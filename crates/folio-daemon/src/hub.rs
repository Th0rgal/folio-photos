use std::net::SocketAddr;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use axum::body::Bytes;
use axum::extract::{DefaultBodyLimit, Path as AxumPath, Query, State};
use axum::http::{HeaderMap, StatusCode, header};
use axum::response::IntoResponse;
use axum::routing::{get, post};
use axum::{Json, Router};
use folio_core::crdt::SyncOp;
use folio_core::exif::{ExifMetadata, parse_exif, parse_video_metadata_from_file};
use folio_core::identity::{b2_tier0_key, b2_tier1_key, media_mime_type};
use folio_core::media::{build_derivatives, build_video_derivatives};
use folio_core::{Catalog, CatalogFilter, PhotoSource};
use serde::{Deserialize, Serialize};
use tokio::sync::Semaphore;

use crate::b2::B2Client;
use crate::cache::MediaStore;
use crate::ingest::{index_all_b2_prefixes_locked, ingest_photo_bytes};

#[derive(Clone)]
pub struct HubState {
    pub catalog: Arc<Mutex<Catalog>>,
    pub store: MediaStore,
    pub b2: Option<B2Client>,
    pub device_id: String,
    pub tmp_dir: PathBuf,
    pub b2_indexing: Arc<AtomicBool>,
    pub hydrate_sem: Arc<Semaphore>,
}

impl HubState {
    pub fn new(
        catalog: Arc<Mutex<Catalog>>,
        store: MediaStore,
        b2: Option<B2Client>,
        device_id: String,
        tmp_dir: PathBuf,
    ) -> Self {
        Self {
            catalog,
            store,
            b2,
            device_id,
            tmp_dir,
            b2_indexing: Arc::new(AtomicBool::new(false)),
            hydrate_sem: Arc::new(Semaphore::new(8)),
        }
    }
}

#[derive(Deserialize)]
struct OpsQuery {
    since: Option<String>,
}

#[derive(Deserialize)]
struct PushOpsBody {
    ops: Vec<SyncOp>,
}

#[derive(Deserialize)]
struct AssetsQuery {
    source: Option<String>,
    media_kind: Option<String>,
    favorites_only: Option<bool>,
    tag: Option<String>,
    recipe: Option<String>,
    q: Option<String>,
    limit: Option<usize>,
    offset: Option<usize>,
}

#[derive(Deserialize)]
struct UploadQuery {
    source: Option<String>,
    filename: Option<String>,
}

#[derive(Serialize)]
struct HealthResp {
    ok: bool,
    device_id: String,
    b2_remote: String,
    b2_indexing: bool,
    stats: folio_core::CatalogStats,
}

pub fn build_router(state: HubState) -> Router {
    Router::new()
        .route("/v1/health", get(health))
        .route("/v1/assets", get(list_assets))
        .route("/v1/ops", get(get_ops).post(post_ops))
        .route("/v1/deriv/t0/:sha", get(get_tier0))
        .route("/v1/deriv/t1/:sha", get(get_tier1))
        .route("/v1/original/:sha", get(get_original))
        .route("/v1/upload", post(upload_photo))
        .route("/v1/index-b2", post(trigger_index_b2))
        .layer(DefaultBodyLimit::max(512 * 1024 * 1024))
        .with_state(state)
}

pub async fn serve_hub(addr: SocketAddr, state: HubState) -> Result<(), String> {
    if state.b2.is_some() {
        let bg_state = state.clone();
        tokio::spawn(async move {
            loop {
                run_b2_index_once(&bg_state).await;
                warm_unhydrated_b2_derivatives(&bg_state, 64).await;
                tokio::time::sleep(Duration::from_secs(15 * 60)).await;
            }
        });
    }
    let app = build_router(state);
    let listener = tokio::net::TcpListener::bind(addr)
        .await
        .map_err(|e| format!("bind {addr}: {e}"))?;
    tracing::info!("Folio Photos dgx-spark hub listening on http://{addr}");
    axum::serve(listener, app)
        .await
        .map_err(|e| format!("serve error: {e}"))
}

