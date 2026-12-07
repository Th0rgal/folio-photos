import Std.Data.HashMap
import Std.Data.HashSet
import LeanUI.Defs
import LeanUI.Kernel
import LeanUI.Text
import LeanUI.Vulkan
import LeanUI.Runtime
import FolioDesktop.Theme
import FolioDesktop.State
import FolioDesktop.GridLayout
import FolioDesktop.Rpc
import FolioDesktop.Ui
/-!
# FolioDesktop.Main — Pure Lean 4 `LeanUI` live Wayland + Vulkan application for Folio Photos

Supports:
- Interactive Wayland + Vulkan window (`--dark` / `--light`, `--demo`, `--no-gpu`, `--width`, `--height`)
  with separated Thumbnail (`512` slots) and Viewer (`24` slots) atomic LRU caches keyed by exact
  string path (eliminating slot recycling corruption), directional neighbor prefetch (`idx-2..idx+2`),
  procedural supersampled 3D ruby-red glass heart asset, exact frame-synchronized click hit maps,
  debounced Hi-Res zoom sharpening, and Unix-socket RPC to `folio-photosd`.
- `--self-test`: verifies Orb theme tokens, justified & grouped layout invariants, float formatting,
  effective aspect dimensions, reducer transitions, and bounded LRU slot eviction/recycling.
- `--headless-golden <out.png>`: renders deterministic RGBA8 PNG golden screenshots (`--dark` / `--light`).
-/
namespace FolioDesktop

open LeanUI

-- =============================================================================
-- Procedural 3D Ruby-Red Glass Heart (`96×96` premultiplied RGBA8, slot 0)
-- =============================================================================

private def clamp01 (x : Float) : Float :=
  if x < 0.0 then 0.0 else if x > 1.0 then 1.0 else x

/-- Inigo Quilez exact analytical heart signed distance function in normalized `(u, v) ∈ [-1, 1]²`. -/
private def sdHeartNorm (u v : Float) : Float :=
  let hx := Float.abs (u * 0.72)
  let hy := 0.54 - v * 0.72
  if hx + hy > 1.0 then
    let dx := hx - 0.25
    let dy := hy - 0.75
    Float.sqrt (dx * dx + dy * dy) - 0.35355339
  else
    let d1 := hx * hx + (hy - 1.0) * (hy - 1.0)
    let m := 0.5 * (if hx + hy > 0.0 then hx + hy else 0.0)
    let d2 := (hx - m) * (hx - m) + (hy - m) * (hy - m)
    let mn := if d1 < d2 then d1 else d2
    let sgn := if hx - hy >= 0.0 then 1.0 else -1.0
    Float.sqrt mn * sgn

