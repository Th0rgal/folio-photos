use chrono::{DateTime, Datelike, NaiveDateTime, TimeZone, Utc};
use serde::{Deserialize, Serialize};
use serde_json::Value;

/// Parsed Fujifilm MakerNote Film Simulation & recipe settings (read-only, zero `fuji-bridge` dependency).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
pub struct FujiRecipe {
    pub film: String,
    pub dynamic_range: Option<String>,
    pub highlight_tone: Option<i32>,
    pub shadow_tone: Option<i32>,
    pub color: Option<i32>,
    pub sharpness: Option<i32>,
    pub grain_effect: Option<String>,
}

/// Core photographic metadata extracted from EXIF, Fujifilm MakerNotes, or sidecars.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, Default)]
pub struct ExifMetadata {
    pub orientation: u16,
    pub captured_at: Option<i64>,
    pub month_key: Option<String>,
    pub camera_make: Option<String>,
    pub camera_model: Option<String>,
    pub focal_length_mm: Option<f32>,
    pub aperture: Option<f32>,
    pub shutter: Option<String>,
    pub iso: Option<u32>,
    pub gps_lat: Option<f64>,
    pub gps_lon: Option<f64>,
    pub recipe: Option<FujiRecipe>,
}

/// Parsed Google Photos Takeout `.json` sidecar metadata.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, Default)]
pub struct TakeoutSidecar {
    pub title: Option<String>,
    pub description: Option<String>,
    pub captured_at: Option<i64>,
    pub gps_lat: Option<f64>,
    pub gps_lon: Option<f64>,
    pub favorited: bool,
    pub album: Option<String>,
}

/// Minimal info parsed from an Apple iCloud `.AAE` adjustment sidecar.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
pub struct AppleAaeInfo {
    pub has_adjustments: bool,
    pub format_identifier: Option<String>,
}

/// Core video container metadata extracted in pure Rust from ISO-BMFF (`mp4`/`mov`/`m4v`/`3gp`)
/// or probed via `ffprobe` when available for WebM/MKV/AVI.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, Default)]
pub struct VideoMetadata {
    pub width: u32,
    pub height: u32,
    pub duration_ms: u64,
    pub rotation_cw: u16,
    pub captured_at: Option<i64>,
    pub month_key: Option<String>,
    pub gps_lat: Option<f64>,
    pub gps_lon: Option<f64>,
    pub camera_make: Option<String>,
    pub camera_model: Option<String>,
}

/// True if `bytes` begins with a known video container header (MP4/MOV/M4V/3GP ISO-BMFF, WebM/MKV EBML, or AVI RIFF).
pub fn is_video_container_bytes(bytes: &[u8]) -> bool {
    if bytes.len() >= 12 && &bytes[4..8] == b"ftyp" {
        let brand = &bytes[8..12];
        // Exclude still-image ISO-BMFF brands (Canon CR3 `crx `, HEIC/HEIF/AVIF)
        return !matches!(
            brand,
            b"crx " | b"heic" | b"heix" | b"hevc" | b"hevx" | b"mif1" | b"msf1" | b"avif" | b"avis"
        );
    }
    if bytes.len() >= 4 && bytes[0..4] == [0x1A, 0x45, 0xDF, 0xA3] {
        return true; // Matroska / WebM EBML
    }
    if bytes.len() >= 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"AVI " {
        return true;
    }
    false
}

/// Extract embedded JPEG slice from a Fujifilm `.RAF` or camera RAW container, or return raw JPEG slice if already JPEG.
/// Never misclassifies standard non-JPEG raster formats (WebP, PNG, GIF) that may contain coincidental `FF D8 FF` bytes.
pub fn jpeg_slice(bytes: &[u8]) -> Option<&[u8]> {
    if bytes.len() >= 2 && bytes[0] == 0xFF && bytes[1] == 0xD8 {
        return Some(bytes);
    }
    // Standard raster & video containers should never be scanned for embedded RAW JPEGs
    if is_video_container_bytes(bytes) {
        return None;
    }
    if bytes.len() >= 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
        return None;
    }
    if bytes.len() >= 8 && &bytes[0..8] == b"\x89PNG\r\n\x1a\n" {
        return None;
    }
    if bytes.len() >= 6 && (&bytes[0..6] == b"GIF87a" || &bytes[0..6] == b"GIF89a") {
        return None;
    }
    // Fujifilm RAF header: magic "FUJIFILMCCD-RAW ", JPEG offset at 0x54 (BE u32), length at 0x58 (BE u32)
    if bytes.len() >= 0x5C && &bytes[0..16] == b"FUJIFILMCCD-RAW " {
        let off = u32::from_be_bytes(bytes[0x54..0x58].try_into().ok()?) as usize;
        let len = u32::from_be_bytes(bytes[0x58..0x5C].try_into().ok()?) as usize;
        if off.checked_add(len).is_some_and(|end| end <= bytes.len()) && len >= 4 {
            return Some(&bytes[off..off + len]);
        }
    }
    // Camera RAW containers only (Canon CR3 ISO-BMFF `ftyp`, TIFF-based CR2/DNG/ARW `II`/`MM`)
    let is_isobmff = bytes.len() >= 12 && &bytes[4..8] == b"ftyp";
    let is_tiff_raw = bytes.len() >= 4 && (&bytes[0..2] == b"II" || &bytes[0..2] == b"MM");
    if is_isobmff {
        // Canon CR3 files contain a tiny 160x120 THMB JPEG followed by a full-resolution PRVW/mdat JPEG.
        // Pick the largest valid embedded JPEG inside the first 4 MiB so previews are crisp.
        let limit = bytes.len().min(4 * 1024 * 1024);
        let mut best: Option<&[u8]> = None;
        let mut i = 12usize;
        while i + 4 < limit {
            if bytes[i] == 0xFF && bytes[i + 1] == 0xD8 && bytes[i + 2] == 0xFF {
                let mut j = i + 4;
                let mut found_end: Option<usize> = None;
                let search_end = bytes.len().min(i + 8 * 1024 * 1024);
                while j + 1 < search_end {
                    if bytes[j] == 0xFF && bytes[j + 1] == 0xD9 {
                        found_end = Some(j + 2);
                        break;
                    }
                    j += 1;
                }
                let candidate = match found_end {
                    Some(end) => &bytes[i..end],
                    None => &bytes[i..],
                };
                if best.is_none_or(|prev| candidate.len() > prev.len()) {
                    best = Some(candidate);
                }
                if let Some(end) = found_end {
                    i = end;
                    continue;
                } else {
                    break;
                }
            }
            i += 1;
        }
        if best.is_some() {
            return best;
        }
    }
    if is_tiff_raw {
        let limit = bytes.len().min(512 * 1024);
        for i in 2..limit.saturating_sub(4) {
            if bytes[i] == 0xFF && bytes[i + 1] == 0xD8 && bytes[i + 2] == 0xFF {
                return Some(&bytes[i..]);
            }
        }
    }
    None
}