/// Low-priority background warmer that steadily generates Tier-0 (320px WebP) and Tier-1 (2048px JPEG)
/// derivatives for B2-indexed Fuji/Canon archives so mobile & desktop browsing stays instant.
async fn warm_unhydrated_b2_derivatives(st: &HubState, batch_limit: usize) {
    let pending = {
        let Ok(cat) = st.catalog.lock() else {
            return;
        };
        cat.list_unhydrated_b2_assets(batch_limit).unwrap_or_default()
    };
    if pending.is_empty() {
        return;
    }
    tracing::info!(
        "Background B2 derivative warmer starting on {} unhydrated assets",
        pending.len()
    );
    let mut warmed = 0usize;
    let mut handles = Vec::new();
    let warm_sem = Arc::new(Semaphore::new(2));
    for asset in pending {
        let permit = match warm_sem.clone().acquire_owned().await {
            Ok(p) => p,
            Err(_) => break,
        };
        let st_c = st.clone();
        let sha = asset.sha256.clone();
        handles.push(tokio::spawn(async move {
            let _p = permit;
            hydrate_derivative(&st_c, &sha, false).await.is_some()
        }));
    }
    for h in handles {
        if matches!(h.await, Ok(true)) {
            warmed += 1;
        }
    }
    if warmed > 0 {
        tracing::info!("Background B2 derivative warmer finished: warmed={warmed}");
    }
}

async fn run_b2_index_once(st: &HubState) -> Option<crate::ingest::IngestSummary> {
    let b2 = st.b2.clone()?;
    if st
        .b2_indexing
        .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
        .is_err()
    {
        return None;
    }
    let catalog = st.catalog.clone();
    let store = st.store.clone();
    let flag = st.b2_indexing.clone();
    let res = tokio::task::spawn_blocking(move || {
        let out = index_all_b2_prefixes_locked(&catalog, &store, &b2, false, false).ok();
        flag.store(false, Ordering::SeqCst);
        out
    })
    .await
    .ok()
    .flatten();
    if let Some(ref sum) = res {
        tracing::info!(
            "B2 archive index pass finished: scanned={}, ingested={}, existing={}, errors={}",
            sum.scanned,
            sum.ingested,
            sum.deduplicated,
            sum.errors
        );
    }
    res
}

async fn trigger_index_b2(
    State(st): State<HubState>,
) -> Result<Json<serde_json::Value>, StatusCode> {
    if st.b2.is_none() {
        return Ok(Json(serde_json::json!({
            "ok": false,
            "error": "FOLIO_B2_REMOTE not configured on hub",
        })));
    }
    match run_b2_index_once(&st).await {
        Some(sum) => Ok(Json(serde_json::json!({
            "ok": true,
            "already_running": false,
            "scanned": sum.scanned,
            "ingested": sum.ingested,
            "deduplicated": sum.deduplicated,
            "errors": sum.errors,
        }))),
        None => Ok(Json(serde_json::json!({
            "ok": true,
            "already_running": true,
        }))),
    }
}

async fn health(State(st): State<HubState>) -> Result<Json<HealthResp>, StatusCode> {
    let cat = st.catalog.lock().map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
    let stats = cat.stats().map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
    Ok(Json(HealthResp {
        ok: true,
        device_id: st.device_id.clone(),
        b2_remote: st
            .b2
            .as_ref()
            .map(|b| b.remote.clone())
            .unwrap_or_default(),
        b2_indexing: st.b2_indexing.load(Ordering::Relaxed),
        stats,
    }))
}

