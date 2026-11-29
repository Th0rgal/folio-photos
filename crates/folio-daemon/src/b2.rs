use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

use chrono::Utc;
use folio_core::crdt::{decode_ops_jsonl_zst, encode_ops_jsonl_zst};
use folio_core::identity::{b2_ops_key, b2_snapshot_key};
use folio_core::{Catalog, CatalogError};
use serde::Deserialize;
use thiserror::Error;

#[derive(Debug, Error)]
pub enum B2Error {
    #[error("Backblaze B2 remote is not configured (set FOLIO_B2_REMOTE, e.g. b2:th0rgal-archives)")]
    NotConfigured,
    #[error("rclone failed: {0}")]
    Rclone(String),
    #[error("I/O error: {0}")]
    Io(#[from] std::io::Error),
    #[error("JSON error: {0}")]
    Json(#[from] serde_json::Error),
    #[error("Catalog error: {0}")]
    Catalog(#[from] CatalogError),
    #[error("CRDT error: {0}")]
    Crdt(#[from] folio_core::crdt::CrdtError),
}

#[derive(Debug, Clone, Deserialize)]
pub struct RcloneEntry {
    #[serde(rename = "Path")]
    pub path: String,
    #[serde(rename = "Name")]
    pub name: String,
    #[serde(rename = "Size")]
    pub size: i64,
    #[serde(rename = "ModTime")]
    pub mod_time: String,
    #[serde(rename = "IsDir")]
    pub is_dir: bool,
}

#[derive(Debug, Clone)]
pub struct B2Client {
    /// rclone remote prefix, e.g. `b2:th0rgal-archives` or local path for offline testing.
    pub remote: String,
}

impl B2Client {
    pub fn new(remote: impl Into<String>) -> Result<Self, B2Error> {
        let r = remote.into().trim().trim_end_matches('/').to_string();
        if r.is_empty() {
            return Err(B2Error::NotConfigured);
        }
        Ok(Self { remote: r })
    }

    fn remote_path(&self, key: &str) -> String {
        let clean = key.trim_start_matches('/');
        if clean.is_empty() {
            self.remote.clone()
        } else {
            format!("{}/{}", self.remote, clean)
        }
    }

    /// Recursively list files under `prefix` using `rclone lsjson -R --files-only`.
    pub fn list_prefix(&self, prefix: &str) -> Result<Vec<RcloneEntry>, B2Error> {
        let target = self.remote_path(prefix);
        let out = Command::new("rclone")
            .args(["lsjson", "-R", "--files-only", &target])
            .output()?;
        if !out.status.success() {
            return Err(B2Error::Rclone(
                String::from_utf8_lossy(&out.stderr).trim().to_string(),
            ));
        }
        let entries: Vec<RcloneEntry> = serde_json::from_slice(&out.stdout)?;
        Ok(entries)
    }

    /// Upload a local file to `key` inside the Backblaze B2 remote.
    pub fn upload_file(&self, local_path: &Path, key: &str) -> Result<(), B2Error> {
        let dst = self.remote_path(key);
        let out = Command::new("rclone")
            .args(["copyto", &local_path.to_string_lossy(), &dst])
            .output()?;
        if !out.status.success() {
            return Err(B2Error::Rclone(
                String::from_utf8_lossy(&out.stderr).trim().to_string(),
            ));
        }
        Ok(())
    }

    /// Upload raw bytes to `key` via a temporary file.
    pub fn upload_bytes(&self, bytes: &[u8], key: &str, tmp_dir: &Path) -> Result<(), B2Error> {
        fs::create_dir_all(tmp_dir)?;
        let tmp = tmp_dir.join(format!("upload-{}.tmp", uuid::Uuid::new_v4()));
        fs::write(&tmp, bytes)?;
        let res = self.upload_file(&tmp, key);
        let _ = fs::remove_file(&tmp);
        res
    }

    /// Download `key` from Backblaze B2 to `local_path`.
    pub fn download_file(&self, key: &str, local_path: &Path) -> Result<(), B2Error> {
        if let Some(parent) = local_path.parent() {
            fs::create_dir_all(parent)?;
        }
        let src = self.remote_path(key);
        let out = Command::new("rclone")
            .args(["copyto", &src, &local_path.to_string_lossy()])
            .output()?;
        if !out.status.success() {
            return Err(B2Error::Rclone(
                String::from_utf8_lossy(&out.stderr).trim().to_string(),
            ));
        }
        Ok(())
    }

    /// Flush all locally unflushed CRDT ops as a compressed JSONL segment to B2.
    pub fn flush_ops(
        &self,
        catalog: &Catalog,
        device_id: &str,
        tmp_dir: &Path,
    ) -> Result<usize, B2Error> {
        let unflushed = catalog.unflushed_ops(10_000)?;
        if unflushed.is_empty() {
            return Ok(0);
        }
        let ids: Vec<String> = unflushed.iter().map(|(id, _)| id.clone()).collect();
        let ops: Vec<_> = unflushed.into_iter().map(|(_, op)| op).collect();
        let bytes = encode_ops_jsonl_zst(&ops)?;
        let seg_id = Utc::now().format("%Y%m%dT%H%M%S%.3fZ").to_string();
        let key = b2_ops_key(device_id, &seg_id);
        self.upload_bytes(&bytes, &key, tmp_dir)?;
        catalog.mark_ops_flushed(&ids)?;
        Ok(ids.len())
    }

    /// Pull any unseen CRDT op-log segments from `photos/sync/ops/` in B2 and merge into SQLite.
    pub fn pull_ops(&self, catalog: &Catalog, tmp_dir: &Path) -> Result<usize, B2Error> {
        let entries = match self.list_prefix("photos/sync/ops") {
            Ok(e) => e,
            Err(_) => return Ok(0), // prefix may not exist yet on fresh bucket
        };
        let mut merged = 0usize;
        for entry in entries {
            if entry.is_dir || !entry.path.ends_with(".jsonl.zst") {
                continue;
            }
            let key = format!("photos/sync/ops/{}", entry.path.trim_start_matches('/'));
            let state_key = format!("b2_op_seg:{key}");
            if catalog.get_sync_value(&state_key)?.is_some() {
                continue;
            }
            let local_tmp: PathBuf = tmp_dir.join(format!("pull-{}.jsonl.zst", uuid::Uuid::new_v4()));
            if self.download_file(&key, &local_tmp).is_ok() {
                if let Ok(bytes) = fs::read(&local_tmp)
                    && let Ok(ops) = decode_ops_jsonl_zst(&bytes)
                {
                    merged += catalog.apply_ops(&ops)?;
                    catalog.set_sync_value(&state_key, "applied")?;
                }
                let _ = fs::remove_file(&local_tmp);
            }
        }
        Ok(merged)
    }

    /// Export a compressed SQLite catalog snapshot and upload to B2 for instant new-device bootstrap.
    pub fn upload_snapshot(&self, catalog: &Catalog, tmp_dir: &Path) -> Result<u64, B2Error> {
        fs::create_dir_all(tmp_dir)?;
        let snap_path = tmp_dir.join("catalog-v1.sqlite.zst");
        let sz = catalog.export_snapshot_zst(&snap_path)?;
        self.upload_file(&snap_path, b2_snapshot_key())?;
        let _ = fs::remove_file(&snap_path);
        Ok(sz)
    }
}