/// Parse EXIF & Fujifilm MakerNote metadata from JPEG or RAW container bytes.
pub fn parse_exif(bytes: &[u8]) -> ExifMetadata {
    let mut meta = ExifMetadata {
        orientation: 1,
        ..Default::default()
    };
    let Some(jpeg) = jpeg_slice(bytes) else {
        return meta;
    };
    let Some(tiff) = find_exif_tiff_block(jpeg) else {
        return meta;
    };
    parse_tiff_block(tiff, &mut meta);
    if let Some(ts) = meta.captured_at {
        meta.month_key = Some(month_key_from_epoch(ts));
    }
    meta
}

pub fn month_key_from_epoch(epoch: i64) -> String {
    let dt = DateTime::<Utc>::from_timestamp(epoch, 0).unwrap_or_else(Utc::now);
    format!("{:04}-{:02}", dt.year(), dt.month())
}

/// Parse Google Photos Takeout JSON sidecar (`IMG_1234.JPG.json` or `IMG_1234.JPG.supplemental-metadata.json`).
pub fn parse_google_takeout_sidecar(json_str: &str, album_hint: Option<&str>) -> Option<TakeoutSidecar> {
    let v: Value = serde_json::from_str(json_str).ok()?;
    let captured_at = v
        .get("photoTakenTime")
        .or_else(|| v.get("videoTakenTime"))
        .or_else(|| v.get("creationTime"))
        .and_then(|o| o.get("timestamp"))
        .and_then(|t| t.as_str().and_then(|s| s.parse::<i64>().ok()).or_else(|| t.as_i64()));

    let geo = v.get("geoDataExif").or_else(|| v.get("geoData"));
    let lat = geo.and_then(|g| g.get("latitude")).and_then(Value::as_f64);
    let lon = geo.and_then(|g| g.get("longitude")).and_then(Value::as_f64);
    let (gps_lat, gps_lon) = match (lat, lon) {
        (Some(a), Some(b)) if a.abs() > 1e-6 || b.abs() > 1e-6 => (Some(a), Some(b)),
        _ => (None, None),
    };

    Some(TakeoutSidecar {
        title: v.get("title").and_then(Value::as_str).map(ToString::to_string),
        description: v
            .get("description")
            .and_then(Value::as_str)
            .filter(|s| !s.trim().is_empty())
            .map(ToString::to_string),
        captured_at,
        gps_lat,
        gps_lon,
        favorited: v.get("favorited").and_then(Value::as_bool).unwrap_or(false),
        album: album_hint.map(ToString::to_string),
    })
}

/// Parse lightweight metadata from an Apple `.AAE` plist sidecar produced by iCloud Photos.
pub fn parse_apple_aae_sidecar(xml: &str) -> AppleAaeInfo {
    let has_adjustments = xml.contains("adjustmentData") || xml.contains("adjustmentFormatIdentifier");
    let format_identifier = extract_plist_string_value(xml, "adjustmentFormatIdentifier");
    AppleAaeInfo {
        has_adjustments,
        format_identifier,
    }
}

fn extract_plist_string_value(xml: &str, key: &str) -> Option<String> {
    let needle = format!("<key>{key}</key>");
    let start = xml.find(&needle)? + needle.len();
    let rest = &xml[start..];
    let s_open = rest.find("<string>")? + "<string>".len();
    let s_close = rest[s_open..].find("</string>")?;
    Some(rest[s_open..s_open + s_close].trim().to_string())
}

