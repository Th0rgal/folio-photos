use std::ffi::{CString, c_int, c_uchar, c_ulong, c_void};
use std::io::Cursor;
use std::sync::LazyLock;

use image::codecs::jpeg::JpegEncoder;
use image::imageops::FilterType;
use image::{DynamicImage, GenericImageView, ImageFormat, RgbaImage};
use thiserror::Error;

use crate::crdt::{CropRect, EditRecipe};
use crate::exif::{jpeg_slice, parse_exif};

#[derive(Debug, Error)]
pub enum MediaError {
    #[error("no decodable image bytes found")]
    UnsupportedFormat,
    #[error("image decode error: {0}")]
    Decode(String),
    #[error("image encode error: {0}")]
    Encode(String),
}

/// Decoded RGBA8 frame ready for zero-copy upload into LeanUI Vulkan or Android Bitmap.
#[derive(Debug, Clone)]
pub struct RgbaFrame {
    pub width: u32,
    pub height: u32,
    pub rgba: Vec<u8>,
}

/// Three-tier derivatives generated for fast browsing & offline Favorites Vault.
#[derive(Debug, Clone)]
pub struct Derivatives {
    pub orig_width: u32,
    pub orig_height: u32,
    /// Tier-0 (`320px` long edge, WebP) — ~12-18 KB, 100% synced locally on every device.
    pub tier0_webp: Vec<u8>,
    /// Tier-1 (`2048px` long edge, JPEG q88) — ~200-350 KB, pinned locally for every Favorite.
    pub tier1_jpeg: Vec<u8>,
}

// ============================================================================
// Dynamic `libturbojpeg` loader (`dlopen`) — zero link-time breakage on any host
// ============================================================================

const TJPF_RGBA: c_int = 7;
const TJSAMP_420: c_int = 2;
const TJFLAG_FASTUPSAMPLE: c_int = 256;
const TJFLAG_FASTDCT: c_int = 2048;

const TJXOP_NONE: c_int = 0;
const TJXOP_ROT90: c_int = 5;
const TJXOP_ROT180: c_int = 6;
const TJXOP_ROT270: c_int = 7;
const TJXOPT_TRIM: c_int = 2;
const TJXOPT_CROP: c_int = 4;

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct TjRegion {
    x: c_int,
    y: c_int,
    w: c_int,
    h: c_int,
}

#[repr(C)]
struct TjTransform {
    r: TjRegion,
    op: c_int,
    options: c_int,
    data: *mut c_void,
    custom_filter: *mut c_void,
}

type TjInit = unsafe extern "C" fn() -> *mut c_void;
type TjDestroy = unsafe extern "C" fn(*mut c_void) -> c_int;
type TjFree = unsafe extern "C" fn(*mut c_uchar);
type TjDecompressHeader3 = unsafe extern "C" fn(
    *mut c_void,
    *const c_uchar,
    c_ulong,
    *mut c_int,
    *mut c_int,
    *mut c_int,
    *mut c_int,
) -> c_int;
type TjDecompress2 = unsafe extern "C" fn(
    *mut c_void,
    *const c_uchar,
    c_ulong,
    *mut c_uchar,
    c_int,
    c_int,
    c_int,
    c_int,
    c_int,
) -> c_int;
type TjCompress2 = unsafe extern "C" fn(
    *mut c_void,
    *const c_uchar,
    c_int,
    c_int,
    c_int,
    c_int,
    *mut *mut c_uchar,
    *mut c_ulong,
    c_int,
    c_int,
    c_int,
) -> c_int;
type TjTransformFn = unsafe extern "C" fn(
    *mut c_void,
    *const c_uchar,
    c_ulong,
    c_int,
    *mut *mut c_uchar,
    *mut c_ulong,
    *mut TjTransform,
    c_int,
) -> c_int;

struct TurboJpegApi {
    init_decompress: TjInit,
    init_compress: TjInit,
    init_transform: TjInit,
    destroy: TjDestroy,
    free: TjFree,
    decompress_header3: TjDecompressHeader3,
    decompress2: TjDecompress2,
    compress2: TjCompress2,
    transform: TjTransformFn,
}

unsafe impl Send for TurboJpegApi {}
unsafe impl Sync for TurboJpegApi {}

