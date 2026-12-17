use std::fs;
use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::sync::{Arc, Mutex};

use folio_core::crdt::{CropRect, HlcClock, OpKind, SyncOp};
use folio_core::media::{has_turbojpeg, materialize_edited_jpeg};
use folio_core::{Catalog, CatalogFilter, PhotoSource};
use serde::{Deserialize, Serialize};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::{UnixListener, UnixStream};

use crate::b2::B2Client;
use crate::cache::MediaStore;
use crate::ingest::{index_b2_prefix, ingest_directory, ingest_takeout};
use crate::sync::sync_all;
use crate::vault::reconcile_favorites_vault;

#[derive(Clone)]
pub struct DaemonCtx {
    pub catalog: Arc<Mutex<Catalog>>,
    pub clock: Arc<Mutex<HlcClock>>,
    pub store: MediaStore,
    pub vault_dir: PathBuf,
    pub device_id: String,
    pub hub_url: Option<String>,
    pub b2: Option<B2Client>,
    pub pin_originals_default: bool,
}

#[derive(Debug, Deserialize)]
pub struct RpcRequest {
    pub method: String,
    #[serde(default)]
    pub params: serde_json::Value,
}

#[derive(Debug, Serialize)]
pub struct RpcResponse {
    pub ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub result: Option<serde_json::Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

impl RpcResponse {
    fn ok(val: serde_json::Value) -> Self {
        Self {
            ok: true,
            result: Some(val),
            error: None,
        }
    }
    fn err(msg: impl Into<String>) -> Self {
        Self {
            ok: false,
            result: None,
            error: Some(msg.into()),
        }
    }
}

pub async fn serve_unix(socket_path: PathBuf, ctx: DaemonCtx) -> Result<(), String> {
    if let Some(parent) = socket_path.parent() {
        fs::create_dir_all(parent).map_err(|e| e.to_string())?;
    }
    let _ = fs::remove_file(&socket_path);
    let listener = UnixListener::bind(&socket_path).map_err(|e| e.to_string())?;
    tracing::info!("Folio Photos local IPC socket ready at {}", socket_path.display());

    // Background periodic sync with dgx-spark hub / Backblaze B2 so Desktop stays fresh automatically
    if ctx.hub_url.is_some() || ctx.b2.is_some() {
        let bg = ctx.clone();
        tokio::spawn(async move {
            tokio::time::sleep(std::time::Duration::from_secs(2)).await;
            loop {
                match sync_all(
                    bg.catalog.clone(),
                    &bg.store,
                    &bg.vault_dir,
                    &bg.device_id,
                    bg.hub_url.as_deref(),
                    bg.b2.as_ref(),
                    bg.pin_originals_default,
                )
                .await
                {
                    Ok(rep) => tracing::info!(
                        "Background sync ({}) finished: synced_assets={}, pulled_ops={}, pushed_ops={}",
                        rep.via,
                        rep.synced_assets,
                        rep.pulled_ops,
                        rep.pushed_ops
                    ),
                    Err(e) => tracing::debug!("Background sync skipped/failed: {e}"),
                }
                tokio::time::sleep(std::time::Duration::from_secs(10 * 60)).await;
            }
        });
    }

    loop {
        let (stream, _) = listener.accept().await.map_err(|e| e.to_string())?;
        let ctx_clone = ctx.clone();
        tokio::spawn(async move {
            handle_client(stream, ctx_clone).await;
        });
    }
}

async fn handle_client(stream: UnixStream, ctx: DaemonCtx) {
    let (reader, mut writer) = stream.into_split();
    let mut lines = BufReader::new(reader).lines();
    while let Ok(Some(line)) = lines.next_line().await {
        if line.trim().is_empty() {
            continue;
        }
        let resp = match serde_json::from_str::<RpcRequest>(&line) {
            Ok(req) => dispatch(req, &ctx).await,
            Err(e) => RpcResponse::err(format!("invalid JSON request: {e}")),
        };
        if let Ok(mut out) = serde_json::to_string(&resp) {
            out.push('\n');
            if writer.write_all(out.as_bytes()).await.is_err() {
                break;
            }
        }
    }
}

async fn dispatch(req: RpcRequest, ctx: &DaemonCtx) -> RpcResponse {
    match req.method.as_str() {
        "status" => {
            let stats_res = {
                let Ok(cat) = ctx.catalog.lock() else {
                    return RpcResponse::err("catalog lock poisoned");
                };
                cat.stats()
            };
            match stats_res {
                Ok(stats) => {
                    let store_c = ctx.store.clone();
                    let cache = tokio::task::spawn_blocking(move || store_c.cache_stats())
                        .await
                        .unwrap_or_default();
                    RpcResponse::ok(serde_json::json!({
                        "online": true,
                        "device_id": ctx.device_id,
                        "hub_url": ctx.hub_url.clone().unwrap_or_default(),
                        "b2_remote": ctx.b2.as_ref().map(|b| b.remote.clone()).unwrap_or_default(),
                        "turbojpeg": has_turbojpeg(),
                        "stats": stats,
                        "cache": cache,
                    }))
                }
                Err(e) => RpcResponse::err(e.to_string()),
            }
        }

        "render_thumbs" => {
            let shas: Vec<String> = req
                .params
                .get("shas")
                .and_then(|v| v.as_array())
                .map(|arr| {
                    arr.iter()
                        .filter_map(|x| x.as_str().map(|s| s.to_string()))
                        .take(64)
                        .collect()
                })
                .unwrap_or_default();
            let thumb_edge = req
                .params
                .get("thumb_edge")
                .and_then(|v| v.as_u64())
                .unwrap_or(320) as u32;
            if shas.is_empty() {
                return RpcResponse::ok(serde_json::json!({ "thumbs": [] }));
            }
            let targets: Vec<(folio_core::AssetRecord, folio_core::crdt::EditRecipe)> = {
                let Ok(cat) = ctx.catalog.lock() else {
                    return RpcResponse::err("catalog lock poisoned");
                };
                shas.iter()
                    .filter_map(|sha| {
                        let a = cat.get_asset(sha).ok()??;
                        let e = cat.load_edit_state(sha).unwrap_or_default();
                        Some((a, e))
                    })
                    .collect()
            };
            let sem = Arc::new(tokio::sync::Semaphore::new(8));
            let mut handles = Vec::with_capacity(targets.len());
            for (asset, edit) in targets {
                let Ok(permit) = sem.clone().acquire_owned().await else {
                    break;
                };
                let store_c = ctx.store.clone();
                let b2_c = ctx.b2.clone();
                handles.push(tokio::task::spawn_blocking(move || {
                    let _p = permit;
                    let sha = asset.sha256.clone();
                    match store_c.ensure_rgba_frame(&asset, &edit, thumb_edge, b2_c.as_ref()) {
                        Ok(frame) => Some(serde_json::json!({
                            "sha256": sha,
                            "thumb_path": frame.rgba_path,
                            "thumb_w": frame.width,
                            "thumb_h": frame.height,
                        })),
                        Err(_) => None,
                    }
                }));
            }
            let mut thumbs = Vec::with_capacity(handles.len());
            for h in handles {
                if let Ok(Some(item)) = h.await {
                    thumbs.push(item);
                }
            }
            RpcResponse::ok(serde_json::json!({ "thumbs": thumbs }))
        }

        "clear_cache" => {
            let store_c = ctx.store.clone();
            let cache = tokio::task::spawn_blocking(move || store_c.clear_volatile_cache())
                .await
                .unwrap_or_default();
            RpcResponse::ok(serde_json::json!({ "cache": cache }))
        }

        "warm_thumbs" => {
            let limit = req
                .params
                .get("limit")
                .and_then(|v| v.as_u64())
                .unwrap_or(500) as usize;
            let thumb_edge = req
                .params
                .get("thumb_edge")
                .and_then(|v| v.as_u64())
                .unwrap_or(320) as u32;
            let targets: Vec<(folio_core::AssetRecord, folio_core::crdt::EditRecipe)> = {
                let Ok(cat) = ctx.catalog.lock() else {
                    return RpcResponse::err("catalog lock poisoned");
                };
                cat.list_assets(&CatalogFilter {
                    limit: limit.min(5000),
                    ..Default::default()
                })
                .unwrap_or_default()
                .into_iter()
                .filter_map(|a| {
                    let e = cat.load_edit_state(&a.sha256).unwrap_or_default();
                    if ctx.store.get_cached_rgba_frame(&a, &e, thumb_edge).is_some() {
                        None
                    } else {
                        Some((a, e))
                    }
                })
                .collect()
            };
            let queued = targets.len();
            if queued > 0 {
                let store_bg = ctx.store.clone();
                let b2_bg = ctx.b2.clone();
                tokio::spawn(async move {
                    let sem = Arc::new(tokio::sync::Semaphore::new(8));
                    for (a, e) in targets {
                        let Ok(permit) = sem.clone().acquire_owned().await else {
                            break;
                        };
                        let store_c = store_bg.clone();
                        let b2_c = b2_bg.clone();
                        tokio::task::spawn_blocking(move || {
                            let _p = permit;
                            let _ = store_c.ensure_rgba_frame(&a, &e, thumb_edge, b2_c.as_ref());
                        });
                    }
                });
            }
            RpcResponse::ok(serde_json::json!({ "queued": queued }))
        }

        "library" => {
            let source = req
                .params
                .get("source")
                .and_then(|v| v.as_str())
                .filter(|s| !s.is_empty() && *s != "all")
                .map(PhotoSource::from_str_loose);
            let media_kind = req
                .params
                .get("media_kind")
                .and_then(|v| v.as_str())
                .filter(|s| !s.is_empty() && *s != "all")
                .map(ToString::to_string);
            let favorites_only = req
                .params
                .get("favorites_only")
                .and_then(|v| v.as_bool())
                .unwrap_or(false);
            let tag = req
                .params
                .get("tag")
                .and_then(|v| v.as_str())
                .filter(|s| !s.is_empty())
                .map(ToString::to_string);
            let recipe_film = req
                .params
                .get("recipe")
                .and_then(|v| v.as_str())
                .filter(|s| !s.is_empty())
                .map(ToString::to_string);
            let search = req
                .params
                .get("search")
                .and_then(|v| v.as_str())
                .filter(|s| !s.is_empty())
                .map(ToString::to_string);
            let limit = req
                .params
                .get("limit")
                .and_then(|v| v.as_u64())
                .unwrap_or(200) as usize;
            let thumb_edge = req
                .params
                .get("thumb_edge")
                .and_then(|v| v.as_u64())
                .unwrap_or(320) as u32;

            let (assets_with_edits, tags, recipes, months, stats) = {
                let Ok(cat) = ctx.catalog.lock() else {
                    return RpcResponse::err("catalog lock poisoned");
                };
                let filter = CatalogFilter {
                    source,
                    media_kind,
                    favorites_only,
                    tag,
                    recipe_film,
                    search,
                    limit,
                    ..Default::default()
                };
                let assets = match cat.list_assets(&filter) {
                    Ok(a) => a,
                    Err(e) => return RpcResponse::err(e.to_string()),
                };
                let pairs: Vec<(folio_core::AssetRecord, folio_core::crdt::EditRecipe)> = assets
                    .into_iter()
                    .map(|a| {
                        let e = cat.load_edit_state(&a.sha256).unwrap_or_default();
                        (a, e)
                    })
                    .collect();
                let tags = cat.list_tags().unwrap_or_default();
                let recipes = cat.list_recipes().unwrap_or_default();
                let months = cat.list_months().unwrap_or_default();
                let stats = cat.stats().unwrap_or_default();
                (pairs, tags, recipes, months, stats)
            };

            // Instant pass: NEVER block the `library` RPC on synchronous image decodes or remote
            // network hydrations! Return all catalog tiles immediately using already-cached RGBA
            // frames (<50ms for 5,000+ photos) and decode/hydrate missing thumbnails concurrently.
            let mut tiles = Vec::with_capacity(assets_with_edits.len());
            let mut dim_updates: Vec<(String, u32, u32)> = Vec::new();
            let mut bg_warm: Vec<(folio_core::AssetRecord, folio_core::crdt::EditRecipe)> = Vec::new();

            for (mut a, edit) in assets_with_edits {
                let thumb = match ctx
                    .store
                    .get_cached_rgba_frame(&a, &edit, thumb_edge)
                {
                    Some(hit) => Some(hit),
                    None => {
                        if bg_warm.len() < 120 {
                            bg_warm.push((a.clone(), edit.clone()));
                        }
                        None
                    }
                };
                // Self-heal missing or orientation-inverted stored dimensions when the
                // unedited decoded thumbnail reveals the true oriented aspect ratio.
                if let Some(ref t) = thumb
                    && t.width > 0
                    && t.height > 0
                    && edit.rotate_cw % 360 == 0
                    && edit.crop.is_none()
                {
                    let missing = a.width == 0 || a.height == 0;
                    let inverted = !missing
                        && a.width != a.height
                        && t.width != t.height
                        && (a.width > a.height) != (t.width > t.height);
                    if missing {
                        a.width = t.width;
                        a.height = t.height;
                        dim_updates.push((a.sha256.clone(), a.width, a.height));
                    } else if inverted {
                        std::mem::swap(&mut a.width, &mut a.height);
                        dim_updates.push((a.sha256.clone(), a.width, a.height));
                    }
                }
                tiles.push(serde_json::json!({
                    "asset": a,
                    "thumb_path": thumb.as_ref().map(|t| t.rgba_path.as_str()).unwrap_or(""),
                    "thumb_w": thumb.as_ref().map(|t| t.width).unwrap_or(0),
                    "thumb_h": thumb.as_ref().map(|t| t.height).unwrap_or(0),
                }));
            }

            if !dim_updates.is_empty()
                && let Ok(cat) = ctx.catalog.lock()
            {
                for (sha, w, h) in dim_updates {
                    let _ = cat.update_asset_dimensions(&sha, w, h);
                }
            }

            if !bg_warm.is_empty() {
                let store_bg = ctx.store.clone();
                let b2_bg = ctx.b2.clone();
                let cat_bg = ctx.catalog.clone();
                tokio::spawn(async move {
                    let sem = Arc::new(tokio::sync::Semaphore::new(4));
                    for (ba, be) in bg_warm {
                        let Ok(permit) = sem.clone().acquire_owned().await else {
                            break;
                        };
                        let store_c = store_bg.clone();
                        let b2_c = b2_bg.clone();
                        let cat_c = cat_bg.clone();
                        tokio::task::spawn_blocking(move || {
                            let _p = permit;
                            if let Ok(frame) =
                                store_c.ensure_rgba_frame(&ba, &be, thumb_edge, b2_c.as_ref())
                                && (ba.width == 0 || ba.height == 0)
                                && frame.width > 0
                                && frame.height > 0
                                && be.rotate_cw % 360 == 0
                                && be.crop.is_none()
                                && let Ok(cat) = cat_c.lock()
                            {
                                let _ = cat.update_asset_dimensions(
                                    &ba.sha256,
                                    frame.width,
                                    frame.height,
                                );
                            }
                        });
                    }
                });
            }

            RpcResponse::ok(serde_json::json!({
                "stats": stats,
                "tags": tags,
                "recipes": recipes,
                "months": months,
                "tiles": tiles,
            }))
        }

        "render_photo" => {
            let Some(sha) = req.params.get("sha").and_then(|v| v.as_str()) else {
                return RpcResponse::err("missing params.sha");
            };
            let max_edge = req
                .params
                .get("max_edge")
                .and_then(|v| v.as_u64())
                .unwrap_or(2048) as u32;
            let prefetch_shas: Vec<String> = req
                .params
                .get("prefetch")
                .and_then(|v| v.as_array())
                .map(|arr| {
                    arr.iter()
                        .filter_map(|v| v.as_str().map(ToString::to_string))
                        .collect()
                })
                .unwrap_or_default();

            let (mut asset, edit) = {
                let Ok(cat) = ctx.catalog.lock() else {
                    return RpcResponse::err("catalog lock poisoned");
                };
                let Some(a) = cat.get_asset(sha).ok().flatten() else {
                    return RpcResponse::err(format!("asset not found: {sha}"));
                };
                let e = cat.load_edit_state(sha).unwrap_or_default();
                (a, e)
            };

            // Opportunistically backfill video duration / GPS or EXIF GPS from local files.
            if let Some(local_p) = asset
                .local_path
                .clone()
                .or_else(|| asset.pinned_local_path.clone())
            {
                let lp = std::path::Path::new(&local_p);
                if asset.is_video() && (asset.duration_ms == 0 || asset.gps_lat.is_none()) && lp.exists() {
                    let vm = folio_core::exif::parse_video_metadata_from_file(lp);
                    if asset.duration_ms == 0 && vm.duration_ms > 0 {
                        asset.duration_ms = vm.duration_ms;
                        if let Ok(cat) = ctx.catalog.lock() {
                            let _ = cat.update_asset_duration(&asset.sha256, vm.duration_ms);
                        }
                    }
                    if asset.gps_lat.is_none()
                        && let (Some(lat), Some(lon)) = (vm.gps_lat, vm.gps_lon)
                    {
                        asset.gps_lat = Some(lat);
                        asset.gps_lon = Some(lon);
                        if let Ok(cat) = ctx.catalog.lock() {
                            let _ = cat.update_asset_gps(&asset.sha256, lat, lon);
                        }
                    }
                } else if !asset.is_video()
                    && asset.gps_lat.is_none()
                    && let Ok(mut f) = fs::File::open(lp)
                {
                    use std::io::Read;
                    let mut hdr = vec![0u8; 131_072];
                    if let Ok(n) = f.read(&mut hdr) {
                        hdr.truncate(n);
                        let ex = folio_core::exif::parse_exif(&hdr);
                        if let (Some(lat), Some(lon)) = (ex.gps_lat, ex.gps_lon) {
                            asset.gps_lat = Some(lat);
                            asset.gps_lon = Some(lon);
                            if let Ok(cat) = ctx.catalog.lock() {
                                let _ = cat.update_asset_gps(&asset.sha256, lat, lon);
                            }
                        }
                    }
                }
            }

            // Spawn directional prefetch for neighbors (idx-2..idx+2)
            if !prefetch_shas.is_empty() {
                let ctx_bg = ctx.clone();
                tokio::task::spawn_blocking(move || {
                    for psha in prefetch_shas {
                        let pair = {
                            let Ok(cat) = ctx_bg.catalog.lock() else {
                                break;
                            };
                            cat.get_asset(&psha)
                                .ok()
                                .flatten()
                                .map(|a| (a, cat.load_edit_state(&psha).unwrap_or_default()))
                        };
                        if let Some((pa, pe)) = pair {
                            let _ = ctx_bg
                                .store
                                .ensure_rgba_frame(&pa, &pe, max_edge, ctx_bg.b2.as_ref());
                        }
                    }
                });
            }

            match ctx
                .store
                .ensure_rgba_frame(&asset, &edit, max_edge, ctx.b2.as_ref())
            {
                Ok(frame) => {
                    let stream_url = ctx
                        .hub_url
                        .as_deref()
                        .map(|u| format!("{}/v1/original/{}", u.trim_end_matches('/'), asset.sha256))
                        .unwrap_or_default();
                    RpcResponse::ok(serde_json::json!({
                        "sha256": asset.sha256,
                        "rgba_path": frame.rgba_path,
                        "width": frame.width,
                        "height": frame.height,
                        "stream_url": stream_url,
                        "asset": asset,
                    }))
                }
                Err(e) => RpcResponse::err(e),
            }
        }

        "resolve_video" => {
            let Some(sha) = req.params.get("sha").and_then(|v| v.as_str()) else {
                return RpcResponse::err("missing params.sha");
            };
            let asset = {
                let Ok(cat) = ctx.catalog.lock() else {
                    return RpcResponse::err("catalog lock poisoned");
                };
                let Some(a) = cat.get_asset(sha).ok().flatten() else {
                    return RpcResponse::err(format!("asset not found: {sha}"));
                };
                a
            };
            let store_c = ctx.store.clone();
            let b2_c = ctx.b2.clone();
            let cat_c = ctx.catalog.clone();
            let hub_url = ctx.hub_url.clone();
            match tokio::task::spawn_blocking(move || {
                let local_p = store_c.ensure_local_original_path(&asset, b2_c.as_ref());
                let mut dur = asset.duration_ms;
                let mut w = asset.width;
                let mut h = asset.height;
                if let Some(ref p) = local_p {
                    let vm = folio_core::exif::parse_video_metadata_from_file(p);
                    if dur == 0 && vm.duration_ms > 0 {
                        dur = vm.duration_ms;
                        if let Ok(cat) = cat_c.lock() {
                            let _ = cat.update_asset_duration(&asset.sha256, dur);
                        }
                    }
                    if (w == 0 || h == 0) && vm.width > 0 && vm.height > 0 {
                        w = vm.width;
                        h = vm.height;
                        if let Ok(cat) = cat_c.lock() {
                            let _ = cat.update_asset_dimensions(&asset.sha256, w, h);
                        }
                    }
                }
                let stream_url = hub_url
                    .as_deref()
                    .map(|u| format!("{}/v1/original/{}", u.trim_end_matches('/'), asset.sha256))
                    .unwrap_or_default();
                (
                    asset.sha256,
                    asset.ext,
                    local_p.map(|p| p.to_string_lossy().to_string()).unwrap_or_default(),
                    stream_url,
                    dur,
                    w,
                    h,
                )
            })
            .await
            {
                Ok((sha256, ext, video_path, stream_url, duration_ms, width, height)) => {
                    if video_path.is_empty() && stream_url.is_empty() {
                        RpcResponse::err("video file unavailable locally, on hub, or in B2")
                    } else {
                        RpcResponse::ok(serde_json::json!({
                            "sha256": sha256,
                            "ext": ext,
                            "video_path": video_path,
                            "stream_url": stream_url,
                            "duration_ms": duration_ms,
                            "width": width,
                            "height": height,
                        }))
                    }
                }
                Err(e) => RpcResponse::err(e.to_string()),
            }
        }

        "toggle_favorite" => {
            let Some(sha) = req.params.get("sha").and_then(|v| v.as_str()) else {
                return RpcResponse::err("missing params.sha");
            };
            let explicit = req.params.get("value").and_then(|v| v.as_bool());
            let new_val = {
                let Ok(cat) = ctx.catalog.lock() else {
                    return RpcResponse::err("catalog lock poisoned");
                };
                let cur = cat.load_edit_state(sha).unwrap_or_default().favorite;
                let next = explicit.unwrap_or(!cur);
                let hlc = ctx.clock.lock().unwrap().tick();
                let op = SyncOp {
                    hlc,
                    asset: sha.to_string(),
                    kind: OpKind::SetFavorite { value: next },
                };
                if let Err(e) = cat.apply_ops(&[op]) {
                    return RpcResponse::err(e.to_string());
                }
                let _ = reconcile_favorites_vault(
                    &cat,
                    &ctx.store,
                    &ctx.vault_dir,
                    ctx.b2.as_ref(),
                    ctx.pin_originals_default,
                );
                next
            };
            RpcResponse::ok(serde_json::json!({ "sha256": sha, "favorite": new_val }))
        }

        "set_edit" => {
            let Some(sha) = req.params.get("sha").and_then(|v| v.as_str()) else {
                return RpcResponse::err("missing params.sha");
            };
            let rotate_cw = req
                .params
                .get("rotate_cw")
                .and_then(|v| v.as_u64())
                .unwrap_or(0) as u16;
            let crop: Option<CropRect> = req
                .params
                .get("crop")
                .and_then(|v| serde_json::from_value(v.clone()).ok());
            let Ok(cat) = ctx.catalog.lock() else {
                return RpcResponse::err("catalog lock poisoned");
            };
            let hlc = ctx.clock.lock().unwrap().tick();
            let op = SyncOp {
                hlc,
                asset: sha.to_string(),
                kind: OpKind::SetEdit { rotate_cw, crop },
            };
            if let Err(e) = cat.apply_ops(&[op]) {
                return RpcResponse::err(e.to_string());
            }
            let _ = reconcile_favorites_vault(
                &cat,
                &ctx.store,
                &ctx.vault_dir,
                ctx.b2.as_ref(),
                ctx.pin_originals_default,
            );
            RpcResponse::ok(serde_json::json!({ "sha256": sha, "rotate_cw": rotate_cw, "crop": crop }))
        }

        "add_tag" | "remove_tag" => {
            let Some(sha) = req.params.get("sha").and_then(|v| v.as_str()) else {
                return RpcResponse::err("missing params.sha");
            };
            let Some(tag) = req.params.get("tag").and_then(|v| v.as_str()) else {
                return RpcResponse::err("missing params.tag");
            };
            let Ok(cat) = ctx.catalog.lock() else {
                return RpcResponse::err("catalog lock poisoned");
            };
            let hlc = ctx.clock.lock().unwrap().tick();
            let kind = if req.method == "add_tag" {
                OpKind::AddTag { tag: tag.to_string() }
            } else {
                OpKind::RemoveTag { tag: tag.to_string() }
            };
            let op = SyncOp {
                hlc,
                asset: sha.to_string(),
                kind,
            };
            if let Err(e) = cat.apply_ops(&[op]) {
                return RpcResponse::err(e.to_string());
            }
            RpcResponse::ok(serde_json::json!({ "sha256": sha, "tag": tag }))
        }

        "copy_to_clipboard" => {
            let Some(sha) = req.params.get("sha").and_then(|v| v.as_str()) else {
                return RpcResponse::err("missing params.sha");
            };
            let (asset, edit) = {
                let Ok(cat) = ctx.catalog.lock() else {
                    return RpcResponse::err("catalog lock poisoned");
                };
                let Some(a) = cat.get_asset(sha).ok().flatten() else {
                    return RpcResponse::err("asset not found");
                };
                let e = cat.load_edit_state(sha).unwrap_or_default();
                (a, e)
            };
            let jpeg = if asset.is_video() {
                if let Some(t1) = ctx.store.load_tier1_bytes(&asset.sha256, ctx.b2.as_ref()) {
                    t1
                } else if let Some(vp) = ctx.store.ensure_local_original_path(&asset, ctx.b2.as_ref())
                    && let Ok(d) = folio_core::media::build_video_derivatives(
                        Some(&vp),
                        None,
                        asset.width,
                        asset.height,
                        asset.duration_ms,
                    )
                {
                    let _ = ctx.store.store_derivatives(&asset.sha256, &d.tier0_webp, &d.tier1_jpeg);
                    d.tier1_jpeg
                } else {
                    return RpcResponse::err("video poster frame unavailable");
                }
            } else {
                let Some(raw) = ctx
                    .store
                    .load_original_bytes(&asset, ctx.b2.as_ref())
                    .or_else(|| ctx.store.load_tier1_bytes(&asset.sha256, ctx.b2.as_ref()))
                else {
                    return RpcResponse::err("photo bytes unavailable locally or in B2");
                };
                let Ok(j) = materialize_edited_jpeg(&raw, &edit, None) else {
                    return RpcResponse::err("failed to materialize edited JPEG");
                };
                j
            };
            let mut child = match Command::new("wl-copy")
                .args(["--type", "image/jpeg"])
                .stdin(Stdio::piped())
                .spawn()
            {
                Ok(c) => c,
                Err(e) => return RpcResponse::err(format!("wl-copy failed: {e}")),
            };
            if let Some(mut stdin) = child.stdin.take() {
                let _ = std::io::Write::write_all(&mut stdin, &jpeg);
            }
            let _ = child.wait();
            RpcResponse::ok(serde_json::json!({ "copied_bytes": jpeg.len() }))
        }

        "export_photo" => {
            let Some(sha) = req.params.get("sha").and_then(|v| v.as_str()) else {
                return RpcResponse::err("missing params.sha");
            };
            let Some(dest_path) = req.params.get("dest_path").and_then(|v| v.as_str()) else {
                return RpcResponse::err("missing params.dest_path");
            };
            let (asset, edit) = {
                let Ok(cat) = ctx.catalog.lock() else {
                    return RpcResponse::err("catalog lock poisoned");
                };
                let Some(a) = cat.get_asset(sha).ok().flatten() else {
                    return RpcResponse::err("asset not found");
                };
                let e = cat.load_edit_state(sha).unwrap_or_default();
                (a, e)
            };
            let dest = std::path::Path::new(dest_path);
            if let Some(parent) = dest.parent() {
                let _ = std::fs::create_dir_all(parent);
            }
            if asset.is_video() {
                let Some(src_vid) = ctx.store.ensure_local_original_path(&asset, ctx.b2.as_ref()) else {
                    return RpcResponse::err("video file unavailable locally or in B2");
                };
                return match std::fs::copy(&src_vid, dest) {
                    Ok(bytes) => RpcResponse::ok(serde_json::json!({
                        "path": dest_path,
                        "bytes": bytes
                    })),
                    Err(e) => RpcResponse::err(format!("failed to copy video to {dest_path}: {e}")),
                };
            }
            let Some(raw) = ctx
                .store
                .load_original_bytes(&asset, ctx.b2.as_ref())
                .or_else(|| ctx.store.load_tier1_bytes(&asset.sha256, ctx.b2.as_ref()))
            else {
                return RpcResponse::err("photo bytes unavailable locally or in B2");
            };
            let has_edits = (edit.rotate_cw % 360) != 0 || edit.crop.is_some();
            let out_bytes = if has_edits {
                match materialize_edited_jpeg(&raw, &edit, None) {
                    Ok(j) => j,
                    Err(_) => raw,
                }
            } else {
                raw
            };
            match std::fs::write(dest, &out_bytes) {
                Ok(()) => RpcResponse::ok(serde_json::json!({
                    "path": dest_path,
                    "bytes": out_bytes.len()
                })),
                Err(e) => RpcResponse::err(format!("failed to write {dest_path}: {e}")),
            }
        }

        "save_media_portal" => {
            let Some(sha) = req.params.get("sha").and_then(|v| v.as_str()) else {
                return RpcResponse::err("missing params.sha");
            };
            let default_name = req
                .params
                .get("default_name")
                .and_then(|v| v.as_str())
                .unwrap_or("folio_export.jpg")
                .to_string();
            let sha_owned = sha.to_string();
            let ctx_c = ctx.clone();
            match tokio::task::spawn_blocking(move || {
                let chosen = choose_save_destination(&default_name);
                let Some(dest_str) = chosen else {
                    return Ok::<Option<String>, String>(None);
                };
                let (asset, edit) = {
                    let cat = ctx_c.catalog.lock().map_err(|_| "catalog lock poisoned".to_string())?;
                    let a = cat
                        .get_asset(&sha_owned)
                        .ok()
                        .flatten()
                        .ok_or_else(|| "asset not found".to_string())?;
                    let e = cat.load_edit_state(&sha_owned).unwrap_or_default();
                    (a, e)
                };
                let dest = std::path::Path::new(&dest_str);
                if let Some(parent) = dest.parent() {
                    let _ = std::fs::create_dir_all(parent);
                }
                if asset.is_video() {
                    let src = ctx_c
                        .store
                        .ensure_local_original_path(&asset, ctx_c.b2.as_ref())
                        .ok_or_else(|| "video file unavailable locally or in B2".to_string())?;
                    std::fs::copy(&src, dest).map_err(|e| e.to_string())?;
                } else {
                    let raw = ctx_c
                        .store
                        .load_original_bytes(&asset, ctx_c.b2.as_ref())
                        .or_else(|| ctx_c.store.load_tier1_bytes(&asset.sha256, ctx_c.b2.as_ref()))
                        .ok_or_else(|| "photo bytes unavailable locally or in B2".to_string())?;
                    let has_edits = (edit.rotate_cw % 360) != 0 || edit.crop.is_some();
                    let out_bytes = if has_edits {
                        materialize_edited_jpeg(&raw, &edit, None).unwrap_or(raw)
                    } else {
                        raw
                    };
                    std::fs::write(dest, &out_bytes).map_err(|e| e.to_string())?;
                }
                Ok(Some(dest_str))
            })
            .await
            {
                Ok(Ok(Some(path))) => RpcResponse::ok(serde_json::json!({ "saved": true, "path": path })),
                Ok(Ok(None)) => RpcResponse::ok(serde_json::json!({ "saved": false, "cancelled": true })),
                Ok(Err(e)) => RpcResponse::err(e),
                Err(e) => RpcResponse::err(e.to_string()),
            }
        }

        "set_hidden" => {
            let Some(sha) = req.params.get("sha").and_then(|v| v.as_str()) else {
                return RpcResponse::err("missing params.sha");
            };
            let hidden = req
                .params
                .get("hidden")
                .and_then(|v| v.as_bool())
                .unwrap_or(true);
            let op = {
                let Ok(mut clock) = ctx.clock.lock() else {
                    return RpcResponse::err("clock lock poisoned");
                };
                SyncOp {
                    hlc: clock.tick(),
                    asset: sha.to_string(),
                    kind: OpKind::SetHidden { value: hidden },
                }
            };
            if let Ok(cat) = ctx.catalog.lock() {
                let _ = cat.apply_ops(&[op]);
            }
            RpcResponse::ok(serde_json::json!({ "sha": sha, "hidden": hidden }))
        }

        "sync_now" => {
            let res = sync_all(
                ctx.catalog.clone(),
                &ctx.store,
                &ctx.vault_dir,
                &ctx.device_id,
                ctx.hub_url.as_deref(),
                ctx.b2.as_ref(),
                ctx.pin_originals_default,
            )
            .await;
            match res {
                Ok(report) => RpcResponse::ok(serde_json::to_value(report).unwrap_or_default()),
                Err(e) => RpcResponse::err(e),
            }
        }

        "import_dir" => {
            let Some(path) = req.params.get("path").and_then(|v| v.as_str()) else {
                return RpcResponse::err("missing params.path");
            };
            let source = req
                .params
                .get("source")
                .and_then(|v| v.as_str())
                .map(PhotoSource::from_str_loose)
                .unwrap_or(PhotoSource::Other);
            let dry_run = req
                .params
                .get("dry_run")
                .and_then(|v| v.as_bool())
                .unwrap_or(false);
            let Ok(cat) = ctx.catalog.lock() else {
                return RpcResponse::err("catalog lock poisoned");
            };
            match ingest_directory(
                &cat,
                &ctx.store,
                &PathBuf::from(path),
                source,
                ctx.b2.as_ref(),
                &ctx.device_id,
                dry_run,
            ) {
                Ok(sum) => RpcResponse::ok(serde_json::to_value(sum).unwrap_or_default()),
                Err(e) => RpcResponse::err(e),
            }
        }

        "import_takeout" => {
            let Some(path) = req.params.get("path").and_then(|v| v.as_str()) else {
                return RpcResponse::err("missing params.path");
            };
            let dry_run = req
                .params
                .get("dry_run")
                .and_then(|v| v.as_bool())
                .unwrap_or(false);
            let Ok(cat) = ctx.catalog.lock() else {
                return RpcResponse::err("catalog lock poisoned");
            };
            match ingest_takeout(
                &cat,
                &ctx.store,
                &PathBuf::from(path),
                ctx.b2.as_ref(),
                &ctx.device_id,
                dry_run,
            ) {
                Ok(sum) => RpcResponse::ok(serde_json::to_value(sum).unwrap_or_default()),
                Err(e) => RpcResponse::err(e),
            }
        }

        "index_b2" => {
            let Some(b2) = &ctx.b2 else {
                return RpcResponse::err("FOLIO_B2_REMOTE not configured");
            };
            let prefix = req
                .params
                .get("prefix")
                .and_then(|v| v.as_str())
                .unwrap_or("pictures/fuji");
            let source = req
                .params
                .get("source")
                .and_then(|v| v.as_str())
                .map(PhotoSource::from_str_loose)
                .unwrap_or(PhotoSource::Fuji);
            let build_derivs = req
                .params
                .get("build_derivs")
                .and_then(|v| v.as_bool())
                .unwrap_or(false);
            let dry_run = req
                .params
                .get("dry_run")
                .and_then(|v| v.as_bool())
                .unwrap_or(true);
            let Ok(cat) = ctx.catalog.lock() else {
                return RpcResponse::err("catalog lock poisoned");
            };
            match index_b2_prefix(&cat, &ctx.store, b2, prefix, source, build_derivs, dry_run) {
                Ok(sum) => RpcResponse::ok(serde_json::to_value(sum).unwrap_or_default()),
                Err(e) => RpcResponse::err(e),
            }
        }

        other => RpcResponse::err(format!("unknown method: {other}")),
    }
}

/// Non-blocking XDG Desktop Portal (`org.freedesktop.portal.FileChooser.SaveFile` -> Flea) file chooser
/// via `busctl --user`, falling back cleanly to `zenity` or `~/Downloads/<default_name>`.
fn choose_save_destination(default_name: &str) -> Option<String> {
    if let Some(portal_res) = portal_save_file_dialog(default_name) {
        return portal_res;
    }
    let home = std::env::var("HOME").unwrap_or_else(|_| "/home/thomas".into());
    let default_dest = format!("{home}/Downloads/{default_name}");
    if let Ok(z) = Command::new("zenity")
        .args([
            "--file-selection",
            "--save",
            "--confirm-overwrite",
            &format!("--title=Save {default_name}"),
            &format!("--filename={default_dest}"),
        ])
        .output()
    {
        if z.status.success() {
            let p = String::from_utf8_lossy(&z.stdout).trim().to_string();
            return (!p.is_empty()).then_some(p);
        }
        return None;
    }
    let _ = fs::create_dir_all(format!("{home}/Downloads"));
    Some(default_dest)
}

/// Returns `Some(Some(path))` if chosen via portal, `Some(None)` if user explicitly cancelled portal,
/// or `None` if XDG Desktop Portal / `busctl` is unavailable on this session.
fn portal_save_file_dialog(current_name: &str) -> Option<Option<String>> {
    use std::io::BufRead;
    use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

    let busctl = ["busctl", "/run/current-system/sw/bin/busctl", "/usr/bin/busctl"]
        .into_iter()
        .find(|cand| {
            if cand.starts_with('/') {
                std::path::Path::new(cand).exists()
            } else {
                Command::new("which")
                    .arg(cand)
                    .stdout(Stdio::null())
                    .stderr(Stdio::null())
                    .status()
                    .is_ok_and(|s| s.success())
            }
        })?;

    let token_ms = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() % 100_000_000)
        .unwrap_or(1);
    let token = format!("folio_{}_{}", std::process::id(), token_ms);