fn find_exif_tiff_block(jpeg: &[u8]) -> Option<&[u8]> {
    if jpeg.len() < 4 || jpeg[0] != 0xFF || jpeg[1] != 0xD8 {
        return None;
    }
    let mut pos = 2usize;
    while pos + 4 <= jpeg.len() {
        if jpeg[pos] != 0xFF {
            break;
        }
        while pos < jpeg.len() && jpeg[pos] == 0xFF {
            pos += 1;
        }
        if pos >= jpeg.len() {
            break;
        }
        let marker = jpeg[pos];
        pos += 1;
        if marker == 0xDA || marker == 0xD9 {
            break;
        }
        if pos + 2 > jpeg.len() {
            break;
        }
        let seg_len = u16::from_be_bytes([jpeg[pos], jpeg[pos + 1]]) as usize;
        if seg_len < 2 || pos + seg_len > jpeg.len() {
            break;
        }
        let payload = &jpeg[pos + 2..pos + seg_len];
        if marker == 0xE1 && payload.len() >= 14 && &payload[0..6] == b"Exif\0\0" {
            return Some(&payload[6..]);
        }
        pos += seg_len;
    }
    None
}

#[derive(Clone, Copy)]
struct Endian(bool); // true = little-endian

impl Endian {
    fn u16(self, b: &[u8], off: usize) -> Option<u16> {
        let s: [u8; 2] = b.get(off..off + 2)?.try_into().ok()?;
        Some(if self.0 {
            u16::from_le_bytes(s)
        } else {
            u16::from_be_bytes(s)
        })
    }
    fn u32(self, b: &[u8], off: usize) -> Option<u32> {
        let s: [u8; 4] = b.get(off..off + 4)?.try_into().ok()?;
        Some(if self.0 {
            u32::from_le_bytes(s)
        } else {
            u32::from_be_bytes(s)
        })
    }
    fn rational(self, b: &[u8], off: usize) -> Option<(u32, u32)> {
        Some((self.u32(b, off)?, self.u32(b, off + 4)?))
    }
}

fn parse_tiff_block(tiff: &[u8], meta: &mut ExifMetadata) {
    if tiff.len() < 8 {
        return;
    }
    let endian = match &tiff[0..2] {
        b"II" => Endian(true),
        b"MM" => Endian(false),
        _ => return,
    };
    let Some(ifd0_off) = endian.u32(tiff, 4).map(|v| v as usize) else {
        return;
    };
    let mut exif_ifd_off: Option<usize> = None;
    let mut gps_ifd_off: Option<usize> = None;

    for_each_ifd_entry(tiff, ifd0_off, endian, |tag, ty, count, val_off| match tag {
        0x010F => meta.camera_make = read_ascii(tiff, ty, count, val_off, endian),
        0x0110 => meta.camera_model = read_ascii(tiff, ty, count, val_off, endian),
        0x0112 => {
            if let Some(o) = read_u16_val(tiff, ty, val_off, endian)
                && (1..=8).contains(&o)
            {
                meta.orientation = o;
            }
        }
        0x0132 => {
            if meta.captured_at.is_none()
                && let Some(s) = read_ascii(tiff, ty, count, val_off, endian)
            {
                meta.captured_at = parse_exif_datetime(&s);
            }
        }
        0x8769 => exif_ifd_off = endian.u32(tiff, val_off).map(|v| v as usize),
        0x8825 => gps_ifd_off = endian.u32(tiff, val_off).map(|v| v as usize),
        _ => {}
    });

    if let Some(exif_off) = exif_ifd_off {
        for_each_ifd_entry(tiff, exif_off, endian, |tag, ty, count, val_off| match tag {
            0x9003 | 0x9004 => {
                if let Some(s) = read_ascii(tiff, ty, count, val_off, endian)
                    && let Some(ts) = parse_exif_datetime(&s)
                {
                    if tag == 0x9003 || meta.captured_at.is_none() {
                        meta.captured_at = Some(ts);
                    }
                }
            }
            0x829A => {
                if let Some(off) = endian.u32(tiff, val_off).map(|v| v as usize)
                    && let Some((num, den)) = endian.rational(tiff, off)
                    && den > 0
                {
                    meta.shutter = Some(format_shutter(num, den));
                }
            }
            0x829D => {
                if let Some(off) = endian.u32(tiff, val_off).map(|v| v as usize)
                    && let Some((num, den)) = endian.rational(tiff, off)
                    && den > 0
                {
                    meta.aperture = Some(num as f32 / den as f32);
                }
            }
            0x8827 => {
                if let Some(iso) = read_u16_val(tiff, ty, val_off, endian) {
                    meta.iso = Some(iso as u32);
                }
            }
            0x920A => {
                if let Some(off) = endian.u32(tiff, val_off).map(|v| v as usize)
                    && let Some((num, den)) = endian.rational(tiff, off)
                    && den > 0
                {
                    meta.focal_length_mm = Some(num as f32 / den as f32);
                }
            }
            0x927C => {
                // MakerNote
                if let Some(off) = endian.u32(tiff, val_off).map(|v| v as usize) {
                    let len = count as usize;
                    if let Some(mn) = tiff.get(off..off.saturating_add(len).min(tiff.len()))
                        && let Some(recipe) = parse_fuji_makernote(mn)
                    {
                        meta.recipe = Some(recipe);
                    }
                }
            }
            _ => {}
        });
    }

    if let Some(gps_off) = gps_ifd_off {
        let (mut lat_ref, mut lon_ref) = (None, None);
        let (mut lat_val, mut lon_val) = (None, None);
        for_each_ifd_entry(tiff, gps_off, endian, |tag, ty, count, val_off| match tag {
            1 => lat_ref = read_ascii(tiff, ty, count, val_off, endian),
            2 => lat_val = read_gps_dms(tiff, val_off, endian),
            3 => lon_ref = read_ascii(tiff, ty, count, val_off, endian),
            4 => lon_val = read_gps_dms(tiff, val_off, endian),
            _ => {}
        });
        if let Some(mut lat) = lat_val {
            if lat_ref.as_deref() == Some("S") {
                lat = -lat;
            }
            meta.gps_lat = Some(lat);
        }
        if let Some(mut lon) = lon_val {
            if lon_ref.as_deref() == Some("W") {
                lon = -lon;
            }
            meta.gps_lon = Some(lon);
        }
    }
}