impl TurboJpegApi {
    fn load() -> Option<Self> {
        let candidates = ["libturbojpeg.so.0", "libturbojpeg.so"];
        let mut handle = std::ptr::null_mut();
        for name in candidates {
            if let Ok(cname) = CString::new(name) {
                // SAFETY: dlopen with valid NUL-terminated library soname.
                handle = unsafe { libc::dlopen(cname.as_ptr(), libc::RTLD_LAZY | libc::RTLD_LOCAL) };
                if !handle.is_null() {
                    break;
                }
            }
        }
        if handle.is_null() {
            return None;
        }
        unsafe fn sym<T: Copy>(h: *mut c_void, name: &str) -> Option<T> {
            let cname = CString::new(name).ok()?;
            let ptr = unsafe { libc::dlsym(h, cname.as_ptr()) };
            if ptr.is_null() {
                None
            } else {
                Some(unsafe { std::mem::transmute_copy(&ptr) })
            }
        }
        // SAFETY: symbol signatures match libjpeg-turbo turbojpeg.h ABI.
        unsafe {
            Some(Self {
                init_decompress: sym(handle, "tjInitDecompress")?,
                init_compress: sym(handle, "tjInitCompress")?,
                init_transform: sym(handle, "tjInitTransform")?,
                destroy: sym(handle, "tjDestroy")?,
                free: sym(handle, "tjFree")?,
                decompress_header3: sym(handle, "tjDecompressHeader3")?,
                decompress2: sym(handle, "tjDecompress2")?,
                compress2: sym(handle, "tjCompress2")?,
                transform: sym(handle, "tjTransform")?,
            })
        }
    }

    fn decode_rgba_scaled(&self, jpeg: &[u8], max_edge: u32) -> Option<RgbaFrame> {
        let h = unsafe { (self.init_decompress)() };
        if h.is_null() {
            return None;
        }
        let (mut w, mut hh, mut subsamp, mut cs) = (0, 0, 0, 0);
        let rc = unsafe {
            (self.decompress_header3)(
                h,
                jpeg.as_ptr(),
                jpeg.len() as c_ulong,
                &mut w,
                &mut hh,
                &mut subsamp,
                &mut cs,
            )
        };
        if rc != 0 || w <= 0 || hh <= 0 {
            unsafe { (self.destroy)(h) };
            return None;
        }
        // Pick largest libturbojpeg power-of-two DCT scaling factor that still covers max_edge
        let (out_w, out_h) = if max_edge > 0 {
            let mut denom = 1i32;
            for d in [8, 4, 2, 1] {
                let sw = (w + d - 1) / d;
                let sh = (hh + d - 1) / d;
                if sw.max(sh) >= max_edge as i32 {
                    denom = d;
                    break;
                }
            }
            (((w + denom - 1) / denom) as u32, ((hh + denom - 1) / denom) as u32)
        } else {
            (w as u32, hh as u32)
        };
        let mut rgba = vec![0u8; (out_w as usize) * (out_h as usize) * 4];
        let rc2 = unsafe {
            (self.decompress2)(
                h,
                jpeg.as_ptr(),
                jpeg.len() as c_ulong,
                rgba.as_mut_ptr(),
                out_w as c_int,
                0,
                out_h as c_int,
                TJPF_RGBA,
                TJFLAG_FASTUPSAMPLE | TJFLAG_FASTDCT,
            )
        };
        unsafe { (self.destroy)(h) };
        (rc2 == 0).then_some(RgbaFrame {
            width: out_w,
            height: out_h,
            rgba,
        })
    }

    fn compress_rgba_jpeg(&self, frame: &RgbaFrame, quality: i32) -> Option<Vec<u8>> {
        let h = unsafe { (self.init_compress)() };
        if h.is_null() {
            return None;
        }
        let mut dst_buf: *mut c_uchar = std::ptr::null_mut();
        let mut dst_size: c_ulong = 0;
        let rc = unsafe {
            (self.compress2)(
                h,
                frame.rgba.as_ptr(),
                frame.width as c_int,
                0,
                frame.height as c_int,
                TJPF_RGBA,
                &mut dst_buf,
                &mut dst_size,
                TJSAMP_420,
                quality,
                TJFLAG_FASTDCT,
            )
        };
        unsafe { (self.destroy)(h) };
        if rc != 0 || dst_buf.is_null() || dst_size == 0 {
            if !dst_buf.is_null() {
                unsafe { (self.free)(dst_buf) };
            }
            return None;
        }
        let out = unsafe { std::slice::from_raw_parts(dst_buf, dst_size as usize) }.to_vec();
        unsafe { (self.free)(dst_buf) };
        Some(out)
    }

