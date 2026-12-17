use std::fs::File;
use std::io::{self, Read};
use std::path::Path;

use chrono::{DateTime, Datelike, Timelike, Utc};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

/// Capture origin / source category of an asset in Folio Photos.
///
/// Strictly separated from cloud storage location (all assets are archived in Backblaze B2,
/// tracked independently by `archived_b2` and `b2_original_key`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum PhotoSource {
    #[serde(alias = "fujifilm")]
    Fuji,
    Canon,
    #[serde(alias = "razr", alias = "android", alias = "dcim", alias = "iphone")]
    Phone,
    #[serde(alias = "screenshots", alias = "screen")]
    Screenshot,
    #[serde(
        alias = "local",
        alias = "icloud",
        alias = "apple",
        alias = "google",
        alias = "gphotos",
        alias = "takeout"
    )]
    Other,
}

impl PhotoSource {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Fuji => "fuji",
            Self::Canon => "canon",
            Self::Phone => "phone",
            Self::Screenshot => "screenshot",
            Self::Other => "other",
        }
    }

    pub fn from_str_loose(s: &str) -> Self {
        match s.trim().to_ascii_lowercase().as_str() {
            "fuji" | "fujifilm" => Self::Fuji,
            "canon" => Self::Canon,
            "phone" | "razr" | "android" | "dcim" | "iphone" => Self::Phone,
            "screenshot" | "screenshots" | "screen" => Self::Screenshot,
            _ => Self::Other,
        }
    }
}

/// Authoritative capture-source classifier combining EXIF camera identity, RAW extensions,
/// screenshot naming/paths, camera folder conventions, and an optional caller fallback hint.
///
/// Always prefers real EXIF camera make/model over caller path hints so e.g. a Fujifilm photo
/// stored in a phone's gallery or Google Takeout is classified as `Fuji` rather than `Phone`.
pub fn classify_photo_source(
    camera_make: Option<&str>,
    camera_model: Option<&str>,
    path_or_key: Option<&str>,
    filename: &str,
    ext: &str,
    hint: Option<PhotoSource>,
) -> PhotoSource {
    // 1. Real EXIF camera make / model is ground truth.
    let make = camera_make.unwrap_or("").trim().to_ascii_lowercase();
    let model = camera_model.unwrap_or("").trim().to_ascii_lowercase();
    let cam = format!("{make} {model}");
    if !make.is_empty() || !model.is_empty() {
        if cam.contains("fuji") {
            return PhotoSource::Fuji;
        }
        if cam.contains("canon") {
            return PhotoSource::Canon;
        }
        if is_phone_camera_signature(&make, &model) {
            return PhotoSource::Phone;
        }
        if is_dedicated_camera_signature(&make, &model) {
            return PhotoSource::Other;
        }
    }

    // 2. Unambiguous camera RAW extensions.
    let clean_ext = ext.trim().trim_start_matches('.').to_ascii_lowercase();
    if clean_ext == "raf" {
        return PhotoSource::Fuji;
    }
    if matches!(clean_ext.as_str(), "cr3" | "cr2" | "crw") {
        return PhotoSource::Canon;
    }

    // 3. Screenshot path / filename detection (when no camera EXIF was present).
    let path_lower = path_or_key
        .unwrap_or("")
        .replace('\\', "/")
        .to_ascii_lowercase();
    let file_lower = Path::new(filename)
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or(filename)
        .trim()
        .to_ascii_lowercase();

    if path_lower.contains("screenshot")
        || path_lower.contains("screen_shot")
        || path_lower.contains("screen shot")
        || path_lower.contains("screen_recording")
        || path_lower.contains("screenrecord")
        || path_lower.contains("screencast")
        || path_lower.starts_with("download/")
        || path_lower.contains("/download/")
        || path_lower.starts_with("downloads/")
        || path_lower.contains("/downloads/")
        || path_lower == "download"
        || path_lower == "downloads"
        || file_lower.starts_with("screenshot")
        || file_lower.starts_with("screen_shot")
        || file_lower.starts_with("screen shot")
        || file_lower.starts_with("screen_recording")
        || file_lower.starts_with("screen-recording")
        || file_lower.starts_with("screenrecord")
        || file_lower.starts_with("screencast")
        || file_lower.starts_with("capture_")
        || file_lower.starts_with("grim_")
        || file_lower.starts_with("hyprshot")
    {
        return PhotoSource::Screenshot;
    }

    // 4. Camera / phone path & filename conventions (handles stripped EXIF & B2 metadata-only index).
    if has_path_token(&path_lower, "fuji")
        || path_lower.contains("fujifilm")
        || path_lower.contains("fujix")
        || path_lower.contains("xapp")
        || is_fuji_stem(&file_lower)
    {
        return PhotoSource::Fuji;
    }
    if has_path_token(&path_lower, "canon")
        || path_lower.contains("100canon")
        || is_canon_video_stem(&file_lower)
    {
        return PhotoSource::Canon;
    }
    if path_lower.contains("dcim/camera")
        || path_lower.contains("dcim/opencamera")
        || path_lower.contains("movies/camera")
        || has_path_token(&path_lower, "phone")
        || file_lower.starts_with("pxl_")
        || file_lower.starts_with("mvimg_")
        || is_phone_dated_stem(&file_lower)
    {
        return PhotoSource::Phone;
    }

    // 5. Explicit non-generic hint (e.g. CLI `--source canon` or known B2 prefix).
    if let Some(h) = hint
        && h != PhotoSource::Other
    {
        return h;
    }

    PhotoSource::Other
}