fn parse_fuji_makernote(mn: &[u8]) -> Option<FujiRecipe> {
    if mn.len() < 16 || !mn.starts_with(b"FUJIFILM") {
        return None;
    }
    let endian = Endian(true); // Fujifilm MakerNote IFD is always little-endian
    let ifd_off = endian.u32(mn, 8)? as usize;
    let mut film: Option<String> = None;
    let mut dynamic_range: Option<String> = None;
    let mut highlight_tone = None;
    let mut shadow_tone = None;
    let mut color = None;
    let mut sharpness = None;
    let mut grain_effect = None;

    for_each_ifd_entry(mn, ifd_off, endian, |tag, ty, _count, val_off| {
        let Some(v) = read_u16_val(mn, ty, val_off, endian) else {
            return;
        };
        match tag {
            0x1401 => {
                film = Some(
                    match v {
                        0x0000 => "Provia / Standard",
                        0x0100 => "Studio Portrait",
                        0x0110 => "Studio Portrait Enhanced",
                        0x0120 => "Astia / Soft",
                        0x0130 => "Studio Portrait Sharpness",
                        0x0200 => "Velvia / Vivid",
                        0x0400 => "Velvia",
                        0x0500 => "Pro Neg. Std",
                        0x0501 => "Pro Neg. Hi",
                        0x0600 => "Classic Chrome",
                        0x0700 => "Eterna / Cinema",
                        0x0800 => "Classic Neg.",
                        0x0900 => "Eterna Bleach Bypass",
                        0x0A00 => "Nostalgic Neg.",
                        0x0B00 => "Reala Ace",
                        _ => "Fujifilm",
                    }
                    .to_string(),
                );
            }
            0x1003 => {
                color = Some(v as i32);
                if film.is_none() && v == 0x0300 {
                    film = Some("Monochrome".to_string());
                } else if v == 0x0301 {
                    film = Some("Acros".to_string());
                }
            }
            0x1402 => {
                dynamic_range = Some(match v {
                    100 => "DR100".to_string(),
                    200 => "DR200".to_string(),
                    400 => "DR400".to_string(),
                    other => format!("DR{other}"),
                });
            }
            0x1041 => shadow_tone = Some(fuji_tone_steps(v)),
            0x1040 => highlight_tone = Some(fuji_tone_steps(v)),
            0x1001 => sharpness = Some(v as i32),
            0x1047 => {
                grain_effect = Some(
                    match v {
                        0 => "Off",
                        32 => "Weak",
                        64 => "Strong",
                        _ => "Custom",
                    }
                    .to_string(),
                );
            }
            _ => {}
        }
    });

    film.map(|film| FujiRecipe {
        film,
        dynamic_range,
        highlight_tone,
        shadow_tone,
        color,
        sharpness,
        grain_effect,
    })
}

fn fuji_tone_steps(raw: u16) -> i32 {
    // Fujifilm encodes tone as signed 16-bit divided by -16
    let signed = raw as i16 as i32;
    -(signed / 16)
}

fn for_each_ifd_entry(
    buf: &[u8],
    ifd_off: usize,
    endian: Endian,
    mut f: impl FnMut(u16, u16, u32, usize),
) {
    let Some(num_entries) = endian.u16(buf, ifd_off) else {
        return;
    };
    for i in 0..num_entries as usize {
        let entry_off = ifd_off + 2 + i * 12;
        if entry_off + 12 > buf.len() {
            break;
        }
        let Some(tag) = endian.u16(buf, entry_off) else {
            continue;
        };
        let Some(ty) = endian.u16(buf, entry_off + 2) else {
            continue;
        };
        let Some(count) = endian.u32(buf, entry_off + 4) else {
            continue;
        };
        f(tag, ty, count, entry_off + 8);
    }
}

fn read_u16_val(buf: &[u8], ty: u16, val_off: usize, endian: Endian) -> Option<u16> {
    match ty {
        3 => endian.u16(buf, val_off),
        4 | 9 => endian.u32(buf, val_off).map(|v| v as u16),
        _ => None,
    }
}

fn read_ascii(buf: &[u8], ty: u16, count: u32, val_off: usize, endian: Endian) -> Option<String> {
    if ty != 2 || count == 0 {
        return None;
    }
    let slice = if count <= 4 {
        buf.get(val_off..val_off + count as usize)?
    } else {
        let off = endian.u32(buf, val_off)? as usize;
        buf.get(off..off.saturating_add(count as usize).min(buf.len()))?
    };
    let s = String::from_utf8_lossy(slice)
        .trim_end_matches('\0')
        .trim()
        .to_string();
    (!s.is_empty()).then_some(s)
}

