use std::fs;
use std::path::{Path, PathBuf};

use chrono::{DateTime, Utc};
use folio_core::crdt::{HlcClock, OpKind, SyncOp};
use folio_core::exif::{
    month_key_from_epoch, parse_apple_aae_sidecar, parse_exif, parse_google_takeout_sidecar,
};
use folio_core::identity::{
    b2_original_key, b2_tier0_key, b2_tier1_key, is_raw_ext, is_supported_photo_ext, sha256_bytes,
    stack_id_for,
};
use folio_core::media::build_derivatives;
use folio_core::{AssetRecord, Catalog, PhotoSource};
use serde::{Deserialize, Serialize};

use crate::b2::B2Client;
use crate::cache::MediaStore;

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct IngestSummary {
    pub scanned: usize,
    pub ingested: usize,
    pub deduplicated: usize,
    pub uploaded_b2: usize,
    pub favorites_imported: usize,
    pub errors: usize,
}

/// Ingest a single raw photo byte payload (used by directory import, Takeout, and Razr HTTP upload).
#[allow(clippy::too_many_arguments)]
pub fn ingest_photo_bytes(
    catalog: &Catalog,
    store: &MediaStore,
    bytes: &[u8],
    filename: &str,
    local_path: Option<&Path>,
    source: PhotoSource,
    b2: Option<&B2Client>,
    existing_b2_key: Option<&str>,
    fallback_captured_at: Option<i64>,
    dry_run: bool,
) -> Result<(AssetRecord, bool), String> {
    let sha = sha256_bytes(bytes);
    if let Ok(Some(existing)) = catalog.get_asset(&sha) {
        return Ok((existing, false));
    }

    let path_obj = Path::new(filename);
    let stem = path_obj
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("photo")
        .to_string();
    let ext = path_obj
        .extension()
        .and_then(|s| s.to_str())
        .unwrap_or("jpg")
        .to_ascii_lowercase();

    let exif = parse_exif(bytes);
    let captured_at = exif
        .captured_at
        .or(fallback_captured_at)
        .unwrap_or_else(|| Utc::now().timestamp());
    let month_key = month_key_from_epoch(captured_at);

    let (width, height, tier0_ready, tier1_ready) = match build_derivatives(bytes) {
        Ok(deriv) => {
            if !dry_run {
                let (p0, p1) = store
                    .store_derivatives(&sha, &deriv.tier0_webp, &deriv.tier1_jpeg)
                    .map_err(|e| e.to_string())?;
                if let Some(client) = b2 {
                    let _ = client.upload_file(&p0, &b2_tier0_key(&sha));
                    let _ = client.upload_file(&p1, &b2_tier1_key(&sha));
                }
            }
            (deriv.orig_width, deriv.orig_height, true, true)
        }
        Err(_) => (0, 0, false, false),
    };

    let b2_key = existing_b2_key
        .map(ToString::to_string)
        .unwrap_or_else(|| b2_original_key(captured_at, &sha, &ext));

    let mut archived_b2 = existing_b2_key.is_some();
    if !dry_run && existing_b2_key.is_none()
        && let Some(client) = b2
    {
        let upload_res = if let Some(lp) = local_path {
            client.upload_file(lp, &b2_key)
        } else {
            let tmp_dir = store.orig_cache_dir.join("tmp-upload");
            client.upload_bytes(bytes, &b2_key, &tmp_dir)
        };
        match upload_res {
            Ok(()) => archived_b2 = true,
            Err(e) => {
                tracing::warn!("B2 upload deferred for {filename} ({b2_key}): {e}");
            }
        }
    }

    let record = AssetRecord {
        sha256: sha,
        stem: stem.clone(),
        ext: ext.clone(),
        source,
        b2_original_key: b2_key,
        local_path: local_path.map(|p| p.to_string_lossy().to_string()),
        size_bytes: bytes.len() as u64,
        width,
        height,
        captured_at,
        month_key: month_key.clone(),
        camera_make: exif.camera_make,
        camera_model: exif.camera_model,
        focal_length_mm: exif.focal_length_mm,
        aperture: exif.aperture,
        shutter: exif.shutter,
        iso: exif.iso,
        gps_lat: exif.gps_lat,
        gps_lon: exif.gps_lon,
        recipe_film: exif.recipe.as_ref().map(|r| r.film.clone()),
        recipe: exif.recipe,
        stack_id: Some(stack_id_for(source, &month_key, &stem)),
        has_raw_pair: is_raw_ext(&ext),
        tier0_ready,
        tier1_ready,
        archived_b2,
        favorite: false,
        rotate_cw: 0,
        crop: None,
        hidden: false,
        pin_original: false,
        caption: None,
        tags: vec![],
        albums: vec![],
        pinned_local_path: None,
    };

    if !dry_run {
        catalog.upsert_asset(&record).map_err(|e| e.to_string())?;
    }
    Ok((record, true))
}

