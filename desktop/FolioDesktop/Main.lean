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
  with bounded LRU texture slot cache (`maxSlots := 256`), directional neighbor prefetch (`idx-2..idx+2`),
  darkroom lightbox (`#0B0B0C`), interactive crop presets, EXIF/Fuji Recipe/B2 inspector, and
  Unix-socket RPC to `folio-photosd` via `folio-photos-cli` with graceful curated-demo fallback.
- `--self-test`: verifies theme tokens, justified & grouped layout invariants, reducer transitions,
  and bounded LRU slot eviction/recycling.
- `--headless-golden <out.png>`: renders deterministic RGBA8 PNG golden screenshots (`--dark` / `--light`).
-/
namespace FolioDesktop

open LeanUI

-- =============================================================================
-- Bounded LRU Texture Slot Cache (`maxSlots := 256`, recycles evicted slots)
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

def ImageLruCache.lookup (c : ImageLruCache) (key : String) : Option Nat :=
  c.spec.lookup key

private def loadRgbaIntoLru (cacheRef : IO.Ref ImageLruCache) (path : String) (w h : Nat) : IO (Option Nat) := do
  if path.isEmpty || w == 0 || h == 0 then return none
  let c ← cacheRef.get
  if let some slot := c.lookup path then
    let (spec', _, _) := c.spec.touchOrInsert path
    cacheRef.set { c with spec := spec' }
    return some slot
  try
    let bytes ← IO.FS.readBinFile path
    if bytes.size < w * h * 4 then return none
    let buf : Text.ImageBuffer := { width := w, height := h, rgba := bytes }
    let slot ← cacheRef.modifyGet fun cur =>
      let (next, s, _) := cur.insertOrTouchBuffer path buf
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
  -- Palette tuples: (topR, topG, topB, midR, midG, midB, botR, botG, botB, sunX, sunY, accentR, accentG, accentB)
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
          -- Subtle ridge / architectural silhouette right below horizon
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
      -- Subtle deterministic film grain
      let grain := ((x * 13 + y * 29 + variant * 7) % 7)
      let r := min 255 (baseR + (aR * glow) / 255 + grain)
      let g := min 255 (baseG + (aG * glow) / 255 + grain)
      let b := min 255 (baseB + (aB * glow) / 255 + grain)
      bytes := bytes.push r.toUInt8 |>.push g.toUInt8 |>.push b.toUInt8 |>.push 255
  return { width := w, height := h, rgba := bytes }

private def populateDemoCache (cacheRef : IO.Ref ImageLruCache) (tiles : List PhotoTile) :
    IO (List PhotoTile) := do
  let mut out : Array PhotoTile := #[]
  let mut idx := 0
  for t in tiles do
    let key := s!"demo://{t.sha256}"
    let (bw, bh) :=
      if t.heightPx > t.widthPx then (120, 180)
      else if t.widthPx * 10 > t.heightPx * 16 then (192, 108)
      else (168, 112)
    let buf := makeDemoPhotoBuffer idx bw bh
    let slot ← cacheRef.modifyGet fun cur =>
      let (next, s, _) := cur.insertOrTouchBuffer key buf
      (s, next)
    out := out.push { t with texId := some slot, thumbPath := key, thumbW := bw, thumbH := bh }
    idx := idx + 1
  return out.toList

private def attachThumbsToTiles (cacheRef : IO.Ref ImageLruCache) (tiles : List PhotoTile) :
    IO (List PhotoTile) := do
  let mut out : Array PhotoTile := #[]
  for t in tiles do
    let tid ← loadRgbaIntoLru cacheRef t.thumbPath t.thumbW t.thumbH
    out := out.push { t with texId := tid }
  return out.toList

private def demoStateWithCache (mode : ThemeMode) (cacheRef : IO.Ref ImageLruCache) : IO FolioState := do
  let demo := curatedDemoLibrary
  let tilesWithImg ← populateDemoCache cacheRef demo.tiles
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
  | syncNow
  deriving Repr

inductive BgUpdate where
  | status (st : StatusResponse)
  | library (lib : LibraryResponse) (isDemo : Bool)
  | photoRendered (sha : String) (texSlot : Option Nat) (asset : Option PhotoTile)
  | syncFinished (msg : String)
  | message (msg : String)
  | syncBusy (busy : Bool)

private def pushUpdate (qRef : IO.Ref (Array BgUpdate)) (notify : IO Unit) (u : BgUpdate) : IO Unit := do
  qRef.modify (·.push u)
  notify

private def spawnCommand (cmd : BgCommand) (qRef : IO.Ref (Array BgUpdate))
    (cacheRef : IO.Ref ImageLruCache) (notify : IO Unit) : IO Unit := do
  let _ ← IO.asTask (prio := .dedicated) do
    match cmd with
    | .refreshAll demoForced =>
      if demoForced then
        let demo := curatedDemoLibrary
        let tiles ← populateDemoCache cacheRef demo.tiles
        pushUpdate qRef notify (.library { demo with tiles := tiles } true)
      else
        match ← fetchStatus with
        | .ok st =>
          pushUpdate qRef notify (.status st)
          match ← fetchLibrary .all false "" "" "" 200 320 with
          | .ok lib =>
            let tiles ← attachThumbsToTiles cacheRef lib.tiles
            pushUpdate qRef notify (.library { lib with tiles := tiles } false)
          | .error err =>
            pushUpdate qRef notify (.message s!"Library error: {err}")
        | .error _ =>
          -- Daemon offline: gracefully load curated demo library
          let demo := curatedDemoLibrary
          let tiles ← populateDemoCache cacheRef demo.tiles
          pushUpdate qRef notify (.library { demo with tiles := tiles } true)
    | .renderLightbox sha maxEdge prefetch =>
      match ← renderPhoto sha maxEdge prefetch with
      | .ok resp =>
        let slot ← loadRgbaIntoLru cacheRef resp.rgbaPath resp.width resp.height
        pushUpdate qRef notify (.photoRendered resp.sha256 slot resp.asset)
      | .error _ =>
        -- In demo/offline mode, keep existing thumbnail slot cleanly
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
          let slot ← loadRgbaIntoLru cacheRef resp.rgbaPath resp.width resp.height
          pushUpdate qRef notify (.photoRendered resp.sha256 slot resp.asset)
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
    | .syncNow =>
      pushUpdate qRef notify (.syncBusy true)
      match ← rpcSyncNow with
      | .ok summary =>
        pushUpdate qRef notify (.syncBusy false)
        pushUpdate qRef notify (.syncFinished summary)
        if let .ok st ← fetchStatus then
          pushUpdate qRef notify (.status st)
        if let .ok lib ← fetchLibrary .all false "" "" "" 200 320 then
          let tiles ← attachThumbsToTiles cacheRef lib.tiles
          pushUpdate qRef notify (.library { lib with tiles := tiles } false)
      | .error err =>
        pushUpdate qRef notify (.syncBusy false)
        pushUpdate qRef notify (.message s!"Sync offline: {err}")

private def applyUpdate (st : FolioState) (u : BgUpdate) : FolioState :=
  match u with
  | .status s =>
    { st with
      daemonOnline := s.online
      demoMode := false
      deviceId := s.deviceId
      hubUrl := s.hubUrl
      b2Remote := s.b2Remote
      turbojpeg := s.turbojpeg
      stats := s.stats }
  | .library lib isDemo =>
    { st with
      daemonOnline := !isDemo
      demoMode := isDemo
      stats := lib.stats
      tags := lib.tags
      recipes := lib.recipes
      months := lib.months
      tiles := lib.tiles
      statusMessage :=
        if isDemo then s!"Demo library ({lib.tiles.length} photos) · folio-photosd offline"
        else s!"Loaded {lib.tiles.length} photos from folio-photosd" }
  | .photoRendered sha slotOpt assetOpt =>
    let tiles' := match assetOpt with
      | some a => mapTileBySha st.tiles sha fun old =>
          { a with texId := old.texId, thumbPath := old.thumbPath, thumbW := old.thumbW, thumbH := old.thumbH }
      | none => st.tiles
    if st.viewerSha == some sha then
      { st with tiles := tiles', viewerTexId := slotOpt.orElse (fun _ => st.viewerTexId) }
    else
      { st with tiles := tiles' }
  | .syncFinished msg => { st with syncBusy := false, statusMessage := msg }
  | .message msg => { st with statusMessage := msg }
  | .syncBusy b => { st with syncBusy := b }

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
  viewerHiResSha : Option String := none
  activitySeq : Nat := 0
  deriving Inhabited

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

  let maybeSharpen (mm : LiveModel) : LiveModel :=
    match mm.ui.viewerSha with
    | some sha =>
      if mm.ui.viewerZoomPct >= 150 && mm.viewerHiResSha != some sha && !mm.ui.demoMode then
        { mm with viewerHiResSha := some sha, pendingCmds := mm.pendingCmds ++ [.renderLightbox sha 3864 []] }
      else mm
    | none => mm

  let openSha (s : FolioState) (sha : String) : LiveModel × Damage :=
    let s1 := reduce s (.openViewer sha)
    let prefetch := viewerNeighborShas s1
    (bump { m with ui := s1, viewerHiResSha := none, pendingCmds := m.pendingCmds ++ [.renderLightbox sha 2048 prefetch] }, some vp)

  let stepLightbox (s : FolioState) (delta : Int) : LiveModel × Damage :=
    let s1 := reduce s (.stepViewer delta)
    match s1.viewerSha with
    | some nextSha =>
      (bump { m with ui := s1, viewerHiResSha := none, pendingCmds := m.pendingCmds ++ [.renderLightbox nextSha 2048 (viewerNeighborShas s1)] }, some vp)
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
    else if eid == Ui.idSrcPhone || eid == Ui.idSideSrcPhone then
      onlyUi (reduce st (.setSourceFilter (if st.sourceFilter == .phone && eid == Ui.idSideSrcPhone then .all else .phone)))
    else if eid == Ui.idSrcICloud || eid == Ui.idSideSrcICloud then
      onlyUi (reduce st (.setSourceFilter (if st.sourceFilter == .icloud && eid == Ui.idSideSrcICloud then .all else .icloud)))
    else if eid == Ui.idSrcGoogle || eid == Ui.idSideSrcGoogle then
      onlyUi (reduce st (.setSourceFilter (if st.sourceFilter == .google && eid == Ui.idSideSrcGoogle then .all else .google)))
    else if eid == Ui.idSrcCanon || eid == Ui.idSideSrcCanon then
      onlyUi (reduce st (.setSourceFilter (if st.sourceFilter == .canon && eid == Ui.idSideSrcCanon then .all else .canon)))
    -- Top toolbar controls
    else if eid == Ui.idBtnPalette then
      onlyUi (reduce st .togglePalette)
    else if eid == Ui.idBtnFocus then
      onlyUi (reduce st .toggleSidebar)
    else if eid == Ui.idBtnTheme then
      onlyUi (reduce st .toggleTheme)
    else if eid == Ui.idBtnSync || eid == Ui.idBtnSyncNowBig then
      withCmd { st with statusMessage := "Syncing with hub & Backblaze B2..." } .syncNow
    else if eid == Ui.idBtnClearFilter then
      onlyUi { st with activeTag := "", activeRecipe := "", navSection := .allPhotos }
    -- Lightbox controls
    else if eid == Ui.idViewerClose then
      onlyUi (reduce st .escape)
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
      onlyUi (reduce st (.zoomBy 50))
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
      | 7 => onlyUi (reduce s0 (.setSourceFilter .phone))
      | 8 => onlyUi (reduce s0 (.setSourceFilter .icloud))
      | 9 => onlyUi (reduce s0 (.setSourceFilter .google))
      | 10 => onlyUi (reduce s0 (.setSourceFilter .canon))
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
    -- Filmstrip Scrubber Thumbnails
    else if eid >= Ui.idFilmstripBase && eid < Ui.idFilmstripBase + 50 then
      let offset := eid - Ui.idFilmstripBase
      let vis := visibleTiles st
      let visArr := vis.toArray
      let curIdxOpt : Option Nat :=
        match st.viewerSha with
        | none => none
        | some cur =>
          let rec findI (xs : List PhotoTile) (i : Nat) : Option Nat :=
            match xs with
            | [] => none
            | x :: rest => if x.sha256 == cur then some i else findI rest (i + 1)
          findI vis 0
      match curIdxOpt with
      | some curIdx =>
        let halfWin : Nat := 4
        let startIdx : Nat := if curIdx >= halfWin then curIdx - halfWin else 0
        let endIdx : Nat := min visArr.size (startIdx + 9)
        let startIdx := if endIdx - startIdx < 9 && endIdx >= 9 then endIdx - 9 else startIdx
        match visArr[startIdx + offset]? with
        | some target => openSha st target.sha256
        | none => (m, none)
      | none => (m, none)
    -- Photo Tiles
    else if eid >= Ui.idTileBase then
      let idx := eid - Ui.idTileBase
      match (visibleTiles st)[idx]? with
      | some t => openSha st t.sha256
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
    (maybeSharpen { m with pinchActive := false }, none)

  | .scroll x y dx dy =>
    if st.paletteOpen || st.tagPromptOpen then (m, none)
    else if st.viewerSha.isSome then
      let (_, vh) := currentViewportLogical rt
      -- Ctrl+Scroll zooms Lightbox anchored to cursor (`100%..800%`)
      if m.ctrlHeld && !st.cropActive then
        let delta : Int := if dy < 0 then 28 else -28
        let targetRaw : Int := Int.ofNat st.viewerZoomPct + delta
        let targetPct := clampZoomPct (if targetRaw < 0 then 0 else targetRaw.toNat)
        let gNew := currentLightboxGeom rt st (some targetPct)
        let lx : Int := x / (subPerPx : Int)
        let ly : Int := y / (subPerPx : Int)
        let s1 := reduce { st with hudVisible := true }
          (.setZoomAt targetPct (lx - gNew.stageW / 2) (ly - vh / 2) gNew.maxPanX gNew.maxPanY)
        (maybeSharpen (bump { m with ui := s1, swipeAccumX := 0 }), some vp)
      else if st.viewerZoomPct > minZoomPct && !st.cropActive then
        -- Two-finger trackpad pan when zoomed in
        let g := currentLightboxGeom rt st
        let s1 := reduce st (.panBy (-dx / 32) (-dy / 32) g.maxPanX g.maxPanY)
        (bump { m with ui := s1, swipeAccumX := 0 }, some vp)
      else if !st.cropActive && Int.natAbs dx > Int.natAbs dy && dx != 0 then
        -- Two-finger horizontal swipe at 100% zoom switches between photos (with cooldown)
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
      -- Smooth 1:1 natural touchpad scroll gain
      let step := dy * 3
      let nextInt := Int.ofNat st.scrollYSub + step
      let clamped := if nextInt < 0 then 0 else min limit nextInt.toNat
      if clamped == st.scrollYSub then (m, none)
      else onlyUi { st with scrollYSub := clamped }

  | .scrollTo _ off =>
    onlyUi { st with scrollYSub := off }

  | .pointerButton x y btn down =>
    if btn == 0x110 && st.viewerSha.isSome && !st.paletteOpen && !st.tagPromptOpen then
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
          let elapsed : UInt32 := m.lastEventMs - m.lastClickMs
          let isDbl := m.lastClickMs != 0 && elapsed <= 340 &&
            Int.natAbs (lx - m.lastClickX) <= 14 && Int.natAbs (ly - m.lastClickY) <= 14
          if isDbl then
            let targetPct := if st.viewerZoomPct > minZoomPct then minZoomPct else 250
            let gNew := currentLightboxGeom rt st (some targetPct)
            let s1 := reduce { st with hudVisible := true }
              (.setZoomAt targetPct (lx - gNew.stageW / 2) (ly - vh / 2) gNew.maxPanX gNew.maxPanY)
            (maybeSharpen (bump { m with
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
      ({ m with ctrlHeld := (mods &&& 0x02) != 0 }, none)

  | .key sym mods .pressed =>
    let shiftHeld := (mods &&& 0x01) != 0
    let ctrlHeld := (mods &&& 0x02) != 0 || sym == 0xFFE3 || sym == 0xFFE4
    let superHeld := (mods &&& 0x08) != 0
    let hasCtrlOrSuper := ctrlHeld || superHeld
    let m0 := { m with ctrlHeld := ctrlHeld }
    let onlyUi0 (nextUi : FolioState) : LiveModel × Damage := ({ m0 with ui := nextUi }, some vp)

    if sym == 0xFFE3 || sym == 0xFFE4 then
      (m0, none)
    else if sym == 0xFF1B then -- Escape
      onlyUi0 (reduce st .escape)
    else if (sym == 0xFF0D || sym == 0xFF8D) && st.cropActive then -- Enter saves crop (matching Flea)
      match st.viewerSha with
      | some sha =>
        let s1 := reduce st (.saveCrop sha)
        let tile := findTileBySha s1.tiles sha
        let rot := tile.map (·.rotateCw) |>.getD 0
        let crop := tile.bind (·.crop)
        ({ m0 with ui := s1, pendingCmds := m0.pendingCmds ++ [.setEdit sha rot crop] }, some vp)
      | none => (m0, none)
    else if hasCtrlOrSuper && (sym == 0x6B || sym == 0x4B) then -- Cmd/Ctrl+K
      onlyUi0 (reduce st .togglePalette)
    else if hasCtrlOrSuper && (sym == 0x62 || sym == 0x42) then -- Ctrl+Shift+B or Ctrl+B (Focus Mode)
      onlyUi0 (reduce st .toggleSidebar)
    else if ctrlHeld && (sym == 0x63 || sym == 0x43) then -- Ctrl+C (Copy photo)
      match st.viewerSha with
      | some sha => ({ m0 with pendingCmds := m0.pendingCmds ++ [.copyClipboard sha] }, some vp)
      | none => (m0, none)
    else if shiftHeld && (sym == 0x43 || sym == 0x63) && st.viewerSha.isSome then -- Shift+C (Crop overlay)
      onlyUi0 (reduce st .toggleCrop)
    else if sym == 0x66 || sym == 0x46 || (sym == 0x20 && st.viewerSha.isSome) then -- f / Space (Favorite)
      match st.viewerSha with
      | some sha =>
        let (m1, d) := doToggleFav st sha
        ({ m1 with ctrlHeld := ctrlHeld }, d)
      | none =>
        -- When hovering a tile in the grid, `f` toggles its favorite too!
        match rt.hoveredEntity with
        | some hid =>
          if hid >= Ui.idTileBase then
            match (visibleTiles st)[hid - Ui.idTileBase]? with
            | some t =>
              let (m1, d) := doToggleFav st t.sha256
              ({ m1 with ctrlHeld := ctrlHeld }, d)
            | none => (m0, none)
          else (m0, none)
        | none => (m0, none)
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
    else if (sym == 0x69 || sym == 0x49) && st.viewerSha.isSome then -- 'i' Inspector drawer
      onlyUi0 (reduce st .toggleInspector)
    else if (sym == 0xFF51 || sym == 0x68) && st.viewerSha.isSome then -- Left / 'h'
      let (m1, d) := stepLightbox st (-1)
      ({ m1 with ctrlHeld := ctrlHeld }, d)
    else if (sym == 0xFF53 || sym == 0x6C) && st.viewerSha.isSome then -- Right / 'l'
      let (m1, d) := stepLightbox st 1
      ({ m1 with ctrlHeld := ctrlHeld }, d)
    else if sym == 0x2B || sym == 0x3D then -- '+' / '=' Zoom in
      if st.viewerSha.isSome then (maybeSharpen (bump { m0 with ui := reduce st (.zoomBy 50) }), some vp)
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
  if dark.bg != 0x141414FF || dark.bgSidebar != 0x121313C2 || dark.darkroom != 0x0B0B0CFF ||
     dark.good != 0x199E70FF || dark.amber != 0xD9B23AFF || dark.photoCornerPx != 4 then
    IO.eprintln "FAIL: Orb Obsidian Dark palette token mismatch"
    return 1
  if light.bg != 0xFBFAF6FF || light.bgSidebar != 0xF6F6F4B8 || light.darkroom != 0x0B0B0CFF ||
     light.good != 0x10855BFF || light.amber != 0xC98500FF || light.photoCornerPx != 4 then
    IO.eprintln "FAIL: Warm Paper Light palette token mismatch"
    return 1
  if defaultFonts.uiSans != "IBM Plex Sans" || defaultFonts.editorialSerif != "Michelangelus" ||
     defaultFonts.metricsMono != "Lilex" then
    IO.eprintln "FAIL: Font triad mismatch"
    return 1

  -- 2. Verify justified & month-grouped grid layout invariants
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
    IO.eprintln s!"FAIL: layoutGroupedGrid header/tile mismatch (headers={grouped.headers.length}, tiles={grouped.tiles.length})"
    return 1
  for p in grouped.tiles do
    if p.x + p.w > containerW || p.w == 0 || p.h == 0 then
      IO.eprintln s!"FAIL: grouped tile out of bounds: {reprStr p}"
      return 1

  -- 3. Verify pure reducer transitions (default favorites, Fuji recipe clear, 4x rotate identity, crop presets, zoom clamp, involutions)
  let s0 : FolioState := { tiles := demo.tiles, stats := demo.stats }
  if s0.navSection != .favorites then
    IO.eprintln s!"FAIL: expected default navSection=.favorites, got {reprStr s0.navSection}"
    return 1
  let sFujiRec := reduce (reduce s0 (.setSourceFilter .fuji)) (.setRecipeFilter "Classic Chrome")
  let sAfterSrc := reduce sFujiRec (.setSourceFilter .icloud)
  if !sAfterSrc.activeRecipe.isEmpty || sAfterSrc.navSection == .recipes then
    IO.eprintln "FAIL: switching source away from Fuji did not clear activeRecipe"
    return 1
  let firstSha := (demo.tiles.head!).sha256
  let sRot4 := reduce (reduce (reduce (reduce s0 (.rotateCw firstSha)) (.rotateCw firstSha)) (.rotateCw firstSha)) (.rotateCw firstSha)
  let origRot := (findTileBySha s0.tiles firstSha).map (·.rotateCw) |>.getD 999
  let afterRot := (findTileBySha sRot4.tiles firstSha).map (·.rotateCw) |>.getD 999
  if origRot != afterRot then
    IO.eprintln s!"FAIL: 4x rotateCw did not return to original angle ({origRot} != {afterRot})"
    return 1

  let sZoomHi := reduce s0 (.zoomBy 9999)
  let sZoomLo := reduce sZoomHi (.zoomBy (-9999))
  if sZoomHi.viewerZoomPct != 800 || sZoomLo.viewerZoomPct != 100 then
    IO.eprintln s!"FAIL: zoom clamp expected [100, 800], got hi={sZoomHi.viewerZoomPct} lo={sZoomLo.viewerZoomPct}"
    return 1

  let sPinch := reduce s0 (.setZoomAt 250 120 (-60) 400 300)
  let sPinchBack := reduce sPinch (.setZoomAt 100 0 0 0 0)
  if sPinch.viewerZoomPct != 250 || sPinch.viewerPanX == 0 || sPinchBack.viewerZoomPct != 100 ||
     sPinchBack.viewerPanX != 0 || sPinchBack.viewerPanY != 0 then
    IO.eprintln "FAIL: cursor-anchored setZoomAt / reset pan invariant failed"
    return 1

  let sOpenZoom := reduce (reduce s0 (.openViewer firstSha)) (.setZoomAt 250 50 50 300 300)
  let sEscZoom := reduce sOpenZoom .escape
  let sEscClose := reduce sEscZoom .escape
  if sEscZoom.viewerZoomPct != 100 || !sEscZoom.viewerSha.isSome || sEscClose.viewerSha.isSome then
    IO.eprintln "FAIL: Esc must reset zoom to 100% before closing lightbox"
    return 1

  let draggedCrop := dragCropBox .br { xM := 100, yM := 100, wM := 400, hM := 400 } 150 100
  if draggedCrop.wM != 550 || draggedCrop.hM != 500 then
    IO.eprintln s!"FAIL: dragCropBox br expected 550x500, got {draggedCrop.wM}x{draggedCrop.hM}"
    return 1

  if reduce (reduce s0 .toggleSidebar) .toggleSidebar != s0 then
    IO.eprintln "FAIL: toggleSidebar involution failed"
    return 1
  if reduce (reduce s0 .toggleTheme) .toggleTheme != s0 then
    IO.eprintln "FAIL: toggleTheme involution failed"
    return 1

  let sOpen := reduce s0 (.openViewer firstSha)
  let sCrop := reduce sOpen (.applyCropPreset .ratio4x5)
  if !sCrop.cropActive || sCrop.cropPreset != .ratio4x5 then
    IO.eprintln "FAIL: crop preset transition failed"
    return 1
  let sEsc1 := reduce sCrop .escape
  let sEsc2 := reduce sEsc1 .escape
  if sEsc1.cropActive || !sEsc1.viewerSha.isSome || sEsc2.viewerSha.isSome then
    IO.eprintln "FAIL: escape hierarchy failed"
    return 1

  -- 4. Verify bounded LRU cache eviction & slot recycling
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
    IO.eprintln s!"FAIL: LRU eviction invariant failed (entries={lru.spec.entries.length}, bufs={lru.buffers.size}, evicted={evictedCount})"
    return 1

  -- 5. Verify pure JSON parser on RPC shape
  let sampleJson := "{\"ok\":true,\"result\":{\"online\":true,\"stats\":{\"total_assets\":10,\"favorites\":5}}}"
  match parseJson sampleJson with
  | none =>
    IO.eprintln "FAIL: JSON parser failed on sample status"
    return 1
  | some j =>
    let total := ((j.getField "result").bind (·.getField "stats")).map (·.getNat "total_assets" 0) |>.getD 0
    if total != 10 then
      IO.eprintln s!"FAIL: JSON parsed total_assets={total}, expected 10"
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

def main (args : List String) : IO UInt32 := do
  if args.contains "--self-test" then
    return ← runSelfTest

  let baseCfg := Runtime.parseRuntimeArgs args
  let mode : ThemeMode := if baseCfg.darkTheme then .dark else .light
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
    let cacheRef ← IO.mkRef ({} : ImageLruCache)
    let mut initSt ← demoStateWithCache mode cacheRef
    if fujiFlag then
      initSt := reduce initSt (.setSourceFilter .fuji)
    if openViewerFlag then
      if let some first := (visibleTiles initSt).head?.orElse (fun _ => initSt.tiles.head?) then
        initSt := { (reduce initSt (.openViewer first.sha256)) with inspectorOpen := args.contains "--inspector" }
        if args.contains "--zoom" then
          initSt := reduce initSt (.setZoomAt 220 90 (-40) 600 400)
        if args.contains "--crop" then
          initSt := reduce initSt (.applyCropPreset .ratio3x2)
    let cache ← cacheRef.get
    let rt0 ← Runtime.initRuntime { rcfg with headless := true } initSt
    let extraFonts ← openExtraFonts
    let rtWithImgs :=
      { rt0 with atlas := { rt0.atlas with images := cache.buffers, imagesGen := cache.gen } }
    let rt1 ← Runtime.stepFrameWithRegions rtWithImgs (fun _ s _ => (s, none)) (fun rt => Ui.buildFrame rt extraFonts)
    if let some parent := outPath.parent then
      IO.FS.createDirAll parent
    Vulkan.writeFramebufferPNG rt1.vulkan outPath
    closeExtraFonts extraFonts
    Runtime.shutdownRuntime rt1
    IO.println s!"wrote golden {outPath} ({rcfg.width}x{rcfg.height}, theme={reprStr mode}, images={cache.buffers.size})"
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
    let cacheRef ← IO.mkRef ({} : ImageLruCache)
    let lastActSeqRef ← IO.mkRef (0 : Nat)
    let lastActMsRef ← IO.mkRef (← IO.monoMsNow)
    let hudTimerGenRef ← IO.mkRef (0 : Nat)

    let rt ← Runtime.withProducerWake fun wakeFd notify => do
      spawnCommand (.refreshAll demoForced) qRef cacheRef notify
      Runtime.runWindow rt0
        handleEvent
        (fun rt => do
          let cache ← cacheRef.get
          let rtUi : Runtime.RuntimeState FolioState :=
            { app := rt.app.ui
              wayland := rt.wayland
              vulkan := rt.vulkan
              atlas :=
                if rt.atlas.imagesGen != cache.gen then
                  { rt.atlas with images := cache.buffers, imagesGen := cache.gen }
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
          Ui.buildFrame rtUi extraFonts)
        (fun rt => do
          let mut model := rt.app
          let mut dmg : Damage := none
          if !model.pendingCmds.isEmpty then
            for c in model.pendingCmds do
              spawnCommand c qRef cacheRef notify
            model := { model with pendingCmds := [] }
          let ups ← qRef.modifyGet (fun arr => (arr, #[]))
          if !ups.isEmpty then
            let nextUi := ups.foldl applyUpdate model.ui
            model := { model with ui := nextUi }
            dmg := some rt.viewportDeviceRect
          -- Single-shot calm darkroom HUD auto-hide after 2.4s of pointer/key inactivity
          let nowMs ← IO.monoMsNow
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
