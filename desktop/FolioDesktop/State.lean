import FolioDesktop.Theme
import LeanUI.Kit.Selection
import LeanUI.Kit.AppShell
import LeanUI.Kit.ContextMenu
import LeanUI.Kit.CommandPalette
/-!
# FolioDesktop.State — Pure Lean 4 application state, LRU spec & event reducer (`0` FFI)
-/
namespace FolioDesktop

inductive SourceFilter where
  | all
  | fuji
  | canon
  | phone
  | screenshot
  | other
  deriving DecidableEq, Repr, Inhabited

def SourceFilter.toRpcString : SourceFilter → String
  | .all => "all"
  | .fuji => "fuji"
  | .canon => "canon"
  | .phone => "phone"
  | .screenshot => "screenshot"
  | .other => "other"

def SourceFilter.label : SourceFilter → String
  | .all => "All"
  | .fuji => "Fuji"
  | .canon => "Canon"
  | .phone => "Phone"
  | .screenshot => "Local"
  | .other => "Other"

def SourceFilter.matchesSource (f : SourceFilter) (src : String) : Bool :=
  let s := src.toLower
  match f with
  | .all => true
  | .other => s == "other" || s == "local" || s == "icloud" || s == "google"
  | .fuji => s == "fuji"
  | .canon => s == "canon"
  | .phone => s == "phone"
  | .screenshot => s == "screenshot"

inductive NavSection where
  | allPhotos
  | favorites
  | videos
  | recentEdits
  | tags
  | recipes
  | sync
  deriving DecidableEq, Repr, Inhabited

inductive CropPreset where
  | free
  | ratio3x2
  | ratio4x5
  | ratio1x1
  deriving DecidableEq, Repr, Inhabited

def CropPreset.label : CropPreset → String
  | .free => "Free"
  | .ratio3x2 => "3:2"
  | .ratio4x5 => "4:5"
  | .ratio1x1 => "1:1"

/-- Normalized crop rectangle in milli-units (`0..1000`, where `1000 = 1.0`). -/
structure CropBox where
  xM : Nat := 0
  yM : Nat := 0
  wM : Nat := 1000
  hM : Nat := 1000
  deriving DecidableEq, Repr, Inhabited

def CropBox.isFull (c : CropBox) : Bool :=
  c.xM == 0 && c.yM == 0 && c.wM == 1000 && c.hM == 1000

def CropBox.clamp (c : CropBox) : CropBox :=
  let w := max 50 (min 1000 c.wM)
  let h := max 50 (min 1000 c.hM)
  let x := min (1000 - w) c.xM
  let y := min (1000 - h) c.yM
  { xM := x, yM := y, wM := w, hM := h }

/-- Compute centered crop box in normalized milli-units for a preset aspect ratio on an `imgW × imgH` photo. -/
def cropBoxForPreset (preset : CropPreset) (imgW imgH : Nat) : CropBox :=
  let sw := max 1 imgW
  let sh := max 1 imgH
  match preset with
  | .free => { xM := 80, yM := 80, wM := 840, hM := 840 }
  | .ratio3x2 =>
    -- Target aspect 3/2: compare sw*2 vs sh*3
    if sw * 2 >= sh * 3 then
      let wM := min 1000 ((sh * 3 * 1000) / (sw * 2))
      CropBox.clamp { xM := (1000 - wM) / 2, yM := 0, wM := wM, hM := 1000 }
    else
      let hM := min 1000 ((sw * 2 * 1000) / (sh * 3))
      CropBox.clamp { xM := 0, yM := (1000 - hM) / 2, wM := 1000, hM := hM }
  | .ratio4x5 =>
    -- Target aspect 4/5: compare sw*5 vs sh*4
    if sw * 5 >= sh * 4 then
      let wM := min 1000 ((sh * 4 * 1000) / (sw * 5))
      CropBox.clamp { xM := (1000 - wM) / 2, yM := 0, wM := wM, hM := 1000 }
    else
      let hM := min 1000 ((sw * 5 * 1000) / (sh * 4))
      CropBox.clamp { xM := 0, yM := (1000 - hM) / 2, wM := 1000, hM := hM }
  | .ratio1x1 =>
    if sw >= sh then
      let wM := min 1000 ((sh * 1000) / sw)
      CropBox.clamp { xM := (1000 - wM) / 2, yM := 0, wM := wM, hM := 1000 }
    else
      let hM := min 1000 ((sw * 1000) / sh)
      CropBox.clamp { xM := 0, yM := (1000 - hM) / 2, wM := 1000, hM := hM }

structure FujiRecipeInfo where
  film : String := ""
  dynamicRange : String := ""
  highlightTone : Option Int := none
  shadowTone : Option Int := none
  color : Option Int := none
  sharpness : Option Int := none
  grainEffect : String := ""
  deriving DecidableEq, Repr, Inhabited

structure PhotoTile where
  sha256 : String
  stem : String
  ext : String := "jpg"
  mediaKind : String := "photo"
  durationMs : Nat := 0
  source : String := "fuji"
  b2OriginalKey : String := ""
  localPath : String := ""
  sizeBytes : Nat := 0
  widthPx : Nat := 6000
  heightPx : Nat := 4000
  capturedAt : Int := 0
  monthKey : String := "2026-11"
  cameraMake : String := ""
  cameraModel : String := ""
  focalLength : String := ""
  aperture : String := ""
  shutter : String := ""
  iso : Nat := 0
  gpsLatMicro : Option Int := none
  gpsLonMicro : Option Int := none
  locationLabel : String := ""
  recipeFilm : String := ""
  recipe : Option FujiRecipeInfo := none
  hasRawPair : Bool := false
  archivedB2 : Bool := false
  favorite : Bool := false
  pinnedOffline : Bool := false
  rotateCw : Nat := 0
  crop : Option CropBox := none
  tags : List String := []
  thumbPath : String := ""
  thumbW : Nat := 0
  thumbH : Nat := 0
  thumbRotateCw : Nat := 0
  texId : Option Nat := none
  deriving DecidableEq, Repr, Inhabited

def isVideoExt (ext : String) : Bool :=
  let e := (ext.trimAscii.toString.dropWhile (· == '.')).toString.toLower
  e == "mp4" || e == "mov" || e == "m4v" || e == "webm" ||
  e == "mkv" || e == "avi" || e == "3gp" || e == "mts"

def PhotoTile.isVideo (t : PhotoTile) : Bool :=
  t.mediaKind.toLower == "video" || isVideoExt t.ext