async fn list_assets(
    State(st): State<HubState>,
    Query(q): Query<AssetsQuery>,
) -> Result<Json<serde_json::Value>, StatusCode> {
    let cat = st.catalog.lock().map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
    let limit = q.limit.unwrap_or(500).clamp(1, 5000);
    let offset = q.offset.unwrap_or(0);
    let filter = CatalogFilter {
        source: q.source.as_deref().map(PhotoSource::from_str_loose),
        media_kind: q.media_kind,
        favorites_only: q.favorites_only.unwrap_or(false),
        tag: q.tag,
        recipe_film: q.recipe,
        search: q.q,
        limit,
        offset,
        ..Default::default()
    };
    let assets = cat
        .list_assets(&filter)
        .map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
    let stats = cat.stats().unwrap_or_default();
    let total = stats.total_assets as usize;
    let has_more = assets.len() >= limit && (offset + assets.len()) < total;
    let tags = cat.list_tags().unwrap_or_default();
    let recipes = cat.list_recipes().unwrap_or_default();
    Ok(Json(serde_json::json!({
        "assets": assets,
        "total": total,
        "limit": limit,
        "offset": offset,
        "has_more": has_more,
        "tags": tags,
        "recipes": recipes,
    })))
}

async fn get_ops(
    State(st): State<HubState>,
    Query(q): Query<OpsQuery>,
) -> Result<Json<serde_json::Value>, StatusCode> {
    let cat = st.catalog.lock().map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
    let ops = cat
        .ops_since(q.since.as_deref().unwrap_or(""), 10_000)
        .map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
    Ok(Json(serde_json::json!({ "ops": ops })))
}

async fn post_ops(
    State(st): State<HubState>,
    Json(body): Json<PushOpsBody>,
) -> Result<Json<serde_json::Value>, StatusCode> {
    let (applied, flushed) = {
        let cat = st.catalog.lock().map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
        let applied = cat
            .apply_ops(&body.ops)
            .map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
        let flushed = if let Some(b2) = &st.b2 {
            b2.flush_ops(&cat, &st.device_id, &st.tmp_dir).unwrap_or(0)
        } else {
            0
        };
        (applied, flushed)
    };
    Ok(Json(serde_json::json!({
        "ok": true,
        "applied": applied,
        "flushed_b2": flushed,
    })))
}

async fn hydrate_derivative(st: &HubState, sha: &str, want_tier1: bool) -> Option<Vec<u8>> {
    // 1. Fast path: local cache or pre-built B2 derivative
    let st_fast = st.clone();
    let sha_fast = sha.to_string();
    let existing = tokio::task::spawn_blocking(move || {
        if want_tier1 {
            st_fast.store.load_tier1_bytes(&sha_fast, st_fast.b2.as_ref())
        } else {
            st_fast.store.load_tier0_bytes(&sha_fast, st_fast.b2.as_ref())
        }
    })
    .await
    .ok()
    .flatten();
    if existing.is_some() {
        return existing;
    }

    // 2. On-demand hydration from original (e.g. old B2-indexed Fuji/Canon photos)
    let _permit = st.hydrate_sem.acquire().await.ok()?;
    let st_hyd = st.clone();
    let sha_hyd = sha.to_string();
    tokio::task::spawn_blocking(move || {
        // Re-check local cache in case a concurrent request hydrated this asset while waiting
        if want_tier1 {
            if let Ok(bytes) = std::fs::read(st_hyd.store.tier1_path(&sha_hyd)) {
                return Some(bytes);
            }
        } else if let Ok(bytes) = std::fs::read(st_hyd.store.tier0_path(&sha_hyd)) {
            return Some(bytes);
        }

        let asset = {
            let cat = st_hyd.catalog.lock().ok()?;
            cat.get_asset(&sha_hyd).ok().flatten()?
        };
        let (meta, deriv, vid_dur_ms) = if asset.is_video() {
            let orig_path = st_hyd
                .store
                .ensure_local_original_path(&asset, st_hyd.b2.as_ref())?;
            let vm = parse_video_metadata_from_file(&orig_path);
            let d = build_video_derivatives(
                Some(&orig_path),
                None,
                vm.width,
                vm.height,
                vm.duration_ms,
            )
            .ok()?;
            let ex = ExifMetadata {
                orientation: 1,
                captured_at: vm.captured_at,
                month_key: vm.month_key,
                camera_make: vm.camera_make,
                camera_model: vm.camera_model,
                gps_lat: vm.gps_lat,
                gps_lon: vm.gps_lon,
                ..Default::default()
            };
            (ex, d, vm.duration_ms)
        } else {
            let orig = st_hyd
                .store
                .load_original_bytes(&asset, st_hyd.b2.as_ref())?;
            let ex = parse_exif(&orig);
            let d = build_derivatives(&orig).ok()?;
            (ex, d, 0)
        };
        // Release the cached full original if it came from B2 so hydrating thousands of
        // archived Fuji/Canon photos & videos keeps disk usage bounded to tiny WebP/JPEG derivatives.
        if asset.local_path.is_none() && !asset.b2_original_key.is_empty() {
            st_hyd.store.drop_cached_original(&asset);
        }
        if let Ok((p0, p1)) =
            st_hyd
                .store
                .store_derivatives(&sha_hyd, &deriv.tier0_webp, &deriv.tier1_jpeg)
        {
            if let Ok(cat) = st_hyd.catalog.lock() {
                let _ = cat.update_asset_hydrated(
                    &sha_hyd,
                    deriv.orig_width,
                    deriv.orig_height,
                    &meta,
                    true,
                    true,
                );
                if vid_dur_ms > 0 {
                    let _ = cat.update_asset_duration(&sha_hyd, vid_dur_ms);
                }
            }
            // Persist derivatives back to B2 so future devices/restarts never re-download the original
            if let Some(b2_client) = st_hyd.b2.clone() {
                let sha_up = sha_hyd.clone();
                std::thread::spawn(move || {
                    let _ = b2_client.upload_file(&p0, &b2_tier0_key(&sha_up));
                    let _ = b2_client.upload_file(&p1, &b2_tier1_key(&sha_up));
                });
            }
        }
        Some(if want_tier1 {
            deriv.tier1_jpeg
        } else {
            deriv.tier0_webp
        })
    })
    .await
    .ok()
    .flatten()
}

