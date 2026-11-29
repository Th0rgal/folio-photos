use std::collections::{BTreeMap, BTreeSet};
use std::io::{Read, Write};

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use thiserror::Error;

#[derive(Debug, Error)]
pub enum CrdtError {
    #[error("invalid HLC format: {0}")]
    InvalidHlc(String),
    #[error("JSON serialization error: {0}")]
    Json(#[from] serde_json::Error),
    #[error("I/O error: {0}")]
    Io(#[from] std::io::Error),
}

/// Hybrid Logical Clock (HLC) providing total causal ordering across offline devices.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub struct Hlc {
    pub wall_ms: u64,
    pub counter: u16,
    pub device_id: String,
}

impl Hlc {
    pub fn zero() -> Self {
        Self {
            wall_ms: 0,
            counter: 0,
            device_id: String::new(),
        }
    }

    pub fn canonical_string(&self) -> String {
        let secs = (self.wall_ms / 1000) as i64;
        let nanos = ((self.wall_ms % 1000) * 1_000_000) as u32;
        let dt = DateTime::<Utc>::from_timestamp(secs, nanos).unwrap_or_else(Utc::now);
        format!(
            "{}-{:04x}-{}",
            dt.format("%Y-%m-%dT%H:%M:%S%.3fZ"),
            self.counter,
            self.device_id
        )
    }

    pub fn parse_canonical(s: &str) -> Result<Self, CrdtError> {
        // Format: 2026-11-28T21:50:12.041Z-0001-razr
        let z_idx = s
            .find('Z')
            .ok_or_else(|| CrdtError::InvalidHlc(s.to_string()))?;
        let ts_str = &s[..=z_idx];
        let rest = s
            .get(z_idx + 2..)
            .ok_or_else(|| CrdtError::InvalidHlc(s.to_string()))?;
        let dash_idx = rest
            .find('-')
            .ok_or_else(|| CrdtError::InvalidHlc(s.to_string()))?;
        let counter_str = &rest[..dash_idx];
        let device_id = rest[dash_idx + 1..].to_string();
        let dt = DateTime::parse_from_rfc3339(ts_str)
            .map_err(|_| CrdtError::InvalidHlc(s.to_string()))?;
        let wall_ms = dt.timestamp_millis().max(0) as u64;
        let counter = u16::from_str_radix(counter_str, 16)
            .map_err(|_| CrdtError::InvalidHlc(s.to_string()))?;
        Ok(Self {
            wall_ms,
            counter,
            device_id,
        })
    }
}

/// Stateful per-device Hybrid Logical Clock generator.
#[derive(Debug, Clone)]
pub struct HlcClock {
    device_id: String,
    last_wall_ms: u64,
    last_counter: u16,
}

impl HlcClock {
    pub fn new(device_id: impl Into<String>) -> Self {
        Self {
            device_id: device_id.into(),
            last_wall_ms: 0,
            last_counter: 0,
        }
    }

    pub fn with_state(device_id: impl Into<String>, last: &Hlc) -> Self {
        Self {
            device_id: device_id.into(),
            last_wall_ms: last.wall_ms,
            last_counter: last.counter,
        }
    }

    pub fn tick(&mut self) -> Hlc {
        let now = Utc::now().timestamp_millis().max(0) as u64;
        self.tick_at(now)
    }

    pub fn tick_at(&mut self, physical_ms: u64) -> Hlc {
        if physical_ms > self.last_wall_ms {
            self.last_wall_ms = physical_ms;
            self.last_counter = 0;
        } else {
            self.last_counter = self.last_counter.saturating_add(1);
        }
        Hlc {
            wall_ms: self.last_wall_ms,
            counter: self.last_counter,
            device_id: self.device_id.clone(),
        }
    }

    pub fn observe(&mut self, remote: &Hlc) {
        let now = Utc::now().timestamp_millis().max(0) as u64;
        self.observe_at(remote, now);
    }