    /// True lossless JPEG 90°/180°/270° rotate & MCU-aligned crop via `tjTransform`.
    fn lossless_transform(
        &self,
        jpeg: &[u8],
        rotate_cw: u16,
        crop: Option<CropRect>,
    ) -> Option<Vec<u8>> {
        let h = unsafe { (self.init_transform)() };
        if h.is_null() {
            return None;
        }
        let (mut w, mut hh, mut subsamp, mut cs) = (0, 0, 0, 0);
        let rc_hdr = unsafe {
            (self.decompress_header3)(
                h,
                jpeg.as_ptr(),
                jpeg.len() as c_ulong,
                &mut w,
                &mut hh,
                &mut subsamp,
                &mut cs,
            )
        };
        if rc_hdr != 0 || w <= 0 || hh <= 0 {
            unsafe { (self.destroy)(h) };
            return None;
        }
        let op = match EditRecipe::normalize_rotate(rotate_cw) {
            90 => TJXOP_ROT90,
            180 => TJXOP_ROT180,
            270 => TJXOP_ROT270,
            _ => TJXOP_NONE,
        };
        let (post_w, post_h) = if op == TJXOP_ROT90 || op == TJXOP_ROT270 {
            (hh, w)
        } else {
            (w, hh)
        };
        let (mcu_w, mcu_h) = match subsamp {
            0 => (8, 8),   // 4:4:4
            1 => (16, 8),  // 4:2:2
            2 => (16, 16), // 4:2:0
            4 => (8, 16),  // 4:4:0
            _ => (16, 16),
        };
        let mut options = TJXOPT_TRIM;
        let mut region = TjRegion::default();
        if let Some(c) = crop.and_then(CropRect::clamped) {
            let rx = (((c.x * post_w as f32).round() as c_int) / mcu_w) * mcu_w;
            let ry = (((c.y * post_h as f32).round() as c_int) / mcu_h) * mcu_h;
            let rw = ((c.w * post_w as f32).round() as c_int).clamp(mcu_w, post_w - rx);
            let rh = ((c.h * post_h as f32).round() as c_int).clamp(mcu_h, post_h - ry);
            if rw > 0 && rh > 0 {
                region = TjRegion {
                    x: rx,
                    y: ry,
                    w: rw,
                    h: rh,
                };
                options |= TJXOPT_CROP;
            }
        }
        let mut xform = TjTransform {
            r: region,
            op,
            options,
            data: std::ptr::null_mut(),
            custom_filter: std::ptr::null_mut(),
        };
        let mut dst_buf: *mut c_uchar = std::ptr::null_mut();
        let mut dst_size: c_ulong = 0;
        let rc = unsafe {
            (self.transform)(
                h,
                jpeg.as_ptr(),
                jpeg.len() as c_ulong,
                1,
                &mut dst_buf,
                &mut dst_size,
                &mut xform,
                0,
            )
        };
        unsafe { (self.destroy)(h) };
        if rc != 0 || dst_buf.is_null() || dst_size == 0 {
            if !dst_buf.is_null() {
                unsafe { (self.free)(dst_buf) };
            }
            return None;
        }
        let out = unsafe { std::slice::from_raw_parts(dst_buf, dst_size as usize) }.to_vec();
        unsafe { (self.free)(dst_buf) };
        Some(out)
    }
}

fn turbojpeg() -> Option<&'static TurboJpegApi> {
    static API: LazyLock<Option<TurboJpegApi>> = LazyLock::new(TurboJpegApi::load);
    API.as_ref()
}

/// True when `libturbojpeg` was dynamically loaded on this host.
pub fn has_turbojpeg() -> bool {
    turbojpeg().is_some()
}

/// Stage-0 instant optimistic preview extractor (<1ms): finds embedded EXIF/FPXR/MPF thumbnail JPEG
/// inside the first 256 KiB of a camera JPEG without decoding the full 40 MP payload.
pub fn extract_embedded_preview(bytes: &[u8]) -> Option<&[u8]> {
    let jpeg = jpeg_slice(bytes)?;
    let scan_end = jpeg.len().min(256 * 1024);
    // Search after initial SOI (offset 2) for a nested SOI..EOI block >= 2 KiB
    let mut i = 4usize;
    while i + 4 < scan_end {
        if jpeg[i] == 0xFF && jpeg[i + 1] == 0xD8 && jpeg[i + 2] == 0xFF {
            // Find matching EOI
            let mut j = i + 4;
            while j + 1 < scan_end {
                if jpeg[j] == 0xFF && jpeg[j + 1] == 0xD9 {
                    let candidate = &jpeg[i..=j + 1];
                    if candidate.len() >= 2048 {
                        return Some(candidate);
                    }
                    break;
                }
                j += 1;
            }
        }
        i += 1;
    }
    None
}

