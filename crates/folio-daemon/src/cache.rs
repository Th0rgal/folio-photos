use std::fs;
use std::path::{Path, PathBuf};
use std::sync::LazyLock;
use std::time::{Duration, SystemTime};

use folio_core::crdt::EditRecipe;
use folio_core::identity::{b2_tier0_key, b2_tier1_key, is_supported_video_ext};
use folio_core::media::{build_video_derivatives, decode_rgba_scaled};
use folio_core::AssetRecord;
use serde::{Deserialize, Serialize};

use crate::b2::B2Client;

fn shared_http_client() -> &'static reqwest::Client {
    static CLIENT: LazyLock<reqwest::Client> = LazyLock::new(|| {
        reqwest::Client::builder()
            .connect_timeout(Duration::from_millis(2500))
            .timeout(Duration::from_secs(30))
            .build()
            .expect("reqwest client")
    });
    &CLIENT
}

fn fetch_hub_url_bytes(url: &str) -> Option<Vec<u8>> {
    let url_owned = url.to_string();
    let fut = async move {
        let resp = shared_http_client().get(&url_owned).send().await.ok()?;
        if !resp.status().is_success() {
            return None;
        }
        let bytes = resp.bytes().await.ok()?;
        if bytes.is_empty() {
            None
        } else {
            Some(bytes.to_vec())
        }
    };
    if let Ok(handle) = tokio::runtime::Handle::try_current() {
        tokio::task::block_in_place(|| handle.block_on(fut))
    } else {
        tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .ok()?
            .block_on(fut)
    }
}

