use std::path::Path;
use std::sync::{Arc, Mutex};

use folio_core::crdt::SyncOp;
use folio_core::{AssetRecord, Catalog};
use serde::{Deserialize, Serialize};

use crate::b2::B2Client;
use crate::cache::MediaStore;
use crate::ingest::index_all_b2_prefixes_locked;
use crate::vault::{VaultReconcileSummary, reconcile_favorites_vault};

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct SyncReport {
    pub via: String,
    pub pushed_ops: usize,
    pub pulled_ops: usize,
    pub synced_assets: usize,
    pub flushed_b2_ops: usize,
    pub vault: VaultReconcileSummary,
}

#[derive(Debug, Deserialize)]
struct HubOpsResponse {
    ops: Vec<SyncOp>,
}

#[derive(Debug, Serialize)]
struct PushOpsRequest<'a> {
    ops: &'a [SyncOp],
}

#[derive(Debug, Deserialize)]
struct HubAssetsResponse {
    assets: Vec<AssetRecord>,
}

/// Synchronize CRDT ops & catalog metadata with `dgx-spark` hub over `lean-mesh` first,
/// falling back seamlessly to direct Backblaze B2 when off-mesh, and always reconciling
/// the local Offline Favorites Vault.
pub async fn sync_all(
    catalog: Arc<Mutex<Catalog>>,
    store: &MediaStore,
    vault_dir: &Path,
    device_id: &str,
    hub_url: Option<&str>,
    b2: Option<&B2Client>,
    pin_originals_default: bool,
) -> Result<SyncReport, String> {
    let mut report = SyncReport {
        via: "local".into(),
        ..Default::default()
    };

    let mut synced_via_hub = false;
    if let Some(base) = hub_url
        && !base.trim().is_empty()
    {
        let base_clean = base.trim().trim_end_matches('/');
        let client = reqwest::Client::builder()
            .connect_timeout(std::time::Duration::from_secs(4))
            .timeout(std::time::Duration::from_secs(20))
            .build()
            .map_err(|e| e.to_string())?;

        // 0. Best-effort trigger of B2 prefix discovery on hub (discovers Fuji/Canon archive photos)
        let _ = client
            .post(format!("{base_clean}/v1/index-b2"))
            .timeout(std::time::Duration::from_secs(25))
            .send()
            .await;

        // 1. Pull ALL remote assets via pagination (never truncate libraries > 2000 photos!)
        let page_size = 1000usize;
        let mut offset = 0usize;
        loop {
            let Ok(resp) = client
                .get(format!("{base_clean}/v1/assets?limit={page_size}&offset={offset}"))
                .send()
                .await
            else {
                break;
            };
            if !resp.status().is_success() {
                break;
            }
            let Ok(body) = resp.json::<HubAssetsResponse>().await else {
                break;
            };
            let count = body.assets.len();
            {
                let cat = catalog.lock().map_err(|_| "catalog lock poisoned")?;
                for asset in &body.assets {
                    let _ = cat.upsert_asset(asset);
                }
            }
            report.synced_assets += count;
            synced_via_hub = true;
            report.via = format!("dgx-spark ({base_clean})");
            if count < page_size {
                break;
            }
            offset += count;
        }

        // 2. Push local ops to hub (hub immediately flushes them to B2!)
        if synced_via_hub {
            let local_ops = {
                let cat = catalog.lock().map_err(|_| "catalog lock poisoned")?;
                let since_push = cat
                    .get_sync_value("hub_last_pushed_hlc")
                    .ok()
                    .flatten()
                    .unwrap_or_default();
                cat.ops_since(&since_push, 5000).unwrap_or_default()
            };
            if !local_ops.is_empty()
                && let Ok(resp) = client
                    .post(format!("{base_clean}/v1/ops"))
                    .json(&PushOpsRequest { ops: &local_ops })
                    .send()
                    .await
                && resp.status().is_success()
            {
                report.pushed_ops = local_ops.len();
                if let Some(last) = local_ops.last() {
                    let cat = catalog.lock().map_err(|_| "catalog lock poisoned")?;
                    let _ =
                        cat.set_sync_value("hub_last_pushed_hlc", &last.hlc.canonical_string());
                }
            }

            // 3. Pull remote ops from hub
            let since_pull = {
                let cat = catalog.lock().map_err(|_| "catalog lock poisoned")?;
                cat.get_sync_value("hub_last_pulled_hlc")
                    .ok()
                    .flatten()
                    .unwrap_or_default()
            };
            if let Ok(resp) = client
                .get(format!("{base_clean}/v1/ops?since={since_pull}"))
                .send()
                .await
                && resp.status().is_success()
                && let Ok(body) = resp.json::<HubOpsResponse>().await
            {
                let cat = catalog.lock().map_err(|_| "catalog lock poisoned")?;
                if let Ok(n) = cat.apply_ops(&body.ops) {
                    report.pulled_ops = n;
                }
                if let Some(last) = body.ops.last() {
                    let _ =
                        cat.set_sync_value("hub_last_pulled_hlc", &last.hlc.canonical_string());
                }
            }

            // 4. Warm compressed local Tier-0 thumbnails on laptop/desktop for instant offline browsing
            //    (enabled by default; set FOLIO_KEEP_LOCAL_THUMBS=false to disable).
            let keep_local_thumbs = std::env::var("FOLIO_KEEP_LOCAL_THUMBS")
                .map(|v| !matches!(v.trim().to_ascii_lowercase().as_str(), "0" | "false" | "no" | "off"))
                .unwrap_or(true);
            if keep_local_thumbs {
                let batch_limit = std::env::var("FOLIO_LOCAL_THUMBS_BATCH")
                    .ok()
                    .and_then(|v| v.parse::<usize>().ok())
                    .unwrap_or(200);
                let missing_shas: Vec<String> = {
                    let cat = catalog.lock().map_err(|_| "catalog lock poisoned")?;
                    cat.list_assets(&folio_core::AssetFilter {
                        limit: Some(10_000),
                        ..Default::default()
                    })
                    .unwrap_or_default()
                    .into_iter()
                    .map(|a| a.sha256)
                    .filter(|sha| !store.tier0_path(sha).exists())
                    .take(batch_limit)
                    .collect()
                };
                for sha in missing_shas {
                    if let Ok(resp) = client
                        .get(format!("{base_clean}/v1/deriv/t0/{sha}"))
                        .send()
                        .await
                        && resp.status().is_success()
                        && let Ok(bytes) = resp.bytes().await
                        && !bytes.is_empty()
                    {
                        let dest = store.tier0_path(&sha);
                        if let Some(parent) = dest.parent() {
                            let _ = std::fs::create_dir_all(parent);
                        }
                        let _ = std::fs::write(&dest, &bytes);
                    }
                }
            }
        }
    }

    // Direct Backblaze B2 sync (always flush on hub, or fallback when off lean-mesh)
    if let Some(b2_client) = b2 {
        let tmp_dir = store.orig_cache_dir.join("sync-tmp");
        if !synced_via_hub {
            report.via = format!("b2-direct ({})", b2_client.remote);
            if let Ok(sum) = index_all_b2_prefixes_locked(&catalog, store, b2_client, false, false) {
                report.synced_assets += sum.ingested;
            }
            let cat = catalog.lock().map_err(|_| "catalog lock poisoned")?;
            if let Ok(n) = b2_client.pull_ops(&cat, &tmp_dir) {
                report.pulled_ops += n;
            }
        }
        let cat = catalog.lock().map_err(|_| "catalog lock poisoned")?;
        if let Ok(flushed) = b2_client.flush_ops(&cat, device_id, &tmp_dir) {
            report.flushed_b2_ops = flushed;
        }
    }

    // Auto-purge trashed assets older than 30 days (using synced CRDT hidden_hlc.wall_ms)
    // and reconcile local Offline Favorites Vault (Tier-1 2048px + optional originals)
    {
        let cat = catalog.lock().map_err(|_| "catalog lock poisoned")?;
        let _ = cat.purge_expired_trash(30);
        report.vault =
            reconcile_favorites_vault(&cat, store, vault_dir, b2, pin_originals_default)?;
    }
    Ok(report)
}
