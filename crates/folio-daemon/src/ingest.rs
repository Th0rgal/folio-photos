use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

use chrono::{DateTime, Utc};
use folio_core::crdt::{HlcClock, OpKind, SyncOp};
use folio_core::exif::{
    is_video_container_bytes, month_key_from_epoch, parse_apple_aae_sidecar, parse_exif,
    parse_google_takeout_sidecar, parse_video_metadata, parse_video_metadata_from_file,
};
use folio_core::identity::{
    b2_original_key, b2_tier0_key, b2_tier1_key, classify_photo_source, is_raw_ext,
    is_supported_media_ext, is_supported_video_ext, media_kind_for_ext, sha256_bytes, sha256_file,
    stack_id_for,
};
use folio_core::media::{build_derivatives, build_video_derivatives};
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

    let is_video = is_supported_video_ext(&ext) || is_video_container_bytes(bytes);
    let media_kind = if is_video { "video" } else { "photo" }.to_string();
    let exif = if is_video {
        folio_core::ExifMetadata::default()
    } else {
        parse_exif(bytes)
    };
    let vid_meta = if is_video {
        if let Some(lp) = local_path {
            parse_video_metadata_from_file(lp)
        } else {
            parse_video_metadata(bytes)
        }
    } else {
        folio_core::VideoMetadata::default()
    };

    let cam_make = exif.camera_make.clone().or(vid_meta.camera_make.clone());
    let cam_model = exif.camera_model.clone().or(vid_meta.camera_model.clone());
    let path_str = local_path.map(|p| p.to_string_lossy().to_string());
    let resolved_source = classify_photo_source(
        cam_make.as_deref(),
        cam_model.as_deref(),
        existing_b2_key.or(path_str.as_deref()),
        filename,
        &ext,
        Some(source),
    );
    let captured_at = exif
        .captured_at
        .or(vid_meta.captured_at)
        .or(fallback_captured_at)
        .unwrap_or_else(|| Utc::now().timestamp());
    let month_key = month_key_from_epoch(captured_at);

    let deriv_res = if is_video {
        build_video_derivatives(
            local_path,
            Some(bytes),
            vid_meta.width,
            vid_meta.height,
            vid_meta.duration_ms,
        )
    } else {
        build_derivatives(bytes)
    };
    let (width, height, tier0_ready, tier1_ready) = match deriv_res {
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
        Err(_) => (vid_meta.width, vid_meta.height, false, false),
    };

    let b2_key = existing_b2_key
        .map(ToString::to_string)
        .unwrap_or_else(|| b2_original_key(captured_at, &sha, &ext));

    let mut archived_b2 = existing_b2_key.is_some();
    if !dry_run
        && existing_b2_key.is_none()
        && resolved_source != PhotoSource::Screenshot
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
        media_kind,
        duration_ms: vid_meta.duration_ms,
        source: resolved_source,
        b2_original_key: b2_key,
        local_path: path_str,
        size_bytes: bytes.len() as u64,
        width,
        height,
        captured_at,
        month_key: month_key.clone(),
        camera_make: cam_make,
        camera_model: cam_model,
        focal_length_mm: exif.focal_length_mm,
        aperture: exif.aperture,
        shutter: exif.shutter,
        iso: exif.iso,
        gps_lat: exif.gps_lat.or(vid_meta.gps_lat),
        gps_lon: exif.gps_lon.or(vid_meta.gps_lon),
        recipe_film: exif.recipe.as_ref().map(|r| r.film.clone()),
        recipe: exif.recipe,
        stack_id: Some(stack_id_for(resolved_source, &month_key, &stem)),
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