async fn get_tier0(
    State(st): State<HubState>,
    AxumPath(sha): AxumPath<String>,
) -> impl IntoResponse {
    match hydrate_derivative(&st, &sha, false).await {
        Some(bytes) => ([(header::CONTENT_TYPE, "image/webp")], bytes).into_response(),
        None => StatusCode::NOT_FOUND.into_response(),
    }
}

async fn get_tier1(
    State(st): State<HubState>,
    AxumPath(sha): AxumPath<String>,
) -> impl IntoResponse {
    match hydrate_derivative(&st, &sha, true).await {
        Some(bytes) => ([(header::CONTENT_TYPE, "image/jpeg")], bytes).into_response(),
        None => StatusCode::NOT_FOUND.into_response(),
    }
}

fn parse_http_byte_range(range_hdr: &str, total_len: u64) -> Option<Result<(u64, u64), ()>> {
    let spec = range_hdr.trim().strip_prefix("bytes=")?;
    let first = spec.split(',').next()?.trim();
    let (start_s, end_s) = first.split_once('-')?;
    if total_len == 0 {
        return Some(Err(()));
    }
    if start_s.is_empty() {
        // Suffix range `bytes=-500`
        let suffix: u64 = end_s.parse().ok()?;
        if suffix == 0 {
            return Some(Err(()));
        }
        let start = total_len.saturating_sub(suffix);
        Some(Ok((start, total_len - 1)))
    } else {
        let start: u64 = start_s.parse().ok()?;
        if start >= total_len {
            return Some(Err(()));
        }
        let end = if end_s.is_empty() {
            total_len - 1
        } else {
            let e: u64 = end_s.parse().ok()?;
            if e < start {
                return Some(Err(()));
            }
            e.min(total_len - 1)
        };
        Some(Ok((start, end)))
    }
}