fn read_gps_dms(buf: &[u8], val_off: usize, endian: Endian) -> Option<f64> {
    let off = endian.u32(buf, val_off)? as usize;
    let (d_n, d_d) = endian.rational(buf, off)?;
    let (m_n, m_d) = endian.rational(buf, off + 8)?;
    let (s_n, s_d) = endian.rational(buf, off + 16)?;
    if d_d == 0 || m_d == 0 || s_d == 0 {
        return None;
    }
    Some(
        d_n as f64 / d_d as f64
            + (m_n as f64 / m_d as f64) / 60.0
            + (s_n as f64 / s_d as f64) / 3600.0,
    )
}

fn parse_exif_datetime(s: &str) -> Option<i64> {
    NaiveDateTime::parse_from_str(s.trim(), "%Y:%m:%d %H:%M:%S")
        .ok()
        .map(|ndt| Utc.from_utc_datetime(&ndt).timestamp())
}

fn format_shutter(num: u32, den: u32) -> String {
    if num == 0 {
        return "0s".to_string();
    }
    if num < den {
        let recip = ((den as f64) / (num as f64)).round() as u32;
        format!("1/{recip}s")
    } else {
        let secs = num as f64 / den as f64;
        if (secs - secs.round()).abs() < 0.05 {
            format!("{}s", secs.round() as u32)
        } else {
            format!("{secs:.1}s")
        }
    }
}

// ============================================================================
// Pure-Rust ISO-BMFF (`mp4` / `mov` / `m4v` / `3gp`) Video Metadata Parser
// ============================================================================

const QT_EPOCH_OFFSET_SECS: u64 = 2_082_844_800; // 1904-01-01 -> 1970-01-01

/// Parse video dimensions, duration, display rotation, creation timestamp, and ISO-6709 GPS
/// from an in-memory ISO-BMFF (`mp4`/`mov`/`m4v`/`3gp`) buffer in pure Rust (`0` external deps).
pub fn parse_video_metadata(bytes: &[u8]) -> VideoMetadata {
    let mut meta = VideoMetadata::default();
    parse_bmff_boxes(bytes, 0, &mut meta);
    if let Some(ts) = meta.captured_at {
        meta.month_key = Some(month_key_from_epoch(ts));
    }
    meta
}

/// Fast streaming video metadata probe from a file on disk:
/// - Reads only the first `1 MiB` and (for files `> 1 MiB` whose `moov` atom sits after `mdat`)
///   the trailing `2 MiB` so multi-hundred-MB 4K videos never load completely into RAM.
/// - Falls back to `ffprobe` CLI when available for non-BMFF containers (WebM, MKV, AVI).
pub fn parse_video_metadata_from_file(path: &std::path::Path) -> VideoMetadata {
    use std::io::{Read, Seek, SeekFrom};

    let mut meta = VideoMetadata::default();
    if let Ok(mut f) = std::fs::File::open(path)
        && let Ok(file_md) = f.metadata()
    {
        let total_len = file_md.len();
        let head_cap = (total_len.min(1024 * 1024)) as usize;
        let mut head = vec![0u8; head_cap];
        if let Ok(n) = f.read(&mut head) {
            head.truncate(n);
            meta = parse_video_metadata(&head);
        }
        // Camera & phone recordings frequently write `[ftyp][mdat ...][moov]` at the tail of the file.
        if (meta.duration_ms == 0 || meta.width == 0) && total_len > (head_cap as u64) {
            let tail_cap = total_len.min(2 * 1024 * 1024);
            if f.seek(SeekFrom::End(-(tail_cap as i64))).is_ok() {
                let mut tail = vec![0u8; tail_cap as usize];
                if let Ok(n) = f.read(&mut tail) {
                    tail.truncate(n);
                    scan_for_moov_in_tail(&tail, &mut meta);
                }
            }
        }
    }
    if (meta.duration_ms == 0 || meta.width == 0)
        && let Some(probed) = probe_video_via_ffprobe(path)
    {
        if meta.width == 0 || meta.height == 0 {
            meta.width = probed.width;
            meta.height = probed.height;
        }
        if meta.duration_ms == 0 {
            meta.duration_ms = probed.duration_ms;
        }
        if meta.captured_at.is_none() {
            meta.captured_at = probed.captured_at;
        }
    }
    if let Some(ts) = meta.captured_at {
        meta.month_key = Some(month_key_from_epoch(ts));
    }
    meta
}

fn scan_for_moov_in_tail(tail: &[u8], meta: &mut VideoMetadata) {
    // Locate a valid `[size:u32][b"moov"]` header inside the trailing slice.
    let mut i = 0usize;
    while i + 8 <= tail.len() {
        if &tail[i + 4..i + 8] == b"moov" {
            let sz = u32::from_be_bytes([tail[i], tail[i + 1], tail[i + 2], tail[i + 3]]) as usize;
            if sz >= 16 && i + sz <= tail.len() {
                parse_bmff_boxes(&tail[i + 8..i + sz], 1, meta);
                return;
            }
        }
        i += 1;
    }
}

