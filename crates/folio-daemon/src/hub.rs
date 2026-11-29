use std::net::SocketAddr;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use axum::body::Bytes;
use axum::extract::{DefaultBodyLimit, Path as AxumPath, Query, State};
use axum::http::{StatusCode, header};
use axum::response::IntoResponse;
use axum::routing::{get, post};
use axum::{Json, Router};
use folio_core::crdt::SyncOp;
use folio_core::{Catalog, CatalogFilter, PhotoSource};
use serde::{Deserialize, Serialize};

use crate::b2::B2Client;
use crate::cache::MediaStore;
use crate::ingest::ingest_photo_bytes;

#[derive(Clone)]
pub struct HubState {
    pub catalog: Arc<Mutex<Catalog>>,
    pub store: MediaStore,
    pub b2: Option<B2Client>,
    pub device_id: String,
    pub tmp_dir: PathBuf,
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
        .layer(DefaultBodyLimit::max(128 * 1024 * 1024))
        .with_state(state)
}

pub async fn serve_hub(addr: SocketAddr, state: HubState) -> Result<(), String> {
    let app = build_router(state);
    let listener = tokio::net::TcpListener::bind(addr)
        .await
        .map_err(|e| format!("bind {addr}: {e}"))?;
    tracing::info!("Folio Photos dgx-spark hub listening on http://{addr}");
    axum::serve(listener, app)
        .await
        .map_err(|e| format!("serve error: {e}"))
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
        stats,
    }))
}

async fn list_assets(
    State(st): State<HubState>,
    Query(q): Query<AssetsQuery>,
) -> Result<Json<serde_json::Value>, StatusCode> {
    let cat = st.catalog.lock().map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
    let filter = CatalogFilter {
        source: q.source.as_deref().map(PhotoSource::from_str_loose),
        favorites_only: q.favorites_only.unwrap_or(false),
        tag: q.tag,
        recipe_film: q.recipe,
        search: q.q,
        limit: q.limit.unwrap_or(500),
        offset: q.offset.unwrap_or(0),
        ..Default::default()
    };
    let assets = cat
        .list_assets(&filter)
        .map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
    let tags = cat.list_tags().unwrap_or_default();
    let recipes = cat.list_recipes().unwrap_or_default();
    Ok(Json(serde_json::json!({
        "assets": assets,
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

async fn get_tier0(
    State(st): State<HubState>,
    AxumPath(sha): AxumPath<String>,
) -> impl IntoResponse {
    match st.store.load_tier0_bytes(&sha, st.b2.as_ref()) {
        Some(bytes) => ([(header::CONTENT_TYPE, "image/webp")], bytes).into_response(),
        None => StatusCode::NOT_FOUND.into_response(),
    }
}

async fn get_tier1(
    State(st): State<HubState>,
    AxumPath(sha): AxumPath<String>,
) -> impl IntoResponse {
    match st.store.load_tier1_bytes(&sha, st.b2.as_ref()) {
        Some(bytes) => ([(header::CONTENT_TYPE, "image/jpeg")], bytes).into_response(),
        None => StatusCode::NOT_FOUND.into_response(),
    }
}

async fn get_original(
    State(st): State<HubState>,
    AxumPath(sha): AxumPath<String>,
) -> impl IntoResponse {
    let asset = {
        let Ok(cat) = st.catalog.lock() else {
            return StatusCode::INTERNAL_SERVER_ERROR.into_response();
        };
        cat.get_asset(&sha).ok().flatten()
    };
    let Some(asset) = asset else {
        return StatusCode::NOT_FOUND.into_response();
    };
    match st.store.load_original_bytes(&asset, st.b2.as_ref()) {
        Some(bytes) => ([(header::CONTENT_TYPE, "application/octet-stream")], bytes).into_response(),
        None => StatusCode::NOT_FOUND.into_response(),
    }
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
        .unwrap_or(PhotoSource::Phone);
    let filename = q.filename.unwrap_or_else(|| "upload.jpg".to_string());
    let cat = st.catalog.lock().map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
    let (record, is_new) = ingest_photo_bytes(
        &cat,
        &st.store,
        &body,
        &filename,
        None,
        source,
        st.b2.as_ref(),
        None,
        None,
        false,
    )
    .map_err(|_| StatusCode::BAD_REQUEST)?;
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
    use tempfile::tempdir;

    #[tokio::test]
    async fn hub_health_and_ops_roundtrip() {
        let dir = tempdir().unwrap();
        let cat = Catalog::open(&dir.path().join("folio.db")).unwrap();
        let store = MediaStore::new(&dir.path().join("cache"), &dir.path().join("rgba"));
        let state = HubState {
            catalog: Arc::new(Mutex::new(cat)),
            store,
            b2: None,
            device_id: "dgx-spark".into(),
            tmp_dir: dir.path().join("tmp"),
        };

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
}