async fn get_original(
    State(st): State<HubState>,
    AxumPath(sha): AxumPath<String>,
    headers: HeaderMap,
) -> impl IntoResponse {
    use tokio::io::{AsyncReadExt, AsyncSeekExt};

    let st_clone = st.clone();
    let resolved = tokio::task::spawn_blocking(move || {
        let asset = {
            let cat = st_clone.catalog.lock().ok()?;
            cat.get_asset(&sha).ok().flatten()?
        };
        let path = st_clone
            .store
            .ensure_local_original_path(&asset, st_clone.b2.as_ref())?;
        Some((path, media_mime_type(&asset.ext)))
    })
    .await
    .ok()
    .flatten();

    let Some((file_path, mime)) = resolved else {
        return StatusCode::NOT_FOUND.into_response();
    };
    let Ok(mut file) = tokio::fs::File::open(&file_path).await else {
        return StatusCode::NOT_FOUND.into_response();
    };
    let Ok(md) = file.metadata().await else {
        return StatusCode::NOT_FOUND.into_response();
    };
    let total_len = md.len();

    if let Some(range_val) = headers.get(header::RANGE).and_then(|v| v.to_str().ok())
        && let Some(parsed) = parse_http_byte_range(range_val, total_len)
    {
        match parsed {
            Err(()) => {
                return (
                    StatusCode::RANGE_NOT_SATISFIABLE,
                    [
                        (header::ACCEPT_RANGES, "bytes".to_string()),
                        (header::CONTENT_RANGE, format!("bytes */{total_len}")),
                    ],
                )
                    .into_response();
            }
            Ok((start, end)) => {
                let slice_len = (end - start + 1) as usize;
                if file.seek(std::io::SeekFrom::Start(start)).await.is_err() {
                    return StatusCode::INTERNAL_SERVER_ERROR.into_response();
                }
                let mut buf = vec![0u8; slice_len];
                if file.read_exact(&mut buf).await.is_err() {
                    return StatusCode::INTERNAL_SERVER_ERROR.into_response();
                }
                return (
                    StatusCode::PARTIAL_CONTENT,
                    [
                        (header::CONTENT_TYPE, mime.to_string()),
                        (header::ACCEPT_RANGES, "bytes".to_string()),
                        (
                            header::CONTENT_RANGE,
                            format!("bytes {start}-{end}/{total_len}"),
                        ),
                        (header::CONTENT_LENGTH, slice_len.to_string()),
                    ],
                    buf,
                )
                    .into_response();
            }
        }
    }

    let mut buf = Vec::with_capacity(total_len as usize);
    if file.read_to_end(&mut buf).await.is_err() {
        return StatusCode::INTERNAL_SERVER_ERROR.into_response();
    }
    (
        StatusCode::OK,
        [
            (header::CONTENT_TYPE, mime.to_string()),
            (header::ACCEPT_RANGES, "bytes".to_string()),
            (header::CONTENT_LENGTH, buf.len().to_string()),
        ],
        buf,
    )
        .into_response()
}

async fn upload_photo(
    State(st): State<HubState>,
    Query(q): Query<UploadQuery>,
    body: Bytes,
) -> Result<Json<serde_json::Value>, StatusCode> {
    let source = q
        .source
        .as_deref()
        .map(PhotoSource::from_str_loose)
        .unwrap_or(PhotoSource::Other);
    let filename = q.filename.unwrap_or_else(|| "upload.jpg".to_string());
    let st_clone = st.clone();
    let (record, is_new) = tokio::task::spawn_blocking(move || {
        let cat = st_clone
            .catalog
            .lock()
            .map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
        ingest_photo_bytes(
            &cat,
            &st_clone.store,
            &body,
            &filename,
            None,
            source,
            st_clone.b2.as_ref(),
            None,
            None,
            false,
        )
        .map_err(|_| StatusCode::BAD_REQUEST)
    })
    .await
    .map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)??;
    Ok(Json(serde_json::json!({
        "ok": true,
        "is_new": is_new,
        "asset": record,
    })))
}

#[cfg(test)]
mod tests {
    use super::*;
    use folio_core::crdt::{HlcClock, OpKind};
    use image::{DynamicImage, RgbaImage};
    use std::io::Cursor;
    use tempfile::tempdir;