/// Decode an image (JPEG, PNG, WebP, or RAF embedded preview) to oriented RGBA8 scaled to `max_edge`,
/// applying any non-destructive `EditRecipe` (rotate + crop).
pub fn decode_rgba_scaled(
    bytes: &[u8],
    max_edge: u32,
    recipe: Option<&EditRecipe>,
) -> Result<RgbaFrame, MediaError> {
    let meta = parse_exif(bytes);
    let mut img = if let Some(jpeg) = jpeg_slice(bytes) {
        if let Some(tj) = turbojpeg()
            && let Some(frame) = tj.decode_rgba_scaled(jpeg, max_edge)
        {
            let rgba = RgbaImage::from_raw(frame.width, frame.height, frame.rgba)
                .ok_or_else(|| MediaError::Decode("invalid turbojpeg buffer".into()))?;
            DynamicImage::ImageRgba8(rgba)
        } else {
            image::load_from_memory(jpeg).map_err(|e| MediaError::Decode(e.to_string()))?
        }
    } else {
        image::load_from_memory(bytes).map_err(|e| MediaError::Decode(e.to_string()))?
    };

    img = apply_exif_orientation(img, meta.orientation);
    if let Some(edit) = recipe {
        img = apply_edit_recipe(img, edit);
    }
    let (w, h) = img.dimensions();
    if max_edge > 0 && (w > max_edge || h > max_edge) {
        img = img.resize(max_edge, max_edge, FilterType::Triangle);
    }
    let rgba = img.to_rgba8();
    let (rw, rh) = rgba.dimensions();
    Ok(RgbaFrame {
        width: rw,
        height: rh,
        rgba: rgba.into_raw(),
    })
}

/// Generate Tier-0 (`320px` WebP) and Tier-1 (`2048px` JPEG) derivatives from original photo bytes.
pub fn build_derivatives(bytes: &[u8]) -> Result<Derivatives, MediaError> {
    let meta = parse_exif(bytes);
    let source_img = if let Some(jpeg) = jpeg_slice(bytes) {
        if let Some(tj) = turbojpeg()
            && let Some(frame) = tj.decode_rgba_scaled(jpeg, 2048)
        {
            let rgba = RgbaImage::from_raw(frame.width, frame.height, frame.rgba)
                .ok_or_else(|| MediaError::Decode("invalid turbojpeg frame".into()))?;
            DynamicImage::ImageRgba8(rgba)
        } else {
            image::load_from_memory(jpeg).map_err(|e| MediaError::Decode(e.to_string()))?
        }
    } else {
        image::load_from_memory(bytes).map_err(|e| MediaError::Decode(e.to_string()))?
    };

    let oriented = apply_exif_orientation(source_img, meta.orientation);
    let (orig_width, orig_height) = oriented.dimensions();

    // Tier-1: 2048px JPEG
    let t1_img = if orig_width > 2048 || orig_height > 2048 {
        oriented.resize(2048, 2048, FilterType::Triangle)
    } else {
        oriented.clone()
    };
    let tier1_jpeg = encode_jpeg(&t1_img, 88)?;

    // Tier-0: 320px WebP
    let t0_img = if orig_width > 320 || orig_height > 320 {
        t1_img.resize(320, 320, FilterType::Triangle)
    } else {
        t1_img
    };
    let mut tier0_webp = Vec::new();
    t0_img
        .write_to(&mut Cursor::new(&mut tier0_webp), ImageFormat::WebP)
        .map_err(|e| MediaError::Encode(e.to_string()))?;

    Ok(Derivatives {
        orig_width,
        orig_height,
        tier0_webp,
        tier1_jpeg,
    })
}