    pub fn observe_at(&mut self, remote: &Hlc, physical_ms: u64) {
        if physical_ms > self.last_wall_ms && physical_ms > remote.wall_ms {
            self.last_wall_ms = physical_ms;
            self.last_counter = 0;
        } else if self.last_wall_ms == remote.wall_ms {
            self.last_counter = self.last_counter.max(remote.counter).saturating_add(1);
        } else if remote.wall_ms > self.last_wall_ms {
            self.last_wall_ms = remote.wall_ms;
            self.last_counter = remote.counter.saturating_add(1);
        } else {
            self.last_counter = self.last_counter.saturating_add(1);
        }
    }
}

/// Normalized crop rectangle in `[0.0, 1.0]` relative to oriented (post-rotation) image dimensions.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct CropRect {
    pub x: f32,
    pub y: f32,
    pub w: f32,
    pub h: f32,
}

impl CropRect {
    pub fn clamped(self) -> Option<Self> {
        let x = self.x.clamp(0.0, 0.99);
        let y = self.y.clamp(0.0, 0.99);
        let w = self.w.clamp(0.01, 1.0 - x);
        let h = self.h.clamp(0.01, 1.0 - y);
        if (x <= 0.001 && y <= 0.001 && w >= 0.999 && h >= 0.999) || !w.is_finite() || !h.is_finite()
        {
            None
        } else {
            Some(Self { x, y, w, h })
        }
    }
}

/// Individual atomic CRDT mutation operation.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
pub enum OpKind {
    SetFavorite { value: bool },
    SetEdit { rotate_cw: u16, crop: Option<CropRect> },
    AddTag { tag: String },
    RemoveTag { tag: String },
    AddAlbum { album: String },
    RemoveAlbum { album: String },
    SetHidden { value: bool },
    SetPinOriginal { value: bool },
    SetCaption { caption: Option<String> },
}

/// Signed/timestamped append-only sync operation persisted in SQLite & Backblaze B2 JSONL segments.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SyncOp {
    pub hlc: Hlc,
    pub asset: String,
    #[serde(flatten)]
    pub kind: OpKind,
}

impl SyncOp {
    /// Deterministic deduplication ID for idempotent ingestion.
    pub fn op_id(&self) -> String {
        let kind_tag = match &self.kind {
            OpKind::SetFavorite { .. } => "fav",
            OpKind::SetEdit { .. } => "edit",
            OpKind::AddTag { tag } => return format!("{}:{}:+tag:{}", self.hlc.canonical_string(), self.asset, normalize_label(tag)),
            OpKind::RemoveTag { tag } => return format!("{}:{}:-tag:{}", self.hlc.canonical_string(), self.asset, normalize_label(tag)),
            OpKind::AddAlbum { album } => return format!("{}:{}:+alb:{}", self.hlc.canonical_string(), self.asset, album.trim()),
            OpKind::RemoveAlbum { album } => return format!("{}:{}:-alb:{}", self.hlc.canonical_string(), self.asset, album.trim()),
            OpKind::SetHidden { .. } => "hid",
            OpKind::SetPinOriginal { .. } => "pin",
            OpKind::SetCaption { .. } => "cap",
        };
        format!("{}:{}:{}", self.hlc.canonical_string(), self.asset, kind_tag)
    }
}

/// Materialized per-asset CRDT state (per-field LWW + add-wins LWW-Element-Set for tags & albums).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, Default)]
pub struct EditRecipe {
    pub favorite: bool,
    pub favorite_hlc: Option<Hlc>,

    pub rotate_cw: u16,
    pub crop: Option<CropRect>,
    pub edit_hlc: Option<Hlc>,

    pub hidden: bool,
    pub hidden_hlc: Option<Hlc>,

    pub pin_original: bool,
    pub pin_original_hlc: Option<Hlc>,

    pub caption: Option<String>,
    pub caption_hlc: Option<Hlc>,

    pub tag_adds: BTreeMap<String, Hlc>,
    pub tag_removes: BTreeMap<String, Hlc>,

    pub album_adds: BTreeMap<String, Hlc>,
    pub album_removes: BTreeMap<String, Hlc>,
}

impl EditRecipe {
    /// Normalize rotation degrees to `{0, 90, 180, 270}`.
    pub fn normalize_rotate(deg: u16) -> u16 {
        ((deg + 45) / 90 * 90) % 360
    }