fn parse_bmff_boxes(buf: &[u8], depth: u8, meta: &mut VideoMetadata) {
    if depth > 7 {
        return;
    }
    let mut pos = 0usize;
    while pos + 8 <= buf.len() {
        let raw_size = u32::from_be_bytes([buf[pos], buf[pos + 1], buf[pos + 2], buf[pos + 3]]) as u64;
        let box_type: [u8; 4] = [buf[pos + 4], buf[pos + 5], buf[pos + 6], buf[pos + 7]];
        let (hdr_len, box_size): (usize, usize) = if raw_size == 1 {
            if pos + 16 > buf.len() {
                break;
            }
            let ext = u64::from_be_bytes(buf[pos + 8..pos + 16].try_into().unwrap_or([0; 8]));
            if ext < 16 {
                break;
            }
            (16, (ext as usize).min(buf.len() - pos))
        } else if raw_size == 0 {
            (8, buf.len() - pos)
        } else if raw_size < 8 {
            break;
        } else {
            (8, (raw_size as usize).min(buf.len() - pos))
        };
        if box_size < hdr_len || pos + box_size > buf.len() {
            break;
        }
        let payload = &buf[pos + hdr_len..pos + box_size];
        match &box_type {
            b"moov" | b"trak" | b"mdia" | b"udta" | b"ilst" => {
                parse_bmff_boxes(payload, depth + 1, meta);
            }
            b"meta" => {
                // QuickTime `meta` may be direct container or FullBox (`4`-byte version+flags prefix).
                if payload.len() >= 12 && matches!(&payload[4..8], b"hdlr" | b"keys" | b"ilst") {
                    parse_bmff_boxes(payload, depth + 1, meta);
                } else if payload.len() > 4 {
                    parse_bmff_boxes(&payload[4..], depth + 1, meta);
                }
            }
            b"mvhd" => parse_mvhd_box(payload, meta),
            b"tkhd" => parse_tkhd_box(payload, meta),
            [0xA9, b'x', b'y', b'z'] => parse_xyz_gps_box(payload, meta),
            [0xA9, b'm', b'a', b'k'] => {
                if let Some(s) = extract_qt_text_atom(payload) {
                    meta.camera_make = Some(s);
                }
            }
            [0xA9, b'm', b'o', b'd'] => {
                if let Some(s) = extract_qt_text_atom(payload) {
                    meta.camera_model = Some(s);
                }
            }
            _ => {}
        }
        pos += box_size;
    }
}

fn parse_mvhd_box(p: &[u8], meta: &mut VideoMetadata) {
    if p.len() < 20 {
        return;
    }
    let version = p[0];
    let (creation, timescale, duration): (u64, u32, u64) = if version == 1 {
        if p.len() < 32 {
            return;
        }
        let c = u64::from_be_bytes(p[4..12].try_into().unwrap_or([0; 8]));
        let ts = u32::from_be_bytes(p[20..24].try_into().unwrap_or([0; 4]));
        let d = u64::from_be_bytes(p[24..32].try_into().unwrap_or([0; 8]));
        (c, ts, d)
    } else {
        let c = u32::from_be_bytes(p[4..8].try_into().unwrap_or([0; 4])) as u64;
        let ts = u32::from_be_bytes(p[12..16].try_into().unwrap_or([0; 4]));
        let d = u32::from_be_bytes(p[16..20].try_into().unwrap_or([0; 4])) as u64;
        (c, ts, d)
    };
    if timescale > 0 && duration > 0 && duration != u32::MAX as u64 && duration != u64::MAX {
        meta.duration_ms = duration.saturating_mul(1000) / (timescale as u64);
    }
    if creation >= QT_EPOCH_OFFSET_SECS {
        let unix_ts = (creation - QT_EPOCH_OFFSET_SECS) as i64;
        // Sanity window: 2000-01-01 .. 2100-01-01
        if (946_684_800..=4_102_444_800).contains(&unix_ts) {
            meta.captured_at = Some(unix_ts);
        }
    }
}

fn parse_tkhd_box(p: &[u8], meta: &mut VideoMetadata) {
    let version = *p.first().unwrap_or(&0);
    // Matrix starts at offset 40 (v0) or 52 (v1); 9 * 4 = 36 bytes, followed by width (u32 16.16) & height (u32 16.16).
    let matrix_off = if version == 1 { 52usize } else { 40usize };
    if p.len() < matrix_off + 44 {
        return;
    }
    let w_fp = u32::from_be_bytes(p[matrix_off + 36..matrix_off + 40].try_into().unwrap_or([0; 4]));
    let h_fp = u32::from_be_bytes(p[matrix_off + 40..matrix_off + 44].try_into().unwrap_or([0; 4]));
    let raw_w = w_fp >> 16;
    let raw_h = h_fp >> 16;
    if raw_w == 0 || raw_h == 0 {
        return; // Audio or metadata track
    }
    let a = i32::from_be_bytes(p[matrix_off..matrix_off + 4].try_into().unwrap_or([0; 4]));
    let b = i32::from_be_bytes(p[matrix_off + 4..matrix_off + 8].try_into().unwrap_or([0; 4]));
    let c = i32::from_be_bytes(p[matrix_off + 12..matrix_off + 16].try_into().unwrap_or([0; 4]));
    let d = i32::from_be_bytes(p[matrix_off + 16..matrix_off + 20].try_into().unwrap_or([0; 4]));

    let rot: u16 = if a.abs() < 1024 && b > 0 && c < 0 && d.abs() < 1024 {
        90
    } else if a < 0 && b.abs() < 1024 && c.abs() < 1024 && d < 0 {
        180
    } else if a.abs() < 1024 && b < 0 && c > 0 && d.abs() < 1024 {
        270
    } else {
        0
    };
    let (disp_w, disp_h) = if rot == 90 || rot == 270 {
        (raw_h, raw_w)
    } else {
        (raw_w, raw_h)
    };
    if (disp_w as u64) * (disp_h as u64) > (meta.width as u64) * (meta.height as u64) {
        meta.width = disp_w;
        meta.height = disp_h;
        meta.rotation_cw = rot;
    }
}