fn download_hub_url_to_file(url: &str, dest: &Path) -> bool {
    let url_owned = url.to_string();
    let dest_owned = dest.to_path_buf();
    let fut = async move {
        if let Some(parent) = dest_owned.parent() {
            let _ = fs::create_dir_all(parent);
        }
        let mut resp = shared_http_client().get(&url_owned).send().await.ok()?;
        if !resp.status().is_success() {
            return None;
        }
        let tmp = dest_owned.with_extension("part");
        let mut file = fs::File::create(&tmp).ok()?;
        use std::io::Write;
        let mut total = 0usize;
        while let Ok(Some(chunk)) = resp.chunk().await {
            if file.write_all(&chunk).is_err() {
                let _ = fs::remove_file(&tmp);
                return None;
            }
            total += chunk.len();
        }
        if total == 0 || fs::rename(&tmp, &dest_owned).is_err() {
            let _ = fs::remove_file(&tmp);
            return None;
        }
        Some(())
    };
    let res = if let Ok(handle) = tokio::runtime::Handle::try_current() {
        tokio::task::block_in_place(|| handle.block_on(fut))
    } else {
        tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .ok()
            .and_then(|rt| rt.block_on(fut))
    };
    res.is_some()
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DecodedFrameRef {
    pub width: u32,
    pub height: u32,
    pub rgba_path: String,
    pub aspect_ratio: f32,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct CacheUsageStats {
    pub tier0_count: u64,
    pub tier0_bytes: u64,
    pub tier1_count: u64,
    pub tier1_bytes: u64,
    pub orig_bytes: u64,
    pub rgba_count: u64,
    pub rgba_bytes: u64,
    pub max_rgba_bytes: u64,
    pub max_orig_bytes: u64,
}

/// Manages local Tier-0/Tier-1 derivative storage and the bounded RAM-backed (`$XDG_RUNTIME_DIR`)
/// RGBA frame ring cache consumed by the Lean 4 `LeanUI` desktop client.
#[derive(Debug, Clone)]
pub struct MediaStore {
    pub tier0_dir: PathBuf,
    pub tier1_dir: PathBuf,
    pub orig_cache_dir: PathBuf,
    pub rgba_dir: PathBuf,
    pub max_rgba_cache_bytes: u64,
    pub max_orig_cache_bytes: u64,
    pub hub_url: Option<String>,
}

impl MediaStore {
    pub fn new(cache_dir: &Path, runtime_rgba_dir: &Path) -> Self {
        let tier0_dir = cache_dir.join("deriv/t0");
        let tier1_dir = cache_dir.join("deriv/t1");
        let orig_cache_dir = cache_dir.join("orig-cache");
        let _ = fs::create_dir_all(&tier0_dir);
        let _ = fs::create_dir_all(&tier1_dir);
        let _ = fs::create_dir_all(&orig_cache_dir);
        let _ = fs::create_dir_all(runtime_rgba_dir);
        let max_orig_mb: u64 = std::env::var("FOLIO_ORIG_CACHE_MB")
            .ok()
            .and_then(|v| v.parse().ok())
            .filter(|&mb| mb >= 128)
            .unwrap_or(2048);
        let max_rgba_mb: u64 = std::env::var("FOLIO_RGBA_CACHE_MB")
            .ok()
            .and_then(|v| v.parse().ok())
            .filter(|&mb| mb >= 128)
            .unwrap_or(1024);
        Self {
            tier0_dir,
            tier1_dir,
            orig_cache_dir,
            rgba_dir: runtime_rgba_dir.to_path_buf(),
            max_rgba_cache_bytes: max_rgba_mb * 1024 * 1024,
            max_orig_cache_bytes: max_orig_mb * 1024 * 1024,
            hub_url: None,
        }
    }

    pub fn with_hub_url(mut self, hub_url: Option<String>) -> Self {
        self.hub_url = hub_url
            .map(|u| u.trim().trim_end_matches('/').to_string())
            .filter(|u| !u.is_empty());
        self
    }

    pub fn tier0_path(&self, sha256: &str) -> PathBuf {
        let p2 = &sha256[..sha256.len().min(2)];
        self.tier0_dir.join(p2).join(format!("{sha256}.webp"))
    }

    pub fn tier1_path(&self, sha256: &str) -> PathBuf {
        let p2 = &sha256[..sha256.len().min(2)];
        self.tier1_dir.join(p2).join(format!("{sha256}.jpg"))
    }

    pub fn store_derivatives(
        &self,
        sha256: &str,
        tier0_webp: &[u8],
        tier1_jpeg: &[u8],
    ) -> Result<(PathBuf, PathBuf), std::io::Error> {
        let p0 = self.tier0_path(sha256);
        let p1 = self.tier1_path(sha256);
        if let Some(parent) = p0.parent() {
            fs::create_dir_all(parent)?;
        }
        if let Some(parent) = p1.parent() {
            fs::create_dir_all(parent)?;
        }
        fs::write(&p0, tier0_webp)?;
        fs::write(&p1, tier1_jpeg)?;
        Ok((p0, p1))
    }

    pub fn load_tier0_bytes(&self, sha256: &str, b2: Option<&B2Client>) -> Option<Vec<u8>> {
        let p = self.tier0_path(sha256);
        if p.exists() {
            return fs::read(&p).ok();
        }
        if let Some(base) = &self.hub_url
            && let Some(bytes) = fetch_hub_url_bytes(&format!("{base}/v1/deriv/t0/{sha256}"))
        {
            if let Some(parent) = p.parent() {
                let _ = fs::create_dir_all(parent);
            }
            let _ = fs::write(&p, &bytes);
            return Some(bytes);
        }
        if let Some(client) = b2
            && client.download_file(&b2_tier0_key(sha256), &p).is_ok()
        {
            return fs::read(&p).ok();
        }
        None
    }

    pub fn load_tier1_bytes(&self, sha256: &str, b2: Option<&B2Client>) -> Option<Vec<u8>> {
        let p = self.tier1_path(sha256);
        if p.exists() {
            return fs::read(&p).ok();
        }
        if let Some(base) = &self.hub_url
            && let Some(bytes) = fetch_hub_url_bytes(&format!("{base}/v1/deriv/t1/{sha256}"))
        {
            if let Some(parent) = p.parent() {
                let _ = fs::create_dir_all(parent);
            }
            let _ = fs::write(&p, &bytes);
            return Some(bytes);
        }
        if let Some(client) = b2
            && client.download_file(&b2_tier1_key(sha256), &p).is_ok()
        {
            return fs::read(&p).ok();
        }
        None
    }

    /// Resolve a playable/streamable local disk `PathBuf` for an original photo or video
    /// without reading multi-hundred-MB video payloads into a `Vec<u8>` in RAM.
    pub fn ensure_local_original_path(
        &self,
        asset: &AssetRecord,
        b2: Option<&B2Client>,
    ) -> Option<PathBuf> {
        if let Some(lp) = &asset.local_path {
            let p = Path::new(lp);
            if p.exists() {
                return Some(p.to_path_buf());
            }
        }
        if let Some(vp) = &asset.pinned_local_path {
            let p = Path::new(vp);
            if p.exists()
                && (!asset.is_video()
                    || p.extension()
                        .and_then(|e| e.to_str())
                        .is_some_and(is_supported_video_ext))
            {
                return Some(p.to_path_buf());
            }
        }
        let cached = self
            .orig_cache_dir
            .join(format!("{}.{}", asset.sha256, asset.ext));
        if cached.exists() {
            return Some(cached);
        }
        if let Some(base) = &self.hub_url
            && download_hub_url_to_file(&format!("{base}/v1/original/{}", asset.sha256), &cached)
        {
            self.evict_orig_cache_if_needed();
            return Some(cached);
        }
        if let Some(client) = b2
            && !asset.b2_original_key.is_empty()
            && client.download_file(&asset.b2_original_key, &cached).is_ok()
            && cached.exists()
        {
            self.evict_orig_cache_if_needed();
            return Some(cached);
        }
        None
    }

    pub fn load_original_bytes(
        &self,
        asset: &AssetRecord,
        b2: Option<&B2Client>,
    ) -> Option<Vec<u8>> {
        let p = self.ensure_local_original_path(asset, b2)?;
        fs::read(p).ok()
    }

    /// Remove a cached original file after derivative hydration so large multi-thousand-photo
    /// B2 archives never bloat local cache disks.
    pub fn drop_cached_original(&self, asset: &AssetRecord) {
        let cached = self
            .orig_cache_dir
            .join(format!("{}.{}", asset.sha256, asset.ext));
        let _ = fs::remove_file(cached);
    }

    /// Bounded LRU eviction on `orig_cache_dir` so on-demand B2 downloads never fill disk.
    pub fn evict_orig_cache_if_needed(&self) {
        let Ok(entries) = fs::read_dir(&self.orig_cache_dir) else {
            return;
        };
        let mut files: Vec<(PathBuf, u64, SystemTime)> = Vec::new();
        let mut total = 0u64;
        for ent in entries.flatten() {
            let p = ent.path();
            if !p.is_file() {
                continue;
            }
            if let Ok(md) = ent.metadata() {
                let sz = md.len();
                let mt = md.modified().unwrap_or(SystemTime::UNIX_EPOCH);
                total += sz;
                files.push((p, sz, mt));
            }
        }
        if total <= self.max_orig_cache_bytes {
            return;
        }
        files.sort_by_key(|(_, _, mt)| *mt);
        let target = (self.max_orig_cache_bytes * 3) / 4;
        for (p, sz, _) in files {
            if total <= target {
                break;
            }
            let _ = fs::remove_file(&p);
            total = total.saturating_sub(sz);
        }
    }

    /// Zero-decode lookup of an already-materialized RGBA thumbnail frame on disk.
    pub fn get_cached_rgba_frame(
        &self,
        asset: &AssetRecord,
        recipe: &EditRecipe,
        max_edge: u32,
    ) -> Option<DecodedFrameRef> {
        let (rgba_path, meta_path) = self.rgba_paths(&asset.sha256, recipe, max_edge);
        read_rgba_meta(&rgba_path, &meta_path)
    }

    /// Instant local-only RGBA frame decode (zero network I/O; returns Err if media not yet cached).
    #[allow(dead_code)]
    pub fn ensure_rgba_frame_local_only(
        &self,
        asset: &AssetRecord,
        recipe: &EditRecipe,
        max_edge: u32,
    ) -> Result<DecodedFrameRef, String> {
        let (rgba_path, meta_path) = self.rgba_paths(&asset.sha256, recipe, max_edge);
        if let Some(hit) = read_rgba_meta(&rgba_path, &meta_path) {
            return Ok(hit);
        }
        let load_local = |p: PathBuf| -> Option<Vec<u8>> {
            p.exists().then(|| fs::read(&p).ok()).flatten()
        };
        let load_orig_local = || -> Option<Vec<u8>> {
            if let Some(lp) = &asset.local_path {
                let p = Path::new(lp);
                if p.exists() {
                    return fs::read(p).ok();
                }
            }
            load_local(
                self.orig_cache_dir
                    .join(format!("{}.{}", asset.sha256, asset.ext)),
            )
        };
        if asset.is_video() {
            let poster_bytes = if max_edge > 0 && max_edge <= 360 {
                load_local(self.tier0_path(&asset.sha256))
                    .or_else(|| load_local(self.tier1_path(&asset.sha256)))
            } else {
                load_local(self.tier1_path(&asset.sha256))
                    .or_else(|| load_local(self.tier0_path(&asset.sha256)))
            };
            if let Some(pb) = poster_bytes {
                return self.decode_and_store_rgba(&pb, recipe, max_edge, &rgba_path, &meta_path);
            }
            let local_vid = asset
                .local_path
                .as_deref()
                .map(PathBuf::from)
                .filter(|p| p.exists())
                .or_else(|| {
                    let cached = self
                        .orig_cache_dir
                        .join(format!("{}.{}", asset.sha256, asset.ext));
                    cached.exists().then_some(cached)
                })
                .ok_or_else(|| format!("no local video cached for {}", asset.sha256))?;
            let deriv = build_video_derivatives(
                Some(&local_vid),
                None,
                asset.width,
                asset.height,
                asset.duration_ms,
            )
            .map_err(|e| e.to_string())?;
            let _ = self.store_derivatives(&asset.sha256, &deriv.tier0_webp, &deriv.tier1_jpeg);
            let chosen = if max_edge > 0 && max_edge <= 360 {
                &deriv.tier0_webp
            } else {
                &deriv.tier1_jpeg
            };
            return self.decode_and_store_rgba(chosen, recipe, max_edge, &rgba_path, &meta_path);
        }

        let bytes = if max_edge > 0 && max_edge <= 360 {
            load_local(self.tier0_path(&asset.sha256))
                .or_else(|| load_local(self.tier1_path(&asset.sha256)))
                .or_else(load_orig_local)
        } else if max_edge > 0 && max_edge <= 2048 {
            load_local(self.tier1_path(&asset.sha256))
                .or_else(load_orig_local)
                .or_else(|| load_local(self.tier0_path(&asset.sha256)))
        } else {
            load_orig_local().or_else(|| load_local(self.tier1_path(&asset.sha256)))
        }
        .ok_or_else(|| format!("no local bytes cached for {}", asset.sha256))?;

        self.decode_and_store_rgba(&bytes, recipe, max_edge, &rgba_path, &meta_path)
    }

    fn rgba_paths(&self, sha256: &str, recipe: &EditRecipe, max_edge: u32) -> (PathBuf, PathBuf) {
        let edit_sig = format!(
            "r{}-c{}",
            recipe.rotate_cw,
            recipe
                .crop
                .map(|c| format!("{:.3}_{:.3}_{:.3}_{:.3}", c.x, c.y, c.w, c.h))
                .unwrap_or_else(|| "none".into())
        );
        let base_name = format!("{sha256}_{max_edge}_{edit_sig}");
        (
            self.rgba_dir.join(format!("{base_name}.rgba")),
            self.rgba_dir.join(format!("{base_name}.meta")),
        )
    }

    fn decode_and_store_rgba(
        &self,
        bytes: &[u8],
        recipe: &EditRecipe,
        max_edge: u32,
        rgba_path: &Path,
        meta_path: &Path,
    ) -> Result<DecodedFrameRef, String> {
        let frame = decode_rgba_scaled(bytes, max_edge, Some(recipe)).map_err(|e| e.to_string())?;
        fs::write(rgba_path, &frame.rgba).map_err(|e| e.to_string())?;
        let _ = fs::write(meta_path, format!("{} {}\n", frame.width, frame.height));
        self.evict_rgba_if_needed();

        Ok(DecodedFrameRef {
            width: frame.width,
            height: frame.height,
            rgba_path: rgba_path.to_string_lossy().to_string(),
            aspect_ratio: if frame.height > 0 {
                frame.width as f32 / frame.height as f32
            } else {
                1.5
            },
        })
    }

    /// Decode an asset into an RGBA8 buffer inside tmpfs (`rgba_dir`) with active `EditRecipe` applied,
    /// using Tier-0 for thumbnails (`<=360px`), Tier-1 for screen previews (`<=2048px`), and Original for deep zoom.
    pub fn ensure_rgba_frame(
        &self,
        asset: &AssetRecord,
        recipe: &EditRecipe,
        max_edge: u32,
        b2: Option<&B2Client>,
    ) -> Result<DecodedFrameRef, String> {
        let (rgba_path, meta_path) = self.rgba_paths(&asset.sha256, recipe, max_edge);

        if let Some(hit) = read_rgba_meta(&rgba_path, &meta_path) {
            return Ok(hit);
        }

        if asset.is_video() {
            let poster_bytes = if max_edge > 0 && max_edge <= 360 {
                self.load_tier0_bytes(&asset.sha256, b2)
                    .or_else(|| self.load_tier1_bytes(&asset.sha256, b2))
            } else {
                self.load_tier1_bytes(&asset.sha256, b2)
                    .or_else(|| self.load_tier0_bytes(&asset.sha256, b2))
            };
            if let Some(pb) = poster_bytes {
                return self.decode_and_store_rgba(&pb, recipe, max_edge, &rgba_path, &meta_path);
            }
            let local_vid = self.ensure_local_original_path(asset, b2);
            let deriv = build_video_derivatives(
                local_vid.as_deref(),
                None,
                asset.width,
                asset.height,
                asset.duration_ms,
            )
            .map_err(|e| e.to_string())?;
            let _ = self.store_derivatives(&asset.sha256, &deriv.tier0_webp, &deriv.tier1_jpeg);
            let chosen = if max_edge > 0 && max_edge <= 360 {
                &deriv.tier0_webp
            } else {
                &deriv.tier1_jpeg
            };
            return self.decode_and_store_rgba(chosen, recipe, max_edge, &rgba_path, &meta_path);
        }

        let bytes = if max_edge > 0 && max_edge <= 360 {
            self.load_tier0_bytes(&asset.sha256, b2)
                .or_else(|| self.load_tier1_bytes(&asset.sha256, b2))
                .or_else(|| self.load_original_bytes(asset, b2))
        } else if max_edge > 0 && max_edge <= 2048 {
            self.load_tier1_bytes(&asset.sha256, b2)
                .or_else(|| self.load_original_bytes(asset, b2))
                .or_else(|| self.load_tier0_bytes(&asset.sha256, b2))
        } else {
            self.load_original_bytes(asset, b2)
                .or_else(|| self.load_tier1_bytes(&asset.sha256, b2))
        }
        .ok_or_else(|| format!("no local, hub, or B2 media bytes available for {}", asset.sha256))?;

        self.decode_and_store_rgba(&bytes, recipe, max_edge, &rgba_path, &meta_path)
    }

    /// Bounded LRU eviction on the tmpfs RGBA frame directory so memory stays strictly capped.
    fn evict_rgba_if_needed(&self) {
        let Ok(entries) = fs::read_dir(&self.rgba_dir) else {
            return;
        };
        let mut files: Vec<(PathBuf, u64, SystemTime)> = Vec::new();
        let mut total = 0u64;
        for ent in entries.flatten() {
            let p = ent.path();
            if p.extension().and_then(|e| e.to_str()) != Some("rgba") {
                continue;
            }
            if let Ok(md) = ent.metadata() {
                let sz = md.len();
                let mt = md.modified().unwrap_or(SystemTime::UNIX_EPOCH);
                total += sz;
                files.push((p, sz, mt));
            }
        }
        if total <= self.max_rgba_cache_bytes {
            return;
        }
        files.sort_by_key(|(_, _, mt)| *mt);
        let target = (self.max_rgba_cache_bytes * 3) / 4;
        for (p, sz, _) in files {
            if total <= target {
                break;
            }
            let _ = fs::remove_file(&p);
            let _ = fs::remove_file(p.with_extension("meta"));
            total = total.saturating_sub(sz);
        }
    }

    pub fn cache_stats(&self) -> CacheUsageStats {
        let (tier0_count, tier0_bytes) = dir_usage(&self.tier0_dir, None);
        let (tier1_count, tier1_bytes) = dir_usage(&self.tier1_dir, None);
        let (_, orig_bytes) = dir_usage(&self.orig_cache_dir, None);
        let (rgba_count, rgba_bytes) = dir_usage(&self.rgba_dir, Some("rgba"));
        CacheUsageStats {
            tier0_count,
            tier0_bytes,
            tier1_count,
            tier1_bytes,
            orig_bytes,
            rgba_count,
            rgba_bytes,
            max_rgba_bytes: self.max_rgba_cache_bytes,
            max_orig_bytes: self.max_orig_cache_bytes,
        }
    }

    /// Clears volatile viewer/RAM caches (`t1`, `orig-cache`, `rgba`) while preserving
    /// compressed `t0` thumbnails and offline Favorites Vault.
    pub fn clear_volatile_cache(&self) -> CacheUsageStats {
        clear_dir_files(&self.tier1_dir);
        clear_dir_files(&self.orig_cache_dir);
        clear_dir_files(&self.rgba_dir);
        self.cache_stats()
    }
}

fn dir_usage(root: &Path, ext_filter: Option<&str>) -> (u64, u64) {
    let mut count = 0u64;
    let mut bytes = 0u64;
    let mut stack = vec![root.to_path_buf()];
    while let Some(dir) = stack.pop() {
        let Ok(entries) = fs::read_dir(&dir) else {
            continue;
        };
        for ent in entries.flatten() {
            let p = ent.path();
            if let Ok(md) = ent.metadata() {
                if md.is_dir() {
                    stack.push(p);
                } else if md.is_file() {
                    if let Some(ext) = ext_filter
                        && p.extension().and_then(|e| e.to_str()) != Some(ext)
                    {
                        continue;
                    }
                    count += 1;
                    bytes += md.len();
                }
            }
        }
    }
    (count, bytes)
}

fn clear_dir_files(root: &Path) {
    let mut stack = vec![root.to_path_buf()];
    while let Some(dir) = stack.pop() {
        let Ok(entries) = fs::read_dir(&dir) else {
            continue;
        };
        for ent in entries.flatten() {
            let p = ent.path();
            if let Ok(md) = ent.metadata() {
                if md.is_dir() {
                    stack.push(p);
                } else if md.is_file() {
                    let _ = fs::remove_file(&p);
                }
            }
        }
    }
}

fn read_rgba_meta(rgba_path: &Path, meta_path: &Path) -> Option<DecodedFrameRef> {
    let meta = fs::read_to_string(meta_path).ok()?;
    let mut parts = meta.split_whitespace();
    let w: u32 = parts.next()?.parse().ok()?;
    let h: u32 = parts.next()?.parse().ok()?;
    if w == 0 || h == 0 {
        return None;
    }
    let len = fs::metadata(rgba_path).ok()?.len();
    if len < (w as u64) * (h as u64) * 4 {
        return None;
    }
    Some(DecodedFrameRef {
        width: w,
        height: h,
        rgba_path: rgba_path.to_string_lossy().to_string(),
        aspect_ratio: w as f32 / h as f32,
    })
}