    /// Apply a `SyncOp` deterministically. Commutative, associative, and idempotent.
    pub fn apply(&mut self, op: &SyncOp) -> bool {
        match &op.kind {
            OpKind::SetFavorite { value } => {
                if is_newer(&op.hlc, &self.favorite_hlc) {
                    self.favorite = *value;
                    self.favorite_hlc = Some(op.hlc.clone());
                    true
                } else {
                    false
                }
            }
            OpKind::SetEdit { rotate_cw, crop } => {
                if is_newer(&op.hlc, &self.edit_hlc) {
                    self.rotate_cw = Self::normalize_rotate(*rotate_cw);
                    self.crop = crop.and_then(CropRect::clamped);
                    self.edit_hlc = Some(op.hlc.clone());
                    true
                } else {
                    false
                }
            }
            OpKind::AddTag { tag } => {
                let norm = normalize_label(tag);
                if norm.is_empty() {
                    return false;
                }
                update_map_max(&mut self.tag_adds, norm, &op.hlc)
            }
            OpKind::RemoveTag { tag } => {
                let norm = normalize_label(tag);
                if norm.is_empty() {
                    return false;
                }
                update_map_max(&mut self.tag_removes, norm, &op.hlc)
            }
            OpKind::AddAlbum { album } => {
                let norm = album.trim().to_string();
                if norm.is_empty() {
                    return false;
                }
                update_map_max(&mut self.album_adds, norm, &op.hlc)
            }
            OpKind::RemoveAlbum { album } => {
                let norm = album.trim().to_string();
                if norm.is_empty() {
                    return false;
                }
                update_map_max(&mut self.album_removes, norm, &op.hlc)
            }
            OpKind::SetHidden { value } => {
                if is_newer(&op.hlc, &self.hidden_hlc) {
                    self.hidden = *value;
                    self.hidden_hlc = Some(op.hlc.clone());
                    true
                } else {
                    false
                }
            }
            OpKind::SetPinOriginal { value } => {
                if is_newer(&op.hlc, &self.pin_original_hlc) {
                    self.pin_original = *value;
                    self.pin_original_hlc = Some(op.hlc.clone());
                    true
                } else {
                    false
                }
            }
            OpKind::SetCaption { caption } => {
                if is_newer(&op.hlc, &self.caption_hlc) {
                    self.caption = caption
                        .as_deref()
                        .map(str::trim)
                        .filter(|s| !s.is_empty())
                        .map(ToString::to_string);
                    self.caption_hlc = Some(op.hlc.clone());
                    true
                } else {
                    false
                }
            }
        }
    }

    /// Active tags (`add_hlc >= remove_hlc`, add-wins bias on tie).
    pub fn active_tags(&self) -> BTreeSet<String> {
        self.tag_adds
            .iter()
            .filter(|(k, add_ts)| {
                self.tag_removes
                    .get(*k)
                    .is_none_or(|rem_ts| *add_ts >= rem_ts)
            })
            .map(|(k, _)| k.clone())
            .collect()
    }

    /// Active albums (`add_hlc >= remove_hlc`).
    pub fn active_albums(&self) -> BTreeSet<String> {
        self.album_adds
            .iter()
            .filter(|(k, add_ts)| {
                self.album_removes
                    .get(*k)
                    .is_none_or(|rem_ts| *add_ts >= rem_ts)
            })
            .map(|(k, _)| k.clone())
            .collect()
    }

    /// True if any visual geometry edit (rotate or crop) is active.
    pub fn has_visual_edits(&self) -> bool {
        self.rotate_cw != 0 || self.crop.is_some()
    }
}

fn is_newer(incoming: &Hlc, current: &Option<Hlc>) -> bool {
    match current {
        None => true,
        Some(cur) => incoming > cur,
    }
}

fn update_map_max(map: &mut BTreeMap<String, Hlc>, key: String, ts: &Hlc) -> bool {
    match map.get(&key) {
        Some(existing) if existing >= ts => false,
        _ => {
            map.insert(key, ts.clone());
            true
        }
    }
}