fn extract_qt_text_atom(p: &[u8]) -> Option<String> {
    if p.len() >= 16 && &p[4..8] == b"data" {
        let s = std::str::from_utf8(&p[16..]).ok()?.trim_matches('\0').trim();
        if !s.is_empty() {
            return Some(s.to_string());
        }
    }
    if p.len() >= 4 {
        let str_len = u16::from_be_bytes([p[0], p[1]]) as usize;
        if 4 + str_len <= p.len()
            && let Ok(s) = std::str::from_utf8(&p[4..4 + str_len])
        {
            let trimmed = s.trim_matches('\0').trim();
            if !trimmed.is_empty() {
                return Some(trimmed.to_string());
            }
        }
    }
    None
}

fn parse_xyz_gps_box(p: &[u8], meta: &mut VideoMetadata) {
    let Some(raw) = extract_qt_text_atom(p) else {
        return;
    };
    if let Some((lat, lon)) = parse_iso6709_coords(&raw) {
        meta.gps_lat = Some(lat);
        meta.gps_lon = Some(lon);
    }
}

/// Parse ISO-6709 GPS string such as `"+35.0116+135.7681/"` or `"+38.7139-009.1394+042.0/"`.
pub fn parse_iso6709_coords(s: &str) -> Option<(f64, f64)> {
    let clean = s.trim().trim_end_matches('/');
    let bytes = clean.as_bytes();
    if bytes.len() < 6 || (bytes[0] != b'+' && bytes[0] != b'-') {
        return None;
    }
    let mut sign_positions = Vec::new();
    for (idx, &ch) in bytes.iter().enumerate() {
        if ch == b'+' || ch == b'-' {
            sign_positions.push(idx);
        }
    }
    if sign_positions.len() < 2 {
        return None;
    }
    let lat_end = sign_positions[1];
    let lon_end = sign_positions.get(2).copied().unwrap_or(clean.len());
    let lat: f64 = clean.get(0..lat_end)?.parse().ok()?;
    let lon: f64 = clean.get(lat_end..lon_end)?.parse().ok()?;
    if (-90.0..=90.0).contains(&lat) && (-180.0..=180.0).contains(&lon) && (lat.abs() > 1e-6 || lon.abs() > 1e-6) {
        Some((lat, lon))
    } else {
        None
    }
}