/-- Synthesize a clean, Apple Photos SF-Symbols–inspired `96×96` premultiplied RGBA8 crimson heart:
crisp anti-aliased silhouette with a subtle vertical red gradient and zero heavy 3D gloss. -/
private def makeGlassHeartBuffer (sz : Nat := 96) : Text.ImageBuffer := Id.run do
  let mut bytes := ByteArray.emptyWithCapacity (sz * sz * 4)
  let invHalf : Float := 2.0 / sz.toFloat
  for py in [0:sz] do
    let v := (py.toFloat + 0.5) * invHalf - 1.0
    for px in [0:sz] do
      let u := (px.toFloat + 0.5) * invHalf - 1.0
      let d := sdHeartNorm u v
      let cov := clamp01 ((0.012 - d) / 0.024)
      if cov <= 0.001 then
        bytes := bytes.push 0 |>.push 0 |>.push 0 |>.push 0
      else
        -- Clean Apple Crimson vertical gradient (#FF3B5C top → #DF2446 bottom)
        let gradY := clamp01 ((v + 0.65) / 1.35)
        let rF := 255.0 * (1.0 - gradY) + 223.0 * gradY
        let gF := 59.0 * (1.0 - gradY) + 36.0 * gradY
        let bF := 92.0 * (1.0 - gradY) + 70.0 * gradY
        let premR := clamp01 ((rF / 255.0) * cov)
        let premG := clamp01 ((gF / 255.0) * cov)
        let premB := clamp01 ((bF / 255.0) * cov)
        bytes := bytes.push ((premR * 255.0 + 0.5).toUInt32.toUInt8)
          |>.push ((premG * 255.0 + 0.5).toUInt32.toUInt8)
          |>.push ((premB * 255.0 + 0.5).toUInt32.toUInt8)
          |>.push ((cov * 255.0 + 0.5).toUInt32.toUInt8)
  return { width := sz, height := sz, rgba := bytes, hasAlpha := true }

/-- Synthesize a crisp `96×96` premultiplied RGBA8 Apple SF-Symbols–style outline heart
for the unfavorited state, sharing the exact smooth heart silhouette of `makeGlassHeartBuffer`. -/
private def makeOutlineHeartBuffer (sz : Nat := 96) : Text.ImageBuffer := Id.run do
  let mut bytes := ByteArray.emptyWithCapacity (sz * sz * 4)
  let invHalf : Float := 2.0 / sz.toFloat
  for py in [0:sz] do
    let v := (py.toFloat + 0.5) * invHalf - 1.0
    for px in [0:sz] do
      let u := (px.toFloat + 0.5) * invHalf - 1.0
      let d := sdHeartNorm u v
      let ringDist := Float.abs (d + 0.042)
      let strokeCov := clamp01 ((0.040 - ringDist) / 0.022)
      let alpha := clamp01 (strokeCov * 0.80)
      if alpha <= 0.002 then
        bytes := bytes.push 0 |>.push 0 |>.push 0 |>.push 0
      else
        let c := min 255 ((245.0 * alpha + 0.5).toUInt32.toNat)
        let a := min 255 ((255.0 * alpha + 0.5).toUInt32.toNat)
        bytes := bytes.push c.toUInt8 |>.push c.toUInt8 |>.push c.toUInt8 |>.push a.toUInt8
  return { width := sz, height := sz, rgba := bytes, hasAlpha := true }

-- =============================================================================
-- Bounded LRU Texture Slot Cache + Separated Atomic ImageBank
-- =============================================================================

structure ImageLruCache where
  spec : ImageLruSpec := { maxSlots := 256 }
  buffers : Array Text.ImageBuffer := #[]
  gen : Nat := 0
  deriving Inhabited

def ImageLruCache.insertOrTouchBuffer (c : ImageLruCache) (key : String) (buf : Text.ImageBuffer) :
    ImageLruCache × Nat × Option String :=
  let (spec', slot, evicted) := c.spec.touchOrInsert key
  let buffers' :=
    if slot < c.buffers.size then
      c.buffers.set! slot buf
    else
      c.buffers.push buf
  ({ spec := spec', buffers := buffers', gen := c.gen + 1 }, slot, evicted)

/-- Slot-partitioned, atomic texture bank separating:
- Static UI textures (`slot 0`: 3D glass heart, never evicted)
- Thumbnail LRU (`slots 1..512`, `maxSlots = 512`)
- Lightbox full-res LRU (`slots 513..536`, `maxSlots = 24`)
Lookups always resolve by exact string cache key via `keyToSlot` so recycled slots never corrupt tiles. -/
structure ImageBank where
  thumbOffset : Nat := 2
  thumbLru : ImageLruSpec := { maxSlots := 768 }
  viewerOffset : Nat := 770
  viewerLru : ImageLruSpec := { maxSlots := 24 }
  buffers : Array Text.ImageBuffer := #[makeGlassHeartBuffer 96, makeOutlineHeartBuffer 96]
  keyToSlot : Std.HashMap String Nat := {}
  gen : Nat := 1
  deriving Inhabited

private def ensureBufSlot (arr : Array Text.ImageBuffer) (slot : Nat) (buf : Text.ImageBuffer) :
    Array Text.ImageBuffer := Id.run do
  let mut a := arr
  while a.size <= slot do
    a := a.push {}
  return a.set! slot buf

def ImageBank.lookup (b : ImageBank) (key : String) : Option Nat :=
  b.keyToSlot[key]?

def ImageBank.touchKey (b : ImageBank) (key : String) (isViewer : Bool) : ImageBank × Option Nat :=
  match b.keyToSlot[key]? with
  | none => (b, none)
  | some slot =>
    if isViewer then
      let (lru', _, _) := b.viewerLru.touchOrInsert key
      ({ b with viewerLru := lru' }, some slot)
    else
      let (lru', _, _) := b.thumbLru.touchOrInsert key
      ({ b with thumbLru := lru' }, some slot)

def ImageBank.insertBuffer (b : ImageBank) (key : String) (buf : Text.ImageBuffer) (isViewer : Bool) :
    ImageBank × Nat :=
  let (lru', relSlot, evicted?) :=
    if isViewer then b.viewerLru.touchOrInsert key
    else b.thumbLru.touchOrInsert key
  let absSlot := (if isViewer then b.viewerOffset else b.thumbOffset) + relSlot
  let buffers' := ensureBufSlot b.buffers absSlot buf
  let map1 := match evicted? with
    | some evKey => b.keyToSlot.erase evKey
    | none => b.keyToSlot
  let map2 := map1.insert key absSlot
  let next : ImageBank :=
    if isViewer then
      { b with viewerLru := lru', buffers := buffers', keyToSlot := map2, gen := b.gen + 1 }
    else
      { b with thumbLru := lru', buffers := buffers', keyToSlot := map2, gen := b.gen + 1 }
  (next, absSlot)

private def loadRgbaIntoBank (bankRef : IO.Ref ImageBank) (path : String) (w h : Nat)
    (isViewer : Bool := false) : IO (Option Nat) := do
  if path.isEmpty || w == 0 || h == 0 then return none
  let hit ← bankRef.modifyGet fun cur =>
    let (next, s) := cur.touchKey path isViewer
    (s, next)
  if hit.isSome then return hit
  try
    let bytes ← IO.FS.readBinFile path
    if bytes.size < w * h * 4 then return none
    let buf : Text.ImageBuffer := { width := w, height := h, rgba := bytes, hasAlpha := false }
    let slot ← bankRef.modifyGet fun cur =>
      let (next, s) := cur.insertBuffer path buf isViewer
      (s, next)
    return some slot
  catch _ =>
    return none

-- =============================================================================
-- Procedural Photographic Demo Buffers (for `--demo`, offline fallback, `--headless-golden`)
-- =============================================================================

/-- Synthesize a warm, film-inspired RGBA8 photographic scene buffer for demo/golden rendering. -/
private def makeDemoPhotoBuffer (variant : Nat) (w h : Nat) : Text.ImageBuffer := Id.run do
  let mut bytes := ByteArray.emptyWithCapacity (w * h * 4)
  let (tR, tG, tB, mR, mG, mB, bR, bG, bB, sx, sy, aR, aG, aB) :
      (Nat × Nat × Nat × Nat × Nat × Nat × Nat × Nat × Nat × Nat × Nat × Nat × Nat × Nat) :=
    match variant % 8 with
    | 0 => (28, 34, 48, 138, 86, 68, 30, 26, 28, 68, 42, 232, 168, 96)   -- Kyoto dusk Classic Neg
    | 1 => (42, 56, 70, 118, 126, 132, 34, 38, 42, 35, 30, 198, 184, 152) -- Classic Chrome architecture
    | 2 => (62, 46, 36, 156, 112, 74, 42, 32, 26, 52, 46, 224, 174, 118)  -- Warm cafe amber
    | 3 => (36, 78, 108, 96, 148, 166, 26, 52, 68, 72, 34, 238, 212, 168) -- Coastal Reala Ace
    | 4 => (52, 72, 92, 182, 156, 128, 48, 44, 40, 28, 36, 240, 204, 154) -- Golden cliffside
    | 5 => (38, 38, 40, 124, 124, 126, 22, 22, 24, 62, 38, 214, 214, 210) -- Acros + Ye monochrome
    | 6 => (44, 52, 42, 116, 128, 98, 28, 34, 28, 48, 28, 216, 196, 144)  -- Forest portrait bokeh
    | _ => (84, 48, 42, 186, 118, 76, 36, 28, 32, 55, 44, 244, 188, 108)  -- Nostalgic Neg autumn
  let sunX := (w * sx) / 100
  let sunY := (h * sy) / 100
  let horizonY := (h * 58) / 100
  for y in [0:h] do
    let inSky := y < horizonY
    for x in [0:w] do
      let (baseR, baseG, baseB) :=
        if inSky then
          let t := (y * 255) / max 1 horizonY
          ((tR * (255 - t) + mR * t) / 255,
           (tG * (255 - t) + mG * t) / 255,
           (tB * (255 - t) + mB * t) / 255)
        else
          let dy := y - horizonY
          let span := max 1 (h - horizonY)
          let t := (dy * 255) / span
          let ridge := ((x * 7 + variant * 19) % 23) / 3
          if dy < 8 + ridge then
            (bR / 2 + 12, bG / 2 + 12, bB / 2 + 14)
          else
            ((mR * (255 - t) + bR * t) / 255,
             (mG * (255 - t) + bG * t) / 255,
             (mB * (255 - t) + bB * t) / 255)
      let dxS := if x >= sunX then x - sunX else sunX - x
      let dyS := if y >= sunY then y - sunY else sunY - y
      let dist2 := dxS * dxS + dyS * dyS
      let glow := if dist2 < 1200 then (1200 - dist2) / 14 else 0
      let grain := ((x * 13 + y * 29 + variant * 7) % 7)
      let r := min 255 (baseR + (aR * glow) / 255 + grain)
      let g := min 255 (baseG + (aG * glow) / 255 + grain)
      let b := min 255 (baseB + (aB * glow) / 255 + grain)
      bytes := bytes.push r.toUInt8 |>.push g.toUInt8 |>.push b.toUInt8 |>.push 255
  return { width := w, height := h, rgba := bytes, hasAlpha := false }

private def populateDemoBank (bankRef : IO.Ref ImageBank) (tiles : List PhotoTile) :
    IO (List PhotoTile) := do
  let mut out : Array PhotoTile := #[]
  let mut idx := 0
  for t in tiles do
    let key := s!"demo://{t.sha256}"
    let (bw, bh) :=
      if t.heightPx > t.widthPx then (160, 240)
      else if t.widthPx * 10 > t.heightPx * 16 then (256, 144)
      else (240, 160)
    let buf := makeDemoPhotoBuffer idx bw bh
    let slot ← bankRef.modifyGet fun cur =>
      let (next, s) := cur.insertBuffer key buf false
      (s, next)
    out := out.push { t with texId := some slot, thumbPath := key, thumbW := bw, thumbH := bh, thumbRotateCw := t.rotateCw }
    idx := idx + 1
  return out.toList

private def attachThumbsToTiles (bankRef : IO.Ref ImageBank) (tiles : List PhotoTile)
    (maxLoad : Nat := 360) : IO (List PhotoTile) := do
  let mut out : Array PhotoTile := Array.mkEmpty tiles.length
  let mut loaded : Nat := 0
  for t in tiles do
    if loaded < maxLoad && !t.thumbPath.isEmpty && t.thumbW > 0 && t.thumbH > 0 then
      let tid ← loadRgbaIntoBank bankRef t.thumbPath t.thumbW t.thumbH false
      if tid.isSome then loaded := loaded + 1
      out := out.push { t with texId := tid, thumbRotateCw := t.rotateCw }
    else
      out := out.push { t with texId := none, thumbRotateCw := t.rotateCw }
  return out.toList

private def demoStateWithBank (mode : ThemeMode) (bankRef : IO.Ref ImageBank) : IO FolioState := do
  let demo := curatedDemoLibrary
  let tilesWithImg ← populateDemoBank bankRef demo.tiles
  return {
    theme := mode
    daemonOnline := false
    demoMode := true
    deviceId := "folio-desktop"
    b2Remote := "b2:folio-photos-vault"
    turbojpeg := true
    stats := demo.stats
    tags := demo.tags
    recipes := demo.recipes
    months := demo.months
    tiles := tilesWithImg
    statusMessage := "Curated demo library · daemon offline" }

-- =============================================================================
-- Async Background Commands & Updates
-- =============================================================================

inductive BgCommand where
  | refreshAll (demoForced : Bool)
  | renderLightbox (sha : String) (maxEdge : Nat) (prefetch : List String)
  | toggleFavorite (sha : String)
  | setEdit (sha : String) (rotateCw : Nat) (crop : Option CropBox)
  | addTag (sha : String) (tag : String)
  | copyClipboard (sha : String)
  | openInFolder (tile : PhotoTile)
  | saveAs (tile : PhotoTile)
  | copyText (txt : String)
  | setHidden (sha : String) (hidden : Bool)
  | syncNow
  | loadViewportThumbs (shas : List String)
  | clearCache
  | warmThumbs
  deriving Repr

inductive BgUpdate where
  | status (st : StatusResponse)
  | library (lib : LibraryResponse) (isDemo : Bool)
  | photoRendered (sha : String) (texKey : String) (texSlot : Option Nat) (asset : Option PhotoTile)
  | thumbsReady (items : List (String × String × Nat × Nat × Option Nat))
  | cacheUpdated (cache : CacheStats) (msg : String)
  | systemTheme (mode : ThemeMode)
  | syncFinished (msg : String)
  | message (msg : String)
  | syncBusy (busy : Bool)

private def pushUpdate (qRef : IO.Ref (Array BgUpdate)) (notify : IO Unit) (u : BgUpdate) : IO Unit := do
  qRef.modify (·.push u)
  notify

private def spawnCommand (cmd : BgCommand) (qRef : IO.Ref (Array BgUpdate))
    (bankRef : IO.Ref ImageBank) (inFlightRef : IO.Ref (Std.HashSet String))
    (failedRef : IO.Ref (Std.HashSet String)) (notify : IO Unit) : IO Unit := do
  let _ ← IO.asTask (prio := .dedicated) do
    match cmd with
    | .refreshAll demoForced =>
      if demoForced then
        let demo := curatedDemoLibrary
        let tiles ← populateDemoBank bankRef demo.tiles
        pushUpdate qRef notify (.library { demo with tiles := tiles } true)
      else
        match ← fetchStatus with
        | .ok st =>
          pushUpdate qRef notify (.status st)
          -- Stage 1: instant first screen (120 newest tiles, <150ms) so the grid renders immediately.
          match ← fetchLibrary .all false "" "" "" 120 320 with
          | .ok fastLib =>
            let fastTiles ← attachThumbsToTiles bankRef fastLib.tiles 120
            pushUpdate qRef notify (.library { fastLib with tiles := fastTiles } false)
          | .error _ => pure ()
          -- Stage 2: load full catalog (capped to 360 pre-loaded textures so the 512-slot LRU never evicts top tiles).
          match ← fetchLibrary .all false "" "" "" 5000 320 with
          | .ok lib =>
            let tiles ← attachThumbsToTiles bankRef lib.tiles 360
            pushUpdate qRef notify (.library { lib with tiles := tiles } false)
            -- If any top tiles were still warming thumbnails in the background, do up to 2 quiet
            -- follow-up passes so freshly hydrated B2/local thumbnails appear automatically.
            let mut missing := (tiles.take 40).filter (·.thumbPath.isEmpty) |>.length
            for _ in [0:2] do
              if missing > 0 then
                IO.sleep 2000
                if let .ok lib2 ← fetchLibrary .all false "" "" "" 5000 320 then
                  let tiles2 ← attachThumbsToTiles bankRef lib2.tiles 360
                  let missing2 := (tiles2.take 40).filter (·.thumbPath.isEmpty) |>.length
                  if missing2 < missing then
                    pushUpdate qRef notify (.library { lib2 with tiles := tiles2 } false)
                    missing := missing2
                  else
                    missing := 0
          | .error err =>
            pushUpdate qRef notify (.message s!"Library error: {err}")
        | .error _ =>
          let demo := curatedDemoLibrary
          let tiles ← populateDemoBank bankRef demo.tiles
          pushUpdate qRef notify (.library { demo with tiles := tiles } true)
    | .renderLightbox sha maxEdge prefetch =>
      match ← renderPhoto sha maxEdge prefetch with
      | .ok resp =>
        let slot ← loadRgbaIntoBank bankRef resp.rgbaPath resp.width resp.height true
        pushUpdate qRef notify (.photoRendered resp.sha256 resp.rgbaPath slot resp.asset)
      | .error _ =>
        pure ()
    | .toggleFavorite sha =>
      match ← rpcToggleFavorite sha with
      | .ok fav =>
        pushUpdate qRef notify (.message (if fav then "Added to Favorites & Offline Vault" else "Removed from Favorites"))
      | .error _ =>
        pure ()
    | .setEdit sha rot crop =>
      match ← rpcSetEdit sha rot crop with
      | .ok () =>
        pushUpdate qRef notify (.message s!"Saved edit ({rot % 360}°)")
        match ← renderPhoto sha 2048 [] with
        | .ok resp =>
          let slot ← loadRgbaIntoBank bankRef resp.rgbaPath resp.width resp.height true
          pushUpdate qRef notify (.photoRendered resp.sha256 resp.rgbaPath slot resp.asset)
        | .error _ => pure ()
      | .error _ =>
        pure ()
    | .addTag sha tag =>
      match ← rpcAddTag sha tag with
      | .ok () => pushUpdate qRef notify (.message s!"Tagged #{tag}")
      | .error _ => pure ()
    | .copyClipboard sha =>
      match ← rpcCopyToClipboard sha with
      | .ok bytes => pushUpdate qRef notify (.message s!"Copied edited JPEG to clipboard ({Ui.formatBytes bytes})")
      | .error err => pushUpdate qRef notify (.message s!"Copy: {err}")
    | .openInFolder tile =>
      match ← openInFolder tile with
      | .ok msg => pushUpdate qRef notify (.message msg)
      | .error err => pushUpdate qRef notify (.message s!"Open folder: {err}")
    | .saveAs tile =>
      match ← savePhotoAs tile with
      | .ok msg => pushUpdate qRef notify (.message msg)
      | .error err => pushUpdate qRef notify (.message s!"Save As: {err}")
    | .copyText txt =>
      match ← copyTextToClipboard txt with
      | .ok msg => pushUpdate qRef notify (.message msg)
      | .error err => pushUpdate qRef notify (.message err)
    | .setHidden sha hidden =>
      match ← rpcSetHidden sha hidden with
      | .ok _ => pushUpdate qRef notify (.message (if hidden then "Moved photo to Trash (30d)" else "Restored photo"))
      | .error err => pushUpdate qRef notify (.message s!"Trash: {err}")
    | .syncNow =>
      pushUpdate qRef notify (.syncBusy true)
      match ← rpcSyncNow with
      | .ok summary =>
        pushUpdate qRef notify (.syncBusy false)
        pushUpdate qRef notify (.syncFinished summary)
        if let .ok st ← fetchStatus then
          pushUpdate qRef notify (.status st)
        failedRef.set {}
        if let .ok lib ← fetchLibrary .all false "" "" "" 5000 320 then
          let tiles ← attachThumbsToTiles bankRef lib.tiles 360
          pushUpdate qRef notify (.library { lib with tiles := tiles } false)
      | .error err =>
        pushUpdate qRef notify (.syncBusy false)
        pushUpdate qRef notify (.message s!"Sync offline: {err}")
    | .loadViewportThumbs shas =>
      match ← rpcRenderThumbs shas 320 with
      | .ok items =>
        let mut ready : Array (String × String × Nat × Nat × Option Nat) := #[]
        let mut okSet : Std.HashSet String := {}
        for it in items do
          let slot ← loadRgbaIntoBank bankRef it.thumbPath it.thumbW it.thumbH false
          if slot.isSome then
            okSet := okSet.insert it.sha256
            ready := ready.push (it.sha256, it.thumbPath, it.thumbW, it.thumbH, slot)
        inFlightRef.modify fun s => shas.foldl (fun acc x => acc.erase x) s
        failedRef.modify fun s =>
          shas.foldl (fun acc x => if okSet.contains x then acc else acc.insert x) s
        if !ready.isEmpty then
          pushUpdate qRef notify (.thumbsReady ready.toList)
      | .error _ =>
        inFlightRef.modify fun s => shas.foldl (fun acc x => acc.erase x) s
        failedRef.modify fun s => shas.foldl (fun acc x => acc.insert x) s
    | .clearCache =>
      match ← rpcClearCache with
      | .ok cache =>
        bankRef.set {}
        failedRef.set {}
        pushUpdate qRef notify (.cacheUpdated cache "Cleared volatile viewer & RAM cache (t0 thumbnails & Favorites kept)")
      | .error err =>
        pushUpdate qRef notify (.message s!"Clear cache failed: {err}")
    | .warmThumbs =>
      match ← rpcWarmThumbs 1000 320 with
      | .ok queued =>
        failedRef.set {}
        let msg :=
          if queued == 0 then "All thumbnails are already cached in RAM"
          else s!"Warming {queued} thumbnails in background (8 workers)…"
        pushUpdate qRef notify (.message msg)
        if let .ok st ← fetchStatus then
          pushUpdate qRef notify (.status st)
      | .error err =>
        pushUpdate qRef notify (.message s!"Warm thumbs failed: {err}")

-- =============================================================================
-- Interactive Event Loop Model & Shortcuts
-- =============================================================================

private inductive CropDragMode where
  | none | move | tl | tr | bl | br
  deriving DecidableEq, Repr, Inhabited

private structure LiveModel where
  ui : FolioState
  pendingCmds : List BgCommand := []
  ctrlHeld : Bool := false
  demoForced : Bool := false
  lastEventMs : UInt32 := 0
  lastClickMs : UInt32 := 0
  lastClickX : Int := 0
  lastClickY : Int := 0
  pressDownOnStage : Bool := false
  pressDownX : Int := 0
  pressDownY : Int := 0
  didDrag : Bool := false
  panDragging : Bool := false
  panStartX : Int := 0
  panStartY : Int := 0
  panOrigX : Int := 0
  panOrigY : Int := 0
  pinchActive : Bool := false
  pinchBaseZoom : Nat := 100
  pinchBasePanX : Int := 0
  pinchBasePanY : Int := 0
  swipeAccumX : Int := 0
  lastSwipeMs : UInt32 := 0
  cropDrag : CropDragMode := .none
  cropDragStartX : Int := 0
  cropDragStartY : Int := 0
  cropDragOrigBox : CropBox := {}
  viewerTexKey : Option String := none
  viewerHiResSha : Option String := none
  sharpenPending : Bool := false
  zoomSeq : Nat := 0
  activitySeq : Nat := 0
  /-- Exact SHA maps synchronized from the immediately preceding `Ui.buildFrame`. -/
  gridHitShas : Array String := #[]
  filmstripHitShas : Array String := #[]
  deriving Inhabited

private def applyUpdateModel (m : LiveModel) (u : BgUpdate) : LiveModel :=
  let st := m.ui
  match u with
  | .status s =>
    { m with ui := { st with
        daemonOnline := s.online
        demoMode := false
        deviceId := s.deviceId
        hubUrl := s.hubUrl
        b2Remote := s.b2Remote
        turbojpeg := s.turbojpeg
        stats := s.stats
        cache := s.cache } }
  | .library lib isDemo =>
    { m with ui := { st with
        daemonOnline := !isDemo
        demoMode := isDemo
        stats := lib.stats
        tags := lib.tags
        recipes := lib.recipes
        months := lib.months
        tiles := lib.tiles
        statusMessage :=
          if isDemo then s!"Demo library ({lib.tiles.length} photos) · folio-photosd offline"
          else s!"Loaded {lib.tiles.length} photos from folio-photosd" } }
  | .photoRendered sha texKey slotOpt assetOpt =>
    let tiles' := match assetOpt with
      | some a => mapTileBySha st.tiles sha fun old =>
          { a with
            texId := old.texId
            thumbPath := old.thumbPath
            thumbW := old.thumbW
            thumbH := old.thumbH
            thumbRotateCw := old.thumbRotateCw }
      | none => st.tiles
    if st.viewerSha == some sha then
      { m with
        viewerTexKey := if texKey.isEmpty then m.viewerTexKey else some texKey
        ui := { st with tiles := tiles', viewerTexId := slotOpt.orElse (fun _ => st.viewerTexId) } }
    else
      { m with ui := { st with tiles := tiles' } }
  | .thumbsReady items =>
    let bySha : Std.HashMap String (String × Nat × Nat × Option Nat) :=
      items.foldl (fun acc (sha, tp, tw, th, slot) => acc.insert sha (tp, tw, th, slot)) {}
    let tiles' := st.tiles.map fun t =>
      match bySha[t.sha256]? with
      | some (tp, tw, th, slot) =>
        { t with thumbPath := tp, thumbW := tw, thumbH := th, texId := slot, thumbRotateCw := t.rotateCw }
      | none => t
    { m with ui := { st with tiles := tiles' } }
  | .cacheUpdated cache msg =>
    let tiles' := st.tiles.map fun t => { t with thumbPath := "", texId := none }
    { m with ui := { st with cache := cache, tiles := tiles', statusMessage := msg } }
  | .systemTheme mode =>
    if st.theme == mode then m else { m with ui := { st with theme := mode } }
  | .syncFinished msg => { m with ui := { st with syncBusy := false, statusMessage := msg } }
  | .message msg => { m with ui := { st with statusMessage := msg } }
  | .syncBusy b => { m with ui := { st with syncBusy := b } }

private def currentViewportLogical (rt : Runtime.RuntimeState LiveModel) : Int × Int :=
  let sc := rt.wayland.scale120
  let (bw, bh) := rt.wayland.deviceBufferSize
  (max 360 ((bw : Int) * (scaleDen : Int) / max 1 (sc : Int)),
   max 240 ((bh : Int) * (scaleDen : Int) / max 1 (sc : Int)))

private def currentLightboxGeom (rt : Runtime.RuntimeState LiveModel) (st : FolioState)
    (zoomOverride : Option Nat := none) : LightboxGeom :=
  let (vw, vh) := currentViewportLogical rt
  let curTile := st.viewerSha.bind (findTileBySha st.tiles)
  let texToUse := st.viewerTexId.orElse (fun _ => curTile.bind (·.texId))
  let (natW, natH) : Nat × Nat :=
    match texToUse.bind (fun idx => rt.atlas.images[idx]?) with
    | some im => (max 1 im.width, max 1 im.height)
    | none => match curTile with
      | some t => t.effectiveDims
      | none => (3, 2)
  computeLightboxGeom vw vh st.inspectorOpen st.cropActive natW natH
    (zoomOverride.getD st.viewerZoomPct) st.viewerPanX st.viewerPanY

private def dragCropBox (mode : CropDragMode) (orig : CropBox) (dxM dyM : Int) : CropBox :=
  let minSz : Int := 80
  let ox : Int := orig.xM
  let oy : Int := orig.yM
  let ow : Int := orig.wM
  let oh : Int := orig.hM
  let right : Int := ox + ow
  let bottom : Int := oy + oh
  match mode with
  | .none => orig
  | .move =>
    let nx := clampInt 0 (1000 - ow) (ox + dxM)
    let ny := clampInt 0 (1000 - oh) (oy + dyM)
    CropBox.clamp { xM := nx.toNat, yM := ny.toNat, wM := orig.wM, hM := orig.hM }
  | .tl =>
    let nx := clampInt 0 (right - minSz) (ox + dxM)
    let ny := clampInt 0 (bottom - minSz) (oy + dyM)
    CropBox.clamp { xM := nx.toNat, yM := ny.toNat, wM := (right - nx).toNat, hM := (bottom - ny).toNat }
  | .tr =>
    let nr := clampInt (ox + minSz) 1000 (right + dxM)
    let ny := clampInt 0 (bottom - minSz) (oy + dyM)
    CropBox.clamp { xM := orig.xM, yM := ny.toNat, wM := (nr - ox).toNat, hM := (bottom - ny).toNat }
  | .bl =>
    let nx := clampInt 0 (right - minSz) (ox + dxM)
    let nb := clampInt (oy + minSz) 1000 (bottom + dyM)
    CropBox.clamp { xM := nx.toNat, yM := orig.yM, wM := (right - nx).toNat, hM := (nb - oy).toNat }
  | .br =>
    let nr := clampInt (ox + minSz) 1000 (right + dxM)
    let nb := clampInt (oy + minSz) 1000 (bottom + dyM)
    CropBox.clamp { xM := orig.xM, yM := orig.yM, wM := (nr - ox).toNat, hM := (nb - oy).toNat }

private def handleEvent (rt : Runtime.RuntimeState LiveModel) (m : LiveModel) (ev : Event) :
    LiveModel × Damage :=
  let vp := rt.viewportDeviceRect
  let st := m.ui
  let bump (mm : LiveModel) : LiveModel := { mm with activitySeq := mm.activitySeq + 1 }
  let onlyUi (nextUi : FolioState) (d : Damage := some vp) : LiveModel × Damage :=
    (bump { m with ui := nextUi }, d)
  let withCmds (nextUi : FolioState) (cs : List BgCommand) : LiveModel × Damage :=
    (bump { m with ui := nextUi, pendingCmds := m.pendingCmds ++ cs }, some vp)
  let withCmd (nextUi : FolioState) (c : BgCommand) : LiveModel × Damage :=
    withCmds nextUi [c]

  let maybeSharpenNow (mm : LiveModel) : LiveModel :=
    match mm.ui.viewerSha with
    | some sha =>
      if mm.ui.viewerZoomPct >= 150 && mm.viewerHiResSha != some sha && !mm.ui.demoMode then
        { mm with viewerHiResSha := some sha, sharpenPending := false,
                  pendingCmds := mm.pendingCmds ++ [.renderLightbox sha 3864 []] }
      else { mm with sharpenPending := false }
    | none => { mm with sharpenPending := false }

  let scheduleSharpen (mm : LiveModel) : LiveModel :=
    match mm.ui.viewerSha with
    | some sha =>
      if mm.ui.viewerZoomPct >= 150 && mm.viewerHiResSha != some sha && !mm.ui.demoMode then
        { mm with sharpenPending := true, zoomSeq := mm.zoomSeq + 1 }
      else mm
    | none => mm

  let openSha (s : FolioState) (sha : String) : LiveModel × Damage :=
    let s1 := reduce s (.openViewer sha)
    let prefetch := viewerNeighborShas s1
    (bump { m with
      ui := s1
      viewerTexKey := none
      viewerHiResSha := none
      sharpenPending := false
      pendingCmds := m.pendingCmds ++ [.renderLightbox sha 2048 prefetch] }, some vp)

  let stepLightbox (s : FolioState) (delta : Int) : LiveModel × Damage :=
    let s1 := reduce s (.stepViewer delta)
    match s1.viewerSha with
    | some nextSha =>
      (bump { m with
        ui := s1
        viewerTexKey := none
        viewerHiResSha := none
        sharpenPending := false
        pendingCmds := m.pendingCmds ++ [.renderLightbox nextSha 2048 (viewerNeighborShas s1)] }, some vp)
    | none => onlyUi s1

  let doToggleFav (s : FolioState) (sha : String) : LiveModel × Damage :=
    let s1 := reduce s (.toggleFavorite sha)
    withCmd s1 (.toggleFavorite sha)

  let doRotate (s : FolioState) (sha : String) (cw : Bool) : LiveModel × Damage :=
    let s1 := reduce s (if cw then .rotateCw sha else .rotateCcw sha)
    let tile := findTileBySha s1.tiles sha
    let rot := tile.map (·.rotateCw) |>.getD 0
    let crop := tile.bind (·.crop)
    withCmd s1 (.setEdit sha rot crop)

  match ev with
  | .activate eid =>
    -- Navigation
    if eid == Ui.idNavAll then
      onlyUi (reduce st (.setNavSection .allPhotos))
    else if eid == Ui.idNavFavorites then
      onlyUi (reduce st (.setNavSection .favorites))
    else if eid == Ui.idNavRecentEdits then
      onlyUi (reduce st (.setNavSection .recentEdits))
    else if eid == Ui.idNavSync || eid == Ui.idBtnSyncPill then
      onlyUi (reduce st (.setNavSection .sync))
    -- Source filters (toolbar & sidebar)
    else if eid == Ui.idSrcAll || eid == Ui.idSideSrcAll then
      onlyUi (reduce st (.setSourceFilter .all))
    else if eid == Ui.idSrcFuji || eid == Ui.idSideSrcFuji then
      onlyUi (reduce st (.setSourceFilter (if st.sourceFilter == .fuji && eid == Ui.idSideSrcFuji then .all else .fuji)))
    else if eid == Ui.idSrcCanon || eid == Ui.idSideSrcCanon then
      onlyUi (reduce st (.setSourceFilter (if st.sourceFilter == .canon && eid == Ui.idSideSrcCanon then .all else .canon)))
    else if eid == Ui.idSrcPhone || eid == Ui.idSideSrcPhone then
      onlyUi (reduce st (.setSourceFilter (if st.sourceFilter == .phone && eid == Ui.idSideSrcPhone then .all else .phone)))
    else if eid == Ui.idSrcScreenshot || eid == Ui.idSideSrcScreenshot then
      onlyUi (reduce st (.setSourceFilter (if st.sourceFilter == .screenshot && eid == Ui.idSideSrcScreenshot then .all else .screenshot)))
    else if eid == Ui.idSrcOther || eid == Ui.idSideSrcOther then
      onlyUi (reduce st (.setSourceFilter (if st.sourceFilter == .other && eid == Ui.idSideSrcOther then .all else .other)))
    -- Top toolbar controls
    else if eid == Ui.idBtnPalette then
      onlyUi (reduce st .togglePalette)
    else if eid == Ui.idBtnFocus then
      onlyUi (reduce st .toggleSidebar)
    else if eid == Ui.idCtxBackdrop then
      onlyUi { st with contextMenu := none }
    else if eid == Ui.idCtxOpenFolder then
      match st.contextMenu.bind (fun cm => findTileBySha st.tiles cm.sha) with
      | some tile => withCmd { st with contextMenu := none, statusMessage := s!"Opening {tile.stem} in folder..." } (.openInFolder tile)
      | none => onlyUi { st with contextMenu := none }
    else if eid == Ui.idCtxSaveAs then
      match st.contextMenu.bind (fun cm => findTileBySha st.tiles cm.sha) with
      | some tile => withCmd { st with contextMenu := none, statusMessage := s!"Saving {tile.stem}..." } (.saveAs tile)
      | none => onlyUi { st with contextMenu := none }
    else if eid == Ui.idCtxCopyImage then
      match st.contextMenu with
      | some cm => withCmd { st with contextMenu := none } (.copyClipboard cm.sha)
      | none => onlyUi { st with contextMenu := none }
    else if eid == Ui.idCtxCopyPath then
      match st.contextMenu.bind (fun cm => findTileBySha st.tiles cm.sha) with
      | some tile =>
        let p := if !tile.localPath.isEmpty then tile.localPath else if !tile.b2OriginalKey.isEmpty then tile.b2OriginalKey else tile.stem
        withCmd { st with contextMenu := none } (.copyText p)
      | none => onlyUi { st with contextMenu := none }
    else if eid == Ui.idCtxFavorite then
      match st.contextMenu with
      | some cm => doToggleFav { st with contextMenu := none } cm.sha
      | none => onlyUi { st with contextMenu := none }
    else if eid == Ui.idCtxRotateCw then
      match st.contextMenu with
      | some cm => doRotate { st with contextMenu := none } cm.sha true
      | none => onlyUi { st with contextMenu := none }
    else if eid == Ui.idCtxTrash then
      match st.contextMenu with
      | some cm =>
        let nextTiles := st.tiles.filter (fun t => t.sha256 != cm.sha)
        let closeViewer := st.viewerSha == some cm.sha
        let nextUi : FolioState := {
          st with
          contextMenu := none
          tiles := nextTiles
          viewerSha := if closeViewer then none else st.viewerSha
          viewerTexId := if closeViewer then none else st.viewerTexId
          statusMessage := "Moved photo to Trash (30d)"
        }
        withCmd nextUi (.setHidden cm.sha true)
      | none => onlyUi { st with contextMenu := none }
    else if eid == Ui.idBtnTheme then
      onlyUi (reduce st .toggleTheme)
    else if eid == Ui.idBtnSync || eid == Ui.idBtnSyncNowBig then
      withCmd { st with statusMessage := "Syncing with hub & Backblaze B2..." } .syncNow
    else if eid == Ui.idBtnWarmThumbs then
      withCmd { st with statusMessage := "Warming thumbnail cache..." } .warmThumbs
    else if eid == Ui.idBtnClearCache then
      withCmd { st with statusMessage := "Clearing volatile image cache..." } .clearCache
    else if eid == Ui.idBtnClearFilter then
      onlyUi { st with activeTag := "", activeRecipe := "", navSection := .allPhotos }
    -- Lightbox controls
    else if eid == Ui.idViewerClose then
      -- Explicit X click closes lightbox directly
      onlyUi { st with viewerSha := none, viewerTexId := none, viewerZoomPct := minZoomPct,
                       viewerPanX := 0, viewerPanY := 0, hudVisible := true, inspectorOpen := false, cropActive := false }
    else if eid == Ui.idViewerInfoCard then
      (bump m, none)
    else if eid == Ui.idViewerPrev then
      stepLightbox st (-1)
    else if eid == Ui.idViewerNext then
      stepLightbox st 1
    else if eid == Ui.idViewerRotateCcw then
      match st.viewerSha with | some sha => doRotate st sha false | none => (m, none)
    else if eid == Ui.idViewerRotateCw then
      match st.viewerSha with | some sha => doRotate st sha true | none => (m, none)
    else if eid == Ui.idViewerCrop then
      onlyUi (reduce st .toggleCrop)
    else if eid == Ui.idViewerFavorite then
      match st.viewerSha with | some sha => doToggleFav st sha | none => (m, none)
    else if eid == Ui.idViewerCopy then
      match st.viewerSha with | some sha => withCmd st (.copyClipboard sha) | none => (m, none)
    else if eid == Ui.idViewerTag then
      onlyUi (reduce st .toggleTagPrompt)
    else if eid == Ui.idViewerInspector then
      onlyUi (reduce st .toggleInspector)
    else if eid == Ui.idViewerZoomIn then
      (scheduleSharpen (bump { m with ui := reduce st (.zoomBy 100) }), some vp)
    else if eid == Ui.idViewerZoomOut then
      onlyUi (reduce st (.zoomBy (-50)))
    else if eid == Ui.idViewerZoomReset then
      onlyUi (reduce st .resetZoom)
    -- Crop presets bar
    else if eid == Ui.idCropFree then
      onlyUi (reduce st (.applyCropPreset .free))
    else if eid == Ui.idCrop3x2 then
      onlyUi (reduce st (.applyCropPreset .ratio3x2))
    else if eid == Ui.idCrop4x5 then
      onlyUi (reduce st (.applyCropPreset .ratio4x5))
    else if eid == Ui.idCrop1x1 then
      onlyUi (reduce st (.applyCropPreset .ratio1x1))
    else if eid == Ui.idCropReset then
      match st.viewerSha with
      | some sha =>
        let s1 := reduce st (.resetEdits sha)
        withCmd s1 (.setEdit sha 0 none)
      | none => (m, none)
    else if eid == Ui.idCropSave then
      match st.viewerSha with
      | some sha =>
        let s1 := reduce st (.saveCrop sha)
        let tile := findTileBySha s1.tiles sha
        let rot := tile.map (·.rotateCw) |>.getD 0
        let crop := tile.bind (·.crop)
        withCmd s1 (.setEdit sha rot crop)
      | none => (m, none)
    -- Modal backdrops
    else if eid == Ui.idPaletteBackdrop || eid == Ui.idTagBackdrop then
      onlyUi (reduce st .escape)
    -- Sidebar Recipes
    else if eid >= Ui.idRecipeBase && eid < Ui.idRecipeBase + 50 then
      let idx := eid - Ui.idRecipeBase
      match st.recipes[idx]? with
      | some rc => onlyUi (reduce st (.setRecipeFilter rc.film))
      | none => (m, none)
    -- Sidebar Tags
    else if eid >= Ui.idTagBase && eid < Ui.idTagBase + 50 then
      let idx := eid - Ui.idTagBase
      match st.tags[idx]? with
      | some tc => onlyUi (reduce st (.setTagFilter tc.tag))
      | none => (m, none)
    -- Command Palette Actions
    else if eid >= Ui.idPaletteActionBase && eid < Ui.idPaletteActionBase + 50 then
      let idx := eid - Ui.idPaletteActionBase
      let s0 := { st with paletteOpen := false }
      match idx with
      | 0 => onlyUi (reduce s0 (.setNavSection .allPhotos))
      | 1 => onlyUi (reduce s0 (.setNavSection .favorites))
      | 2 => onlyUi (reduce s0 (.setNavSection .recentEdits))
      | 3 => onlyUi (reduce s0 (.setNavSection .sync))
      | 4 => onlyUi (reduce s0 .toggleSidebar)
      | 5 => onlyUi (reduce s0 .toggleTheme)
      | 6 => onlyUi (reduce s0 (.setSourceFilter .fuji))
      | 7 => onlyUi (reduce s0 (.setSourceFilter .canon))
      | 8 => onlyUi (reduce s0 (.setSourceFilter .phone))
      | 9 => onlyUi (reduce s0 (.setSourceFilter .screenshot))
      | 10 => onlyUi (reduce s0 (.setSourceFilter .other))
      | 11 => onlyUi { s0 with sourceFilter := .all, activeTag := "", activeRecipe := "", searchQuery := "", navSection := .allPhotos }
      | 12 => withCmd s0 .syncNow
      | _ => onlyUi s0
    -- Quick Tag Chips
    else if eid >= Ui.idQuickTagBase && eid < Ui.idQuickTagBase + 50 then
      let idx := eid - Ui.idQuickTagBase
      match st.viewerSha, Ui.quickTagChoices[idx]? with
      | some sha, some tg =>
        let s1 := reduce st (.addTagLocal sha tg)
        withCmd s1 (.addTag sha tg)
      | _, _ => onlyUi (reduce st .escape)
    -- Filmstrip Scrubber Thumbnails (exact frame-synchronized SHA lookup)
    else if eid >= Ui.idFilmstripBase && eid < Ui.idFilmstripBase + 50 then
      if st.viewerSha.isSome then
        let offset := eid - Ui.idFilmstripBase
        match m.filmstripHitShas[offset]? with
        | some targetSha => openSha st targetSha
        | none => (m, none)
      else (m, none)
    -- Photo Tiles (ONLY when lightbox is closed, using exact frame-synchronized `gridHitShas`)
    else if eid >= Ui.idTileBase then
      if st.viewerSha.isSome then
        (m, none)
      else
        let idx := eid - Ui.idTileBase
        let shaOpt := (m.gridHitShas[idx]?).orElse (fun _ => ((visibleTiles st)[idx]?).map (·.sha256))
        match shaOpt with
        | some sha => openSha st sha
        | none => (m, none)
    else
      (m, none)

  | .time ms =>
    ({ m with lastEventMs := ms }, none)

  | .pinchBegin _ _ _ =>
    if st.viewerSha.isSome && !st.cropActive then
      (bump { m with
        pinchActive := true
        pinchBaseZoom := st.viewerZoomPct
        pinchBasePanX := st.viewerPanX
        pinchBasePanY := st.viewerPanY
        swipeAccumX := 0
        ui := { st with hudVisible := true } }, some vp)
    else
      (m, none)

  | .pinchUpdate x y dx dy scaleMilli =>
    if st.viewerSha.isSome && !st.cropActive && m.pinchActive then
      let (_, vh) := currentViewportLogical rt
      let targetPct := clampZoomPct ((m.pinchBaseZoom * scaleMilli) / 1000)
      let gNew := currentLightboxGeom rt st (some targetPct)
      let lx : Int := x / (subPerPx : Int)
      let ly : Int := y / (subPerPx : Int)
      let anchorDx : Int := lx - gNew.stageW / 2
      let anchorDy : Int := ly - vh / 2
      let sBase : FolioState :=
        { st with
          viewerZoomPct := m.pinchBaseZoom
          viewerPanX := m.pinchBasePanX
          viewerPanY := m.pinchBasePanY
          hudVisible := true }
      let sZoom := reduce sBase (.setZoomAt targetPct anchorDx anchorDy gNew.maxPanX gNew.maxPanY)
      let sPan := reduce sZoom (.panBy (dx / 64) (dy / 64) gNew.maxPanX gNew.maxPanY)
      (bump { m with ui := sPan }, some vp)
    else
      (m, none)

  | .pinchEnd _ =>
    (maybeSharpenNow { m with pinchActive := false }, none)

  | .scroll x y dx dy =>
    if st.paletteOpen || st.tagPromptOpen then (m, none)
    else if st.viewerSha.isSome then
      let (_, vh) := currentViewportLogical rt
      if m.ctrlHeld && !st.cropActive then
        let delta : Int := if dy < 0 then 28 else -28
        let targetRaw : Int := Int.ofNat st.viewerZoomPct + delta
        let targetPct := clampZoomPct (if targetRaw < 0 then 0 else targetRaw.toNat)
        if targetPct == st.viewerZoomPct then (m, none)
        else
          let gNew := currentLightboxGeom rt st (some targetPct)
          let lx : Int := x / (subPerPx : Int)
          let ly : Int := y / (subPerPx : Int)
          let s1 := reduce { st with hudVisible := true }
            (.setZoomAt targetPct (lx - gNew.stageW / 2) (ly - vh / 2) gNew.maxPanX gNew.maxPanY)
          (scheduleSharpen (bump { m with ui := s1, swipeAccumX := 0 }), some vp)
      else if st.viewerZoomPct > minZoomPct && !st.cropActive then
        let g := currentLightboxGeom rt st
        let s1 := reduce st (.panBy (-dx / 32) (-dy / 32) g.maxPanX g.maxPanY)
        (bump { m with ui := s1, swipeAccumX := 0 }, some vp)
      else if !st.cropActive && Int.natAbs dx > Int.natAbs dy && dx != 0 then
        let elapsed : UInt32 := m.lastEventMs - m.lastSwipeMs
        if m.lastSwipeMs != 0 && elapsed < 380 then
          ({ m with swipeAccumX := 0 }, none)
        else
          let nextAcc := m.swipeAccumX + dx
          if Int.natAbs nextAcc >= 2200 then
            let dir : Int := if nextAcc > 0 then 1 else -1
            let (m1, d) := stepLightbox st dir
            ({ m1 with swipeAccumX := 0, lastSwipeMs := m.lastEventMs }, d)
          else
            ({ m with swipeAccumX := nextAcc }, none)
      else
        (m, none)
    else
      let limit := (rt.scrollRegions.find? (·.id == Ui.idGridScroll)).map (·.limitY) |>.getD 0
      let step := dy * 3
      let nextInt := Int.ofNat st.scrollYSub + step
      let clamped := if nextInt < 0 then 0 else min limit nextInt.toNat
      if clamped == st.scrollYSub then (m, none)
      else onlyUi { st with scrollYSub := clamped }

  | .scrollTo _ off =>
    onlyUi { st with scrollYSub := off }

  | .pointerButton x y btn down =>
    if btn == 0x111 && down && !st.paletteOpen && !st.tagPromptOpen then
      -- Right-click: open Monolith context menu on the active lightbox photo or hovered grid tile
      let lx : Int := x / (subPerPx : Int)
      let ly : Int := y / (subPerPx : Int)
      let targetSha? : Option String :=
        match st.viewerSha with
        | some sha => some sha
        | none =>
          match hitTest rt.hitRegions x y with
          | some eid =>
            if eid >= Ui.idTileBase && eid < Ui.idTileBase + 200000 then
              m.gridHitShas[eid - Ui.idTileBase]?
            else none
          | none => none
      match targetSha? with
      | some sha => onlyUi { st with contextMenu := some { sha := sha, x := lx, y := ly } }
      | none => onlyUi { st with contextMenu := none }
    else if btn == 0x110 && st.viewerSha.isSome && !st.paletteOpen && !st.tagPromptOpen then
      let lx : Int := x / (subPerPx : Int)
      let ly : Int := y / (subPerPx : Int)
      let (_, vh) := currentViewportLogical rt
      let g := currentLightboxGeom rt st
      if down then
        let hitControl := (hitTest rt.hitRegions x y).isSome
        if hitControl || lx >= g.stageW then
          (bump { m with pressDownOnStage := false, panDragging := false, cropDrag := .none }, none)
        else if st.cropActive then
          let cb := st.cropBox.clamp
          let cropX := g.imgX + (g.drawW * (cb.xM : Int)) / 1000
          let cropY := g.imgY + (g.drawH * (cb.yM : Int)) / 1000
          let cropW := max 24 ((g.drawW * (cb.wM : Int)) / 1000)
          let cropH := max 24 ((g.drawH * (cb.hM : Int)) / 1000)
          let near (ax ay : Int) : Bool := Int.natAbs (lx - ax) <= 24 && Int.natAbs (ly - ay) <= 24
          let mode : CropDragMode :=
            if near cropX cropY then .tl
            else if near (cropX + cropW) cropY then .tr
            else if near cropX (cropY + cropH) then .bl
            else if near (cropX + cropW) (cropY + cropH) then .br
            else if lx >= cropX && lx <= cropX + cropW && ly >= cropY && ly <= cropY + cropH then .move
            else .none
          (bump { m with
            cropDrag := mode
            cropDragStartX := lx
            cropDragStartY := ly
            cropDragOrigBox := cb
            pressDownOnStage := false }, none)
        else
          (bump { m with
            pressDownOnStage := true
            pressDownX := lx
            pressDownY := ly
            didDrag := false
            panDragging := st.viewerZoomPct > minZoomPct
            panStartX := lx
            panStartY := ly
            panOrigX := st.viewerPanX
            panOrigY := st.viewerPanY }, none)
      else
        if m.cropDrag != .none then
          (bump { m with cropDrag := .none, pressDownOnStage := false }, none)
        else if m.pressDownOnStage && !m.didDrag && !st.cropActive then
          if st.inspectorOpen then
            -- Clicking stage outside the floating `(i)` card dismisses it cleanly
            (bump { m with
              ui := { st with inspectorOpen := false }
              pressDownOnStage := false
              panDragging := false }, some vp)
          else
            let elapsed : UInt32 := m.lastEventMs - m.lastClickMs
            let isDbl := m.lastClickMs != 0 && elapsed <= 340 &&
              Int.natAbs (lx - m.lastClickX) <= 14 && Int.natAbs (ly - m.lastClickY) <= 14
            if isDbl then
              let targetPct := if st.viewerZoomPct > minZoomPct then minZoomPct else 250
              let gNew := currentLightboxGeom rt st (some targetPct)
              let s1 := reduce { st with hudVisible := true }
                (.setZoomAt targetPct (lx - gNew.stageW / 2) (ly - vh / 2) gNew.maxPanX gNew.maxPanY)
              (maybeSharpenNow (bump { m with
                ui := s1
                pressDownOnStage := false
                panDragging := false
                lastClickMs := 0 }), some vp)
            else
              let s1 := reduce st .toggleHud
              (bump { m with
                ui := s1
                pressDownOnStage := false
                panDragging := false
                lastClickMs := m.lastEventMs
                lastClickX := lx
                lastClickY := ly }, some vp)
        else
          ({ m with pressDownOnStage := false, panDragging := false, didDrag := false }, none)
    else
      (m, none)

  | .key sym mods .released =>
    if sym == 0xFFE3 || sym == 0xFFE4 then
      ({ m with ctrlHeld := false }, none)
    else
      let ctrlHeld := (mods &&& 4) != 0
      ({ m with ctrlHeld := ctrlHeld }, none)

  | .key sym mods .pressed | .key sym mods .repeated =>
    let ctrl := (mods &&& 4) != 0 || (mods &&& 64) != 0
    let shift := (mods &&& 1) != 0
    let ctrlHeld := ctrl || sym == 0xFFE3 || sym == 0xFFE4
    let m0 := bump { m with ctrlHeld := ctrlHeld }
    let onlyUi0 (nextUi : FolioState) : LiveModel × Damage := ({ m0 with ui := nextUi }, some vp)

    if sym == 0xFF1B then -- Escape
      onlyUi0 (reduce st .escape)
    else if ctrl && (sym == 0x6B || sym == 0x4B) then -- Ctrl/Cmd+K Palette
      onlyUi0 (reduce st .togglePalette)
    else if ctrl && shift && (sym == 0x62 || sym == 0x42) then -- Ctrl+Shift+B Focus Mode
      onlyUi0 (reduce st .toggleSidebar)
    else if ctrl && (sym == 0x63 || sym == 0x43) && st.viewerSha.isSome then -- Ctrl+C Copy edited JPEG
      match st.viewerSha with
      | some sha => ({ m0 with pendingCmds := m0.pendingCmds ++ [.copyClipboard sha] }, some vp)
      | none => (m0, none)
    else if shift && (sym == 0x63 || sym == 0x43) && st.viewerSha.isSome then -- Shift+C Crop overlay
      onlyUi0 (reduce st .toggleCrop)
    else if sym == 0xFF0D && st.cropActive then -- Enter saves crop
      match st.viewerSha with
      | some sha =>
        let s1 := reduce st (.saveCrop sha)
        let tile := findTileBySha s1.tiles sha
        let rot := tile.map (·.rotateCw) |>.getD 0
        let crop := tile.bind (·.crop)
        ({ m0 with ui := s1, pendingCmds := m0.pendingCmds ++ [.setEdit sha rot crop] }, some vp)
      | none => (m0, none)
    else if sym == 0x20 && st.viewerSha.isSome && !st.cropActive then -- Space toggles HUD
      onlyUi0 (reduce st .toggleHud)
    else if (sym == 0x66 || sym == 0x46) && st.viewerSha.isSome then -- 'f' Favorite in lightbox
      match st.viewerSha with
      | some sha =>
        let (m1, d) := doToggleFav st sha
        ({ m1 with ctrlHeld := ctrlHeld }, d)
      | none => (m0, none)
    else if (sym == 0x66 || sym == 0x46) && st.viewerSha.isNone then -- 'f' Fuji filter in grid
      onlyUi0 (reduce st (.setSourceFilter (if st.sourceFilter == .fuji then .all else .fuji)))
    else if sym == 0x5B && st.viewerSha.isSome then -- '[' Rotate CCW
      match st.viewerSha with
      | some sha =>
        let (m1, d) := doRotate st sha false
        ({ m1 with ctrlHeld := ctrlHeld }, d)
      | none => (m0, none)
    else if sym == 0x5D && st.viewerSha.isSome then -- ']' Rotate CW
      match st.viewerSha with
      | some sha =>
        let (m1, d) := doRotate st sha true
        ({ m1 with ctrlHeld := ctrlHeld }, d)
      | none => (m0, none)
    else if (sym == 0x69 || sym == 0x49) && st.viewerSha.isSome then -- 'i' Info popover
      onlyUi0 (reduce st .toggleInspector)
    else if (sym == 0xFF51 || sym == 0x68) && st.viewerSha.isSome then -- Left / 'h'
      let (m1, d) := stepLightbox st (-1)
      ({ m1 with ctrlHeld := ctrlHeld }, d)
    else if (sym == 0xFF53 || sym == 0x6C) && st.viewerSha.isSome then -- Right / 'l'
      let (m1, d) := stepLightbox st 1
      ({ m1 with ctrlHeld := ctrlHeld }, d)
    else if sym == 0x2B || sym == 0x3D then -- '+' / '=' Zoom in
      if st.viewerSha.isSome then (scheduleSharpen (bump { m0 with ui := reduce st (.zoomBy 50) }), some vp)
      else onlyUi0 (reduce st (.gridZoomBy 24))
    else if sym == 0x2D then -- '-' Zoom out
      if st.viewerSha.isSome then onlyUi0 (reduce st (.zoomBy (-50)))
      else onlyUi0 (reduce st (.gridZoomBy (-24)))
    else if sym == 0x30 && st.viewerSha.isSome then -- '0' Reset zoom
      onlyUi0 (reduce st .resetZoom)
    else if sym == 0x74 || sym == 0x54 then -- 't' Theme toggle
      onlyUi0 (reduce st .toggleTheme)
    else if sym == 0x72 || sym == 0x52 then -- 'r' Sync / Refresh
      ({ m0 with pendingCmds := m0.pendingCmds ++ [.refreshAll m0.demoForced] }, some vp)
    else if sym == 0x31 && st.viewerSha.isNone then -- '1' All Photos
      onlyUi0 (reduce st (.setNavSection .allPhotos))
    else if sym == 0x32 && st.viewerSha.isNone then -- '2' Favorites
      onlyUi0 (reduce st (.setNavSection .favorites))
    else if sym == 0x33 && st.viewerSha.isNone then -- '3' Recent Edits
      onlyUi0 (reduce st (.setNavSection .recentEdits))
    else if sym == 0x34 && st.viewerSha.isNone then -- '4' Sync
      onlyUi0 (reduce st (.setNavSection .sync))
    else
      (m0, none)

  | .pointerMove x y =>
    if st.viewerSha.isSome && !st.paletteOpen && !st.tagPromptOpen then
      let lx : Int := x / (subPerPx : Int)
      let ly : Int := y / (subPerPx : Int)
      let g := currentLightboxGeom rt st
      if m.cropDrag != .none && st.cropActive then
        let dxM : Int := ((lx - m.cropDragStartX) * 1000) / max 1 g.drawW
        let dyM : Int := ((ly - m.cropDragStartY) * 1000) / max 1 g.drawH
        let nextBox := dragCropBox m.cropDrag m.cropDragOrigBox dxM dyM
        (bump { m with ui := reduce st (.setCropBox nextBox) }, some vp)
      else if m.panDragging && st.viewerZoomPct > minZoomPct then
        let moved := Int.natAbs (lx - m.pressDownX) > 4 || Int.natAbs (ly - m.pressDownY) > 4
        let nextPanX := clampInt (-g.maxPanX) g.maxPanX (m.panOrigX + (lx - m.panStartX))
        let nextPanY := clampInt (-g.maxPanY) g.maxPanY (m.panOrigY + (ly - m.panStartY))
        (bump { m with
          didDrag := m.didDrag || moved
          ui := { st with viewerPanX := nextPanX, viewerPanY := nextPanY } }, some vp)
      else
        let m1 := bump m
        if !st.hudVisible then
          ({ m1 with ui := { st with hudVisible := true } }, some vp)
        else
          (m1, some vp)
    else
      (m, some vp)
  | .pointerLeave =>
    ({ m with panDragging := false, cropDrag := .none, pressDownOnStage := false }, some vp)
  | .modifiers mods =>
    ({ m with ctrlHeld := (mods &&& 2) != 0 }, none)
  | .resize _ _ | .scale _ =>
    (m, some vp)
  | _ => (m, none)

-- =============================================================================
-- Self-Test (`--self-test`)
-- =============================================================================

def runSelfTest : IO UInt32 := do
  -- 1. Verify exact Orb Obsidian Dark & Warm Paper Light theme tokens & 3-font triad
  let dark := palette .dark
  let light := palette .light
  if dark.bg != 0x141414FF || dark.bgSidebar != 0x121313C7 || dark.darkroom != 0x0B0B0CFF ||
     dark.good != 0x199E70FF || dark.amber != 0xD9B23AFF then
    IO.eprintln "FAIL: Orb Obsidian Dark palette token mismatch"
    return 1
  if light.bg != 0xFFFFFFFF || light.bgSidebar != 0xF6F6F4B8 || light.darkroom != 0x0B0B0CFF ||
     light.good != 0x1E7A45FF || light.amber != 0x876A0AFF then
    IO.eprintln "FAIL: Orb Light palette token mismatch"
    return 1
  if defaultFonts.uiSans != "IBM Plex Sans" || defaultFonts.editorialSerif != "Michelangelus" ||
     defaultFonts.metricsMono != "Lilex" then
    IO.eprintln "FAIL: Font triad mismatch"
    return 1

  -- 2. Verify float rounding (fixes f/6.400000095367432), GPS parsing, date formatting & effectiveDims
  if formatCleanDecimal1 "6.400000095367432" != "6.4" ||
     formatCleanDecimal1 "23.0000001" != "23" ||
     formatCleanDecimal1 "1.9999999" != "2" then
    IO.eprintln "FAIL: formatCleanDecimal1 rounding mismatch"
    return 1
  if formatEpochDateTime 1795799820 != "Nov 27, 2026 · 17:17" then
    IO.eprintln s!"FAIL: formatEpochDateTime got {formatEpochDateTime 1795799820}"
    return 1
  let portraitThumbTile : PhotoTile :=
    { sha256 := "t1", stem := "DSCF2014", widthPx := 4000, heightPx := 6000, thumbW := 320, thumbH := 213 }
  if portraitThumbTile.effectiveDims != (320, 213) then
    IO.eprintln s!"FAIL: effectiveDims did not prefer decoded thumbnail dims: {reprStr portraitThumbTile.effectiveDims}"
    return 1

  -- 3. Verify justified & month-grouped grid layout invariants
  let demo := curatedDemoLibrary
  let containerW : Nat := 960
  let placed := layoutJustifiedGrid demo.tiles 204 10 containerW
  if placed.length != demo.tiles.length then
    IO.eprintln s!"FAIL: layoutJustifiedGrid dropped tiles ({placed.length} != {demo.tiles.length})"
    return 1
  for p in placed do
    if p.x + p.w > containerW || p.w == 0 || p.h == 0 then
      IO.eprintln s!"FAIL: placed tile out of bounds: {reprStr p}"
      return 1

  let grouped := layoutGroupedGrid demo.tiles 204 10 42 22 containerW
  if grouped.headers.length != 3 || grouped.tiles.length != demo.tiles.length then
    IO.eprintln s!"FAIL: layoutGroupedGrid header/tile mismatch"
    return 1
  for p in grouped.tiles do
    if p.x + p.w > containerW || p.w == 0 || p.h == 0 then
      IO.eprintln s!"FAIL: grouped tile out of bounds: {reprStr p}"
      return 1

  -- 4. Verify pure reducer transitions
  let s0 : FolioState := { tiles := demo.tiles, stats := demo.stats }
  if s0.navSection != .favorites then
    IO.eprintln s!"FAIL: expected default navSection=.favorites"
    return 1
  let sFujiRec := reduce (reduce s0 (.setSourceFilter .fuji)) (.setRecipeFilter "Classic Chrome")
  let sAfterSrc := reduce sFujiRec (.setSourceFilter .phone)
  if !sAfterSrc.activeRecipe.isEmpty || sAfterSrc.navSection == .recipes then
    IO.eprintln "FAIL: switching source away from Fuji did not clear activeRecipe"
    return 1
  let firstSha := (demo.tiles.head!).sha256
  let sRot4 := reduce (reduce (reduce (reduce s0 (.rotateCw firstSha)) (.rotateCw firstSha)) (.rotateCw firstSha)) (.rotateCw firstSha)
  if (findTileBySha s0.tiles firstSha).map (·.rotateCw) != (findTileBySha sRot4.tiles firstSha).map (·.rotateCw) then
    IO.eprintln "FAIL: 4x rotateCw did not return to original angle"
    return 1

  let sZoomHi := reduce s0 (.zoomBy 9999)
  let sZoomLo := reduce sZoomHi (.zoomBy (-9999))
  if sZoomHi.viewerZoomPct != 800 || sZoomLo.viewerZoomPct != 100 then
    IO.eprintln "FAIL: zoom clamp expected [100, 800]"
    return 1

  let sOpenZoom := reduce (reduce s0 (.openViewer firstSha)) (.setZoomAt 250 50 50 300 300)
  let sEscZoom := reduce sOpenZoom .escape
  let sEscClose := reduce sEscZoom .escape
  if sEscZoom.viewerZoomPct != 100 || !sEscZoom.viewerSha.isSome || sEscClose.viewerSha.isSome then
    IO.eprintln "FAIL: Esc must reset zoom to 100% before closing lightbox"
    return 1

  let sOpenInfo := reduce (reduce s0 (.openViewer firstSha)) .toggleInspector
  let sEscInfo := reduce sOpenInfo .escape
  if sEscInfo.inspectorOpen || !sEscInfo.viewerSha.isSome then
    IO.eprintln "FAIL: Esc must close info popover before closing lightbox"
    return 1

  -- 5. Verify bounded LRU cache eviction & ImageBank slot isolation
  let mut lru : ImageLruCache := { spec := { maxSlots := 256 } }
  let dummyBuf : Text.ImageBuffer := { width := 2, height := 2, rgba := ByteArray.mk (Array.replicate 16 255) }
  let mut evictedCount := 0
  for i in [0:320] do
    let (next, slot, ev) := lru.insertOrTouchBuffer s!"key_{i}" dummyBuf
    lru := next
    if slot >= 256 then
      IO.eprintln s!"FAIL: LRU slot {slot} exceeded maxSlots=256"
      return 1
    if ev.isSome then evictedCount := evictedCount + 1
  if lru.spec.entries.length != 256 || lru.buffers.size != 256 || evictedCount != 64 then
    IO.eprintln "FAIL: LRU eviction invariant failed"
    return 1

  let mut bank : ImageBank := {}
  let (bank1, tSlot) := bank.insertBuffer "thumb://1" dummyBuf false
  let (bank2, vSlot) := bank1.insertBuffer "viewer://1" dummyBuf true
  if tSlot != bank.thumbOffset || vSlot != bank.viewerOffset || bank2.lookup "thumb://1" != some bank.thumbOffset || bank2.lookup "viewer://1" != some bank.viewerOffset then
    IO.eprintln "FAIL: ImageBank separated thumb/viewer slots failed"
    return 1

  -- 6. Verify 3D glass heart texture has alpha and valid dimensions
  let heart := makeGlassHeartBuffer 96
  if heart.width != 96 || heart.height != 96 || !heart.hasAlpha || heart.rgba.size != 96 * 96 * 4 then
    IO.eprintln "FAIL: glass heart buffer invalid"
    return 1

  IO.println s!"folio-photos-desktop self-test ok (tiles={grouped.tiles.length}, months={grouped.headers.length}, lruSlots={lru.buffers.size}, evicted={evictedCount}, darkBg=0x{String.ofList (Nat.toDigits 16 dark.bg.toNat)}, lightBg=0x{String.ofList (Nat.toDigits 16 light.bg.toNat)})"
  return 0

-- =============================================================================
-- Main Entry Point (`--self-test`, `--headless-golden`, Live Wayland + Vulkan)
-- =============================================================================

private def openExtraFonts : IO Ui.ExtraFonts := do
  let serif ← Text.openFont 6 "Michelangelus,IBM Plex Serif,Georgia,serif"
  let faSolid ← Text.openFont 7 "Font Awesome 7 Free:style=Solid,Font Awesome 6 Free:style=Solid,Lilex Nerd Font"
  let faRegular ← Text.openFont 8 "Font Awesome 7 Free:style=Regular,Font Awesome 6 Free:style=Regular,Lilex Nerd Font"
  let faBrands ← Text.openFont 9 "Font Awesome 7 Brands,Font Awesome 6 Brands,Lilex Nerd Font"
  return { serif, faSolid, faRegular, faBrands }

private def closeExtraFonts (f : Ui.ExtraFonts) : IO Unit := do
  Text.closeFont f.serif
  Text.closeFont f.faSolid
  Text.closeFont f.faRegular
  Text.closeFont f.faBrands

private def readTrimmedFile (path : System.FilePath) : IO (Option String) := do
  try
    if ← path.pathExists then
      let s ← IO.FS.readFile path
      let t := s.trimAscii.toString
      return if t.isEmpty then none else some t
    return none
  catch _ =>
    return none

/-- Detect system Light/Dark mode from Omarchy/Omarchnix state or GTK settings. -/
private def detectSystemTheme : IO ThemeMode := do
  let home := (← IO.getEnv "HOME").getD ""
  let stateHome := match ← IO.getEnv "XDG_STATE_HOME" with
    | some s => if s.isEmpty then s!"{home}/.local/state" else s
    | none => s!"{home}/.local/state"
  let configHome := match ← IO.getEnv "XDG_CONFIG_HOME" with
    | some s => if s.isEmpty then s!"{home}/.config" else s
    | none => s!"{home}/.config"
  if let some name ← readTrimmedFile s!"{stateHome}/omarchy/current/theme.name" then
    let low := name.toLower
    return if (low.splitOn "light").length > 1 then .light else .dark
  if ← (System.FilePath.mk s!"{stateHome}/omarchy/current/theme/light.mode").pathExists then
    return .light
  if ← (System.FilePath.mk s!"{configHome}/omarchy/current/theme/light.mode").pathExists then
    return .light
  if let some ini ← readTrimmedFile s!"{configHome}/gtk-3.0/settings.ini" then
    if (ini.splitOn "gtk-application-prefer-dark-theme=0").length > 1 ||
       (ini.splitOn "gtk-application-prefer-dark-theme = 0").length > 1 then
      return .light
  return .dark

/-- Lightweight background watcher that syncs Folio's theme live when Omarchy switches Light/Dark. -/
private def spawnSystemThemeWatcher (initial : ThemeMode)
    (qRef : IO.Ref (Array BgUpdate)) (notify : IO Unit) : IO Unit := do
  let _ ← IO.asTask do
    let mut last := initial
    while true do
      IO.sleep 1500
      let cur ← detectSystemTheme
      if cur != last then
        last := cur
        pushUpdate qRef notify (.systemTheme cur)

def main (args : List String) : IO UInt32 := do
  if args.contains "--self-test" then
    return ← runSelfTest

  let baseCfg := Runtime.parseRuntimeArgs args
  let explicitTheme := args.contains "--light" || args.contains "--dark"
  let mode : ThemeMode ←
    if args.contains "--light" then pure .light
    else if args.contains "--dark" then pure .dark
    else detectSystemTheme
  let demoForced := args.contains "--demo"
  let openViewerFlag := args.contains "--viewer"
  let fujiFlag := args.contains "--fuji"
  let gpuMode := match baseCfg.gpuMode with
    | .auto => .present
    | other => other
  let rcfg : Runtime.RuntimeConfig :=
    { baseCfg with
      title := "Folio Photos"
      gpuMode := gpuMode
      fontPattern := "IBM Plex Sans,Inter,sans-serif" }

  if let some outPath := rcfg.headlessGolden then
    let bankRef ← IO.mkRef ({} : ImageBank)
    let mut initSt ← demoStateWithBank mode bankRef
    if fujiFlag then
      initSt := reduce initSt (.setSourceFilter .fuji)
    if openViewerFlag then
      if let some first := (visibleTiles initSt).head?.orElse (fun _ => initSt.tiles.head?) then
        initSt := { (reduce initSt (.openViewer first.sha256)) with inspectorOpen := args.contains "--inspector" }
        if args.contains "--zoom" then
          initSt := reduce initSt (.setZoomAt 220 90 (-40) 600 400)
        if args.contains "--crop" then
          initSt := reduce initSt (.applyCropPreset .ratio3x2)
    let bank ← bankRef.get
    let rt0 ← Runtime.initRuntime { rcfg with headless := true } initSt
    let extraFonts ← openExtraFonts
    let rtWithImgs :=
      { rt0 with atlas := { rt0.atlas with images := bank.buffers, imagesGen := bank.gen } }
    let rt1 ← Runtime.stepFrameWithRegions rtWithImgs (fun _ s _ => (s, none)) fun rt => do
      let res ← Ui.buildFrame rt extraFonts bank.lookup none
      return (res.view, res.scrollRegions)
    if let some parent := outPath.parent then
      IO.FS.createDirAll parent
    Vulkan.writeFramebufferPNG rt1.vulkan outPath
    closeExtraFonts extraFonts
    Runtime.shutdownRuntime rt1
    IO.println s!"wrote golden {outPath} ({rcfg.width}x{rcfg.height}, theme={reprStr mode}, images={bank.buffers.size})"
    return 0

  -- Interactive live Wayland + Vulkan window
  try
    let initSt : FolioState :=
      { theme := mode
        demoMode := demoForced
        statusMessage := if demoForced then "Loading curated demo library..." else "Connecting to folio-photosd..." }
    let initModel : LiveModel := { ui := initSt, demoForced := demoForced }
    let rt0 ← Runtime.openWindowRuntime rcfg "folio-photos" initModel
    let extraFonts ← openExtraFonts
    let qRef ← IO.mkRef (#[] : Array BgUpdate)
    let bankRef ← IO.mkRef ({} : ImageBank)
    let inFlightThumbsRef ← IO.mkRef ({} : Std.HashSet String)
    let failedThumbsRef ← IO.mkRef ({} : Std.HashSet String)
    let hitMapsRef ← IO.mkRef ((#[] : Array String), (#[] : Array String), (#[] : Array String))
    let lastActSeqRef ← IO.mkRef (0 : Nat)
    let lastActMsRef ← IO.mkRef (← IO.monoMsNow)
    let hudTimerGenRef ← IO.mkRef (0 : Nat)
    let lastZoomSeqRef ← IO.mkRef (0 : Nat)
    let lastZoomMsRef ← IO.mkRef (← IO.monoMsNow)
    let sharpenTimerGenRef ← IO.mkRef (0 : Nat)

    let rt ← Runtime.withProducerWake fun wakeFd notify => do
      spawnCommand (.refreshAll demoForced) qRef bankRef inFlightThumbsRef failedThumbsRef notify
      if !explicitTheme then
        spawnSystemThemeWatcher mode qRef notify
      Runtime.runWindow rt0
        handleEvent
        (fun rt => do
          let bank ← bankRef.get
          let rtUi : Runtime.RuntimeState FolioState :=
            { app := rt.app.ui
              wayland := rt.wayland
              vulkan := rt.vulkan
              atlas :=
                if rt.atlas.imagesGen != bank.gen then
                  { rt.atlas with images := bank.buffers, imagesGen := bank.gen }
                else rt.atlas
              primaryFont := rt.primaryFont
              monoFont := rt.monoFont
              boldFont := rt.boldFont
              mediumFont := rt.mediumFont
              semiboldFont := rt.semiboldFont
              focus := rt.focus
              focusVisible := rt.focusVisible
              windowFocused := rt.windowFocused
              hoveredEntity := rt.hoveredEntity
              hitRegions := rt.hitRegions
              scrollRegions := rt.scrollRegions
              activeScrollbarDrag := rt.activeScrollbarDrag
              focusableOrder := rt.focusableOrder
              pressedEntity := rt.pressedEntity }
          let res ← Ui.buildFrame rtUi extraFonts bank.lookup rt.app.viewerTexKey
          hitMapsRef.set (res.gridHitShas, res.filmstripHitShas, res.missingThumbShas)
          return (res.view, res.scrollRegions))
        (fun rt => do
          let mut model := rt.app
          let mut dmg : Damage := none
          -- Sync exact SHA hit maps emitted by the previous rendered frame before event dispatch
          let (gShas, fShas, missingShas) ← hitMapsRef.get
          model := { model with gridHitShas := gShas, filmstripHitShas := fShas }

          -- Viewport-driven lazy thumbnail loading: decode & load visible + lookahead tiles on demand
          if !missingShas.isEmpty && !model.ui.demoMode && model.ui.daemonOnline then
            let inFlight ← inFlightThumbsRef.get
            let failed ← failedThumbsRef.get
            let mut batch : Array String := #[]
            for sha in missingShas do
              if batch.size < 48 && !inFlight.contains sha && !failed.contains sha then
                batch := batch.push sha
            if !batch.isEmpty then
              inFlightThumbsRef.modify fun s => batch.foldl (fun acc x => acc.insert x) s
              spawnCommand (.loadViewportThumbs batch.toList) qRef bankRef inFlightThumbsRef failedThumbsRef notify

          let nowMs ← IO.monoMsNow
          -- Debounce 3864px sharpen until 220ms after the last Ctrl+Scroll / key zoom step
          let prevZoomSeq ← lastZoomSeqRef.get
          if model.zoomSeq != prevZoomSeq then
            lastZoomSeqRef.set model.zoomSeq
            lastZoomMsRef.set nowMs
            if model.sharpenPending then
              let sgen ← sharpenTimerGenRef.modifyGet fun g => (g + 1, g + 1)
              let _ ← IO.asTask do
                IO.sleep 240
                let curGen ← sharpenTimerGenRef.get
                if curGen == sgen then
                  notify
          else if model.sharpenPending then
            let zMs ← lastZoomMsRef.get
            if nowMs >= zMs + 220 then
              match model.ui.viewerSha with
              | some sha =>
                if model.ui.viewerZoomPct >= 150 && model.viewerHiResSha != some sha && !model.ui.demoMode then
                  model := { model with
                    viewerHiResSha := some sha
                    sharpenPending := false
                    pendingCmds := model.pendingCmds ++ [.renderLightbox sha 3864 []] }
                else
                  model := { model with sharpenPending := false }
              | none =>
                model := { model with sharpenPending := false }

          if !model.pendingCmds.isEmpty then
            for c in model.pendingCmds do
              spawnCommand c qRef bankRef inFlightThumbsRef failedThumbsRef notify
            model := { model with pendingCmds := [] }
          let ups ← qRef.modifyGet (fun arr => (arr, #[]))
          if !ups.isEmpty then
            model := ups.foldl applyUpdateModel model
            dmg := some rt.viewportDeviceRect

          -- Single-shot calm darkroom HUD auto-hide after 2.4s of pointer/key inactivity
          let prevSeq ← lastActSeqRef.get
          if model.activitySeq != prevSeq then
            lastActSeqRef.set model.activitySeq
            lastActMsRef.set nowMs
            if model.ui.viewerSha.isSome && model.ui.hudVisible && !model.ui.cropActive && !model.ui.inspectorOpen then
              let gen ← hudTimerGenRef.modifyGet fun g => (g + 1, g + 1)
              let _ ← IO.asTask do
                IO.sleep 2500
                let curGen ← hudTimerGenRef.get
                if curGen == gen then
                  notify
          else if model.ui.viewerSha.isSome && model.ui.hudVisible && !model.ui.cropActive &&
                  !model.ui.inspectorOpen && !model.panDragging && !model.pinchActive &&
                  rt.hoveredEntity.isNone then
            let lastMs ← lastActMsRef.get
            if nowMs >= lastMs + 2400 then
              model := { model with ui := reduce model.ui (.setHudVisible false) }
              dmg := some rt.viewportDeviceRect
          return (model, dmg))
        (fun _ => true)
        (fun _ _ _ => none)
        (some wakeFd)
        (fun m => !m.pendingCmds.isEmpty)
    closeExtraFonts extraFonts
    Runtime.shutdownRuntime rt
    return 0
  catch e =>
    IO.eprintln s!"folio-photos-desktop: cannot open Wayland window: {e}"
    return 1

end FolioDesktop

def main := FolioDesktop.main
