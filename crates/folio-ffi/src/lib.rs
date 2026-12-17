use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use chrono::Utc;
use folio_core::crdt::{CropRect, Hlc, HlcClock, OpKind, SyncOp};
use folio_core::exif::{
    is_video_container_bytes, month_key_from_epoch, parse_exif, parse_video_metadata_from_file,
};
use folio_core::identity::{
    b2_original_key, is_supported_video_ext, sha256_bytes, sha256_file, stack_id_for,
};
use folio_core::media::{
    build_derivatives, build_video_derivatives, decode_rgba_scaled, materialize_edited_jpeg,
};
use folio_core::{AssetRecord, Catalog, CatalogFilter, PhotoSource, VaultEntry};

uniffi::setup_scaffolding!();

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum FolioFfiError {
    #[error("storage error: {msg}")]
    Storage { msg: String },
    #[error("media error: {msg}")]
    Media { msg: String },
    #[error("not found: {msg}")]
    NotFound { msg: String },
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiAsset {
    pub sha256: String,
    pub stem: String,
    pub ext: String,
    pub media_kind: String,
    pub duration_ms: u64,
    pub source: String,
    pub b2_original_key: String,
    pub local_path: Option<String>,
    pub pinned_local_path: Option<String>,
    pub size_bytes: u64,
    pub width: u32,
    pub height: u32,
    pub captured_at: i64,
    pub month_key: String,
    pub camera_model: Option<String>,
    pub focal_length_mm: Option<f32>,
    pub aperture: Option<f32>,
    pub shutter: Option<String>,
    pub iso: Option<u32>,
    pub recipe_film: Option<String>,
    pub archived_b2: bool,
    pub favorite: bool,
    pub rotate_cw: u16,
    pub crop_json: Option<String>,
    pub pin_original: bool,
    pub tags: Vec<String>,
    pub albums: Vec<String>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiStats {
    pub total_assets: u64,
    pub videos: u64,
    pub archived_b2: u64,
    pub favorites: u64,
    pub pinned_favorites: u64,
    pub pinned_bytes: u64,
    pub total_ops: u64,
    pub last_hlc: String,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiDecodedFrame {
    pub width: u32,
    pub height: u32,
    pub rgba: Vec<u8>,
}

fn to_ffi_asset(a: AssetRecord) -> FfiAsset {
    FfiAsset {
        sha256: a.sha256,
        stem: a.stem,
        ext: a.ext,
        media_kind: a.media_kind,
        duration_ms: a.duration_ms,
        source: a.source.as_str().to_string(),
        b2_original_key: a.b2_original_key,
        local_path: a.local_path,
        pinned_local_path: a.pinned_local_path,
        size_bytes: a.size_bytes,
        width: a.width,
        height: a.height,
        captured_at: a.captured_at,
        month_key: a.month_key,
        camera_model: a.camera_model,
        focal_length_mm: a.focal_length_mm,
        aperture: a.aperture,
        shutter: a.shutter,
        iso: a.iso,
        recipe_film: a.recipe_film,
        archived_b2: a.archived_b2,
        favorite: a.favorite,
        rotate_cw: a.rotate_cw,
        crop_json: a.crop.and_then(|c| serde_json::to_string(&c).ok()),
        pin_original: a.pin_original,
        tags: a.tags,
        albums: a.albums,
    }
}

#[derive(uniffi::Object)]
pub struct FolioMobileCore {
    catalog: Mutex<Catalog>,
    clock: Mutex<HlcClock>,
    data_dir: PathBuf,
}

#[uniffi::export]
impl FolioMobileCore {
    #[uniffi::constructor]
    pub fn open(data_dir: String, device_id: String) -> Result<Self, FolioFfiError> {
        let root = PathBuf::from(&data_dir);
        fs::create_dir_all(root.join("favorites"))
            .map_err(|e| FolioFfiError::Storage { msg: e.to_string() })?;
        fs::create_dir_all(root.join("deriv/t0"))
            .map_err(|e| FolioFfiError::Storage { msg: e.to_string() })?;
        fs::create_dir_all(root.join("deriv/t1"))
            .map_err(|e| FolioFfiError::Storage { msg: e.to_string() })?;

        let catalog = Catalog::open(&root.join("catalog.db"))
            .map_err(|e| FolioFfiError::Storage { msg: e.to_string() })?;
        let last = catalog.latest_hlc().unwrap_or_else(|_| Hlc::zero());
        Ok(Self {
            catalog: Mutex::new(catalog),
            clock: Mutex::new(HlcClock::with_state(device_id, &last)),
            data_dir: root,
        })
    }

    pub fn stats(&self) -> Result<FfiStats, FolioFfiError> {
        let cat = self
            .catalog
            .lock()
            .map_err(|_| FolioFfiError::Storage { msg: "lock poisoned".into() })?;
        let s = cat
            .stats()
            .map_err(|e| FolioFfiError::Storage { msg: e.to_string() })?;
        Ok(FfiStats {
            total_assets: s.total_assets,
            videos: s.videos,
            archived_b2: s.archived_b2,
            favorites: s.favorites,
            pinned_favorites: s.pinned_favorites,
            pinned_bytes: s.pinned_bytes,
            total_ops: s.total_ops,
            last_hlc: s.last_hlc,
        })
    }

    pub fn list_assets(
        &self,
        source: Option<String>,
        favorites_only: bool,
        tag: Option<String>,
        search: Option<String>,
        limit: u32,
    ) -> Result<Vec<FfiAsset>, FolioFfiError> {
        let cat = self
            .catalog
            .lock()
            .map_err(|_| FolioFfiError::Storage { msg: "lock poisoned".into() })?;
        let filter = CatalogFilter {
            source: source
                .as_deref()
                .filter(|s| !s.is_empty() && *s != "all")
                .map(PhotoSource::from_str_loose),
            favorites_only,
            tag: tag.filter(|s| !s.is_empty()),
            search: search.filter(|s| !s.is_empty()),
            limit: if limit == 0 { 500 } else { limit as usize },
            ..Default::default()
        };
        let rows = cat
            .list_assets(&filter)
            .map_err(|e| FolioFfiError::Storage { msg: e.to_string() })?;
        Ok(rows.into_iter().map(to_ffi_asset).collect())
    }

    pub fn toggle_favorite(&self, sha256: String) -> Result<bool, FolioFfiError> {
        let cat = self
            .catalog
            .lock()
            .map_err(|_| FolioFfiError::Storage { msg: "lock poisoned".into() })?;
        let cur = cat.load_edit_state(&sha256).unwrap_or_default().favorite;
        let next = !cur;
        let hlc = self.clock.lock().unwrap().tick();
        cat.apply_ops(&[SyncOp {
            hlc,
            asset: sha256.clone(),
            kind: OpKind::SetFavorite { value: next },
        }])
        .map_err(|e| FolioFfiError::Storage { msg: e.to_string() })?;
        if !next {
            if let Ok(Some(old_path)) = cat.remove_vault_entry(&sha256) {
                let _ = fs::remove_file(old_path);
            }
        }
        Ok(next)
    }

    pub fn set_edit(
        &self,
        sha256: String,
        rotate_cw: u16,
        crop_json: Option<String>,
    ) -> Result<(), FolioFfiError> {
        let crop: Option<CropRect> = crop_json
            .as_deref()
            .filter(|s| !s.trim().is_empty())
            .and_then(|s| serde_json::from_str(s).ok());
        let cat = self
            .catalog
            .lock()
            .map_err(|_| FolioFfiError::Storage { msg: "lock poisoned".into() })?;
        let hlc = self.clock.lock().unwrap().tick();
        cat.apply_ops(&[SyncOp {
            hlc,
            asset: sha256,
            kind: OpKind::SetEdit { rotate_cw, crop },
        }])
        .map_err(|e| FolioFfiError::Storage { msg: e.to_string() })?;
        Ok(())
    }

    pub fn add_tag(&self, sha256: String, tag: String) -> Result<(), FolioFfiError> {
        let cat = self
            .catalog
            .lock()
            .map_err(|_| FolioFfiError::Storage { msg: "lock poisoned".into() })?;
        let hlc = self.clock.lock().unwrap().tick();
        cat.apply_ops(&[SyncOp {
            hlc,
            asset: sha256,
            kind: OpKind::AddTag { tag },
        }])
        .map_err(|e| FolioFfiError::Storage { msg: e.to_string() })?;
        Ok(())
    }

    pub fn set_pin_original(&self, sha256: String, pin: bool) -> Result<(), FolioFfiError> {
        let cat = self
            .catalog
            .lock()
            .map_err(|_| FolioFfiError::Storage { msg: "lock poisoned".into() })?;
        let hlc = self.clock.lock().unwrap().tick();
        cat.apply_ops(&[SyncOp {
            hlc,
            asset: sha256,
            kind: OpKind::SetPinOriginal { value: pin },
        }])
        .map_err(|e| FolioFfiError::Storage { msg: e.to_string() })?;
        Ok(())
    }

    /// Merge JSON-encoded CRDT ops received from `dgx-spark` or B2 into local SQLite.
    pub fn merge_ops_json(&self, ops_json: String) -> Result<u32, FolioFfiError> {
        let ops: Vec<SyncOp> = serde_json::from_str(&ops_json)
            .map_err(|e| FolioFfiError::Storage { msg: e.to_string() })?;
        let cat = self
            .catalog
            .lock()
            .map_err(|_| FolioFfiError::Storage { msg: "lock poisoned".into() })?;
        let n = cat
            .apply_ops(&ops)
            .map_err(|e| FolioFfiError::Storage { msg: e.to_string() })?;
        Ok(n as u32)
    }

    /// Export pending local CRDT ops since `since_hlc` as JSON for pushing to `dgx-spark` / B2.
    pub fn export_ops_since_json(&self, since_hlc: String) -> Result<String, FolioFfiError> {
        let cat = self
            .catalog
            .lock()
            .map_err(|_| FolioFfiError::Storage { msg: "lock poisoned".into() })?;
        let ops = cat
            .ops_since(&since_hlc, 5000)
            .map_err(|e| FolioFfiError::Storage { msg: e.to_string() })?;
        serde_json::to_string(&ops).map_err(|e| FolioFfiError::Storage { msg: e.to_string() })
    }

    /// Ingest a local Android DCIM photo or video file, computing SHA-256 + Tier-0/1 derivatives locally.
    pub fn ingest_local_file(
        &self,
        path: String,
        source: String,
    ) -> Result<FfiAsset, FolioFfiError> {
        let p = Path::new(&path);
        let stem = p
            .file_stem()
            .and_then(|s| s.to_str())
            .unwrap_or("IMG")
            .to_string();
        let ext = p
            .extension()
            .and_then(|s| s.to_str())
            .unwrap_or("jpg")
            .to_ascii_lowercase();
        let src = PhotoSource::from_str_loose(&source);
        let is_video = is_supported_video_ext(&ext);

        let (sha, size_bytes, exif, vid_meta, deriv) = if is_video {
            let sha = sha256_file(p).map_err(|e| FolioFfiError::Storage { msg: e.to_string() })?;
            let sz = fs::metadata(p).map(|m| m.len()).unwrap_or(0);
            let vm = parse_video_metadata_from_file(p);
            let d = build_video_derivatives(Some(p), None, vm.width, vm.height, vm.duration_ms)
                .map_err(|e| FolioFfiError::Media { msg: e.to_string() })?;
            (sha, sz, folio_core::ExifMetadata::default(), vm, d)
        } else {
            let bytes = fs::read(p).map_err(|e| FolioFfiError::Storage { msg: e.to_string() })?;
            let sha = sha256_bytes(&bytes);
            let ex = parse_exif(&bytes);
            let d = build_derivatives(&bytes)
                .map_err(|e| FolioFfiError::Media { msg: e.to_string() })?;
            (sha, bytes.len() as u64, ex, folio_core::VideoMetadata::default(), d)
        };

        let captured = exif
            .captured_at
            .or(vid_meta.captured_at)
            .unwrap_or_else(|| Utc::now().timestamp());
        let month_key = month_key_from_epoch(captured);

        let t0_path = self.data_dir.join(format!("deriv/t0/{sha}.webp"));
        let t1_path = self.data_dir.join(format!("deriv/t1/{sha}.jpg"));
        let _ = fs::write(&t0_path, &deriv.tier0_webp);
        let _ = fs::write(&t1_path, &deriv.tier1_jpeg);

        let rec = AssetRecord {
            sha256: sha.clone(),
            stem: stem.clone(),
            ext: ext.clone(),
            media_kind: if is_video { "video".into() } else { "photo".into() },
            duration_ms: vid_meta.duration_ms,
            source: src,
            b2_original_key: b2_original_key(captured, &sha, &ext),
            local_path: Some(path),
            size_bytes,
            width: deriv.orig_width,
            height: deriv.orig_height,
            captured_at: captured,
            month_key: month_key.clone(),
            camera_make: exif.camera_make.or(vid_meta.camera_make),
            camera_model: exif.camera_model.or(vid_meta.camera_model),
            focal_length_mm: exif.focal_length_mm,
            aperture: exif.aperture,
            shutter: exif.shutter,
            iso: exif.iso,
            gps_lat: exif.gps_lat.or(vid_meta.gps_lat),
            gps_lon: exif.gps_lon.or(vid_meta.gps_lon),
            recipe_film: exif.recipe.as_ref().map(|r| r.film.clone()),
            recipe: exif.recipe,
            stack_id: Some(stack_id_for(src, &month_key, &stem)),
            has_raw_pair: false,
            tier0_ready: true,
            tier1_ready: true,
            archived_b2: false,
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
        let cat = self
            .catalog
            .lock()
            .map_err(|_| FolioFfiError::Storage { msg: "lock poisoned".into() })?;
        cat.upsert_asset(&rec)
            .map_err(|e| FolioFfiError::Storage { msg: e.to_string() })?;
        Ok(to_ffi_asset(rec))
    }

    /// Pin an asset's edited Tier-1 (`2048px`) or original JPEG into the local Offline Favorites Vault.
    pub fn pin_favorite_bytes(
        &self,
        sha256: String,
        raw_bytes: Vec<u8>,
        tier: String,
    ) -> Result<String, FolioFfiError> {
        let cat = self
            .catalog
            .lock()
            .map_err(|_| FolioFfiError::Storage { msg: "lock poisoned".into() })?;
        let asset_opt = cat.get_asset(&sha256).ok().flatten();
        let is_video = asset_opt.as_ref().is_some_and(|a| a.is_video())
            || is_video_container_bytes(&raw_bytes);
        let (out_path, payload) = if is_video && tier == "t2" {
            let ext = asset_opt
                .as_ref()
                .map(|a| a.ext.as_str())
                .filter(|e| !e.is_empty())
                .unwrap_or("mp4");
            (
                self.data_dir
                    .join("favorites")
                    .join(format!("{sha256}_t2.{ext}")),
                raw_bytes,
            )
        } else if is_video {
            let d = build_video_derivatives(None, Some(&raw_bytes), 0, 0, 0)
                .map_err(|e| FolioFfiError::Media { msg: e.to_string() })?;
            (
                self.data_dir
                    .join("favorites")
                    .join(format!("{sha256}_{tier}.jpg")),
                d.tier1_jpeg,
            )
        } else {
            let edit = cat.load_edit_state(&sha256).unwrap_or_default();
            let max_edge = if tier == "t2" { None } else { Some(2048) };
            let edited = materialize_edited_jpeg(&raw_bytes, &edit, max_edge)
                .map_err(|e| FolioFfiError::Media { msg: e.to_string() })?;
            (
                self.data_dir
                    .join("favorites")
                    .join(format!("{sha256}_{tier}.jpg")),
                edited,
            )
        };
        fs::write(&out_path, &payload).map_err(|e| FolioFfiError::Storage { msg: e.to_string() })?;
        let path_str = out_path.to_string_lossy().to_string();
        cat.set_vault_entry(&VaultEntry {
            asset_sha: sha256,
            tier,
            local_path: path_str.clone(),
            size_bytes: payload.len() as u64,
            updated_at: Utc::now().timestamp(),
        })
        .map_err(|e| FolioFfiError::Storage { msg: e.to_string() })?;
        Ok(path_str)
    }

    /// Decode an image byte buffer applying non-destructive edits into RGBA8 for fast Android rendering.
    pub fn decode_with_edits(
        &self,
        sha256: String,
        raw_bytes: Vec<u8>,
        max_edge: u32,
    ) -> Result<FfiDecodedFrame, FolioFfiError> {
        let edit = {
            let cat = self
                .catalog
                .lock()
                .map_err(|_| FolioFfiError::Storage { msg: "lock poisoned".into() })?;
            cat.load_edit_state(&sha256).unwrap_or_default()
        };
        let frame = decode_rgba_scaled(&raw_bytes, max_edge, Some(&edit))
            .map_err(|e| FolioFfiError::Media { msg: e.to_string() })?;
        Ok(FfiDecodedFrame {
            width: frame.width,
            height: frame.height,
            rgba: frame.rgba,
        })
    }
}