/// Recursively ingest a local directory (Fuji folder, `icloudpd` staging dir with `.AAE`, or local archive).
pub fn ingest_directory(
    catalog: &Catalog,
    store: &MediaStore,
    dir: &Path,
    source: PhotoSource,
    b2: Option<&B2Client>,
    device_id: &str,
    dry_run: bool,
) -> Result<IngestSummary, String> {
    let mut files = Vec::new();
    collect_files_recursive(dir, &mut files);
    let mut summary = IngestSummary::default();
    let mut clock = HlcClock::with_state(device_id, &catalog.latest_hlc().unwrap_or_else(|_| folio_core::Hlc::zero()));

    for path in files {
        let Some(ext) = path.extension().and_then(|e| e.to_str()) else {
            continue;
        };
        if !is_supported_photo_ext(ext) {
            continue;
        }
        summary.scanned += 1;
        let Ok(bytes) = fs::read(&path) else {
            summary.errors += 1;
            continue;
        };
        let fname = path
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("photo.jpg");
        let mtime = fs::metadata(&path)
            .ok()
            .and_then(|m| m.modified().ok())
            .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
            .map(|d| d.as_secs() as i64);

        match ingest_photo_bytes(
            catalog,
            store,
            &bytes,
            fname,
            Some(&path),
            source,
            b2,
            None,
            mtime,
            dry_run,
        ) {
            Ok((rec, is_new)) => {
                if is_new {
                    summary.ingested += 1;
                    if rec.archived_b2 {
                        summary.uploaded_b2 += 1;
                    }
                    // Detect paired Apple .AAE sidecar when ingesting from icloudpd
                    let aae_path = path.with_extension("AAE");
                    if !dry_run
                        && aae_path.exists()
                        && let Ok(xml) = fs::read_to_string(&aae_path)
                    {
                        let info = parse_apple_aae_sidecar(&xml);
                        if info.has_adjustments {
                            let _ = catalog.apply_ops(&[SyncOp {
                                hlc: clock.tick(),
                                asset: rec.sha256,
                                kind: OpKind::AddTag {
                                    tag: "icloud-edited".into(),
                                },
                            }]);
                        }
                    }
                } else {
                    summary.deduplicated += 1;
                }
            }
            Err(_) => summary.errors += 1,
        }
    }
    Ok(summary)
}

/// Ingest a Google Photos Takeout export directory, preserving sidecar timestamps, albums, captions & favorites.
pub fn ingest_takeout(
    catalog: &Catalog,
    store: &MediaStore,
    dir: &Path,
    b2: Option<&B2Client>,
    device_id: &str,
    dry_run: bool,
) -> Result<IngestSummary, String> {
    let mut files = Vec::new();
    collect_files_recursive(dir, &mut files);
    let mut summary = IngestSummary::default();
    let mut clock = HlcClock::with_state(device_id, &catalog.latest_hlc().unwrap_or_else(|_| folio_core::Hlc::zero()));

    for path in files {
        let Some(ext) = path.extension().and_then(|e| e.to_str()) else {
            continue;
        };
        if !is_supported_photo_ext(ext) {
            continue;
        }
        summary.scanned += 1;
        let Ok(bytes) = fs::read(&path) else {
            summary.errors += 1;
            continue;
        };
        let fname = path
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("photo.jpg");

        // Locate Google Takeout JSON sidecar (`foo.jpg.json` or `foo.jpg.supplemental-metadata.json`)
        let album_hint = path
            .parent()
            .and_then(|p| p.file_name())
            .and_then(|n| n.to_str())
            .filter(|n| !n.starts_with("Photos from "));
        let sidecar_candidates = [
            PathBuf::from(format!("{}.json", path.to_string_lossy())),
            PathBuf::from(format!("{}.supplemental-metadata.json", path.to_string_lossy())),
        ];
        let sidecar = sidecar_candidates
            .iter()
            .find(|p| p.exists())
            .and_then(|p| fs::read_to_string(p).ok())
            .and_then(|txt| parse_google_takeout_sidecar(&txt, album_hint));

        let fallback_ts = sidecar.as_ref().and_then(|s| s.captured_at);

        match ingest_photo_bytes(
            catalog,
            store,
            &bytes,
            fname,
            Some(&path),
            PhotoSource::Google,
            b2,
            None,
            fallback_ts,
            dry_run,
        ) {
            Ok((rec, is_new)) => {
                if is_new {
                    summary.ingested += 1;
                    if rec.archived_b2 {
                        summary.uploaded_b2 += 1;
                    }
                } else {
                    summary.deduplicated += 1;
                }
                if !dry_run
                    && let Some(sc) = sidecar
                {
                    if rec.gps_lat.is_none()
                        && let (Some(lat), Some(lon)) = (sc.gps_lat, sc.gps_lon)
                    {
                        let _ = catalog.update_asset_gps(&rec.sha256, lat, lon);
                    }
                    let mut ops = Vec::new();
                    if sc.favorited {
                        ops.push(SyncOp {
                            hlc: clock.tick(),
                            asset: rec.sha256.clone(),
                            kind: OpKind::SetFavorite { value: true },
                        });
                        summary.favorites_imported += 1;
                    }
                    if let Some(album) = sc.album {
                        ops.push(SyncOp {
                            hlc: clock.tick(),
                            asset: rec.sha256.clone(),
                            kind: OpKind::AddAlbum { album },
                        });
                    }
                    if let Some(desc) = sc.description {
                        ops.push(SyncOp {
                            hlc: clock.tick(),
                            asset: rec.sha256.clone(),
                            kind: OpKind::SetCaption {
                                caption: Some(desc),
                            },
                        });
                    }
                    if !ops.is_empty() {
                        let _ = catalog.apply_ops(&ops);
                    }
                }
            }
            Err(_) => summary.errors += 1,
        }
    }
    Ok(summary)
}