    let mut mon = Command::new(busctl)
        .args([
            "--user",
            "monitor",
            "--json=short",
            "--match",
            "type='signal',interface='org.freedesktop.portal.Request',member='Response'",
        ])
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .ok()?;

    let call = Command::new(busctl)
        .args([
            "--user",
            "call",
            "org.freedesktop.portal.Desktop",
            "/org/freedesktop/portal/desktop",
            "org.freedesktop.portal.FileChooser",
            "SaveFile",
            "ssa{sv}",
            "",
            "Save Folio Media",
            "2",
            "handle_token",
            "s",
            &token,
            "current_name",
            "s",
            current_name,
        ])
        .output();

    let Ok(res) = call else {
        let _ = mon.kill();
        let _ = mon.wait();
        return None;
    };
    if !res.status.success() {
        let _ = mon.kill();
        let _ = mon.wait();
        return None;
    }

    let out_s = String::from_utf8_lossy(&res.stdout);
    let req_path = out_s.split('"').nth(1).unwrap_or("").to_string();
    let stdout = mon.stdout.take()?;
    let reader = std::io::BufReader::new(stdout);
    let deadline = Instant::now() + Duration::from_secs(300);

    let mut result: Option<Option<String>> = None;
    for line_res in reader.lines() {
        if Instant::now() >= deadline {
            break;
        }
        let Ok(line) = line_res else {
            break;
        };
        let trimmed = line.trim();
        if !trimmed.starts_with('{') {
            continue;
        }
        let Ok(ev) = serde_json::from_str::<serde_json::Value>(trimmed) else {
            continue;
        };
        let ev_path = ev.get("path").and_then(|p| p.as_str()).unwrap_or("");
        if !req_path.is_empty() && ev_path != req_path {
            continue;
        }
        if req_path.is_empty() && !ev_path.contains(&token) {
            continue;
        }
        let data = ev
            .get("payload")
            .and_then(|p| p.get("data"))
            .and_then(|d| d.as_array());
        let Some(arr) = data else {
            result = Some(None);
            break;
        };
        let code = arr.first().and_then(|c| c.as_u64()).unwrap_or(1);
        if code != 0 {
            result = Some(None);
            break;
        }
        let uris_val = arr.get(1).and_then(|r| r.get("uris"));
        let first_uri = uris_val
            .and_then(|u| u.get("data").and_then(|d| d.as_array()).or_else(|| u.as_array()))
            .and_then(|a| a.first())
            .and_then(|s| s.as_str());
        if let Some(uri) = first_uri {
            let decoded = if let Some(rest) = uri.strip_prefix("file://") {
                percent_decode_path(rest)
            } else {
                uri.to_string()
            };
            result = Some(Some(decoded));
        } else {
            result = Some(None);
        }
        break;
    }

    let _ = mon.kill();
    let _ = mon.wait();
    result
}

fn percent_decode_path(s: &str) -> String {
    let bytes = s.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%'
            && i + 2 < bytes.len()
            && let Ok(hex) = std::str::from_utf8(&bytes[i + 1..i + 3])
            && let Ok(val) = u8::from_str_radix(hex, 16)
        {
            out.push(val);
            i += 3;
            continue;
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}
