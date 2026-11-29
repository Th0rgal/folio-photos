use std::fs::File;
use std::io::{self, Read};
use std::path::Path;

use chrono::{DateTime, Datelike, Timelike, Utc};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

/// Logical ingestion source for an asset in Folio Photos.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum PhotoSource {
    Fuji,
    Phone,
    ICloud,
    Google,
    Canon,
    Local,
}

impl PhotoSource {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Fuji => "fuji",
            Self::Phone => "phone",
            Self::ICloud => "icloud",
            Self::Google => "google",
            Self::Canon => "canon",
            Self::Local => "local",
        }
    }

    pub fn from_str_loose(s: &str) -> Self {
        match s.trim().to_ascii_lowercase().as_str() {
            "fuji" | "fujifilm" => Self::Fuji,
            "phone" | "razr" | "android" | "dcim" => Self::Phone,
            "icloud" | "apple" => Self::ICloud,
            "google" | "gphotos" | "takeout" => Self::Google,
            "canon" => Self::Canon,
            _ => Self::Local,
        }
    }
}

/// Compute lowercase hex SHA-256 of an in-memory buffer.
pub fn sha256_bytes(bytes: &[u8]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(bytes);
    hex_encode(&hasher.finalize())
}

/// Stream-compute lowercase hex SHA-256 of a file on disk.
pub fn sha256_file(path: &Path) -> io::Result<String> {
    let mut file = File::open(path)?;
    let mut hasher = Sha256::new();
    let mut buf = [0u8; 64 * 1024];
    loop {
        let n = file.read(&mut buf)?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    Ok(hex_encode(&hasher.finalize()))
}

fn hex_encode(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(bytes.len() * 2);
    for &b in bytes {
        out.push(HEX[(b >> 4) as usize] as char);
        out.push(HEX[(b & 0x0F) as usize] as char);
    }
    out
}

/// Canonical Backblaze B2 object key for a newly ingested original.
/// Existing `pictures/fuji/` & `pictures/canon/` archives keep their verbatim keys untouched.
pub fn b2_original_key(captured_epoch: i64, sha256: &str, ext: &str) -> String {
    let dt = DateTime::<Utc>::from_timestamp(captured_epoch, 0).unwrap_or_else(Utc::now);
    let sha8 = &sha256[..sha256.len().min(8)];
    let clean_ext = ext.trim_start_matches('.').to_ascii_lowercase();
    let ext_final = if clean_ext.is_empty() {
        "jpg"
    } else {
        clean_ext.as_str()
    };
    format!(
        "photos/originals/{:04}/{:04}-{:02}/{:04}{:02}{:02}_{:02}{:02}{:02}_{}.{}",
        dt.year(),
        dt.year(),
        dt.month(),
        dt.year(),
        dt.month(),
        dt.day(),
        dt.hour(),
        dt.minute(),
        dt.second(),
        sha8,
        ext_final
    )
}

/// Tier-0 (`320px` WebP) micro-thumbnail key in Backblaze B2.
pub fn b2_tier0_key(sha256: &str) -> String {
    let prefix = &sha256[..sha256.len().min(2)];
    format!("photos/deriv/t0/{prefix}/{sha256}.webp")
}

/// Tier-1 (`2048px` DRI JPEG) screen-resolution derivative key in Backblaze B2.
pub fn b2_tier1_key(sha256: &str) -> String {
    let prefix = &sha256[..sha256.len().min(2)];
    format!("photos/deriv/t1/{prefix}/{sha256}.jpg")
}

/// Append-only compressed CRDT op-log segment key in Backblaze B2.
pub fn b2_ops_key(device_id: &str, segment_id: &str) -> String {
    let safe_dev: String = device_id
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || c == '-' || c == '_' {
                c
            } else {
                '_'
            }
        })
        .collect();
    format!("photos/sync/ops/{safe_dev}/{segment_id}.jsonl.zst")
}

/// Periodic full SQLite catalog snapshot key in Backblaze B2.
pub fn b2_snapshot_key() -> &'static str {
    "photos/sync/snapshots/catalog-v1.sqlite.zst"
}

/// Canonical stack ID grouping paired JPG + RAW (`RAF`, `CR3`, `DNG`, `ARW`) or Live Photo `.MOV`.
pub fn stack_id_for(source: PhotoSource, month_key: &str, stem: &str) -> String {
    format!(
        "{}:{}:{}",
        source.as_str(),
        month_key,
        stem.trim().to_ascii_uppercase()
    )
}

/// True if file extension is a supported still image or camera RAW container.
pub fn is_supported_photo_ext(ext: &str) -> bool {
    matches!(
        ext.trim_start_matches('.').to_ascii_lowercase().as_str(),
        "jpg" | "jpeg" | "png" | "webp" | "tif" | "tiff" | "gif" | "heic" | "heif" | "raf" | "cr3" | "cr2" | "dng" | "arw"
    )
}

/// True if file extension is a camera RAW format.
pub fn is_raw_ext(ext: &str) -> bool {
    matches!(
        ext.trim_start_matches('.').to_ascii_lowercase().as_str(),
        "raf" | "cr3" | "cr2" | "dng" | "arw"
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn canonical_b2_keys_match_spec() {
        let sha = "9f3a8b2c1d4e5f60718293a4b5c6d7e89f3a8b2c1d4e5f60718293a4b5c6d7e8";
        assert_eq!(
            b2_tier0_key(sha),
            format!("photos/deriv/t0/9f/{sha}.webp")
        );
        assert_eq!(
            b2_tier1_key(sha),
            format!("photos/deriv/t1/9f/{sha}.jpg")
        );
        assert_eq!(
            b2_original_key(1_764_366_612, sha, "JPG"),
            "photos/originals/2025/2025-11/20251128_215012_9f3a8b2c.jpg"
        );
        assert_eq!(
            b2_ops_key("razr-60", "20261128T215012Z"),
            "photos/sync/ops/razr-60/20261128T215012Z.jsonl.zst"
        );
    }

    #[test]
    fn stack_id_pairs_jpg_and_raf() {
        assert_eq!(
            stack_id_for(PhotoSource::Fuji, "2026-11", "DSCF4418"),
            stack_id_for(PhotoSource::Fuji, "2026-11", "dscf4418")
        );
    }
}