fn has_path_token(path_lower: &str, token: &str) -> bool {
    path_lower
        .split(['/', '_', '-', ' '])
        .any(|seg| seg == token)
}

fn is_fuji_stem(stem_lower: &str) -> bool {
    if let Some(rest) = stem_lower
        .strip_prefix("dscf")
        .or_else(|| stem_lower.strip_prefix("_dsf"))
    {
        return rest.chars().next().is_some_and(|c| c.is_ascii_digit());
    }
    false
}

fn is_canon_video_stem(stem_lower: &str) -> bool {
    if let Some(rest) = stem_lower.strip_prefix("mvi_") {
        return rest.len() >= 4 && rest.chars().take(4).all(|c| c.is_ascii_digit());
    }
    false
}

fn is_phone_dated_stem(stem_lower: &str) -> bool {
    if let Some(rest) = stem_lower
        .strip_prefix("img_20")
        .or_else(|| stem_lower.strip_prefix("vid_20"))
    {
        return rest.len() >= 6 && rest.chars().take(6).all(|c| c.is_ascii_digit());
    }
    false
}

fn is_phone_camera_signature(make: &str, model: &str) -> bool {
    let cam = format!("{make} {model}");
    const PHONE_TOKENS: &[&str] = &[
        "motorola",
        "moto ",
        "razr",
        "apple",
        "iphone",
        "ipad",
        "google",
        "pixel",
        "samsung",
        "sm-",
        "oneplus",
        "xiaomi",
        "redmi",
        "poco",
        "nothing",
        "huawei",
        "honor",
        "oppo",
        "vivo",
        "realme",
        "fairphone",
        "xperia",
    ];
    PHONE_TOKENS.iter().any(|tok| cam.contains(tok))
}

fn is_dedicated_camera_signature(make: &str, model: &str) -> bool {
    let cam = format!("{make} {model}");
    if cam.contains("xperia") {
        return false;
    }
    const CAMERA_TOKENS: &[&str] = &[
        "sony",
        "nikon",
        "leica",
        "ricoh",
        "olympus",
        "om digital",
        "panasonic",
        "lumix",
        "hasselblad",
        "pentax",
        "sigma",
    ];
    CAMERA_TOKENS.iter().any(|tok| cam.contains(tok))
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

/// True if file extension is a supported video container.
pub fn is_supported_video_ext(ext: &str) -> bool {
    matches!(
        ext.trim_start_matches('.').to_ascii_lowercase().as_str(),
        "mp4" | "mov" | "m4v" | "webm" | "mkv" | "avi" | "3gp" | "mts"
    )
}

/// True if file extension is any supported photo, RAW, or video format.
pub fn is_supported_media_ext(ext: &str) -> bool {
    is_supported_photo_ext(ext) || is_supported_video_ext(ext)
}

/// Canonical `"photo"` or `"video"` kind string inferred from extension.
pub fn media_kind_for_ext(ext: &str) -> &'static str {
    if is_supported_video_ext(ext) {
        "video"
    } else {
        "photo"
    }
}