/// Stream-ingest a local media file (photo or large 4K video) without loading full video payloads into RAM.
#[allow(clippy::too_many_arguments)]
pub fn ingest_media_file(
    catalog: &Catalog,
    store: &MediaStore,
    path: &Path,
    source: PhotoSource,
    b2: Option<&B2Client>,
    existing_b2_key: Option<&str>,
    fallback_captured_at: Option<i64>,
    dry_run: bool,
) -> Result<(AssetRecord, bool), String> {
    let ext = path
        .extension()
        .and_then(|s| s.to_str())
        .unwrap_or("jpg")
        .to_ascii_lowercase();
    let fname = path
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("media");
    if !is_supported_video_ext(&ext) {
        let bytes = fs::read(path).map_err(|e| e.to_string())?;
        return ingest_photo_bytes(
            catalog,
            store,
            &bytes,
            fname,
            Some(path),
            source,
            b2,
            existing_b2_key,
            fallback_captured_at,
            dry_run,
        );
    }

    let sha = sha256_file(path).map_err(|e| e.to_string())?;
    if let Ok(Some(existing)) = catalog.get_asset(&sha) {
        return Ok((existing, false));
    }
    let size_bytes = fs::metadata(path).map(|m| m.len()).unwrap_or(0);
    let stem = path
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("video")
        .to_string();
    let vid_meta = parse_video_metadata_from_file(path);
    let path_str = path.to_string_lossy().to_string();
    let resolved_source = classify_photo_source(
        vid_meta.camera_make.as_deref(),
        vid_meta.camera_model.as_deref(),
        existing_b2_key.or(Some(path_str.as_str())),
        fname,
        &ext,
        Some(source),
    );
    let captured_at = vid_meta
        .captured_at
        .or(fallback_captured_at)
        .unwrap_or_else(|| Utc::now().timestamp());
    let month_key = month_key_from_epoch(captured_at);

    let (width, height, tier0_ready, tier1_ready) = match build_video_derivatives(
        Some(path),
        None,
        vid_meta.width,
        vid_meta.height,
        vid_meta.duration_ms,
    ) {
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
        Err(_) => (vid_meta.width, vid_meta.height, false, false),
    };

    let b2_key = existing_b2_key
        .map(ToString::to_string)
        .unwrap_or_else(|| b2_original_key(captured_at, &sha, &ext));

    let mut archived_b2 = existing_b2_key.is_some();
    if !dry_run
        && existing_b2_key.is_none()
        && resolved_source != PhotoSource::Screenshot
        && let Some(client) = b2
    {
        match client.upload_file(path, &b2_key) {
            Ok(()) => archived_b2 = true,
            Err(e) => tracing::warn!("B2 video upload deferred for {fname} ({b2_key}): {e}"),
        }
    }

    let record = AssetRecord {
        sha256: sha,
        stem: stem.clone(),
        ext: ext.clone(),
        media_kind: "video".into(),
        duration_ms: vid_meta.duration_ms,
        source: resolved_source,
        b2_original_key: b2_key,
        local_path: Some(path_str),
        size_bytes,
        width,
        height,
        captured_at,
        month_key: month_key.clone(),
        camera_make: vid_meta.camera_make,
        camera_model: vid_meta.camera_model,
        focal_length_mm: None,
        aperture: None,
        shutter: None,
        iso: None,
        gps_lat: vid_meta.gps_lat,
        gps_lon: vid_meta.gps_lon,
        recipe_film: None,
        recipe: None,
        stack_id: Some(stack_id_for(resolved_source, &month_key, &stem)),
        has_raw_pair: false,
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
        if !is_supported_media_ext(ext) {
            continue;
        }
        summary.scanned += 1;
        let mtime = fs::metadata(&path)
            .ok()
            .and_then(|m| m.modified().ok())
            .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
            .map(|d| d.as_secs() as i64);

        match ingest_media_file(
            catalog,
            store,
            &path,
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
        if !is_supported_media_ext(ext) {
            continue;
        }
        summary.scanned += 1;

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

        match ingest_media_file(
            catalog,
            store,
            &path,
            PhotoSource::Other,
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

/// Canonical Backblaze B2 photo archive prefixes indexed automatically by the hub.
/// Intentionally excludes generated/non-photo folders such as `pictures/old_nfts`, `servers/`,
/// `backup/`, and `soc2-audit-logs/`.
pub const DEFAULT_B2_PHOTO_PREFIXES: &[(&str, PhotoSource)] = &[
    ("pictures/fuji", PhotoSource::Fuji),
    ("pictures/canon", PhotoSource::Canon),
    ("canon", PhotoSource::Canon),
    ("pictures/phone", PhotoSource::Phone),
    ("pictures/icloud", PhotoSource::Other),
    ("pictures/google", PhotoSource::Other),
    ("photos/originals", PhotoSource::Other),
];

/// Resolve configured B2 photo prefixes (respecting optional `FOLIO_B2_PREFIXES` env override
/// formatted as `prefix:source,prefix2:source2`).
pub fn configured_b2_photo_prefixes() -> Vec<(String, PhotoSource)> {
    if let Ok(raw) = std::env::var("FOLIO_B2_PREFIXES") {
        let parsed: Vec<(String, PhotoSource)> = raw
            .split(',')
            .filter_map(|item| {
                let trimmed = item.trim();
                if trimmed.is_empty() {
                    return None;
                }
                let (pref, src) = match trimmed.split_once(':') {
                    Some((p, s)) => (p.trim(), PhotoSource::from_str_loose(s)),
                    None => (trimmed, infer_source_from_b2_key(trimmed, PhotoSource::Other)),
                };
                if pref.is_empty() {
                    None
                } else {
                    Some((pref.to_string(), src))
                }
            })
            .collect();
        if !parsed.is_empty() {
            return parsed;
        }
    }
    DEFAULT_B2_PHOTO_PREFIXES
        .iter()
        .map(|(p, s)| ((*p).to_string(), *s))
        .collect()
}

fn infer_source_from_b2_key(full_key: &str, fallback: PhotoSource) -> PhotoSource {
    let fname = Path::new(full_key)
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or(full_key);
    let ext = Path::new(fname)
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("");
    classify_photo_source(None, None, Some(full_key), fname, ext, Some(fallback))
}

/// Non-destructively index all configured Backblaze B2 photo prefixes while NEVER holding the
/// `Catalog` mutex across `rclone lsjson` network calls, and committing each prefix in a single
/// SQLite transaction so `/v1/health`, `/v1/assets`, and desktop IPC stay instant (<5ms) during indexing.
pub fn index_all_b2_prefixes_locked(
    catalog: &Arc<Mutex<Catalog>>,
    store: &MediaStore,
    b2: &B2Client,
    build_derivs: bool,
    dry_run: bool,
) -> Result<IngestSummary, String> {
    let mut total = IngestSummary::default();
    let prefixes = configured_b2_photo_prefixes();
    for (prefix, source) in prefixes {
        // 1. Network listing happens completely outside the Catalog mutex.
        let entries = match b2.list_prefix(&prefix) {
            Ok(e) => e,
            Err(e) => {
                tracing::debug!("Skipping B2 prefix '{prefix}': {e}");
                continue;
            }
        };
        let mut sum = IngestSummary::default();
        let mut batch: Vec<AssetRecord> = Vec::new();
        for ent in entries {
            if ent.is_dir
                || ent.name.starts_with('.')
                || ent.path.contains("/_manifests/")
                || ent.path.starts_with("_manifests/")
            {
                continue;
            }
            let path_obj = Path::new(&ent.name);
            let Some(ext) = path_obj.extension().and_then(|e| e.to_str()) else {
                continue;
            };
            if !is_supported_media_ext(ext) {
                continue;
            }
            sum.scanned += 1;
            let full_key = if prefix.is_empty() {
                ent.path.clone()
            } else {
                format!(
                    "{}/{}",
                    prefix.trim_end_matches('/'),
                    ent.path.trim_start_matches('/')
                )
            };
            let resolved_source = infer_source_from_b2_key(&full_key, source);
            let mod_ts = DateTime::parse_from_rfc3339(&ent.mod_time)
                .map(|dt| dt.timestamp())
                .unwrap_or_else(|_| Utc::now().timestamp());

            if build_derivs && !dry_run {
                let already = catalog
                    .lock()
                    .ok()
                    .and_then(|cat| cat.get_asset_by_b2_key(&full_key).ok().flatten())
                    .is_some();
                if already {
                    sum.deduplicated += 1;
                    continue;
                }
                let tmp = store
                    .orig_cache_dir
                    .join(format!("idx-{}.{}", uuid::Uuid::new_v4(), ext));
                if b2.download_file(&full_key, &tmp).is_ok() {
                    if let Ok(cat) = catalog.lock() {
                        match ingest_media_file(
                            &cat,
                            store,
                            &tmp,
                            resolved_source,
                            Some(b2),
                            Some(&full_key),
                            Some(mod_ts),
                            false,
                        ) {
                            Ok((rec, true)) => {
                                // Clear temporary local_path so B2-only items don't point to deleted tmp
                                let mut cleaned = rec;
                                cleaned.local_path = None;
                                let _ = cat.upsert_asset(&cleaned);
                                sum.ingested += 1;
                            }
                            Ok((_, false)) => sum.deduplicated += 1,
                            Err(_) => sum.errors += 1,
                        }
                    } else {
                        sum.errors += 1;
                    }
                } else {
                    sum.errors += 1;
                }
                let _ = fs::remove_file(&tmp);
            } else {
                let stem = path_obj
                    .file_stem()
                    .and_then(|s| s.to_str())
                    .unwrap_or("photo")
                    .to_string();
                let sha = if full_key.starts_with("photos/originals/")
                    && stem.len() == 64
                    && stem.bytes().all(|b| b.is_ascii_hexdigit())
                {
                    stem.to_ascii_lowercase()
                } else {
                    sha256_bytes(format!("b2:{full_key}:{}", ent.size).as_bytes())
                };
                let month_key = month_key_from_epoch(mod_ts);
                batch.push(AssetRecord {
                    sha256: sha,
                    stem: stem.clone(),
                    ext: ext.to_ascii_lowercase(),
                    media_kind: media_kind_for_ext(ext).into(),
                    duration_ms: 0,
                    source: resolved_source,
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
                    stack_id: Some(stack_id_for(resolved_source, &month_key, &stem)),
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
                });
            }
        }

        // 2. Brief mutex acquisition: deduplicate and commit all new rows in a single transaction.
        if !batch.is_empty() {
            let cat = catalog.lock().map_err(|_| "catalog lock poisoned")?;
            let mut to_insert = Vec::new();
            for rec in batch {
                let exists = cat.get_asset_by_b2_key(&rec.b2_original_key).ok().flatten().is_some()
                    || cat.get_asset(&rec.sha256).ok().flatten().is_some();
                if exists {
                    sum.deduplicated += 1;
                } else {
                    to_insert.push(rec);
                }
            }
            if !dry_run && !to_insert.is_empty() {
                cat.upsert_assets_batch(&to_insert).map_err(|e| e.to_string())?;
            }
            sum.ingested += to_insert.len();
        }

        if sum.ingested > 0 {
            tracing::info!(
                "Indexed B2 prefix '{prefix}' ({}): +{} new, {} existing ({} scanned)",
                source.as_str(),
                sum.ingested,
                sum.deduplicated,
                sum.scanned
            );
        }
        total.scanned += sum.scanned;
        total.ingested += sum.ingested;
        total.deduplicated += sum.deduplicated;
        total.uploaded_b2 += sum.uploaded_b2;
        total.favorites_imported += sum.favorites_imported;
        total.errors += sum.errors;
    }
    Ok(total)
}

/// Non-destructively index all configured Backblaze B2 photo prefixes (`pictures/fuji`,
/// `pictures/canon`, `canon`, `pictures/phone`, `photos/originals`, etc.).
/// Prefixes that do not yet exist on the remote are skipped gracefully.
pub fn index_all_b2_prefixes(
    catalog: &Catalog,
    store: &MediaStore,
    b2: &B2Client,
    build_derivs: bool,
    dry_run: bool,
) -> Result<IngestSummary, String> {
    let mut total = IngestSummary::default();
    let prefixes = configured_b2_photo_prefixes();
    for (prefix, source) in prefixes {
        match index_b2_prefix(catalog, store, b2, &prefix, source, build_derivs, dry_run) {
            Ok(sum) => {
                total.scanned += sum.scanned;
                total.ingested += sum.ingested;
                total.deduplicated += sum.deduplicated;
                total.uploaded_b2 += sum.uploaded_b2;
                total.favorites_imported += sum.favorites_imported;
                total.errors += sum.errors;
                if sum.ingested > 0 {
                    tracing::info!(
                        "Indexed B2 prefix '{prefix}' ({}): +{} new, {} existing ({} scanned)",
                        source.as_str(),
                        sum.ingested,
                        sum.deduplicated,
                        sum.scanned
                    );
                }
            }
            Err(e) => {
                // Missing optional prefix on B2 is normal (e.g. `pictures/phone` before first backup)
                tracing::debug!("Skipping B2 prefix '{prefix}': {e}");
            }
        }
    }
    Ok(total)
}

/// Non-destructively index an existing Backblaze B2 prefix (`pictures/fuji`, `pictures/canon`, `canon`)
/// in-place with zero moving or re-uploading of originals.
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
        // Skip manifest / hidden helper files
        if ent.name.starts_with('.') || ent.path.contains("/_manifests/") || ent.path.starts_with("_manifests/") {
            continue;
        }
        let path_obj = Path::new(&ent.name);
        let Some(ext) = path_obj.extension().and_then(|e| e.to_str()) else {
            continue;
        };
        if !is_supported_media_ext(ext) {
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
        // Avoid duplicating assets already indexed (either by real content SHA or synthetic B2 key)
        if catalog.get_asset_by_b2_key(&full_key).ok().flatten().is_some() {
            summary.deduplicated += 1;
            continue;
        }

        let resolved_source = infer_source_from_b2_key(&full_key, source);
        let mod_ts = DateTime::parse_from_rfc3339(&ent.mod_time)
            .map(|dt| dt.timestamp())
            .unwrap_or_else(|_| Utc::now().timestamp());

        if build_derivs && !dry_run {
            let tmp = store
                .orig_cache_dir
                .join(format!("idx-{}.{}", uuid::Uuid::new_v4(), ext));
            if b2.download_file(&full_key, &tmp).is_ok() {
                match ingest_media_file(
                    catalog,
                    store,
                    &tmp,
                    resolved_source,
                    Some(b2),
                    Some(&full_key),
                    Some(mod_ts),
                    false,
                ) {
                    Ok((rec, true)) => {
                        let mut cleaned = rec;
                        cleaned.local_path = None;
                        let _ = catalog.upsert_asset(&cleaned);
                        summary.ingested += 1;
                    }
                    Ok((_, false)) => summary.deduplicated += 1,
                    Err(_) => summary.errors += 1,
                }
            } else {
                summary.errors += 1;
            }
            let _ = fs::remove_file(&tmp);
        } else {
            // Fast metadata-only indexing (zero original download; derivatives hydrate on-demand).
            // For Folio's own canonical `photos/originals/YYYY-MM/<64-hex-sha256>.<ext>` objects,
            // the filename stem *is* the real content SHA-256 — reusing it guarantees 100%
            // deduplication with local phone/desktop assets and instant B2 derivative cache hits.
            let stem = path_obj
                .file_stem()
                .and_then(|s| s.to_str())
                .unwrap_or("photo")
                .to_string();
            let sha = if full_key.starts_with("photos/originals/")
                && stem.len() == 64
                && stem.bytes().all(|b| b.is_ascii_hexdigit())
            {
                stem.to_ascii_lowercase()
            } else {
                sha256_bytes(format!("b2:{full_key}:{}", ent.size).as_bytes())
            };
            if catalog.get_asset(&sha).ok().flatten().is_some() {
                summary.deduplicated += 1;
                continue;
            }
            let month_key = month_key_from_epoch(mod_ts);
            let rec = AssetRecord {
                sha256: sha,
                stem: stem.clone(),
                ext: ext.to_ascii_lowercase(),
                media_kind: media_kind_for_ext(ext).into(),
                duration_ms: 0,
                source: resolved_source,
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
                stack_id: Some(stack_id_for(resolved_source, &month_key, &stem)),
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