pub fn normalize_label(s: &str) -> String {
    s.trim().trim_start_matches('#').to_ascii_lowercase()
}

/// Encode a batch of `SyncOp`s as zstd-compressed JSONL for Backblaze B2 storage.
pub fn encode_ops_jsonl_zst(ops: &[SyncOp]) -> Result<Vec<u8>, CrdtError> {
    let mut encoder = zstd::stream::Encoder::new(Vec::new(), 3)?;
    for op in ops {
        let line = serde_json::to_string(op)?;
        encoder.write_all(line.as_bytes())?;
        encoder.write_all(b"\n")?;
    }
    Ok(encoder.finish()?)
}

/// Decode a zstd-compressed JSONL op segment from Backblaze B2.
pub fn decode_ops_jsonl_zst(bytes: &[u8]) -> Result<Vec<SyncOp>, CrdtError> {
    let mut decoder = zstd::stream::Decoder::new(bytes)?;
    let mut text = String::new();
    decoder.read_to_string(&mut text)?;
    let mut ops = Vec::new();
    for line in text.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        ops.push(serde_json::from_str(trimmed)?);
    }
    Ok(ops)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hlc_canonical_roundtrip() {
        let hlc = Hlc {
            wall_ms: 1_764_366_612_041,
            counter: 7,
            device_id: "razr-60".into(),
        };
        let s = hlc.canonical_string();
        assert_eq!(Hlc::parse_canonical(&s).unwrap(), hlc);
    }

    #[test]
    fn crdt_merge_is_commutative_associative_and_idempotent() {
        let mut razr = HlcClock::new("razr");
        let mut mac = HlcClock::new("m2air");

        let ops = vec![
            SyncOp {
                hlc: razr.tick_at(1000),
                asset: "abc".into(),
                kind: OpKind::SetFavorite { value: true },
            },
            SyncOp {
                hlc: mac.tick_at(1005),
                asset: "abc".into(),
                kind: OpKind::SetEdit {
                    rotate_cw: 90,
                    crop: Some(CropRect {
                        x: 0.1,
                        y: 0.1,
                        w: 0.8,
                        h: 0.8,
                    }),
                },
            },
            SyncOp {
                hlc: razr.tick_at(1002),
                asset: "abc".into(),
                kind: OpKind::AddTag {
                    tag: "#Paris".into(),
                },
            },
            SyncOp {
                hlc: mac.tick_at(1003),
                asset: "abc".into(),
                kind: OpKind::AddTag {
                    tag: "fuji".into(),
                },
            },
            SyncOp {
                hlc: razr.tick_at(1008),
                asset: "abc".into(),
                kind: OpKind::RemoveTag {
                    tag: "fuji".into(),
                },
            },
        ];

        let mut forward = EditRecipe::default();
        for op in &ops {
            forward.apply(op);
        }

        let mut reverse = EditRecipe::default();
        for op in ops.iter().rev() {
            reverse.apply(op);
        }
        // Replay duplicates to verify idempotence
        for op in &ops {
            reverse.apply(op);
        }

        assert_eq!(forward, reverse);
        assert!(forward.favorite);
        assert_eq!(forward.rotate_cw, 90);
        assert!(forward.crop.is_some());
        assert_eq!(
            forward.active_tags(),
            BTreeSet::from(["paris".to_string()])
        );
    }

    #[test]
    fn jsonl_zst_roundtrip() {
        let mut clk = HlcClock::new("m2air");
        let ops = vec![
            SyncOp {
                hlc: clk.tick_at(2000),
                asset: "deadbeef".into(),
                kind: OpKind::SetFavorite { value: true },
            },
            SyncOp {
                hlc: clk.tick_at(2001),
                asset: "deadbeef".into(),
                kind: OpKind::AddTag {
                    tag: "alps".into(),
                },
            },
        ];
        let encoded = encode_ops_jsonl_zst(&ops).unwrap();
        let decoded = decode_ops_jsonl_zst(&encoded).unwrap();
        assert_eq!(ops, decoded);
    }
}