/// Canonical HTTP/Android MIME type for a photo or video extension.
pub fn media_mime_type(ext: &str) -> &'static str {
    match ext.trim_start_matches('.').to_ascii_lowercase().as_str() {
        "mp4" | "m4v" => "video/mp4",
        "mov" => "video/quicktime",
        "webm" => "video/webm",
        "mkv" => "video/x-matroska",
        "avi" => "video/x-msvideo",
        "3gp" => "video/3gpp",
        "mts" => "video/mp2t",
        "jpg" | "jpeg" => "image/jpeg",
        "png" => "image/png",
        "webp" => "image/webp",
        "gif" => "image/gif",
        "heic" => "image/heic",
        "heif" => "image/heif",
        "tif" | "tiff" => "image/tiff",
        _ => "application/octet-stream",
    }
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

    #[test]
    fn source_classifier_prefers_exif_and_separates_storage() {
        // Fuji photo stored on phone camera roll must classify as Fuji, not Phone
        assert_eq!(
            classify_photo_source(
                Some("FUJIFILM"),
                Some("X100VI"),
                Some("DCIM/Camera/DSCF4418.JPG"),
                "DSCF4418.JPG",
                "jpg",
                Some(PhotoSource::Phone),
            ),
            PhotoSource::Fuji
        );
        // Fuji photo without EXIF in Pictures/Fuji or DSCF filename still classifies as Fuji
        assert_eq!(
            classify_photo_source(
                None,
                None,
                Some("Pictures/FujiXApp/DSCF1234.JPG"),
                "DSCF1234.JPG",
                "jpg",
                Some(PhotoSource::Phone),
            ),
            PhotoSource::Fuji
        );
        // Canon photo in Google/iCloud B2 folder classifies as Canon
        assert_eq!(
            classify_photo_source(
                Some("Canon"),
                Some("Canon EOS R5"),
                Some("pictures/google/IMG_0012.JPG"),
                "IMG_0012.JPG",
                "jpg",
                Some(PhotoSource::Other),
            ),
            PhotoSource::Canon
        );
        // Screenshot on phone classifies as Screenshot, not Phone
        assert_eq!(
            classify_photo_source(
                None,
                None,
                Some("Pictures/Screenshots/Screenshot_20261130-120000.png"),
                "Screenshot_20261130-120000.png",
                "png",
                Some(PhotoSource::Phone),
            ),
            PhotoSource::Screenshot
        );
        // Genuine phone shot classifies as Phone
        assert_eq!(
            classify_photo_source(
                Some("motorola"),
                Some("motorola razr 60 ultra"),
                Some("DCIM/Camera/IMG_20261130_120000.jpg"),
                "IMG_20261130_120000.jpg",
                "jpg",
                None,
            ),
            PhotoSource::Phone
        );
        // Downloaded boarding pass / web image in Download/ classifies as Local (Screenshot)
        assert_eq!(
            classify_photo_source(
                None,
                None,
                Some("Download/transavia-boardingpass-Thomas-Marchand-TO7648-20261204.png"),
                "transavia-boardingpass-Thomas-Marchand-TO7648-20261204.png",
                "png",
                None,
            ),
            PhotoSource::Screenshot
        );
        // WhatsApp / web download without camera EXIF classifies as Other
        assert_eq!(
            classify_photo_source(
                None,
                None,
                Some("Pictures/WhatsApp/IMG-20261130-WA0001.jpg"),
                "IMG-20261130-WA0001.jpg",
                "jpg",
                None,
            ),
            PhotoSource::Other
        );
        // Legacy wire values map cleanly without breaking existing catalogs/APIs
        assert_eq!(PhotoSource::from_str_loose("icloud"), PhotoSource::Other);
        assert_eq!(PhotoSource::from_str_loose("google"), PhotoSource::Other);
        assert_eq!(PhotoSource::from_str_loose("local"), PhotoSource::Other);
        assert_eq!(PhotoSource::from_str_loose("screenshot"), PhotoSource::Screenshot);
    }
}