fn probe_video_via_ffprobe(path: &std::path::Path) -> Option<VideoMetadata> {
    let out = std::process::Command::new("ffprobe")
        .args([
            "-v",
            "quiet",
            "-print_format",
            "json",
            "-show_format",
            "-show_streams",
        ])
        .arg(path)
        .output()
        .ok()?;
    if !out.status.success() {
        return None;
    }
    let v: Value = serde_json::from_slice(&out.stdout).ok()?;
    let mut meta = VideoMetadata::default();
    if let Some(dur_s) = v
        .get("format")
        .and_then(|f| f.get("duration"))
        .and_then(|d| d.as_str())
        .and_then(|s| s.parse::<f64>().ok())
        && dur_s > 0.0
    {
        meta.duration_ms = (dur_s * 1000.0).round() as u64;
    }
    if let Some(streams) = v.get("streams").and_then(|s| s.as_array()) {
        for st in streams {
            if st.get("codec_type").and_then(|c| c.as_str()) == Some("video") {
                let w = st.get("width").and_then(|x| x.as_u64()).unwrap_or(0) as u32;
                let h = st.get("height").and_then(|x| x.as_u64()).unwrap_or(0) as u32;
                if w > 0 && h > 0 {
                    meta.width = w;
                    meta.height = h;
                    break;
                }
            }
        }
    }
    Some(meta)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn jpeg_slice_ignores_webp_with_coincidental_soi() {
        let mut fake_webp = b"RIFF\x20\x00\x00\x00WEBPVP8L".to_vec();
        fake_webp.extend_from_slice(&[0x00, 0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]);
        assert!(jpeg_slice(&fake_webp).is_none());
    }

    #[test]
    fn parse_takeout_json_sidecar() {
        let json = r#"{
            "title": "IMG_20261101.JPG",
            "description": "Montmartre sunset",
            "photoTakenTime": { "timestamp": "1762016400" },
            "geoData": { "latitude": 48.8867, "longitude": 2.3431 },
            "favorited": true
        }"#;
        let sc = parse_google_takeout_sidecar(json, Some("Paris 2026")).unwrap();
        assert_eq!(sc.captured_at, Some(1_762_016_400));
        assert!(sc.favorited);
        assert_eq!(sc.album.as_deref(), Some("Paris 2026"));
        assert!((sc.gps_lat.unwrap() - 48.8867).abs() < 1e-4);
    }

    #[test]
    fn parse_apple_aae_plist() {
        let xml = r#"<plist><dict><key>adjustmentFormatIdentifier</key><string>com.apple.photo</string><key>adjustmentData</key><data>AA==</data></dict></plist>"#;
        let info = parse_apple_aae_sidecar(xml);
        assert!(info.has_adjustments);
        assert_eq!(info.format_identifier.as_deref(), Some("com.apple.photo"));
    }

    #[test]
    fn parse_fuji_makernote_classic_neg() {
        // Minimal Fujifilm MakerNote IFD with 2 entries: FilmMode=0x0800 (Classic Neg.), DR=400
        let mut mn = Vec::new();
        mn.extend_from_slice(b"FUJIFILM");
        mn.extend_from_slice(&12u32.to_le_bytes()); // IFD offset = 12
        mn.extend_from_slice(&2u16.to_le_bytes()); // 2 entries
        // Entry 1: tag 0x1401, type 3 (SHORT), count 1, value 0x0800
        mn.extend_from_slice(&0x1401u16.to_le_bytes());
        mn.extend_from_slice(&3u16.to_le_bytes());
        mn.extend_from_slice(&1u32.to_le_bytes());
        mn.extend_from_slice(&0x0800u16.to_le_bytes());
        mn.extend_from_slice(&0u16.to_le_bytes());
        // Entry 2: tag 0x1402, type 3 (SHORT), count 1, value 400
        mn.extend_from_slice(&0x1402u16.to_le_bytes());
        mn.extend_from_slice(&3u16.to_le_bytes());
        mn.extend_from_slice(&1u32.to_le_bytes());
        mn.extend_from_slice(&400u16.to_le_bytes());
        mn.extend_from_slice(&0u16.to_le_bytes());

        let recipe = parse_fuji_makernote(&mn).unwrap();
        assert_eq!(recipe.film, "Classic Neg.");
        assert_eq!(recipe.dynamic_range.as_deref(), Some("DR400"));
    }

    #[test]
    fn parses_isobmff_mp4_duration_rotated_dims_and_gps() {
        fn bmff_box(tag: &[u8; 4], payload: &[u8]) -> Vec<u8> {
            let mut out = Vec::with_capacity(8 + payload.len());
            out.extend_from_slice(&((8 + payload.len()) as u32).to_be_bytes());
            out.extend_from_slice(tag);
            out.extend_from_slice(payload);
            out
        }

        // ftyp mp42
        let mut ftyp_p = Vec::new();
        ftyp_p.extend_from_slice(b"mp42");
        ftyp_p.extend_from_slice(&0u32.to_be_bytes());
        let mut mp4 = bmff_box(b"ftyp", &ftyp_p);

        // mvhd v0: creation = 1_764_300_000 + QT_EPOCH_OFFSET_SECS, timescale = 1000, duration = 14_500ms
        let mut mvhd_p = vec![0u8; 100];
        let qt_ts = (1_764_300_000u64 + QT_EPOCH_OFFSET_SECS) as u32;
        mvhd_p[4..8].copy_from_slice(&qt_ts.to_be_bytes());
        mvhd_p[12..16].copy_from_slice(&1000u32.to_be_bytes());
        mvhd_p[16..20].copy_from_slice(&14_500u32.to_be_bytes());
        let mvhd = bmff_box(b"mvhd", &mvhd_p);

        // tkhd v0: 1920x1080 rotated 90° CW (portrait phone video -> 1080x1920!)
        let mut tkhd_p = vec![0u8; 84];
        // 90° CW matrix: a=0, b=0x00010000, c=-0x00010000, d=0
        tkhd_p[40..44].copy_from_slice(&0i32.to_be_bytes());
        tkhd_p[44..48].copy_from_slice(&0x0001_0000i32.to_be_bytes());
        tkhd_p[52..56].copy_from_slice(&(-0x0001_0000i32).to_be_bytes());
        tkhd_p[56..60].copy_from_slice(&0i32.to_be_bytes());
        tkhd_p[76..80].copy_from_slice(&(1920u32 << 16).to_be_bytes());
        tkhd_p[80..84].copy_from_slice(&(1080u32 << 16).to_be_bytes());
        let trak = bmff_box(b"trak", &bmff_box(b"tkhd", &tkhd_p));

        // udta -> ©xyz GPS
        let gps_str = b"+35.0116+135.7681/";
        let mut xyz_p = Vec::new();
        xyz_p.extend_from_slice(&(gps_str.len() as u16).to_be_bytes());
        xyz_p.extend_from_slice(&[0x15, 0xC7]);
        xyz_p.extend_from_slice(gps_str);
        let udta = bmff_box(b"udta", &bmff_box(&[0xA9, b'x', b'y', b'z'], &xyz_p));

        let mut moov_p = Vec::new();
        moov_p.extend_from_slice(&mvhd);
        moov_p.extend_from_slice(&trak);
        moov_p.extend_from_slice(&udta);
        mp4.extend_from_slice(&bmff_box(b"moov", &moov_p));
        // Embed coincidental JPEG SOI inside mdat to verify jpeg_slice ignores MP4 containers!
        mp4.extend_from_slice(&bmff_box(b"mdat", &[0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0xFF, 0xD9]));

        assert!(is_video_container_bytes(&mp4));
        assert!(jpeg_slice(&mp4).is_none());
        let vm = parse_video_metadata(&mp4);
        assert_eq!((vm.width, vm.height), (1080, 1920));
        assert_eq!(vm.rotation_cw, 90);
        assert_eq!(vm.duration_ms, 14_500);
        assert_eq!(vm.captured_at, Some(1_764_300_000));
        assert_eq!(vm.month_key.as_deref(), Some("2025-11"));
        assert!((vm.gps_lat.unwrap() - 35.0116).abs() < 1e-4);
        assert!((vm.gps_lon.unwrap() - 135.7681).abs() < 1e-4);
    }
}