def PhotoTile.hasEdits (t : PhotoTile) : Bool :=
  !t.isVideo && ((t.rotateCw % 360) != 0 || t.crop.isSome)

/-- Effective display aspect dimensions for the justified grid.
Prefers actual decoded thumbnail dimensions `(thumbW, thumbH)` (which already reflect EXIF orientation,
rotation, and crop from `folio-photosd`), adjusted by any pending local rotation delta.
Falls back to catalog `(widthPx, heightPx)` with `rotateCw` and `crop`, or `3:2` if unhydrated. -/
def PhotoTile.effectiveDims (t : PhotoTile) : Nat × Nat :=
  if t.thumbW > 0 && t.thumbH > 0 then
    let deltaRot := (t.rotateCw + 360 - (t.thumbRotateCw % 360)) % 360
    if deltaRot == 90 || deltaRot == 270 then (max 1 t.thumbH, max 1 t.thumbW)
    else (max 1 t.thumbW, max 1 t.thumbH)
  else
    let baseW := if t.widthPx > 1 then t.widthPx else 3
    let baseH := if t.heightPx > 1 then t.heightPx else 2
    let rot := t.rotateCw % 360
    let (rw, rh) := if rot == 90 || rot == 270 then (baseH, baseW) else (baseW, baseH)
    match t.crop with
    | some c =>
      let cw := max 1 ((rw * max 50 c.wM) / 1000)
      let ch := max 1 ((rh * max 50 c.hM) / 1000)
      (cw, ch)
    | none => (max 1 rw, max 1 rh)

private def pad2 (n : Nat) : String :=
  if n < 10 then s!"0{n}" else toString n

/-- Format video duration in milliseconds into tabular `M:SS` or `H:MM:SS` (`Lilex tnum`). -/
def formatDurationMs (ms : Nat) : String :=
  let totalSec := (ms + 500) / 1000
  let hrs := totalSec / 3600
  let mins := (totalSec % 3600) / 60
  let secs := totalSec % 60
  if hrs > 0 then s!"{hrs}:{pad2 mins}:{pad2 secs}"
  else s!"{mins}:{pad2 secs}"

/-- Pure 9-slot filmstrip window `(startIdx, count)` centered around `curIdx` inside `total` visible items. -/
def computeFilmstripWindow (total curIdx : Nat) : Nat × Nat :=
  if total <= 1 then (0, 0)
  else
    let halfWin : Nat := 4
    let startIdx0 : Nat := if curIdx >= halfWin then curIdx - halfWin else 0
    let endIdx : Nat := min total (startIdx0 + 9)
    let startIdx := if endIdx - startIdx0 < 9 && endIdx >= 9 then endIdx - 9 else startIdx0
    (startIdx, endIdx - startIdx)