/// Non-destructively index an existing Backblaze B2 prefix (`pictures/fuji`, `pictures/canon`) in-place
/// with zero moving or re-uploading of originals.
pub fn index_b2_prefix(
    catalog: &Catalog,
    store: &MediaStore,
    b2: &B2Client,
    prefix: &str,
    source: PhotoSource,
    build_derivs: bool,
    dry_run: bool,
) -> Result<IngestSummary, String> {
    let entries = b2.list_prefix(prefix).map_err(|e| e.to_string())?;
    let mut summary = IngestSummary::default();

    for ent in entries {
        if ent.is_dir {
            continue;
        }
        let path_obj = Path::new(&ent.name);
        let Some(ext) = path_obj.extension().and_then(|e| e.to_str()) else {
            continue;
        };
        if !is_supported_photo_ext(ext) {
            continue;
        }
        summary.scanned += 1;
        let full_key = if prefix.is_empty() {
            ent.path.clone()
        } else {
            format!(
                "{}/{}",
                prefix.trim_end_matches('/'),
                ent.path.trim_start_matches('/')
            )
        };
        let mod_ts = DateTime::parse_from_rfc3339(&ent.mod_time)
            .map(|dt| dt.timestamp())
            .unwrap_or_else(|_| Utc::now().timestamp());

        if build_derivs && !dry_run {
            let tmp = store
                .orig_cache_dir
                .join(format!("idx-{}.{}", uuid::Uuid::new_v4(), ext));
            if b2.download_file(&full_key, &tmp).is_ok()
                && let Ok(bytes) = fs::read(&tmp)
            {
                match ingest_photo_bytes(
                    catalog,
                    store,
                    &bytes,
                    &ent.name,
                    None,
                    source,
                    Some(b2),
                    Some(&full_key),
                    Some(mod_ts),
                    false,
                ) {
                    Ok((_, true)) => summary.ingested += 1,
                    Ok((_, false)) => summary.deduplicated += 1,
                    Err(_) => summary.errors += 1,
                }
            } else {
                summary.errors += 1;
            }
            let _ = fs::remove_file(&tmp);
        } else {
            // Fast metadata-only indexing (zero original download; uses deterministic key hash until hydrated)
            let stem = path_obj
                .file_stem()
                .and_then(|s| s.to_str())
                .unwrap_or("photo")
                .to_string();
            let synthetic_sha = sha256_bytes(format!("b2:{full_key}:{}", ent.size).as_bytes());
            let month_key = month_key_from_epoch(mod_ts);
            let rec = AssetRecord {
                sha256: synthetic_sha,
                stem: stem.clone(),
                ext: ext.to_ascii_lowercase(),
                source,
                b2_original_key: full_key,
                local_path: None,
                size_bytes: ent.size.max(0) as u64,
                width: 0,
                height: 0,
                captured_at: mod_ts,
                month_key: month_key.clone(),
                camera_make: None,
                camera_model: None,
                focal_length_mm: None,
                aperture: None,
                shutter: None,
                iso: None,
                gps_lat: None,
                gps_lon: None,
                recipe_film: None,
                recipe: None,
                stack_id: Some(stack_id_for(source, &month_key, &stem)),
                has_raw_pair: is_raw_ext(ext),
                tier0_ready: false,
                tier1_ready: false,
                archived_b2: true,
                favorite: false,
                rotate_cw: 0,
                crop: None,
                hidden: false,
                pin_original: false,
                caption: None,
                tags: vec![],
                albums: vec![],
                pinned_local_path: None,
            };
            if !dry_run {
                catalog.upsert_asset(&rec).map_err(|e| e.to_string())?;
            }
            summary.ingested += 1;
        }
    }
    Ok(summary)
}

fn collect_files_recursive(dir: &Path, out: &mut Vec<PathBuf>) {
    let Ok(rd) = fs::read_dir(dir) else {
        return;
    };
    for ent in rd.flatten() {
        let p = ent.path();
        if p.is_dir() {
            collect_files_recursive(&p, out);
        } else if p.is_file() {
            out.push(p);
        }
    }
}