    fn sample_jpeg_bytes(w: u32, h: u32, tint: u8) -> Vec<u8> {
        let mut rgba = RgbaImage::new(w, h);
        for (x, y, px) in rgba.enumerate_pixels_mut() {
            *px = image::Rgba([tint, (x % 256) as u8, (y % 256) as u8, 255]);
        }
        let mut out = Vec::new();
        DynamicImage::ImageRgba8(rgba)
            .write_to(&mut Cursor::new(&mut out), image::ImageFormat::Jpeg)
            .unwrap();
        out
    }

    #[tokio::test]
    async fn hub_health_and_ops_roundtrip() {
        let dir = tempdir().unwrap();
        let cat = Catalog::open(&dir.path().join("folio.db")).unwrap();
        let store = MediaStore::new(&dir.path().join("cache"), &dir.path().join("rgba"));
        let state = HubState::new(
            Arc::new(Mutex::new(cat)),
            store,
            None,
            "dgx-spark".into(),
            dir.path().join("tmp"),
        );

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let app = build_router(state);
        tokio::spawn(async move {
            let _ = axum::serve(listener, app).await;
        });

        let client = reqwest::Client::new();
        let health: serde_json::Value = client
            .get(format!("http://{addr}/v1/health"))
            .send()
            .await
            .unwrap()
            .json()
            .await
            .unwrap();
        assert_eq!(health["ok"], true);

        let mut clk = HlcClock::new("razr-60");
        let op = SyncOp {
            hlc: clk.tick_at(9000),
            asset: "sha_test".into(),
            kind: OpKind::SetFavorite { value: true },
        };
        let push_resp: serde_json::Value = client
            .post(format!("http://{addr}/v1/ops"))
            .json(&serde_json::json!({ "ops": [op] }))
            .send()
            .await
            .unwrap()
            .json()
            .await
            .unwrap();
        assert_eq!(push_resp["applied"], 1);

        let pull_resp: serde_json::Value = client
            .get(format!("http://{addr}/v1/ops"))
            .send()
            .await
            .unwrap()
            .json()
            .await
            .unwrap();
        assert_eq!(pull_resp["ops"].as_array().unwrap().len(), 1);
    }