/-- Pure Gregorian civil date + UTC time formatter for Unix epoch seconds (Howard Hinnant algorithm). -/
def formatEpochDateTime (epochSec : Int) : String :=
  if epochSec <= 0 then ""
  else
    let secPerDay : Int := 86400
    let days := epochSec / secPerDay
    let remSec := (epochSec % secPerDay).toNat
    let hour := remSec / 3600
    let minute := (remSec % 3600) / 60
    let z := days + 719468
    let era := (if z >= 0 then z else z - 146096) / 146097
    let doe := (z - era * 146097).toNat
    let yoe := (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
    let y : Int := (yoe : Int) + era * 400
    let doy := doe - (365 * yoe + yoe / 4 - yoe / 100)
    let mp := (5 * doy + 2) / 153
    let d := doy - (153 * mp + 2) / 5 + 1
    let m := if mp < 10 then mp + 3 else mp - 9
    let year := if m <= 2 then y + 1 else y
    let monStr := match m with
      | 1 => "Jan" | 2 => "Feb" | 3 => "Mar" | 4 => "Apr"
      | 5 => "May" | 6 => "Jun" | 7 => "Jul" | 8 => "Aug"
      | 9 => "Sep" | 10 => "Oct" | 11 => "Nov" | 12 => "Dec"
      | _ => "Jan"
    s!"{monStr} {d}, {year} · {pad2 hour}:{pad2 minute}"

/-- Format microdegree latitude/longitude into a crisp human-readable GPS string. -/
def formatGpsCoords (latMicro lonMicro : Int) : String :=
  let fmt (v : Int) (pos neg : String) : String :=
    let dir := if v >= 0 then pos else neg
    let a := Int.natAbs v
    let deg := a / 1000000
    let frac := (a % 1000000 + 500) / 1000 -- 3 decimal places
    let fracStr :=
      if frac < 10 then s!"00{frac}"
      else if frac < 100 then s!"0{frac}"
      else toString frac
    s!"{deg}.{fracStr}° {dir}"
  s!"{fmt latMicro "N" "S"}, {fmt lonMicro "E" "W"}"

/-- Offline nearest major city / region lookup for microdegree GPS coordinates (~120 km radius). -/
def lookupPlaceName (latMicro lonMicro : Int) : String :=
  let places : List (String × Int × Int) :=
    [ ("Kyoto, Japan", 35011600, 135768100)
    , ("Tokyo, Japan", 35676200, 139650300)
    , ("Osaka, Japan", 34693700, 135502300)
    , ("Paris, France", 48856600, 2352200)
    , ("Lyon, France", 45764000, 4835700)
    , ("Nice, France", 43710200, 7262000)
    , ("Marseille, France", 43296500, 5369800)
    , ("Bordeaux, France", 44837800, -579200)
    , ("Lisbon, Portugal", 38722300, -9139300)
    , ("Porto, Portugal", 41157900, -8629100)
    , ("London, UK", 51507200, -127600)
    , ("Edinburgh, UK", 55953300, -3188300)
    , ("Zurich, Switzerland", 47376900, 8541700)
    , ("Geneva, Switzerland", 46204400, 6143200)
    , ("Amalfi Coast, Italy", 40634000, 14602700)
    , ("Rome, Italy", 41902800, 12496400)
    , ("Milan, Italy", 45464200, 9190000)
    , ("Venice, Italy", 45440800, 12315500)
    , ("Florence, Italy", 43769600, 11255800)
    , ("Barcelona, Spain", 41387400, 2168600)
    , ("Madrid, Spain", 40416800, -3703800)
    , ("Amsterdam, Netherlands", 52367600, 4904100)
    , ("Berlin, Germany", 52520000, 13405000)
    , ("Munich, Germany", 48135100, 11582000)
    , ("Prague, Czechia", 50075500, 14437800)
    , ("Vienna, Austria", 48208200, 16373800)
    , ("Reykjavik, Iceland", 64146600, -21942600)
    , ("New York, USA", 40712800, -74006000)
    , ("San Francisco, USA", 37774900, -122419400)
    , ("Los Angeles, USA", 34052200, -118243700)
    , ("Montreal, Canada", 45501700, -73567300)
    , ("Sydney, Australia", -33868800, 151209300)
    , ("Seoul, South Korea", 37566500, 126978000)
    ]
  let best := places.foldl (init := ("", (200000000000000 : Nat))) fun (bestName, bestD2) (name, plat, plon) =>
    let dlat := Int.natAbs (latMicro - plat) / 1000
    let dlon := Int.natAbs (lonMicro - plon) / 1000
    let d2 := dlat * dlat + dlon * dlon
    if d2 < bestD2 then (name, d2) else (bestName, bestD2)
  -- Threshold ~1.2 degrees (~130 km)
  if best.2 <= 1440000 && !best.1.isEmpty then best.1
  else formatGpsCoords latMicro lonMicro

structure CatalogStats where
  totalAssets : Nat := 0
  videos : Nat := 0
  archivedB2 : Nat := 0
  favorites : Nat := 0
  pinnedFavorites : Nat := 0
  pinnedBytes : Nat := 0
  totalOps : Nat := 0
  lastHlc : String := ""
  deriving DecidableEq, Repr, Inhabited

structure TagCount where
  tag : String
  count : Nat
  deriving DecidableEq, Repr, Inhabited

structure RecipeCount where
  film : String
  count : Nat
  deriving DecidableEq, Repr, Inhabited

structure MonthSummary where
  monthKey : String
  count : Nat
  deriving DecidableEq, Repr, Inhabited

/-- Pure specification of a bounded LRU image texture slot cache.
`entries` is ordered most-recently-used first: `(cacheKey, slotIdx)`. -/
structure ImageLruSpec where
  maxSlots : Nat := 256
  entries : List (String × Nat) := []
  nextFreshSlot : Nat := 0
  deriving DecidableEq, Repr, Inhabited

/-- Look up `key` in the LRU; if present, promote to front. Otherwise allocate a fresh slot
(if `nextFreshSlot < maxSlots`) or evict and recycle the least-recently-used slot.
Returns `(updatedLru, slotIdx, evictedKey?)`. -/
def ImageLruSpec.touchOrInsert (lru : ImageLruSpec) (key : String) :
    ImageLruSpec × Nat × Option String :=
  let cap := max 1 lru.maxSlots
  match lru.entries.find? (fun p => p.1 == key) with
  | some (_, slot) =>
    let rest := lru.entries.filter (fun p => p.1 != key)
    ({ lru with entries := (key, slot) :: rest }, slot, none)
  | none =>
    if lru.entries.length < cap then
      let slot := lru.nextFreshSlot
      ({ lru with entries := (key, slot) :: lru.entries, nextFreshSlot := slot + 1 }, slot, none)
    else
      match lru.entries.reverse with
      | [] =>
        ({ lru with entries := [(key, 0)], nextFreshSlot := max 1 lru.nextFreshSlot }, 0, none)
      | (evictedKey, recycledSlot) :: revPrefix =>
        let kept := revPrefix.reverse
        ({ lru with entries := (key, recycledSlot) :: kept }, recycledSlot, some evictedKey)

def ImageLruSpec.lookup (lru : ImageLruSpec) (key : String) : Option Nat :=
  (lru.entries.find? (fun p => p.1 == key)).map (·.2)

/-- Pure rotation math: always normalized modulo 360. -/
@[inline] def rotateCwAngle (deg : Nat) : Nat := (deg + 90) % 360

@[inline] def rotateCcwAngle (deg : Nat) : Nat := (deg + 270) % 360

def minZoomPct : Nat := 100
def maxZoomPct : Nat := 800

@[inline] def clampZoomPct (z : Nat) : Nat :=
  if z < minZoomPct then minZoomPct
  else if z > maxZoomPct then maxZoomPct
  else z

/-- Sub-percent zoom scale in basis points (`10000 == 100.00%`, `80000 == 800.00%`). -/
def minZoomBps : Nat := 10000
def maxZoomBps : Nat := 80000

@[inline] def clampZoomBps (bps : Nat) : Nat :=
  if bps < minZoomBps then minZoomBps
  else if bps > maxZoomBps then maxZoomBps
  else bps

def minRowHeightPx : Nat := 120
def maxRowHeightPx : Nat := 360

@[inline] def clampRowHeight (h : Nat) : Nat :=
  if h < minRowHeightPx then minRowHeightPx
  else if h > maxRowHeightPx then maxRowHeightPx
  else h

@[inline] def clampInt (lo hi v : Int) : Int :=
  if v < lo then lo else if v > hi then hi else v

/-- Shared logical-pixel geometry for the darkroom lightbox (used by both `Ui.lean` and `Main.lean`). -/
structure LightboxGeom where
  stageW : Int
  inspW : Int
  baseW : Int
  baseH : Int
  drawW : Int
  drawH : Int
  maxPanX : Int
  maxPanY : Int
  panX : Int
  panY : Int
  imgX : Int
  imgY : Int
  deriving DecidableEq, Repr, Inhabited

def computeLightboxGeom (vw vh : Int) (_inspectorOpen cropActive : Bool)
    (natW natH zoomPct : Nat) (rawPanX rawPanY : Int) : LightboxGeom :=
  let inspW : Int := 0
  let stageW : Int := max 240 vw
  let padV : Int := if cropActive then 66 else 12
  let availW : Int := max 120 (stageW - 24)
  let availH : Int := max 120 (vh - 2 * padV)
  let nw : Int := max 1 natW
  let nh : Int := max 1 natH
  let fitByW_H : Int := (availW * nh) / nw
  let (baseW, baseH) :=
    if fitByW_H <= availH then (availW, max 40 fitByW_H)
    else (max 40 ((availH * nw) / nh), availH)
  let z : Int := clampZoomPct zoomPct
  let drawW : Int := max 40 ((baseW * z) / 100)
  let drawH : Int := max 40 ((baseH * z) / 100)
  let maxPanX : Int := max 0 ((drawW - stageW + 32) / 2)
  let maxPanY : Int := max 0 ((drawH - vh + 32) / 2)
  let panX : Int := if z <= (minZoomPct : Int) then 0 else clampInt (-maxPanX) maxPanX rawPanX
  let panY : Int := if z <= (minZoomPct : Int) then 0 else clampInt (-maxPanY) maxPanY rawPanY
  let imgX : Int := (stageW - drawW) / 2 + panX
  let imgY : Int := (vh - drawH) / 2 + panY
  { stageW, inspW, baseW, baseH, drawW, drawH, maxPanX, maxPanY, panX, panY, imgX, imgY }

/-- Sub-percent (`0.01%`) and sub-pixel (`1/64` logical `SubPx`) device-pixel Lightbox geometry.
Eliminates integer logical-pixel staircase jitter during continuous touchpad pinch-zoom and panning
on HiDPI Wayland displays (`scale120`). -/
structure LightboxGeomDev where
  stageDevW : Int
  stageDevH : Int
  baseDevW : Int
  baseDevH : Int
  drawDevW : Int
  drawDevH : Int
  maxPanSubX : Int
  maxPanSubY : Int
  panSubX : Int
  panSubY : Int
  imgDevX : Int
  imgDevY : Int
  deriving DecidableEq, Repr, Inhabited

def computeLightboxGeomDev (bw bh scale120 : Nat) (cropActive : Bool)
    (natW natH zoomBps : Nat) (rawPanSubX rawPanSubY : Int) : LightboxGeomDev :=
  let sc : Int := max 1 scale120
  let stageDevW : Int := max 240 bw
  let stageDevH : Int := max 240 bh
  let padDevW : Int := (12 * sc + 60) / 120
  let padDevH : Int := ((if cropActive then 66 else 12) * sc + 60) / 120
  let availDevW : Int := max 120 (stageDevW - 2 * padDevW)
  let availDevH : Int := max 120 (stageDevH - 2 * padDevH)
  let nw : Int := max 1 natW
  let nh : Int := max 1 natH
  let fitByW_H : Int := (availDevW * nh + nw / 2) / nw
  let (baseDevW, baseDevH) :=
    if fitByW_H <= availDevH then (availDevW, max 40 fitByW_H)
    else (max 40 ((availDevH * nw + nh / 2) / nh), availDevH)
  let zBps : Int := clampZoomBps zoomBps
  let drawDevW : Int := max 40 ((baseDevW * zBps + 5000) / 10000)
  let drawDevH : Int := max 40 ((baseDevH * zBps + 5000) / 10000)
  let marginDev : Int := (32 * sc + 60) / 120
  let maxPanDevX : Int := max 0 ((drawDevW - stageDevW + marginDev) / 2)
  let maxPanDevY : Int := max 0 ((drawDevH - stageDevH + marginDev) / 2)
  let maxPanSubX : Int := (maxPanDevX * 7680) / sc
  let maxPanSubY : Int := (maxPanDevY * 7680) / sc
  let panSubX : Int := if zBps <= (minZoomBps : Int) then 0 else clampInt (-maxPanSubX) maxPanSubX rawPanSubX
  let panSubY : Int := if zBps <= (minZoomBps : Int) then 0 else clampInt (-maxPanSubY) maxPanSubY rawPanSubY
  let subToDev (s : Int) : Int :=
    if s >= 0 then (s * sc + 3840) / 7680
    else -(((-s) * sc + 3840) / 7680)
  let panDevX := subToDev panSubX
  let panDevY := subToDev panSubY
  let imgDevX : Int := (stageDevW - drawDevW) / 2 + panDevX
  let imgDevY : Int := (stageDevH - drawDevH) / 2 + panDevY
  { stageDevW, stageDevH, baseDevW, baseDevH, drawDevW, drawDevH,
    maxPanSubX, maxPanSubY, panSubX, panSubY, imgDevX, imgDevY }

/-- Percent-encode a local filesystem path into a standards-compliant `file://` URI (RFC 8089). -/
def formatFileUri (path : String) : String :=
  let encodeChar (c : Char) : String :=
    match c with
    | '%' => "%25"
    | ' ' => "%20"
    | '#' => "%23"
    | '?' => "%3F"
    | '\r' => "%0D"
    | '\n' => "%0A"
    | _ => String.singleton c
  "file://" ++ String.join (path.toList.map encodeChar)

/-- Format a list of non-empty local paths as an RFC 2483 `text/uri-list` payload (`\r\n`-terminated)
for Wayland clipboard sharing (`wl-copy --type text/uri-list`). -/
def formatFileUriList (paths : List String) : String :=
  let clean := paths.filter (!·.isEmpty)
  String.join (clean.map fun p => formatFileUri p ++ "\r\n")

structure ContextMenuState where
  sha : String
  x : Int
  y : Int
  deriving DecidableEq, Repr, Inhabited

structure CacheStats where
  tier0Count : Nat := 0
  tier0Bytes : Nat := 0
  tier1Count : Nat := 0
  tier1Bytes : Nat := 0
  origBytes : Nat := 0
  rgbaCount : Nat := 0
  rgbaBytes : Nat := 0
  maxRgbaBytes : Nat := 1024 * 1024 * 1024
  maxOrigBytes : Nat := 2048 * 1024 * 1024
  deriving DecidableEq, Repr, Inhabited

structure FolioState where
  theme : ThemeMode := .dark
  sidebarHidden : Bool := false
  shellLayout : LeanUI.Kit.AppShell.ShellLayoutState := {}
  selection : LeanUI.Kit.SelectionState String := {}
  kitContextMenu : Option LeanUI.Kit.ContextMenu.ContextMenuState := none
  kitPalette : LeanUI.Kit.CommandPalette.PaletteState :=
    { placeholder := "Search photos, cameras, recipes, tags, or commands…" }
  sourceFilter : SourceFilter := .all
  navSection : NavSection := .favorites
  activeTag : String := ""
  activeRecipe : String := ""
  searchQuery : String := ""
  contextMenu : Option ContextMenuState := none
  viewerSha : Option String := none
  viewerZoomPct : Nat := 100
  viewerZoomBps : Nat := 10000
  viewerPanX : Int := 0
  viewerPanY : Int := 0
  viewerPanSubX : Int := 0
  viewerPanSubY : Int := 0
  hudVisible : Bool := true
  viewerTexId : Option Nat := none
  cropActive : Bool := false
  cropBox : CropBox := {}
  cropPreset : CropPreset := .free
  inspectorOpen : Bool := false
  paletteOpen : Bool := false
  paletteQuery : String := ""
  tagPromptOpen : Bool := false
  tagDraft : String := ""
  videoPlaying : Bool := false
  videoMuted : Bool := false
  videoPosMs : Nat := 0
  videoDurationMs : Nat := 0
  rowHeightPx : Nat := 204
  scrollYSub : Nat := 0
  gridScroll : LeanUI.Kit.AppShell.ScrollPhysics := {}
  sidebarScroll : LeanUI.Kit.AppShell.ScrollPhysics := {}
  gridScrollbar : LeanUI.Kit.AppShell.OverlayScrollbarState := {}
  sidebarScrollbar : LeanUI.Kit.AppShell.OverlayScrollbarState := {}
  nowMs : Nat := 0
  daemonOnline : Bool := false
  demoMode : Bool := false
  deviceId : String := "folio-desktop"
  hubUrl : String := ""
  b2Remote : String := ""
  turbojpeg : Bool := false
  syncBusy : Bool := false
  stats : CatalogStats := {}
  cache : CacheStats := {}
  tags : List TagCount := []
  recipes : List RecipeCount := []
  months : List MonthSummary := []
  tiles : List PhotoTile := []
  statusMessage : String := "Starting Folio Photos..."
  deriving Repr, Inhabited

def findTileBySha (tiles : List PhotoTile) (sha : String) : Option PhotoTile :=
  tiles.find? (fun t => t.sha256 == sha)

def mapTileBySha (tiles : List PhotoTile) (sha : String) (f : PhotoTile → PhotoTile) : List PhotoTile :=
  tiles.map fun t => if t.sha256 == sha then f t else t

def tileMatchesQuery (q : String) (t : PhotoTile) : Bool :=
  let ql := q.trimAscii.toString.toLower
  if ql.isEmpty then true
  else
    let kindTok := if t.isVideo then "video videos" else "photo photos"
    let hay := s!"{t.stem} {t.ext} {kindTok} {t.cameraModel} {t.recipeFilm} {t.monthKey} {String.intercalate " " t.tags}".toLower
    (hay.splitOn ql).length > 1

def visibleTiles (s : FolioState) : List PhotoTile :=
  s.tiles.filter fun t =>
    let srcOk := s.sourceFilter.matchesSource t.source
    let navOk := match s.navSection with
      | .allPhotos => true
      | .favorites => t.favorite
      | .videos => t.isVideo
      | .recentEdits => t.hasEdits
      | .tags => s.activeTag.isEmpty || t.tags.any (fun tg => tg.toLower == s.activeTag.toLower)
      | .recipes => s.activeRecipe.isEmpty || t.recipeFilm == s.activeRecipe
      | .sync => true
    let tagOk := s.activeTag.isEmpty || t.tags.any (fun tg => tg.toLower == s.activeTag.toLower)
    let recOk := s.activeRecipe.isEmpty || t.recipeFilm == s.activeRecipe
    let qOk := tileMatchesQuery s.searchQuery t
    srcOk && navOk && tagOk && recOk && qOk

/-- Compute directional neighbor SHAs (`idx-2..idx+2`, excluding current) for lightbox prefetch. -/
def viewerNeighborShas (s : FolioState) : List String :=
  match s.viewerSha with
  | none => []
  | some cur =>
    let vis := visibleTiles s
    let rec findIdx (xs : List PhotoTile) (i : Nat) : Option Nat :=
      match xs with
      | [] => none
      | x :: rest => if x.sha256 == cur then some i else findIdx rest (i + 1)
    match findIdx vis 0 with
    | none => []
    | some idx =>
      let offsets : List Int := [1, 2, -1, -2]
      let n : Int := vis.length
      offsets.filterMap fun off =>
        let target : Int := (idx : Int) + off
        if target >= 0 && target < n then
          (vis[target.toNat]?).map (·.sha256)
        else
          none

/-- Return the up-to-9 `PhotoTile`s in the active Lightbox filmstrip window (`computeFilmstripWindow`). -/
def filmstripWindowTiles (s : FolioState) : List PhotoTile :=
  match s.viewerSha with
  | none => []
  | some cur =>
    let visArr := (visibleTiles s).toArray
    match visArr.findIdx? (·.sha256 == cur) with
    | none => []
    | some ci =>
      let (startIdx, count) := computeFilmstripWindow visArr.size ci
      if count <= 1 then []
      else Id.run do
        let mut out : Array PhotoTile := Array.mkEmpty count
        for k in [0:count] do
          if let some ft := visArr[startIdx + k]? then
            out := out.push ft
        return out.toList

inductive FolioAction where
  | toggleFavorite (sha : String)
  | rotateCw (sha : String)
  | rotateCcw (sha : String)
  | toggleCrop
  | applyCropPreset (preset : CropPreset)
  | setCropBox (box : CropBox)
  | saveCrop (sha : String)
  | resetEdits (sha : String)
  | zoomBy (delta : Int)
  | setZoomAt (targetPct : Nat) (anchorDx anchorDy maxPanX maxPanY : Int)
  | setZoomBpsAt (targetBps : Nat) (anchorSubX anchorSubY maxPanSubX maxPanSubY : Int)
  | panBy (dx dy maxPanX maxPanY : Int)
  | panBySub (dxSub dySub maxPanSubX maxPanSubY : Int)
  | setPanSub (panSubX panSubY maxPanSubX maxPanSubY : Int)
  | resetZoom
  | setHudVisible (visible : Bool)
  | toggleHud
  | toggleSidebar
  | toggleTheme
  | setSourceFilter (src : SourceFilter)
  | setNavSection (nav : NavSection)
  | setTagFilter (tag : String)
  | setRecipeFilter (film : String)
  | setSearchQuery (q : String)
  | openViewer (sha : String)
  | stepViewer (delta : Int)
  | toggleInspector
  | togglePalette
  | setPaletteQuery (q : String)
  | toggleTagPrompt
  | setTagDraft (draft : String)
  | addTagLocal (sha : String) (tag : String)
  | gridZoomBy (delta : Int)
  | setRowHeight (heightPx : Nat)
  | selectClick (sha : String) (shift cmdOrCtrl : Bool)
  | selectContextClick (sha : String)
  | selectAllVisible
  | clearSelection
  | batchSetFavorite (shas : List String) (fav : Bool)
  | batchAddTagLocal (shas : List String) (tag : String)
  | batchTrashLocal (shas : List String)
  | toggleVideoPlay
  | setVideoPlaying (playing : Bool)
  | toggleVideoMute
  | seekVideoTo (posMs : Nat)
  | seekVideoBy (deltaMs : Int)
  | escape
  deriving DecidableEq, Repr

def reduce (s : FolioState) (act : FolioAction) : FolioState :=
  match act with
  | .toggleFavorite sha =>
    let nextTiles := mapTileBySha s.tiles sha (fun t => { t with favorite := !t.favorite, pinnedOffline := !t.favorite })
    let favCount := (nextTiles.filter (·.favorite)).length
    let pinCount := (nextTiles.filter (·.pinnedOffline)).length
    { s with
      tiles := nextTiles
      stats := { s.stats with favorites := favCount, pinnedFavorites := pinCount } }
  | .rotateCw sha =>
    let nextTiles := mapTileBySha s.tiles sha (fun t => { t with rotateCw := rotateCwAngle t.rotateCw })
    { s with tiles := nextTiles }
  | .rotateCcw sha =>
    let nextTiles := mapTileBySha s.tiles sha (fun t => { t with rotateCw := rotateCcwAngle t.rotateCw })
    { s with tiles := nextTiles }
  | .toggleCrop =>
    let curTile := s.viewerSha.bind (findTileBySha s.tiles)
    if curTile.map (·.isVideo) |>.getD false then s
    else
      let nextActive := !s.cropActive
      let initBox := match curTile.bind (·.crop) with
        | some c => c
        | none =>
          if s.cropBox.isFull then { xM := 80, yM := 80, wM := 840, hM := 840 }
          else s.cropBox
      { s with
        cropActive := nextActive
        cropBox := if nextActive then initBox else s.cropBox
        viewerZoomPct := if nextActive then minZoomPct else s.viewerZoomPct
        viewerZoomBps := if nextActive then minZoomBps else s.viewerZoomBps
        viewerPanX := if nextActive then 0 else s.viewerPanX
        viewerPanY := if nextActive then 0 else s.viewerPanY
        viewerPanSubX := if nextActive then 0 else s.viewerPanSubX
        viewerPanSubY := if nextActive then 0 else s.viewerPanSubY
        hudVisible := true }
  | .applyCropPreset preset =>
    let curTile := s.viewerSha.bind (findTileBySha s.tiles)
    if curTile.map (·.isVideo) |>.getD false then s
    else
      let (w, h) := match curTile with
        | some t => t.effectiveDims
        | none => (3, 2)
      { s with
        cropActive := true
        cropPreset := preset
        cropBox := cropBoxForPreset preset w h }
  | .setCropBox box =>
    { s with
      cropActive := true
      cropPreset := .free
      cropBox := CropBox.clamp box }
  | .saveCrop sha =>
    let savedCrop := if s.cropBox.isFull then none else some (CropBox.clamp s.cropBox)
    let nextTiles := mapTileBySha s.tiles sha (fun t => { t with crop := savedCrop })
    { s with tiles := nextTiles, cropActive := false }
  | .resetEdits sha =>
    let nextTiles := mapTileBySha s.tiles sha (fun t => { t with rotateCw := 0, crop := none })
    { s with
      tiles := nextTiles
      cropActive := false
      cropPreset := .free
      cropBox := {} }
  | .zoomBy delta =>
    let next : Int := Int.ofNat s.viewerZoomPct + delta
    let clampedNat : Nat := if next < 0 then 0 else next.toNat
    let z := clampZoomPct clampedNat
    { s with
      viewerZoomPct := z
      viewerZoomBps := z * 100
      viewerPanX := if z <= minZoomPct then 0 else s.viewerPanX
      viewerPanY := if z <= minZoomPct then 0 else s.viewerPanY
      viewerPanSubX := if z <= minZoomPct then 0 else s.viewerPanSubX
      viewerPanSubY := if z <= minZoomPct then 0 else s.viewerPanSubY }
  | .setZoomAt targetPct anchorDx anchorDy maxPanX maxPanY =>
    let nextZ := clampZoomPct targetPct
    if nextZ <= minZoomPct then
      { s with viewerZoomPct := minZoomPct, viewerZoomBps := minZoomBps,
               viewerPanX := 0, viewerPanY := 0, viewerPanSubX := 0, viewerPanSubY := 0 }
    else
      let oldZ : Int := max (minZoomPct : Int) (Int.ofNat s.viewerZoomPct)
      let newZ : Int := Int.ofNat nextZ
      let rawPx : Int := anchorDx - ((anchorDx - s.viewerPanX) * newZ) / oldZ
      let rawPy : Int := anchorDy - ((anchorDy - s.viewerPanY) * newZ) / oldZ
      let limX := max 0 maxPanX
      let limY := max 0 maxPanY
      let px := clampInt (-limX) limX rawPx
      let py := clampInt (-limY) limY rawPy
      { s with
        viewerZoomPct := nextZ
        viewerZoomBps := nextZ * 100
        viewerPanX := px
        viewerPanY := py
        viewerPanSubX := px * 64
        viewerPanSubY := py * 64 }
  | .setZoomBpsAt targetBps anchorSubX anchorSubY maxPanSubX maxPanSubY =>
    let nextBps := clampZoomBps targetBps
    if nextBps <= minZoomBps then
      { s with viewerZoomPct := minZoomPct, viewerZoomBps := minZoomBps,
               viewerPanX := 0, viewerPanY := 0, viewerPanSubX := 0, viewerPanSubY := 0 }
    else
      let oldBps : Int := max (minZoomBps : Int) (Int.ofNat s.viewerZoomBps)
      let newBps : Int := Int.ofNat nextBps
      let rawSubX : Int := anchorSubX - ((anchorSubX - s.viewerPanSubX) * newBps) / oldBps
      let rawSubY : Int := anchorSubY - ((anchorSubY - s.viewerPanSubY) * newBps) / oldBps
      let limSubX := max 0 maxPanSubX
      let limSubY := max 0 maxPanSubY
      let pSubX := clampInt (-limSubX) limSubX rawSubX
      let pSubY := clampInt (-limSubY) limSubY rawSubY
      { s with
        viewerZoomPct := clampZoomPct ((nextBps + 50) / 100)
        viewerZoomBps := nextBps
        viewerPanX := pSubX / 64
        viewerPanY := pSubY / 64
        viewerPanSubX := pSubX
        viewerPanSubY := pSubY }
  | .panBy dx dy maxPanX maxPanY =>
    if s.viewerZoomPct <= minZoomPct && s.viewerZoomBps <= minZoomBps then
      { s with viewerPanX := 0, viewerPanY := 0, viewerPanSubX := 0, viewerPanSubY := 0 }
    else
      let limX := max 0 maxPanX
      let limY := max 0 maxPanY
      let px := clampInt (-limX) limX (s.viewerPanX + dx)
      let py := clampInt (-limY) limY (s.viewerPanY + dy)
      { s with
        viewerPanX := px
        viewerPanY := py
        viewerPanSubX := px * 64
        viewerPanSubY := py * 64 }
  | .panBySub dxSub dySub maxPanSubX maxPanSubY =>
    if s.viewerZoomBps <= minZoomBps then
      { s with viewerPanX := 0, viewerPanY := 0, viewerPanSubX := 0, viewerPanSubY := 0 }
    else
      let limSubX := max 0 maxPanSubX
      let limSubY := max 0 maxPanSubY
      let pSubX := clampInt (-limSubX) limSubX (s.viewerPanSubX + dxSub)
      let pSubY := clampInt (-limSubY) limSubY (s.viewerPanSubY + dySub)
      { s with
        viewerPanX := pSubX / 64
        viewerPanY := pSubY / 64
        viewerPanSubX := pSubX
        viewerPanSubY := pSubY }
  | .setPanSub panSubX panSubY maxPanSubX maxPanSubY =>
    if s.viewerZoomBps <= minZoomBps then
      { s with viewerPanX := 0, viewerPanY := 0, viewerPanSubX := 0, viewerPanSubY := 0 }
    else
      let limSubX := max 0 maxPanSubX
      let limSubY := max 0 maxPanSubY
      let pSubX := clampInt (-limSubX) limSubX panSubX
      let pSubY := clampInt (-limSubY) limSubY panSubY
      { s with
        viewerPanX := pSubX / 64
        viewerPanY := pSubY / 64
        viewerPanSubX := pSubX
        viewerPanSubY := pSubY }
  | .resetZoom =>
    { s with viewerZoomPct := minZoomPct, viewerZoomBps := minZoomBps,
             viewerPanX := 0, viewerPanY := 0, viewerPanSubX := 0, viewerPanSubY := 0 }
  | .setHudVisible vis =>
    { s with hudVisible := vis }
  | .toggleHud =>
    { s with hudVisible := !s.hudVisible }
  | .toggleSidebar =>
    { s with sidebarHidden := !s.sidebarHidden }
  | .toggleTheme =>
    { s with theme := match s.theme with | .dark => .light | .light => .dark }
  | .setSourceFilter src =>
    let clearRec := src != .fuji
    let nextNav := if clearRec && s.navSection == .recipes then .allPhotos else s.navSection
    { s with
      sourceFilter := src
      activeRecipe := if clearRec then "" else s.activeRecipe
      navSection := nextNav
      scrollYSub := 0
      gridScroll := s.gridScroll.resetKeepingGain }
  | .setNavSection nav =>
    let clearTag := match nav with | .tags => s.activeTag | _ => ""
    let clearRec := match nav with | .recipes => s.activeRecipe | _ => ""
    { s with
      navSection := nav
      activeTag := clearTag
      activeRecipe := clearRec
      paletteOpen := false
      scrollYSub := 0
      gridScroll := s.gridScroll.resetKeepingGain }
  | .setTagFilter tag =>
    if s.activeTag == tag then
      { s with activeTag := "", navSection := .allPhotos, scrollYSub := 0, gridScroll := s.gridScroll.resetKeepingGain }
    else
      { s with activeTag := tag, activeRecipe := "", navSection := .tags, scrollYSub := 0, gridScroll := s.gridScroll.resetKeepingGain }
  | .setRecipeFilter film =>
    if s.activeRecipe == film then
      { s with activeRecipe := "", navSection := .allPhotos, scrollYSub := 0, gridScroll := s.gridScroll.resetKeepingGain }
    else
      { s with activeRecipe := film, activeTag := "", navSection := .recipes, scrollYSub := 0, gridScroll := s.gridScroll.resetKeepingGain }
  | .setSearchQuery q =>
    { s with searchQuery := q, scrollYSub := 0, gridScroll := s.gridScroll.resetKeepingGain }
  | .openViewer sha =>
    let curTile := findTileBySha s.tiles sha
    let initCrop := curTile.bind (·.crop) |>.getD {}
    let durMs := curTile.map (·.durationMs) |>.getD 0
    { s with
      viewerSha := some sha
      viewerZoomPct := minZoomPct
      viewerZoomBps := minZoomBps
      viewerPanX := 0
      viewerPanY := 0
      viewerPanSubX := 0
      viewerPanSubY := 0
      hudVisible := true
      viewerTexId := none
      cropActive := false
      cropBox := initCrop
      videoPlaying := false
      videoPosMs := 0
      videoDurationMs := durMs
      paletteOpen := false
      tagPromptOpen := false }
  | .stepViewer delta =>
    match s.viewerSha with
    | none => s
    | some cur =>
      let vis := visibleTiles s
      let rec idxOf (xs : List PhotoTile) (i : Nat) : Option Nat :=
        match xs with
        | [] => none
        | x :: rest => if x.sha256 == cur then some i else idxOf rest (i + 1)
      match idxOf vis 0 with
      | none => s
      | some idx =>
        if vis.isEmpty then s
        else
          let n := vis.length
          let nextIdx :=
            if delta < 0 then
              if idx == 0 then n - 1 else idx - 1
            else
              (idx + 1) % n
          match vis[nextIdx]? with
          | some next =>
            { s with
              viewerSha := some next.sha256
              viewerZoomPct := minZoomPct
              viewerZoomBps := minZoomBps
              viewerPanX := 0
              viewerPanY := 0
              viewerPanSubX := 0
              viewerPanSubY := 0
              hudVisible := true
              viewerTexId := none
              cropActive := false
              videoPlaying := false
              videoPosMs := 0
              videoDurationMs := next.durationMs
              cropBox := next.crop.getD {} }
          | none => s
  | .toggleInspector =>
    { s with inspectorOpen := !s.inspectorOpen }
  | .togglePalette =>
    let nextOpen := !s.paletteOpen
    { s with
      paletteOpen := nextOpen
      paletteQuery := ""
      kitPalette := if nextOpen then s.kitPalette.openFresh else s.kitPalette.close }
  | .setPaletteQuery q =>
    { s with paletteQuery := q, kitPalette := { s.kitPalette with query := q, selectedIdx := 0 } }
  | .toggleTagPrompt =>
    { s with tagPromptOpen := !s.tagPromptOpen, tagDraft := "" }
  | .setTagDraft d =>
    { s with tagDraft := d }
  | .addTagLocal sha tag =>
    let clean := tag.trimAscii.toString.toLower
    if clean.isEmpty then { s with tagPromptOpen := false, tagDraft := "" }
    else
      let nextTiles := mapTileBySha s.tiles sha fun t =>
        if t.tags.contains clean then t else { t with tags := t.tags ++ [clean] }
      let hasTag := s.tags.any (fun tc => tc.tag == clean)
      let nextTags :=
        if hasTag then
          s.tags.map fun tc => if tc.tag == clean then { tc with count := tc.count + 1 } else tc
        else
          s.tags ++ [{ tag := clean, count := 1 }]
      { s with tiles := nextTiles, tags := nextTags, tagPromptOpen := false, tagDraft := "" }
  | .gridZoomBy delta =>
    let next : Int := Int.ofNat s.rowHeightPx + delta
    let clampedNat : Nat := if next < 0 then 0 else next.toNat
    { s with rowHeightPx := clampRowHeight clampedNat }
  | .setRowHeight h =>
    { s with rowHeightPx := clampRowHeight h }
  | .selectClick sha shift cmdOrCtrl =>
    let order := (visibleTiles s).map (·.sha256)
    let nextSel :=
      if shift then s.selection.shiftClick order sha
      else if cmdOrCtrl then s.selection.toggleClick sha
      else s.selection.plainClick sha
    { s with selection := nextSel }
  | .selectContextClick sha =>
    { s with selection := s.selection.contextClick sha }
  | .selectAllVisible =>
    let ids := (visibleTiles s).map (·.sha256)
    { s with
      selection :=
        { selected := ids
          primary := ids.head?
          anchor := ids.head? } }
  | .clearSelection =>
    { s with selection := {} }
  | .batchSetFavorite shas fav =>
    let nextTiles := s.tiles.map fun t =>
      if shas.contains t.sha256 then { t with favorite := fav, pinnedOffline := fav } else t
    let favCount := (nextTiles.filter (·.favorite)).length
    let pinCount := (nextTiles.filter (·.pinnedOffline)).length
    { s with
      tiles := nextTiles
      stats := { s.stats with favorites := favCount, pinnedFavorites := pinCount } }
  | .batchAddTagLocal shas tag =>
    let clean := tag.trimAscii.toString.toLower
    if clean.isEmpty || shas.isEmpty then s
    else Id.run do
      let mut addedCount := 0
      let mut outTiles : Array PhotoTile := #[]
      for t in s.tiles do
        if shas.contains t.sha256 && !t.tags.contains clean then
          addedCount := addedCount + 1
          outTiles := outTiles.push { t with tags := t.tags ++ [clean] }
        else
          outTiles := outTiles.push t
      let hasTag := s.tags.any (fun tc => tc.tag == clean)
      let nextTags :=
        if addedCount == 0 then s.tags
        else if hasTag then
          s.tags.map fun tc => if tc.tag == clean then { tc with count := tc.count + addedCount } else tc
        else
          s.tags ++ [{ tag := clean, count := addedCount }]
      return { s with tiles := outTiles.toList, tags := nextTags, tagPromptOpen := false, tagDraft := "" }
  | .batchTrashLocal shas =>
    let nextTiles := s.tiles.filter (fun t => !shas.contains t.sha256)
    let closeViewer := match s.viewerSha with | some v => shas.contains v | none => false
    { s with
      contextMenu := none
      kitContextMenu := none
      selection := {}
      tiles := nextTiles
      viewerSha := if closeViewer then none else s.viewerSha
      videoPlaying := if closeViewer then false else s.videoPlaying
      viewerTexId := if closeViewer then none else s.viewerTexId }
  | .toggleVideoPlay =>
    let curTile := s.viewerSha.bind (findTileBySha s.tiles)
    let dur := max s.videoDurationMs (curTile.map (·.durationMs) |>.getD 0)
    let nextPlay := !s.videoPlaying
    let restartPos := if nextPlay && dur > 0 && s.videoPosMs >= dur then 0 else s.videoPosMs
    { s with videoPlaying := nextPlay, videoPosMs := restartPos, videoDurationMs := dur, hudVisible := true }
  | .setVideoPlaying p =>
    { s with videoPlaying := p, hudVisible := true }
  | .toggleVideoMute =>
    { s with videoMuted := !s.videoMuted, hudVisible := true }
  | .seekVideoTo posMs =>
    let curTile := s.viewerSha.bind (findTileBySha s.tiles)
    let dur := max s.videoDurationMs (curTile.map (·.durationMs) |>.getD 0)
    let clamped := if dur > 0 then min dur posMs else posMs
    { s with videoPosMs := clamped, videoDurationMs := dur, hudVisible := true }
  | .seekVideoBy deltaMs =>
    let curTile := s.viewerSha.bind (findTileBySha s.tiles)
    let dur := max s.videoDurationMs (curTile.map (·.durationMs) |>.getD 0)
    let raw : Int := Int.ofNat s.videoPosMs + deltaMs
    let nonNeg : Nat := if raw < 0 then 0 else raw.toNat
    let clamped := if dur > 0 then min dur nonNeg else nonNeg
    { s with videoPosMs := clamped, videoDurationMs := dur, hudVisible := true }
  | .escape =>
    if s.contextMenu.isSome || s.kitContextMenu.isSome then
      { s with contextMenu := none, kitContextMenu := none }
    else if s.tagPromptOpen then
      { s with tagPromptOpen := false, tagDraft := "" }
    else if s.paletteOpen || s.kitPalette.isOpen then
      { s with paletteOpen := false, paletteQuery := "", kitPalette := s.kitPalette.close }
    else if s.cropActive then
      { s with cropActive := false }
    else if s.viewerSha.isSome && s.inspectorOpen then
      { s with inspectorOpen := false }
    else if s.viewerSha.isSome && (s.viewerZoomPct > minZoomPct || s.viewerZoomBps > minZoomBps) then
      { s with viewerZoomPct := minZoomPct, viewerZoomBps := minZoomBps,
               viewerPanX := 0, viewerPanY := 0, viewerPanSubX := 0, viewerPanSubY := 0, hudVisible := true }
    else if s.viewerSha.isSome then
      { s with viewerSha := none, viewerTexId := none, viewerZoomPct := minZoomPct, viewerZoomBps := minZoomBps,
               viewerPanX := 0, viewerPanY := 0, viewerPanSubX := 0, viewerPanSubY := 0,
               hudVisible := true, inspectorOpen := false, videoPlaying := false, videoPosMs := 0 }
    else if !s.selection.selected.isEmpty then
      { s with selection := {} }
    else
      { s with searchQuery := "", activeTag := "", activeRecipe := "" }

end FolioDesktop
