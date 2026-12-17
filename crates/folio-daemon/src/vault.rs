use std::collections::HashSet;
use std::fs;
use std::path::{Path, PathBuf};

use chrono::Utc;
use folio_core::media::materialize_edited_jpeg;
use folio_core::{Catalog, CatalogFilter, VaultEntry};
use serde::{Deserialize, Serialize};

use crate::b2::B2Client;
use crate::cache::MediaStore;

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct VaultReconcileSummary {
    pub pinned_now: usize,
    pub unpinned: usize,
    pub total_pinned: usize,
    pub total_bytes: u64,
}

/// Reconciles the local **Offline Favorites Vault** (`<data_dir>/favorites/`):
/// - Pins every Favorite at **Tier-1 `2048px`** (materializing active rotate/crop edits).
/// - Optionally pins full **Tier-2 original** when `asset.pin_original` or `pin_originals_default` is set.
/// - Evicts un-starred items cleanly from the vault without deleting canonical originals in B2.
pub fn reconcile_favorites_vault(
    catalog: &Catalog,
    store: &MediaStore,
    vault_dir: &Path,
    b2: Option<&B2Client>,
    pin_originals_default: bool,
) -> Result<VaultReconcileSummary, String> {
    fs::create_dir_all(vault_dir).map_err(|e| e.to_string())?;
    let favs = catalog
        .list_assets(&CatalogFilter {
            favorites_only: true,
            limit: 50_000,
            ..Default::default()
        })
        .map_err(|e| e.to_string())?;

    let fav_shas: HashSet<String> = favs.iter().map(|a| a.sha256.clone()).collect();
    let existing = catalog.list_vault_entries().map_err(|e| e.to_string())?;
    let mut summary = VaultReconcileSummary::default();

    // Remove entries that are no longer favorited
    for entry in &existing {
        if !fav_shas.contains(&entry.asset_sha) {
            if let Ok(Some(old_path)) = catalog.remove_vault_entry(&entry.asset_sha) {
                let _ = fs::remove_file(old_path);
            }
            summary.unpinned += 1;
        }
    }

    // Ensure every favorite is materialized & pinned locally
    for asset in &favs {
        let want_original = asset.pin_original || pin_originals_default;
        let tier = if want_original { "t2" } else { "t1" };

        if asset.is_video() {
            let clean_ext = asset.ext.trim_start_matches('.').to_ascii_lowercase();
            let vid_ext = if clean_ext.is_empty() { "mp4" } else { clean_ext.as_str() };
            let dst: PathBuf = if want_original {
                vault_dir.join(format!("{}_t2.{}", asset.sha256, vid_ext))
            } else {
                vault_dir.join(format!("{}_t1_poster.jpg", asset.sha256))
            };
            if dst.exists() {
                let sz = fs::metadata(&dst).map(|m| m.len()).unwrap_or(0);
                let _ = catalog.set_vault_entry(&VaultEntry {
                    asset_sha: asset.sha256.clone(),
                    tier: tier.to_string(),
                    local_path: dst.to_string_lossy().to_string(),
                    size_bytes: sz,
                    updated_at: Utc::now().timestamp(),
                });
                continue;
            }
            let pinned_ok = if want_original {
                if let Some(src_path) = store.ensure_local_original_path(asset, b2) {
                    fs::copy(&src_path, &dst).ok()
                } else {
                    None
                }
            } else if let Some(t1) = store.load_tier1_bytes(&asset.sha256, b2) {
                fs::write(&dst, &t1).ok().map(|()| t1.len() as u64)
            } else if let Some(src_path) = store.ensure_local_original_path(asset, b2)
                && let Ok(deriv) = folio_core::media::build_video_derivatives(
                    Some(&src_path),
                    None,
                    asset.width,
                    asset.height,
                    asset.duration_ms,
                )
            {
                let _ = store.store_derivatives(&asset.sha256, &deriv.tier0_webp, &deriv.tier1_jpeg);
                fs::write(&dst, &deriv.tier1_jpeg)
                    .ok()
                    .map(|()| deriv.tier1_jpeg.len() as u64)
            } else {
                None
            };
            if let Some(sz) = pinned_ok {
                if let Ok(entries) = fs::read_dir(vault_dir) {
                    let prefix = format!("{}_", asset.sha256);
                    for ent in entries.flatten() {
                        let p = ent.path();
                        if p != dst
                            && p.file_name()
                                .and_then(|n| n.to_str())
                                .is_some_and(|n| n.starts_with(&prefix))
                        {
                            let _ = fs::remove_file(p);
                        }
                    }
                }
                let _ = catalog.set_vault_entry(&VaultEntry {
                    asset_sha: asset.sha256.clone(),
                    tier: tier.to_string(),
                    local_path: dst.to_string_lossy().to_string(),
                    size_bytes: sz,
                    updated_at: Utc::now().timestamp(),
                });
                summary.pinned_now += 1;
            }
            continue;
        }

        let edit = catalog
            .load_edit_state(&asset.sha256)
            .unwrap_or_default();
        let edit_sig = format!(
            "r{}-c{}",
            edit.rotate_cw,
            edit.crop
                .map(|c| format!("{:.3}_{:.3}_{:.3}_{:.3}", c.x, c.y, c.w, c.h))
                .unwrap_or_else(|| "none".into())
        );
        let dst: PathBuf = vault_dir.join(format!("{}_{}_{}.jpg", asset.sha256, tier, edit_sig));
        if dst.exists() {
            let sz = fs::metadata(&dst).map(|m| m.len()).unwrap_or(0);
            let _ = catalog.set_vault_entry(&VaultEntry {
                asset_sha: asset.sha256.clone(),
                tier: tier.to_string(),
                local_path: dst.to_string_lossy().to_string(),
                size_bytes: sz,
                updated_at: Utc::now().timestamp(),
            });
            continue;
        }

        // Resolve source bytes (local original -> Tier-1 cache -> B2 download)
        let source_bytes = if want_original {
            store.load_original_bytes(asset, b2).or_else(|| store.load_tier1_bytes(&asset.sha256, b2))
        } else {
            store.load_tier1_bytes(&asset.sha256, b2).or_else(|| store.load_original_bytes(asset, b2))
        };

        let Some(raw) = source_bytes else {
            continue;
        };

        let max_edge = if want_original { None } else { Some(2048) };
        if let Ok(materialized) = materialize_edited_jpeg(&raw, &edit, max_edge)
            && fs::write(&dst, &materialized).is_ok()
        {
            // Clean up older edit versions of this sha in the vault
            if let Ok(entries) = fs::read_dir(vault_dir) {
                let prefix = format!("{}_", asset.sha256);
                for ent in entries.flatten() {
                    let p = ent.path();
                    if p != dst
                        && p.file_name()
                            .and_then(|n| n.to_str())
                            .is_some_and(|n| n.starts_with(&prefix))
                    {
                        let _ = fs::remove_file(p);
                    }
                }
            }
            let _ = catalog.set_vault_entry(&VaultEntry {
                asset_sha: asset.sha256.clone(),
                tier: tier.to_string(),
                local_path: dst.to_string_lossy().to_string(),
                size_bytes: materialized.len() as u64,
                updated_at: Utc::now().timestamp(),
            });
            summary.pinned_now += 1;
        }
    }

    let final_entries = catalog.list_vault_entries().map_err(|e| e.to_string())?;
    summary.total_pinned = final_entries.len();
    summary.total_bytes = final_entries.iter().map(|e| e.size_bytes).sum();
    Ok(summary)
}