    #[tokio::test]
    async fn hub_indexes_b2_fuji_and_canon_and_hydrates_on_demand() {
        let dir = tempdir().unwrap();
        let mock_b2 = dir.path().join("mock-b2");
        std::fs::create_dir_all(mock_b2.join("pictures/fuji/2025")).unwrap();
        std::fs::create_dir_all(mock_b2.join("pictures/canon/2024")).unwrap();
        std::fs::create_dir_all(mock_b2.join("canon")).unwrap();
        std::fs::create_dir_all(mock_b2.join("pictures/old_nfts")).unwrap();

        std::fs::write(
            mock_b2.join("pictures/fuji/2025/DSCF0101.JPG"),
            sample_jpeg_bytes(480, 320, 210),
        )
        .unwrap();
        std::fs::write(
            mock_b2.join("pictures/canon/2024/IMG_0202.JPG"),
            sample_jpeg_bytes(320, 480, 90),
        )
        .unwrap();
        std::fs::write(
            mock_b2.join("canon/IMG_0303.JPG"),
            sample_jpeg_bytes(400, 300, 140),
        )
        .unwrap();
        // NFTs should NOT be indexed automatically!
        std::fs::write(
            mock_b2.join("pictures/old_nfts/nft_0001.png"),
            sample_jpeg_bytes(200, 200, 50),
        )
        .unwrap();
        // Canonical Folio original under `photos/originals/YYYY-MM/<real-sha256>.jpg` must keep its real SHA-256
        let phone_jpg = sample_jpeg_bytes(320, 400, 180);
        let phone_sha = folio_core::identity::sha256_bytes(&phone_jpg);
        std::fs::create_dir_all(mock_b2.join("photos/originals/2026-11")).unwrap();
        std::fs::write(
            mock_b2.join(format!("photos/originals/2026-11/{phone_sha}.jpg")),
            &phone_jpg,
        )
        .unwrap();

        let cat = Catalog::open(&dir.path().join("hub.db")).unwrap();
        let store = MediaStore::new(&dir.path().join("cache"), &dir.path().join("rgba"));
        let b2 = B2Client::new(mock_b2.to_string_lossy().to_string()).unwrap();
        let state = HubState::new(
            Arc::new(Mutex::new(cat)),
            store,
            Some(b2),
            "dgx-spark".into(),
            dir.path().join("tmp"),
        );

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let app = build_router(state);
        tokio::spawn(async move {
            let _ = axum::serve(listener, app).await;
        });

        let client = reqwest::Client::new();
        let idx: serde_json::Value = client
            .post(format!("http://{addr}/v1/index-b2"))
            .send()
            .await
            .unwrap()
            .json()
            .await
            .unwrap();
        assert_eq!(idx["ok"], true);
        assert_eq!(idx["ingested"], 4);

        // Re-running index-b2 must deduplicate cleanly (0 new)
        let idx2: serde_json::Value = client
            .post(format!("http://{addr}/v1/index-b2"))
            .send()
            .await
            .unwrap()
            .json()
            .await
            .unwrap();
        assert_eq!(idx2["ingested"], 0);
        assert_eq!(idx2["deduplicated"], 4);

        let list: serde_json::Value = client
            .get(format!("http://{addr}/v1/assets?limit=100"))
            .send()
            .await
            .unwrap()
            .json()
            .await
            .unwrap();
        let assets = list["assets"].as_array().unwrap();
        assert_eq!(assets.len(), 4);
        assert_eq!(list["total"], 4);
        assert!(
            assets.iter().any(|a| a["sha256"].as_str() == Some(phone_sha.as_str())),
            "photos/originals/<sha256>.jpg must preserve its canonical content SHA-256"
        );

        // On-demand hydration of t0 & t1 for a B2-only photo must succeed (not 404!)
        let sha = assets[0]["sha256"].as_str().unwrap();
        let t0_resp = client
            .get(format!("http://{addr}/v1/deriv/t0/{sha}"))
            .send()
            .await
            .unwrap();
        assert!(t0_resp.status().is_success());
        let t0_bytes = t0_resp.bytes().await.unwrap();
        assert!(!t0_bytes.is_empty());

        let t1_resp = client
            .get(format!("http://{addr}/v1/deriv/t1/{sha}"))
            .send()
            .await
            .unwrap();
        assert!(t1_resp.status().is_success());
        let t1_bytes = t1_resp.bytes().await.unwrap();
        assert!(!t1_bytes.is_empty());

        // Desktop client with ONLY hub_url (b2 = None) must sync all 3 B2 photos and render RGBA frames!
        let desk_cat = Arc::new(Mutex::new(
            Catalog::open(&dir.path().join("desktop.db")).unwrap(),
        ));
        let desk_store = MediaStore::new(
            &dir.path().join("desk-cache"),
            &dir.path().join("desk-rgba"),
        )
        .with_hub_url(Some(format!("http://{addr}")));
        let rep = crate::sync::sync_all(
            desk_cat.clone(),
            &desk_store,
            &dir.path().join("desk-vault"),
            "m2air",
            Some(&format!("http://{addr}")),
            None,
            false,
        )
        .await
        .unwrap();
        assert_eq!(rep.synced_assets, 4);
        let desk_assets = desk_cat
            .lock()
            .unwrap()
            .list_assets(&CatalogFilter::default())
            .unwrap();
        assert_eq!(desk_assets.len(), 4);
        let frame = tokio::task::spawn_blocking(move || {
            desk_store.ensure_rgba_frame(&desk_assets[0], &Default::default(), 320, None)
        })
        .await
        .unwrap()
        .unwrap();
        assert!(frame.width > 0 && frame.height > 0);
    }
}