/// Materialize a photo with non-destructive `EditRecipe` applied into a shareable JPEG.
/// Uses true lossless `tjTransform` for JPEG sources when `libturbojpeg` is available and EXIF orientation is normal.
pub fn materialize_edited_jpeg(
    original_bytes: &[u8],
    recipe: &EditRecipe,
    max_edge: Option<u32>,
) -> Result<Vec<u8>, MediaError> {
    let meta = parse_exif(original_bytes);
    if max_edge.is_none()
        && meta.orientation == 1
        && let Some(jpeg) = jpeg_slice(original_bytes)
        && let Some(tj) = turbojpeg()
    {
        if !recipe.has_visual_edits() {
            return Ok(jpeg.to_vec());
        }
        if let Some(lossless) = tj.lossless_transform(jpeg, recipe.rotate_cw, recipe.crop) {
            return Ok(lossless);
        }
    }

    let frame = decode_rgba_scaled(original_bytes, max_edge.unwrap_or(0), Some(recipe))?;
    if let Some(tj) = turbojpeg()
        && let Some(enc) = tj.compress_rgba_jpeg(&frame, 92)
    {
        return Ok(enc);
    }
    let rgba = RgbaImage::from_raw(frame.width, frame.height, frame.rgba)
        .ok_or_else(|| MediaError::Encode("rgba buffer size mismatch".into()))?;
    encode_jpeg(&DynamicImage::ImageRgba8(rgba), 92)
}

fn encode_jpeg(img: &DynamicImage, quality: u8) -> Result<Vec<u8>, MediaError> {
    if let Some(tj) = turbojpeg() {
        let rgba = img.to_rgba8();
        let (w, h) = rgba.dimensions();
        let frame = RgbaFrame {
            width: w,
            height: h,
            rgba: rgba.into_raw(),
        };
        if let Some(out) = tj.compress_rgba_jpeg(&frame, quality as i32) {
            return Ok(out);
        }
    }
    let rgb = img.to_rgb8();
    let mut out = Vec::new();
    let mut enc = JpegEncoder::new_with_quality(&mut out, quality);
    enc.encode_image(&rgb)
        .map_err(|e| MediaError::Encode(e.to_string()))?;
    Ok(out)
}

fn apply_exif_orientation(img: DynamicImage, orientation: u16) -> DynamicImage {
    match orientation {
        2 => img.fliph(),
        3 => img.rotate180(),
        4 => img.flipv(),
        5 => img.rotate90().fliph(),
        6 => img.rotate90(),
        7 => img.rotate270().fliph(),
        8 => img.rotate270(),
        _ => img,
    }
}

fn apply_edit_recipe(mut img: DynamicImage, recipe: &EditRecipe) -> DynamicImage {
    img = match EditRecipe::normalize_rotate(recipe.rotate_cw) {
        90 => img.rotate90(),
        180 => img.rotate180(),
        270 => img.rotate270(),
        _ => img,
    };
    if let Some(c) = recipe.crop.and_then(CropRect::clamped) {
        let (w, h) = img.dimensions();
        let x = ((c.x * w as f32).round() as u32).min(w.saturating_sub(1));
        let y = ((c.y * h as f32).round() as u32).min(h.saturating_sub(1));
        let cw = ((c.w * w as f32).round() as u32).clamp(1, w - x);
        let ch = ((c.h * h as f32).round() as u32).clamp(1, h - y);
        img = img.crop_imm(x, y, cw, ch);
    }
    img
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_jpeg(w: u32, h: u32) -> Vec<u8> {
        let mut rgba = RgbaImage::new(w, h);
        for (x, y, px) in rgba.enumerate_pixels_mut() {
            *px = image::Rgba([(x % 256) as u8, (y % 256) as u8, 128, 255]);
        }
        encode_jpeg(&DynamicImage::ImageRgba8(rgba), 90).unwrap()
    }

    #[test]
    fn builds_tier0_and_tier1_derivatives() {
        let jpg = sample_jpeg(640, 400);
        let deriv = build_derivatives(&jpg).unwrap();
        assert_eq!((deriv.orig_width, deriv.orig_height), (640, 400));
        assert!(!deriv.tier0_webp.is_empty());
        assert!(!deriv.tier1_jpeg.is_empty());

        let t0 = image::load_from_memory(&deriv.tier0_webp).unwrap();
        assert_eq!(t0.dimensions(), (320, 200));
    }

    #[test]
    fn materialize_rotate_and_crop() {
        let jpg = sample_jpeg(320, 160);
        let recipe = EditRecipe {
            rotate_cw: 90,
            crop: Some(CropRect {
                x: 0.0,
                y: 0.0,
                w: 0.5,
                h: 0.5,
            }),
            ..Default::default()
        };
        let out = materialize_edited_jpeg(&jpg, &recipe, None).unwrap();
        let img = image::load_from_memory(&out).unwrap();
        // 320x160 rotated 90 -> 160x320, cropped 50% -> 80x160
        assert_eq!(img.dimensions(), (80, 160));
    }
}
