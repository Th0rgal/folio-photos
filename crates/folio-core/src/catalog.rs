use std::fs;
use std::io::{Read, Write};
use std::path::Path;

use rusqlite::{Connection, OptionalExtension, params};
use serde::{Deserialize, Serialize};
use thiserror::Error;

use crate::crdt::{CropRect, EditRecipe, Hlc, SyncOp};
use crate::exif::{ExifMetadata, FujiRecipe};
use crate::identity::{PhotoSource, is_supported_video_ext, media_kind_for_ext};

fn default_media_kind() -> String {
    "photo".to_string()
}

#[derive(Debug, Error)]
pub enum CatalogError {
    #[error("SQLite error: {0}")]
    Sql(#[from] rusqlite::Error),
    #[error("JSON error: {0}")]
    Json(#[from] serde_json::Error),
    #[error("I/O error: {0}")]
    Io(#[from] std::io::Error),
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AssetRecord {
    pub sha256: String,
    pub stem: String,
    pub ext: String,
    #[serde(default = "default_media_kind")]
    pub media_kind: String,
    #[serde(default)]
    pub duration_ms: u64,
    pub source: PhotoSource,
    pub b2_original_key: String,
    pub local_path: Option<String>,
    pub size_bytes: u64,
    pub width: u32,
    pub height: u32,
    pub captured_at: i64,
    pub month_key: String,
    pub camera_make: Option<String>,
    pub camera_model: Option<String>,
    pub focal_length_mm: Option<f32>,
    pub aperture: Option<f32>,
    pub shutter: Option<String>,
    pub iso: Option<u32>,
    #[serde(default)]
    pub gps_lat: Option<f64>,
    #[serde(default)]
    pub gps_lon: Option<f64>,
    pub recipe_film: Option<String>,
    pub recipe: Option<FujiRecipe>,
    pub stack_id: Option<String>,
    pub has_raw_pair: bool,
    pub tier0_ready: bool,
    pub tier1_ready: bool,
    pub archived_b2: bool,
    // Materialized CRDT view
    pub favorite: bool,
    pub rotate_cw: u16,
    pub crop: Option<CropRect>,
    pub hidden: bool,
    pub pin_original: bool,
    pub caption: Option<String>,
    pub tags: Vec<String>,
    pub albums: Vec<String>,
    pub pinned_local_path: Option<String>,
}

impl AssetRecord {
    pub fn is_video(&self) -> bool {
        self.media_kind.eq_ignore_ascii_case("video") || is_supported_video_ext(&self.ext)
    }
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct CatalogFilter {
    pub source: Option<PhotoSource>,
    #[serde(default)]
    pub media_kind: Option<String>,
    pub favorites_only: bool,
    pub tag: Option<String>,
    pub recipe_film: Option<String>,
    pub month_key: Option<String>,
    pub search: Option<String>,
    pub include_hidden: bool,
    pub limit: usize,
    pub offset: usize,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct CatalogStats {
    pub total_assets: u64,
    #[serde(default)]
    pub videos: u64,
    pub archived_b2: u64,
    pub favorites: u64,
    pub pinned_favorites: u64,
    pub pinned_bytes: u64,
    pub total_ops: u64,
    pub last_hlc: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TagCount {
    pub tag: String,
    pub count: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RecipeCount {
    pub film: String,
    pub count: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MonthSummary {
    pub month_key: String,
    pub count: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct VaultEntry {
    pub asset_sha: String,
    pub tier: String,
    pub local_path: String,
    pub size_bytes: u64,
    pub updated_at: i64,
}

/// Canonical SQLite WAL photo catalog storing assets, append-only HLC CRDT ops,
/// materialized edit recipes, tags, and offline Favorites Vault state.
pub struct Catalog {
    conn: Connection,
}

impl Catalog {
    pub fn open(db_path: &Path) -> Result<Self, CatalogError> {
        if let Some(parent) = db_path.parent() {
            fs::create_dir_all(parent)?;
        }
        let conn = Connection::open(db_path)?;
        Self::init(conn)
    }

    pub fn open_in_memory() -> Result<Self, CatalogError> {
        let conn = Connection::open_in_memory()?;
        Self::init(conn)
    }

    fn init(conn: Connection) -> Result<Self, CatalogError> {
        conn.execute_batch(
            "PRAGMA journal_mode = WAL;
             PRAGMA synchronous = NORMAL;
             PRAGMA foreign_keys = ON;

             CREATE TABLE IF NOT EXISTS assets (
               sha256 TEXT PRIMARY KEY,
               stem TEXT NOT NULL,
               ext TEXT NOT NULL,
               source TEXT NOT NULL,
               b2_original_key TEXT NOT NULL,
               local_path TEXT,
               size_bytes INTEGER NOT NULL DEFAULT 0,
               width INTEGER NOT NULL DEFAULT 0,
               height INTEGER NOT NULL DEFAULT 0,
               captured_at INTEGER NOT NULL DEFAULT 0,
               month_key TEXT NOT NULL DEFAULT '1970-01',
               camera_make TEXT,
               camera_model TEXT,
               focal_length_mm REAL,
               aperture REAL,
               shutter TEXT,
               iso INTEGER,
               gps_lat REAL,
               gps_lon REAL,
               recipe_film TEXT,
               recipe_json TEXT,
               stack_id TEXT,
               has_raw_pair INTEGER NOT NULL DEFAULT 0,
               tier0_ready INTEGER NOT NULL DEFAULT 0,
               tier1_ready INTEGER NOT NULL DEFAULT 0,
               archived_b2 INTEGER NOT NULL DEFAULT 0
             );

             CREATE INDEX IF NOT EXISTS idx_assets_captured ON assets(captured_at DESC);
             CREATE INDEX IF NOT EXISTS idx_assets_source ON assets(source, captured_at DESC);
             CREATE INDEX IF NOT EXISTS idx_assets_month ON assets(month_key, captured_at DESC);
             CREATE INDEX IF NOT EXISTS idx_assets_recipe ON assets(recipe_film);
             CREATE INDEX IF NOT EXISTS idx_assets_b2_key ON assets(b2_original_key);

             CREATE TABLE IF NOT EXISTS crdt_ops (
               op_id TEXT PRIMARY KEY,
               hlc TEXT NOT NULL,
               device_id TEXT NOT NULL,
               asset_sha TEXT NOT NULL,
               op_json TEXT NOT NULL,
               flushed_b2 INTEGER NOT NULL DEFAULT 0
             );

             CREATE INDEX IF NOT EXISTS idx_crdt_ops_hlc ON crdt_ops(hlc ASC);
             CREATE INDEX IF NOT EXISTS idx_crdt_ops_asset ON crdt_ops(asset_sha);

             CREATE TABLE IF NOT EXISTS asset_edits (
               asset_sha TEXT PRIMARY KEY,
               favorite INTEGER NOT NULL DEFAULT 0,
               rotate_cw INTEGER NOT NULL DEFAULT 0,
               crop_json TEXT,
               hidden INTEGER NOT NULL DEFAULT 0,
               pin_original INTEGER NOT NULL DEFAULT 0,
               caption TEXT,
               tags_json TEXT NOT NULL DEFAULT '[]',
               albums_json TEXT NOT NULL DEFAULT '[]',
               state_json TEXT NOT NULL
             );

             CREATE INDEX IF NOT EXISTS idx_asset_edits_fav ON asset_edits(favorite);

             CREATE TABLE IF NOT EXISTS asset_tags (
               tag TEXT NOT NULL,
               asset_sha TEXT NOT NULL,
               PRIMARY KEY (tag, asset_sha)
             );

             CREATE TABLE IF NOT EXISTS favorites_vault (
               asset_sha TEXT PRIMARY KEY,
               tier TEXT NOT NULL,
               local_path TEXT NOT NULL,
               size_bytes INTEGER NOT NULL DEFAULT 0,
               updated_at INTEGER NOT NULL DEFAULT 0
             );

             CREATE TABLE IF NOT EXISTS sync_state (
               key TEXT PRIMARY KEY,
               value TEXT NOT NULL
             );",
        )?;
        // Additive migrations for existing catalogs created before GPS / video columns were added.
        let _ = conn.execute("ALTER TABLE assets ADD COLUMN gps_lat REAL", []);
        let _ = conn.execute("ALTER TABLE assets ADD COLUMN gps_lon REAL", []);
        let _ = conn.execute(
            "ALTER TABLE assets ADD COLUMN media_kind TEXT NOT NULL DEFAULT 'photo'",
            [],
        );
        let _ = conn.execute(
            "ALTER TABLE assets ADD COLUMN duration_ms INTEGER NOT NULL DEFAULT 0",
            [],
        );
        let _ = conn.execute(
            "UPDATE assets SET media_kind = 'video'
             WHERE media_kind = 'photo' AND LOWER(ext) IN ('mp4','mov','m4v','webm','mkv','avi','3gp','mts')",
            [],
        );
        let cat = Self { conn };
        cat.reclassify_legacy_sources()?;
        Ok(cat)
    }

    /// Idempotent migration that upgrades legacy storage-mixed sources (`icloud`, `google`, `local`)
    /// and previously misclassified phone rows (e.g. Fuji/Canon shots or screenshots stored on phone)
    /// to their true capture origin (`fuji`, `canon`, `phone`, `screenshot`, `other`).
    fn reclassify_legacy_sources(&self) -> Result<(), CatalogError> {
        let mut stmt = self.conn.prepare(
            "SELECT sha256, source, stem, ext, b2_original_key, local_path, camera_make, camera_model
             FROM assets",
        )?;
        let rows: Vec<(String, String, String, String, String, Option<String>, Option<String>, Option<String>)> = stmt
            .query_map([], |r| {
                Ok((
                    r.get(0)?,
                    r.get(1)?,
                    r.get(2)?,
                    r.get(3)?,
                    r.get(4)?,
                    r.get(5)?,
                    r.get(6)?,
                    r.get(7)?,
                ))
            })?
            .collect::<Result<Vec<_>, _>>()?;
        drop(stmt);

        for (sha, raw_src, stem, ext, b2_key, local_path, make, model) in rows {
            let current = PhotoSource::from_str_loose(&raw_src);
            let hint = if matches!(
                raw_src.trim().to_ascii_lowercase().as_str(),
                "icloud" | "google" | "local" | "other" | "phone"
            ) {
                if raw_src.eq_ignore_ascii_case("phone") {
                    Some(PhotoSource::Phone)
                } else {
                    None
                }
            } else {
                Some(current)
            };
            let path_hint = if !b2_key.is_empty() {
                Some(b2_key.as_str())
            } else {
                local_path.as_deref()
            };
            let filename = format!("{stem}.{ext}");
            let classified = crate::identity::classify_photo_source(
                make.as_deref(),
                model.as_deref(),
                path_hint,
                &filename,
                &ext,
                hint,
            );
            if classified.as_str() != raw_src {
                self.conn.execute(
                    "UPDATE assets SET source = ?2 WHERE sha256 = ?1",
                    params![sha, classified.as_str()],
                )?;
            }
        }
        Ok(())
    }

    pub fn update_asset_dimensions(
        &self,
        sha256: &str,
        width: u32,
        height: u32,
    ) -> Result<(), CatalogError> {
        self.conn.execute(
            "UPDATE assets SET width = ?2, height = ?3 WHERE sha256 = ?1",
            params![sha256, width as i64, height as i64],
        )?;
        Ok(())
    }

    pub fn update_asset_gps(
        &self,
        sha256: &str,
        gps_lat: f64,
        gps_lon: f64,
    ) -> Result<(), CatalogError> {
        self.conn.execute(
            "UPDATE assets SET gps_lat = ?2, gps_lon = ?3 WHERE sha256 = ?1",
            params![sha256, gps_lat, gps_lon],
        )?;
        Ok(())
    }

    pub fn upsert_assets_batch(&self, assets: &[AssetRecord]) -> Result<usize, CatalogError> {
        if assets.is_empty() {
            return Ok(0);
        }
        self.conn.execute_batch("BEGIN IMMEDIATE")?;
        let mut count = 0usize;
        for a in assets {
            if let Err(e) = self.upsert_asset(a) {
                let _ = self.conn.execute_batch("ROLLBACK");
                return Err(e);
            }
            count += 1;
        }
        self.conn.execute_batch("COMMIT")?;
        Ok(count)
    }

    pub fn upsert_asset(&self, a: &AssetRecord) -> Result<(), CatalogError> {
        let recipe_json = a
            .recipe
            .as_ref()
            .map(serde_json::to_string)
            .transpose()?;
        let resolved_kind = if a.media_kind.eq_ignore_ascii_case("video") || is_supported_video_ext(&a.ext) {
            "video"
        } else {
            media_kind_for_ext(&a.ext)
        };
        self.conn.execute(
            "INSERT INTO assets (
               sha256, stem, ext, source, b2_original_key, local_path, size_bytes,
               width, height, captured_at, month_key, camera_make, camera_model,
               focal_length_mm, aperture, shutter, iso, gps_lat, gps_lon, recipe_film, recipe_json,
               stack_id, has_raw_pair, tier0_ready, tier1_ready, archived_b2, media_kind, duration_ms
             ) VALUES (
               ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13,
               ?14, ?15, ?16, ?17, ?18, ?19, ?20, ?21, ?22, ?23, ?24, ?25, ?26, ?27, ?28
             )
             ON CONFLICT(sha256) DO UPDATE SET
               source = CASE
                 WHEN excluded.source != 'other' AND (assets.source IN ('other', 'local', 'icloud', 'google') OR excluded.source IN ('fuji', 'canon', 'screenshot'))
                   THEN excluded.source
                 ELSE assets.source
               END,
               local_path = COALESCE(excluded.local_path, assets.local_path),
               b2_original_key = CASE WHEN excluded.b2_original_key != '' THEN excluded.b2_original_key ELSE assets.b2_original_key END,
               size_bytes = CASE WHEN excluded.size_bytes > 0 THEN excluded.size_bytes ELSE assets.size_bytes END,
               width = CASE WHEN excluded.width > 0 THEN excluded.width ELSE assets.width END,
               height = CASE WHEN excluded.height > 0 THEN excluded.height ELSE assets.height END,
               captured_at = CASE WHEN excluded.captured_at > 0 THEN excluded.captured_at ELSE assets.captured_at END,
               month_key = CASE WHEN excluded.month_key != '1970-01' THEN excluded.month_key ELSE assets.month_key END,
               camera_make = COALESCE(excluded.camera_make, assets.camera_make),
               camera_model = COALESCE(excluded.camera_model, assets.camera_model),
               focal_length_mm = COALESCE(excluded.focal_length_mm, assets.focal_length_mm),
               aperture = COALESCE(excluded.aperture, assets.aperture),
               shutter = COALESCE(excluded.shutter, assets.shutter),
               iso = COALESCE(excluded.iso, assets.iso),
               gps_lat = COALESCE(excluded.gps_lat, assets.gps_lat),
               gps_lon = COALESCE(excluded.gps_lon, assets.gps_lon),
               recipe_film = COALESCE(excluded.recipe_film, assets.recipe_film),
               recipe_json = COALESCE(excluded.recipe_json, assets.recipe_json),
               has_raw_pair = MAX(assets.has_raw_pair, excluded.has_raw_pair),
               tier0_ready = MAX(assets.tier0_ready, excluded.tier0_ready),
               tier1_ready = MAX(assets.tier1_ready, excluded.tier1_ready),
               archived_b2 = MAX(assets.archived_b2, excluded.archived_b2),
               media_kind = excluded.media_kind,
               duration_ms = CASE WHEN excluded.duration_ms > 0 THEN excluded.duration_ms ELSE assets.duration_ms END",
            params![
                a.sha256,
                a.stem,
                a.ext,
                a.source.as_str(),
                a.b2_original_key,
                a.local_path,
                a.size_bytes as i64,
                a.width as i64,
                a.height as i64,
                a.captured_at,
                a.month_key,
                a.camera_make,
                a.camera_model,
                a.focal_length_mm,
                a.aperture,
                a.shutter,
                a.iso.map(|v| v as i64),
                a.gps_lat,
                a.gps_lon,
                a.recipe_film,
                recipe_json,
                a.stack_id,
                a.has_raw_pair as i64,
                a.tier0_ready as i64,
                a.tier1_ready as i64,
                a.archived_b2 as i64,
                resolved_kind,
                a.duration_ms as i64,
            ],
        )?;
        Ok(())
    }

    /// Apply and persist one or more CRDT sync ops idempotently. Returns number of newly inserted ops.
    pub fn apply_ops(&self, ops: &[SyncOp]) -> Result<usize, CatalogError> {
        let mut inserted = 0usize;
        for op in ops {
            let op_id = op.op_id();
            let hlc_str = op.hlc.canonical_string();
            let op_json = serde_json::to_string(op)?;
            let changed = self.conn.execute(
                "INSERT OR IGNORE INTO crdt_ops (op_id, hlc, device_id, asset_sha, op_json)
                 VALUES (?1, ?2, ?3, ?4, ?5)",
                params![op_id, hlc_str, op.hlc.device_id, op.asset, op_json],
            )?;
            if changed > 0 {
                inserted += 1;
            }
            let mut state = self.load_edit_state(&op.asset)?;
            if state.apply(op) || changed > 0 {
                self.save_edit_state(&op.asset, &state)?;
            }
        }
        Ok(inserted)
    }

    pub fn load_edit_state(&self, asset_sha: &str) -> Result<EditRecipe, CatalogError> {
        let raw: Option<String> = self
            .conn
            .query_row(
                "SELECT state_json FROM asset_edits WHERE asset_sha = ?1",
                params![asset_sha],
                |r| r.get(0),
            )
            .optional()?;
        match raw {
            Some(s) => Ok(serde_json::from_str(&s)?),
            None => Ok(EditRecipe::default()),
        }
    }

    fn save_edit_state(&self, asset_sha: &str, state: &EditRecipe) -> Result<(), CatalogError> {
        let tags: Vec<String> = state.active_tags().into_iter().collect();
        let albums: Vec<String> = state.active_albums().into_iter().collect();
        let crop_json = state.crop.as_ref().map(serde_json::to_string).transpose()?;
        let tags_json = serde_json::to_string(&tags)?;
        let albums_json = serde_json::to_string(&albums)?;
        let state_json = serde_json::to_string(state)?;

        self.conn.execute(
            "INSERT INTO asset_edits (
               asset_sha, favorite, rotate_cw, crop_json, hidden, pin_original,
               caption, tags_json, albums_json, state_json
             ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)
             ON CONFLICT(asset_sha) DO UPDATE SET
               favorite = excluded.favorite,
               rotate_cw = excluded.rotate_cw,
               crop_json = excluded.crop_json,
               hidden = excluded.hidden,
               pin_original = excluded.pin_original,
               caption = excluded.caption,
               tags_json = excluded.tags_json,
               albums_json = excluded.albums_json,
               state_json = excluded.state_json",
            params![
                asset_sha,
                state.favorite as i64,
                state.rotate_cw as i64,
                crop_json,
                state.hidden as i64,
                state.pin_original as i64,
                state.caption,
                tags_json,
                albums_json,
                state_json,
            ],
        )?;

        self.conn.execute(
            "DELETE FROM asset_tags WHERE asset_sha = ?1",
            params![asset_sha],
        )?;
        for tag in &tags {
            self.conn.execute(
                "INSERT OR IGNORE INTO asset_tags (tag, asset_sha) VALUES (?1, ?2)",
                params![tag, asset_sha],
            )?;
        }
        Ok(())
    }

    pub fn ops_since(&self, since_hlc: &str, limit: usize) -> Result<Vec<SyncOp>, CatalogError> {
        let lim = if limit == 0 { 10_000 } else { limit } as i64;
        let mut stmt = self.conn.prepare(
            "SELECT op_json FROM crdt_ops WHERE hlc > ?1 ORDER BY hlc ASC LIMIT ?2",
        )?;
        let rows = stmt.query_map(params![since_hlc, lim], |r| r.get::<_, String>(0))?;
        let mut out = Vec::new();
        for row in rows {
            out.push(serde_json::from_str(&row?)?);
        }
        Ok(out)
    }

    pub fn unflushed_ops(&self, limit: usize) -> Result<Vec<(String, SyncOp)>, CatalogError> {
        let lim = if limit == 0 { 10_000 } else { limit } as i64;
        let mut stmt = self.conn.prepare(
            "SELECT op_id, op_json FROM crdt_ops WHERE flushed_b2 = 0 ORDER BY hlc ASC LIMIT ?1",
        )?;
        let rows = stmt.query_map(params![lim], |r| {
            Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
        })?;
        let mut out = Vec::new();
        for row in rows {
            let (id, json) = row?;
            out.push((id, serde_json::from_str(&json)?));
        }
        Ok(out)
    }

    pub fn mark_ops_flushed(&self, op_ids: &[String]) -> Result<(), CatalogError> {
        for id in op_ids {
            self.conn.execute(
                "UPDATE crdt_ops SET flushed_b2 = 1 WHERE op_id = ?1",
                params![id],
            )?;
        }
        Ok(())
    }

    pub fn get_asset(&self, sha256: &str) -> Result<Option<AssetRecord>, CatalogError> {
        let mut stmt = self.conn.prepare(&format!("{} WHERE a.sha256 = ?1", ASSET_SELECT_SQL))?;
        stmt.query_row(params![sha256], map_asset_row)
            .optional()
            .map_err(Into::into)
    }

    pub fn get_asset_by_b2_key(&self, b2_key: &str) -> Result<Option<AssetRecord>, CatalogError> {
        if b2_key.is_empty() {
            return Ok(None);
        }
        let mut stmt = self.conn.prepare(&format!(
            "{} WHERE a.b2_original_key = ?1 LIMIT 1",
            ASSET_SELECT_SQL
        ))?;
        stmt.query_row(params![b2_key], map_asset_row)
            .optional()
            .map_err(Into::into)
    }

    pub fn mark_archived_b2_by_sha_or_stem(
        &self,
        sha256: &str,
        stem: &str,
        b2_key: &str,
    ) -> Result<usize, CatalogError> {
        let mut updated = 0usize;
        if !sha256.is_empty() {
            updated = self.conn.execute(
                "UPDATE assets
                 SET archived_b2 = 1,
                     b2_original_key = CASE WHEN b2_original_key = '' AND ?2 != '' THEN ?2 ELSE b2_original_key END
                 WHERE sha256 = ?1 AND (archived_b2 = 0 OR (b2_original_key = '' AND ?2 != ''))",
                params![sha256, b2_key],
            )?;
        }
        if updated == 0 && !stem.is_empty() {
            updated = self.conn.execute(
                "UPDATE assets
                 SET archived_b2 = 1,
                     b2_original_key = CASE WHEN b2_original_key = '' AND ?2 != '' THEN ?2 ELSE b2_original_key END
                 WHERE UPPER(stem) = UPPER(?1) AND source = 'fuji'
                   AND (archived_b2 = 0 OR (b2_original_key = '' AND ?2 != ''))",
                params![stem, b2_key],
            )?;
        }
        Ok(updated)
    }

    pub fn list_archived_fuji_stems(&self) -> Result<Vec<String>, CatalogError> {
        let mut stmt = self.conn.prepare(
            "SELECT DISTINCT UPPER(stem) FROM assets WHERE source = 'fuji' AND archived_b2 = 1 AND stem != '' ORDER BY 1 ASC",
        )?;
        let rows = stmt.query_map([], |r| r.get::<_, String>(0))?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }

    /// List B2-archived assets that do not yet have Tier-0 / Tier-1 derivatives built,
    /// newest first, for background hub warming.
    pub fn list_unhydrated_b2_assets(&self, limit: usize) -> Result<Vec<AssetRecord>, CatalogError> {
        let lim = if limit == 0 { 100 } else { limit } as i64;
        let mut stmt = self.conn.prepare(&format!(
            "{} WHERE a.archived_b2 = 1 AND a.b2_original_key != '' AND (a.tier0_ready = 0 OR a.tier1_ready = 0) ORDER BY a.captured_at DESC LIMIT ?1",
            ASSET_SELECT_SQL
        ))?;
        let rows = stmt.query_map(params![lim], map_asset_row)?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }

    /// Persist real dimensions, EXIF/recipe/GPS metadata, and derivative readiness discovered
    /// during on-demand hydration of a metadata-only B2-indexed photo.
    pub fn update_asset_hydrated(
        &self,
        sha256: &str,
        width: u32,
        height: u32,
        meta: &ExifMetadata,
        tier0_ready: bool,
        tier1_ready: bool,
    ) -> Result<(), CatalogError> {
        let recipe_film = meta.recipe.as_ref().map(|r| r.film.clone());
        let recipe_json = meta
            .recipe
            .as_ref()
            .map(serde_json::to_string)
            .transpose()?;
        let refined_source: Option<String> = self
            .get_asset(sha256)?
            .map(|existing| {
                let path_hint = if !existing.b2_original_key.is_empty() {
                    Some(existing.b2_original_key.as_str())
                } else {
                    existing.local_path.as_deref()
                };
                let filename = format!("{}.{}", existing.stem, existing.ext);
                crate::identity::classify_photo_source(
                    meta.camera_make.as_deref().or(existing.camera_make.as_deref()),
                    meta.camera_model.as_deref().or(existing.camera_model.as_deref()),
                    path_hint,
                    &filename,
                    &existing.ext,
                    Some(existing.source),
                )
                .as_str()
                .to_string()
            });
        self.conn.execute(
            "UPDATE assets SET
               source = COALESCE(?18, source),
               width = CASE WHEN ?2 > 0 THEN ?2 ELSE width END,
               height = CASE WHEN ?3 > 0 THEN ?3 ELSE height END,
               captured_at = COALESCE(?4, captured_at),
               month_key = COALESCE(?5, month_key),
               camera_make = COALESCE(?6, camera_make),
               camera_model = COALESCE(?7, camera_model),
               focal_length_mm = COALESCE(?8, focal_length_mm),
               aperture = COALESCE(?9, aperture),
               shutter = COALESCE(?10, shutter),
               iso = COALESCE(?11, iso),
               gps_lat = COALESCE(?12, gps_lat),
               gps_lon = COALESCE(?13, gps_lon),
               recipe_film = COALESCE(?14, recipe_film),
               recipe_json = COALESCE(?15, recipe_json),
               tier0_ready = MAX(tier0_ready, ?16),
               tier1_ready = MAX(tier1_ready, ?17)
             WHERE sha256 = ?1",
            params![
                sha256,
                width as i64,
                height as i64,
                meta.captured_at,
                meta.month_key,
                meta.camera_make,
                meta.camera_model,
                meta.focal_length_mm,
                meta.aperture,
                meta.shutter,
                meta.iso.map(|v| v as i64),
                meta.gps_lat,
                meta.gps_lon,
                recipe_film,
                recipe_json,
                tier0_ready as i64,
                tier1_ready as i64,
                refined_source,
            ],
        )?;
        Ok(())
    }

    pub fn update_asset_duration(
        &self,
        sha256: &str,
        duration_ms: u64,
    ) -> Result<(), CatalogError> {
        if duration_ms > 0 {
            self.conn.execute(
                "UPDATE assets SET duration_ms = ?2, media_kind = 'video' WHERE sha256 = ?1",
                params![sha256, duration_ms as i64],
            )?;
        }
        Ok(())
    }

    pub fn list_assets(&self, filter: &CatalogFilter) -> Result<Vec<AssetRecord>, CatalogError> {
        let mut sql = String::from(ASSET_SELECT_SQL);
        let mut clauses: Vec<String> = Vec::new();
        let mut bind_vals: Vec<rusqlite::types::Value> = Vec::new();

        if !filter.include_hidden {
            clauses.push("COALESCE(e.hidden, 0) = 0".into());
        }
        if let Some(src) = filter.source {
            bind_vals.push(rusqlite::types::Value::Text(src.as_str().to_string()));
            clauses.push(format!("a.source = ?{}", bind_vals.len()));
        }
        if let Some(kind) = &filter.media_kind {
            let k = kind.trim().to_ascii_lowercase();
            if k == "video" || k == "videos" {
                clauses.push("a.media_kind = 'video'".into());
            } else if k == "photo" || k == "photos" {
                clauses.push("a.media_kind = 'photo'".into());
            }
        }
        if filter.favorites_only {
            clauses.push("COALESCE(e.favorite, 0) = 1".into());
        }
        if let Some(tag) = &filter.tag {
            bind_vals.push(rusqlite::types::Value::Text(tag.trim().to_ascii_lowercase()));
            clauses.push(format!(
                "EXISTS (SELECT 1 FROM asset_tags t WHERE t.asset_sha = a.sha256 AND t.tag = ?{})",
                bind_vals.len()
            ));
        }
        if let Some(film) = &filter.recipe_film {
            bind_vals.push(rusqlite::types::Value::Text(film.clone()));
            clauses.push(format!("a.recipe_film = ?{}", bind_vals.len()));
        }
        if let Some(month) = &filter.month_key {
            bind_vals.push(rusqlite::types::Value::Text(month.clone()));
            clauses.push(format!("a.month_key = ?{}", bind_vals.len()));
        }
        if let Some(q) = &filter.search {
            let trimmed = q.trim();
            if !trimmed.is_empty() {
                let pat = format!("%{}%", trimmed.to_ascii_lowercase());
                bind_vals.push(rusqlite::types::Value::Text(pat));
                let idx = bind_vals.len();
                clauses.push(format!(
                    "(LOWER(a.stem) LIKE ?{idx} OR LOWER(a.ext) LIKE ?{idx} OR LOWER(a.media_kind) LIKE ?{idx} OR LOWER(COALESCE(a.camera_model,'')) LIKE ?{idx} OR LOWER(COALESCE(a.recipe_film,'')) LIKE ?{idx} OR LOWER(COALESCE(e.tags_json,'')) LIKE ?{idx} OR LOWER(COALESCE(e.caption,'')) LIKE ?{idx} OR a.month_key LIKE ?{idx})"
                ));
            }
        }

        if !clauses.is_empty() {
            sql.push_str(" WHERE ");
            sql.push_str(&clauses.join(" AND "));
        }
        sql.push_str(" ORDER BY a.captured_at DESC, a.stem DESC");

        let limit = if filter.limit == 0 { 500 } else { filter.limit };
        bind_vals.push(rusqlite::types::Value::Integer(limit as i64));
        sql.push_str(&format!(" LIMIT ?{}", bind_vals.len()));
        bind_vals.push(rusqlite::types::Value::Integer(filter.offset as i64));
        sql.push_str(&format!(" OFFSET ?{}", bind_vals.len()));

        let mut stmt = self.conn.prepare(&sql)?;
        let rows = stmt.query_map(rusqlite::params_from_iter(bind_vals), map_asset_row)?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }

    pub fn list_tags(&self) -> Result<Vec<TagCount>, CatalogError> {
        let mut stmt = self.conn.prepare(
            "SELECT tag, COUNT(*) AS c FROM asset_tags GROUP BY tag ORDER BY c DESC, tag ASC",
        )?;
        let rows = stmt.query_map([], |r| {
            Ok(TagCount {
                tag: r.get(0)?,
                count: r.get::<_, i64>(1)? as u64,
            })
        })?;
        rows.collect::<Result<Vec<_>, _>>().map_err(Into::into)
    }

    pub fn list_recipes(&self) -> Result<Vec<RecipeCount>, CatalogError> {
        let mut stmt = self.conn.prepare(
            "SELECT recipe_film, COUNT(*) AS c FROM assets
             WHERE recipe_film IS NOT NULL AND recipe_film != ''
             GROUP BY recipe_film ORDER BY c DESC, recipe_film ASC",
        )?;
        let rows = stmt.query_map([], |r| {
            Ok(RecipeCount {
                film: r.get(0)?,
                count: r.get::<_, i64>(1)? as u64,
            })
        })?;
        rows.collect::<Result<Vec<_>, _>>().map_err(Into::into)
    }

    pub fn list_months(&self) -> Result<Vec<MonthSummary>, CatalogError> {
        let mut stmt = self.conn.prepare(
            "SELECT month_key, COUNT(*) AS c FROM assets GROUP BY month_key ORDER BY month_key DESC",
        )?;
        let rows = stmt.query_map([], |r| {
            Ok(MonthSummary {
                month_key: r.get(0)?,
                count: r.get::<_, i64>(1)? as u64,
            })
        })?;
        rows.collect::<Result<Vec<_>, _>>().map_err(Into::into)
    }

    pub fn set_vault_entry(&self, entry: &VaultEntry) -> Result<(), CatalogError> {
        self.conn.execute(
            "INSERT INTO favorites_vault (asset_sha, tier, local_path, size_bytes, updated_at)
             VALUES (?1, ?2, ?3, ?4, ?5)
             ON CONFLICT(asset_sha) DO UPDATE SET
               tier = excluded.tier,
               local_path = excluded.local_path,
               size_bytes = excluded.size_bytes,
               updated_at = excluded.updated_at",
            params![
                entry.asset_sha,
                entry.tier,
                entry.local_path,
                entry.size_bytes as i64,
                entry.updated_at,
            ],
        )?;
        Ok(())
    }

    pub fn remove_vault_entry(&self, asset_sha: &str) -> Result<Option<String>, CatalogError> {
        let path: Option<String> = self
            .conn
            .query_row(
                "SELECT local_path FROM favorites_vault WHERE asset_sha = ?1",
                params![asset_sha],
                |r| r.get(0),
            )
            .optional()?;
        self.conn.execute(
            "DELETE FROM favorites_vault WHERE asset_sha = ?1",
            params![asset_sha],
        )?;
        Ok(path)
    }

    pub fn list_vault_entries(&self) -> Result<Vec<VaultEntry>, CatalogError> {
        let mut stmt = self.conn.prepare(
            "SELECT asset_sha, tier, local_path, size_bytes, updated_at FROM favorites_vault",
        )?;
        let rows = stmt.query_map([], |r| {
            Ok(VaultEntry {
                asset_sha: r.get(0)?,
                tier: r.get(1)?,
                local_path: r.get(2)?,
                size_bytes: r.get::<_, i64>(3)? as u64,
                updated_at: r.get(4)?,
            })
        })?;
        rows.collect::<Result<Vec<_>, _>>().map_err(Into::into)
    }

    pub fn stats(&self) -> Result<CatalogStats, CatalogError> {
        let total_assets: i64 =
            self.conn
                .query_row("SELECT COUNT(*) FROM assets", [], |r| r.get(0))?;
        let videos: i64 = self.conn.query_row(
            "SELECT COUNT(*) FROM assets a LEFT JOIN asset_edits e ON e.asset_sha = a.sha256 WHERE a.media_kind = 'video' AND COALESCE(e.hidden, 0) = 0",
            [],
            |r| r.get(0),
        )?;
        let archived_b2: i64 = self.conn.query_row(
            "SELECT COUNT(*) FROM assets WHERE archived_b2 = 1",
            [],
            |r| r.get(0),
        )?;
        let favorites: i64 = self.conn.query_row(
            "SELECT COUNT(*) FROM asset_edits WHERE favorite = 1 AND hidden = 0",
            [],
            |r| r.get(0),
        )?;
        let (pinned_favorites, pinned_bytes): (i64, i64) = self.conn.query_row(
            "SELECT COUNT(*), COALESCE(SUM(size_bytes), 0) FROM favorites_vault",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )?;
        let total_ops: i64 =
            self.conn
                .query_row("SELECT COUNT(*) FROM crdt_ops", [], |r| r.get(0))?;
        let last_hlc: String = self
            .conn
            .query_row("SELECT COALESCE(MAX(hlc), '') FROM crdt_ops", [], |r| {
                r.get(0)
            })?;
        Ok(CatalogStats {
            total_assets: total_assets as u64,
            videos: videos as u64,
            archived_b2: archived_b2 as u64,
            favorites: favorites as u64,
            pinned_favorites: pinned_favorites as u64,
            pinned_bytes: pinned_bytes as u64,
            total_ops: total_ops as u64,
            last_hlc,
        })
    }

    /// Permanently removes trashed (`hidden = 1`) catalog rows whose CRDT `hidden_hlc.wall_ms`
    /// is older than `retention_days` (default 30 days), preserving `crdt_ops` tombstones.
    pub fn purge_expired_trash(&self, retention_days: u64) -> Result<usize, CatalogError> {
        let now_ms = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_millis() as u64)
            .unwrap_or(0);
        let cutoff_ms = now_ms.saturating_sub(retention_days.saturating_mul(86_400_000));
        let mut stmt = self
            .conn
            .prepare("SELECT asset_sha, state_json FROM asset_edits WHERE hidden = 1")?;
        let mut expired = Vec::new();
        let rows = stmt.query_map([], |r| {
            Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
        })?;
        for row in rows {
            let (sha, state_json) = row?;
            if let Ok(state) = serde_json::from_str::<EditRecipe>(&state_json) {
                if let Some(hlc) = state.hidden_hlc {
                    if hlc.wall_ms > 0 && hlc.wall_ms <= cutoff_ms {
                        expired.push(sha);
                    }
                }
            }
        }
        drop(stmt);
        for sha in &expired {
            self.conn
                .execute("DELETE FROM favorites_vault WHERE asset_sha = ?1", params![sha])?;
            self.conn
                .execute("DELETE FROM asset_tags WHERE asset_sha = ?1", params![sha])?;
            self.conn
                .execute("DELETE FROM asset_edits WHERE asset_sha = ?1", params![sha])?;
            self.conn
                .execute("DELETE FROM assets WHERE sha256 = ?1", params![sha])?;
        }
        Ok(expired.len())
    }

    pub fn get_sync_value(&self, key: &str) -> Result<Option<String>, CatalogError> {
        self.conn
            .query_row(
                "SELECT value FROM sync_state WHERE key = ?1",
                params![key],
                |r| r.get(0),
            )
            .optional()
            .map_err(Into::into)
    }

    pub fn set_sync_value(&self, key: &str, value: &str) -> Result<(), CatalogError> {
        self.conn.execute(
            "INSERT INTO sync_state (key, value) VALUES (?1, ?2)
             ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            params![key, value],
        )?;
        Ok(())
    }

    pub fn latest_hlc(&self) -> Result<Hlc, CatalogError> {
        let s: String = self
            .conn
            .query_row("SELECT COALESCE(MAX(hlc), '') FROM crdt_ops", [], |r| {
                r.get(0)
            })?;
        Ok(Hlc::parse_canonical(&s).unwrap_or_else(|_| Hlc::zero()))
    }

    /// Compress a clean SQLite snapshot into a `.sqlite.zst` file for Backblaze B2 bootstrap.
    pub fn export_snapshot_zst(&self, out_path: &Path) -> Result<u64, CatalogError> {
        if let Some(parent) = out_path.parent() {
            fs::create_dir_all(parent)?;
        }
        let tmp_db = out_path.with_extension("tmp.sqlite");
        let _ = fs::remove_file(&tmp_db);
        self.conn.execute(
            "VACUUM INTO ?1",
            params![tmp_db.to_string_lossy().to_string()],
        )?;
        let mut raw = fs::File::open(&tmp_db)?;
        let out_file = fs::File::create(out_path)?;
        let mut enc = zstd::stream::Encoder::new(out_file, 6)?;
        let mut buf = [0u8; 64 * 1024];
        loop {
            let n = raw.read(&mut buf)?;
            if n == 0 {
                break;
            }
            enc.write_all(&buf[..n])?;
        }
        let f = enc.finish()?;
        let sz = f.metadata()?.len();
        let _ = fs::remove_file(&tmp_db);
        Ok(sz)
    }
}

const ASSET_SELECT_SQL: &str = "
SELECT
  a.sha256, a.stem, a.ext, a.source, a.b2_original_key, a.local_path,
  a.size_bytes, a.width, a.height, a.captured_at, a.month_key,
  a.camera_make, a.camera_model, a.focal_length_mm, a.aperture, a.shutter, a.iso,
  a.recipe_film, a.recipe_json, a.stack_id, a.has_raw_pair,
  a.tier0_ready, a.tier1_ready, a.archived_b2,
  COALESCE(e.favorite, 0), COALESCE(e.rotate_cw, 0), e.crop_json,
  COALESCE(e.hidden, 0), COALESCE(e.pin_original, 0), e.caption,
  COALESCE(e.tags_json, '[]'), COALESCE(e.albums_json, '[]'),
  v.local_path, a.gps_lat, a.gps_lon, a.media_kind, a.duration_ms
FROM assets a
LEFT JOIN asset_edits e ON e.asset_sha = a.sha256
LEFT JOIN favorites_vault v ON v.asset_sha = a.sha256
";

fn map_asset_row(r: &rusqlite::Row<'_>) -> rusqlite::Result<AssetRecord> {
    let ext: String = r.get(2)?;
    let source_str: String = r.get(3)?;
    let recipe_json: Option<String> = r.get(18)?;
    let crop_json: Option<String> = r.get(26)?;
    let tags_json: String = r.get(30)?;
    let albums_json: String = r.get(31)?;
    let raw_kind: Option<String> = r.get(35)?;
    let media_kind = match raw_kind {
        Some(k) if k.eq_ignore_ascii_case("video") || is_supported_video_ext(&ext) => "video".to_string(),
        _ => media_kind_for_ext(&ext).to_string(),
    };
    let duration_ms = r.get::<_, Option<i64>>(36)?.unwrap_or(0).max(0) as u64;

    Ok(AssetRecord {
        sha256: r.get(0)?,
        stem: r.get(1)?,
        ext,
        media_kind,
        duration_ms,
        source: PhotoSource::from_str_loose(&source_str),
        b2_original_key: r.get(4)?,
        local_path: r.get(5)?,
        size_bytes: r.get::<_, i64>(6)? as u64,
        width: r.get::<_, i64>(7)? as u32,
        height: r.get::<_, i64>(8)? as u32,
        captured_at: r.get(9)?,
        month_key: r.get(10)?,
        camera_make: r.get(11)?,
        camera_model: r.get(12)?,
        focal_length_mm: r.get(13)?,
        aperture: r.get(14)?,
        shutter: r.get(15)?,
        iso: r.get::<_, Option<i64>>(16)?.map(|v| v as u32),
        gps_lat: r.get(33)?,
        gps_lon: r.get(34)?,
        recipe_film: r.get(17)?,
        recipe: recipe_json.and_then(|s| serde_json::from_str(&s).ok()),
        stack_id: r.get(19)?,
        has_raw_pair: r.get::<_, i64>(20)? != 0,
        tier0_ready: r.get::<_, i64>(21)? != 0,
        tier1_ready: r.get::<_, i64>(22)? != 0,
        archived_b2: r.get::<_, i64>(23)? != 0,
        favorite: r.get::<_, i64>(24)? != 0,
        rotate_cw: r.get::<_, i64>(25)? as u16,
        crop: crop_json.and_then(|s| serde_json::from_str(&s).ok()),
        hidden: r.get::<_, i64>(27)? != 0,
        pin_original: r.get::<_, i64>(28)? != 0,
        caption: r.get(29)?,
        tags: serde_json::from_str(&tags_json).unwrap_or_default(),
        albums: serde_json::from_str(&albums_json).unwrap_or_default(),
        pinned_local_path: r.get(32)?,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::crdt::{HlcClock, OpKind};

    fn dummy_asset(sha: &str, stem: &str, src: PhotoSource) -> AssetRecord {
        AssetRecord {
            sha256: sha.into(),
            stem: stem.into(),
            ext: "jpg".into(),
            media_kind: "photo".into(),
            duration_ms: 0,
            source: src,
            b2_original_key: format!("pictures/fuji/{stem}.JPG"),
            local_path: None,
            size_bytes: 12_000_000,
            width: 6000,
            height: 4000,
            captured_at: 1_764_300_000,
            month_key: "2025-11".into(),
            camera_make: Some("FUJIFILM".into()),
            camera_model: Some("X100VI".into()),
            focal_length_mm: Some(23.0),
            aperture: Some(2.0),
            shutter: Some("1/250s".into()),
            iso: Some(400),
            gps_lat: Some(38.7139),
            gps_lon: Some(-9.1394),
            recipe_film: Some("Classic Neg.".into()),
            recipe: None,
            stack_id: None,
            has_raw_pair: true,
            tier0_ready: true,
            tier1_ready: true,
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
        }
    }

    #[test]
    fn catalog_upsert_crdt_and_filtering() {
        let cat = Catalog::open_in_memory().unwrap();
        cat.upsert_asset(&dummy_asset("sha1", "DSCF0001", PhotoSource::Fuji))
            .unwrap();
        cat.upsert_asset(&dummy_asset("sha2", "IMG_0002", PhotoSource::Phone))
            .unwrap();

        let mut clk = HlcClock::new("m2air");
        let n = cat
            .apply_ops(&[
                SyncOp {
                    hlc: clk.tick_at(5000),
                    asset: "sha1".into(),
                    kind: OpKind::SetFavorite { value: true },
                },
                SyncOp {
                    hlc: clk.tick_at(5001),
                    asset: "sha1".into(),
                    kind: OpKind::AddTag {
                        tag: "kyoto".into(),
                    },
                },
                SyncOp {
                    hlc: clk.tick_at(5002),
                    asset: "sha1".into(),
                    kind: OpKind::SetEdit {
                        rotate_cw: 270,
                        crop: None,
                    },
                },
            ])
            .unwrap();
        assert_eq!(n, 3);

        let favs = cat
            .list_assets(&CatalogFilter {
                favorites_only: true,
                ..Default::default()
            })
            .unwrap();
        assert_eq!(favs.len(), 1);
        assert_eq!(favs[0].sha256, "sha1");
        assert_eq!(favs[0].rotate_cw, 270);
        assert_eq!(favs[0].tags, vec!["kyoto".to_string()]);

        let by_tag = cat
            .list_assets(&CatalogFilter {
                tag: Some("kyoto".into()),
                ..Default::default()
            })
            .unwrap();
        assert_eq!(by_tag.len(), 1);

        let stats = cat.stats().unwrap();
        assert_eq!(stats.total_assets, 2);
        assert_eq!(stats.favorites, 1);
        assert_eq!(stats.total_ops, 3);
    }

    #[test]
    fn catalog_gps_and_dimension_updates_persist() {
        let cat = Catalog::open_in_memory().unwrap();
        let mut a = dummy_asset("sha_gps", "DSCF0099", PhotoSource::Fuji);
        a.width = 4000;
        a.height = 6000;
        a.gps_lat = None;
        a.gps_lon = None;
        cat.upsert_asset(&a).unwrap();

        let loaded = cat.get_asset("sha_gps").unwrap().unwrap();
        assert_eq!(loaded.gps_lat, None);
        assert_eq!(loaded.gps_lon, None);

        cat.update_asset_gps("sha_gps", 35.0116, 135.7681).unwrap();
        cat.update_asset_dimensions("sha_gps", 6000, 4000).unwrap();

        let updated = cat.get_asset("sha_gps").unwrap().unwrap();
        assert!((updated.gps_lat.unwrap() - 35.0116).abs() < 1e-6);
        assert!((updated.gps_lon.unwrap() - 135.7681).abs() < 1e-6);
        assert_eq!((updated.width, updated.height), (6000, 4000));
    }
}
