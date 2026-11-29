import LeanUI.Defs
import LeanUI.Kernel
import LeanUI.Text
import LeanUI.Runtime
import FolioDesktop.Theme
import FolioDesktop.State
import FolioDesktop.GridLayout
/-!
# FolioDesktop.Ui — Orb Obsidian Dark & Warm Paper Light 3-pane scene builder (`LeanUI`)

Layout:
- Collapsible frosted left sidebar (`224px`, hidden in Focus Mode `Ctrl+Shift+B`) with:
  Library (`All Photos`, `Favorites` + pinned offline count, `Recent Edits`),
  Sources (`Fuji`, `Phone`, `iCloud`, `Google`, `Canon`),
  Fuji Recipes, Tags, and bottom B2 Sync pill (`#199E70` dot).
- Main canvas with top toolbar (Source pills, `Cmd+K` palette, Focus Mode, Theme, Sync) and
  justified masonry photo grid with `Michelangelus` editorial month headers (`November 2026`),
  subtle amber favorite star badges, and green B2/offline pin dots.
- `#0B0B0C` pure darkroom Fullscreen Lightbox with `[`/`]` rotate, `Shift+C` rule-of-thirds crop
  overlay & presets (`Free`, `3:2`, `4:5`, `1:1`, `Reset`, `Save`), `f` favorite star,
  `i` EXIF + Fuji Recipe + B2 provenance inspector drawer (`Lilex`), `Ctrl+C` Copy, zoom readout.
- Command Palette (`Cmd/Ctrl+K`) and Quick Tag prompt overlays.
-/
namespace FolioDesktop.Ui

open LeanUI

-- =============================================================================
-- Stable EntityIds for interactive controls
-- =============================================================================

-- Navigation & Sidebar
def idNavAll : EntityId := 10
def idNavFavorites : EntityId := 11
def idNavRecentEdits : EntityId := 12
def idNavSync : EntityId := 13

-- Source filters (both sidebar & top toolbar map to these or distinct ids)
def idSrcAll : EntityId := 20
def idSrcFuji : EntityId := 21
def idSrcPhone : EntityId := 22
def idSrcICloud : EntityId := 23
def idSrcGoogle : EntityId := 24
def idSrcCanon : EntityId := 25

def idSideSrcAll : EntityId := 30
def idSideSrcFuji : EntityId := 31
def idSideSrcPhone : EntityId := 32
def idSideSrcICloud : EntityId := 33
def idSideSrcGoogle : EntityId := 34
def idSideSrcCanon : EntityId := 35

-- Toolbar buttons
def idBtnPalette : EntityId := 40
def idBtnFocus : EntityId := 41
def idBtnTheme : EntityId := 42
def idBtnSync : EntityId := 43
def idBtnClearFilter : EntityId := 44
def idBtnSyncPill : EntityId := 45
def idBtnSyncNowBig : EntityId := 46

-- Lightbox controls
def idViewerPrev : EntityId := 60
def idViewerNext : EntityId := 61
def idViewerRotateCcw : EntityId := 62
def idViewerRotateCw : EntityId := 63
def idViewerCrop : EntityId := 64
def idViewerFavorite : EntityId := 65
def idViewerCopy : EntityId := 66
def idViewerTag : EntityId := 67
def idViewerInspector : EntityId := 68
def idViewerClose : EntityId := 69
def idViewerZoomOut : EntityId := 70
def idViewerZoomReset : EntityId := 71
def idViewerZoomIn : EntityId := 72

-- Crop overlay preset bar
def idCropFree : EntityId := 80
def idCrop3x2 : EntityId := 81
def idCrop4x5 : EntityId := 82
def idCrop1x1 : EntityId := 83
def idCropReset : EntityId := 84
def idCropSave : EntityId := 85

-- Scroll & modal backdrops
def idGridScroll : EntityId := 90
def idPaletteBackdrop : EntityId := 91
def idTagBackdrop : EntityId := 92

-- Indexed dynamic ranges
def idRecipeBase : EntityId := 200      -- up to 249
def idTagBase : EntityId := 300         -- up to 349
def idPaletteActionBase : EntityId := 400 -- up to 449
def idQuickTagBase : EntityId := 500    -- up to 549
def idTileBase : EntityId := 10000      -- 10000 + tile index in visibleTiles

def formatBytes (n : Nat) : String :=
  if n >= 1073741824 then
    let tenths := (n * 10) / 1073741824
    s!"{tenths / 10}.{tenths % 10} GB"
  else if n >= 1048576 then
    let tenths := (n * 10) / 1048576
    s!"{tenths / 10}.{tenths % 10} MB"
  else if n >= 1024 then
    s!"{n / 1024} KB"
  else
    s!"{n} B"

def truncateStr (s : String) (maxChars : Nat) : String :=
  if s.length <= maxChars then s
  else if maxChars <= 1 then "…"
  else (s.take (maxChars - 1)).toString ++ "…"

def quickTagChoices : List String :=
  ["kyoto", "street", "portraits", "architecture", "coast", "dusk", "monochrome", "print"]

def paletteActions : List (String × String) :=
  [ ("All Photos", "1")
  , ("Favorites & Offline Vault", "2")
  , ("Recent Edits", "3")
  , ("Backblaze B2 & Hub Sync", "4")
  , ("Toggle Focus Mode (Hide Sidebar)", "Ctrl+Shift+B")
  , ("Toggle Dark / Warm Paper Theme", "T")
  , ("Filter Source: Fujifilm", "F")
  , ("Filter Source: Phone", "")
  , ("Filter Source: iCloud", "")
  , ("Filter Source: Google Photos", "")
  , ("Filter Source: Canon", "")
  , ("Clear All Filters", "Esc")
  , ("Sync Now with Hub & B2", "R")
  ]

private structure Builder where
  sc : Nat
  ac : Text.GlyphAtlasCache
  prims : Scene := #[]
  hits : Array (EntityId × Rect) := #[]
  focus : Array EntityId := #[]

private def px (sc : Nat) (n : Int) : Int := (n * (sc : Int)) / (scaleDen : Int)
private def pxN (sc : Nat) (n : Nat) : Nat := (n * sc) / scaleDen
private def sub (n : Int) : Int := n * (subPerPx : Int)

private def devRect (sc : Nat) (x y w h : Int) : Rect :=
  { x := px sc x, y := px sc y, w := px sc w, h := px sc h }

private def subRect (x y w h : Int) : Rect :=
  { x := sub x, y := sub y, w := sub w, h := sub h }

private def pushQuad (b : Builder) (x y w h : Int) (fill : Color) (rad : Nat := 0)
    (bw : Nat := 0) (border : Color := 0) : Builder :=
  let bwPx := if bw > 0 then max 1 (pxN b.sc bw) else 0
  { b with prims := b.prims.push (.quad (devRect b.sc x y w h) fill (pxN b.sc rad) bwPx border) }

private def pushRRect (b : Builder) (x y w h : Int) (fill : Color)
    (bt br bb bl : Nat) (border : Color) : Builder :=
  let s (v : Nat) := if v > 0 then max 1 (pxN b.sc v) else 0
  { b with prims := b.prims.push (.rrect (devRect b.sc x y w h) fill (0, 0, 0, 0) (s bt, s br, s bb, s bl) border) }

private def pushHit (b : Builder) (id : EntityId) (x y w h : Int) : Builder :=
  { b with hits := b.hits.push (id, subRect x y w h), focus := b.focus.push id }

private def drawText (b : Builder) (font : Text.FontHandle) (pt : Nat)
    (x y : Int) (col : Color) (txt : String) (features : String := "") : IO Builder := do
  if txt.isEmpty || font.facePtr == 0 then return b
  let (ac', _, glyphs) ← Text.layoutTextRun b.ac font (pt * subPerPx) b.sc (sub x) (sub y) col txt features
  return { b with ac := ac', prims := b.prims ++ glyphs }

private def drawButton (b : Builder) (font : Text.FontHandle) (id : EntityId)
    (x y w h : Int) (label : String) (hovered : Bool)
    (fill fillHov border fg : Color) (pt : Nat := 12) (rad : Nat := 7) : IO Builder := do
  let f := if hovered then fillHov else fill
  let b1 := pushQuad b x y w h f rad (if border == 0 then 0 else 1) border
  let b2 := pushHit b1 id x y w h
  let estW : Int := (label.length : Int) * (pt : Int) * 54 / 100
  let tx := max (x + 8) (x + (w - estW) / 2)
  let ty := y + (h / 2) + 4
  drawText b2 font pt tx ty fg label

private def drawPill (b : Builder) (font : Text.FontHandle) (id : EntityId)
    (x y w h : Int) (label : String) (active hovered : Bool)
    (bgNorm bgAct bgHov border fgNorm fgAct : Color) (pt : Nat := 11) : IO Builder := do
  let fill := if active then bgAct else if hovered then bgHov else bgNorm
  let fg := if active then fgAct else fgNorm
  let bw := if active || border != 0 then 1 else 0
  let b1 := pushQuad b x y w h fill 6 bw border
  let b2 := pushHit b1 id x y w h
  let estW : Int := (label.length : Int) * (pt : Int) * 54 / 100
  let tx := max (x + 8) (x + (w - estW) / 2)
  let ty := y + (h / 2) + 4
  drawText b2 font pt tx ty fg label

private def drawSideRow (b : Builder) (labelFont badgeFont : Text.FontHandle)
    (id : EntityId) (x y w h : Int) (label badge : String)
    (active hovered : Bool) (dotCol : Option Color)
    (actBg hovBg fgNorm fgAct fgSubtle : Color) : IO Builder := do
  let mut b0 := b
  let fill := if active then actBg else if hovered then hovBg else 0
  if fill != 0 then
    b0 := pushQuad b0 x y w h fill 6
  b0 := pushHit b0 id x y w h
  let mut textX := x + 10
  if let some dc := dotCol then
    b0 := pushQuad b0 (x + 10) (y + (h - 7) / 2) 7 7 dc 4
    textX := x + 23
  b0 ← drawText b0 labelFont 12 textX (y + (h / 2) + 4) (if active then fgAct else fgNorm) (truncateStr label 20)
  if !badge.isEmpty then
    let estB : Int := (badge.length : Int) * 6 + 6
    b0 ← drawText b0 badgeFont 10 (x + w - estB - 6) (y + (h / 2) + 4) fgSubtle badge "tnum"
  return b0

private def formatTone (opt : Option Int) : String :=
  match opt with
  | none => "—"
  | some v => if v > 0 then s!"+{v}" else toString v

/-- Build the complete scene, hit-test list, focus order, and scroll regions for Folio Photos. -/
def buildFrame (rt : Runtime.RuntimeState FolioState) (serifFont : Text.FontHandle) :
    IO (Runtime.FrameView × List Runtime.ScrollRegion) := do
  let st := rt.app
  let pal := palette st.theme
  let sc := rt.wayland.scale120
  let (bw, bh) := rt.wayland.deviceBufferSize
  let vw : Int := max 360 ((bw : Int) * (scaleDen : Int) / max 1 (sc : Int))
  let vh : Int := max 240 ((bh : Int) * (scaleDen : Int) / max 1 (sc : Int))
  let hov := rt.hoveredEntity
  let headFont := if serifFont.facePtr != 0 then serifFont else rt.semiboldFont

  let mut b : Builder := { sc := sc, ac := rt.atlas }

  let sidebarW : Int := if st.sidebarHidden then 0 else min 224 (vw / 3)
  let hoverBg : Color := if st.theme == .dark then 0x242426FF else 0xEBE8DFFF
  let activeBg : Color := if st.theme == .dark then 0x272729FF else 0xE4E0D6FF
  let pillBorder : Color := pal.border
  let primaryBtnBg := pal.fgStrong
  let primaryBtnHov : Color := if st.theme == .dark then 0xFFFFFFFF else 0x2B2823FF
  let primaryBtnFg := pal.bg

  -- ===========================================================================
  -- 1. COLLAPSIBLE FROSTED LEFT SIDEBAR (`224px`, hidden in Focus Mode)
  -- ===========================================================================
  if sidebarW > 0 then
    b := pushRRect b 0 0 sidebarW vh pal.bgSidebar 0 1 0 0 pal.border

    -- Brand header (`Michelangelus` serif + subtle live dot)
    b := pushQuad b 16 19 8 8 (if st.daemonOnline then pal.good else pal.amber) 4
    b ← drawText b headFont 17 31 28 pal.fgStrong "Folio Photos"

    let itemX : Int := 10
    let itemW : Int := sidebarW - 20
    let mut sy : Int := 52

    -- LIBRARY section
    b ← drawText b rt.primaryFont 10 18 sy pal.fgSubtle "LIBRARY"
    sy := sy + 10
    let totalCount := max st.stats.totalAssets st.tiles.length
    let favCount := max st.stats.favorites (st.tiles.filter (·.favorite)).length
    let pinCount := max st.stats.pinnedFavorites (st.tiles.filter (·.pinnedOffline)).length
    let editCount := (st.tiles.filter (·.hasEdits)).length

    b ← drawSideRow b (if st.navSection == .allPhotos then rt.semiboldFont else rt.primaryFont) rt.monoFont
          idNavAll itemX sy itemW 28 "All Photos" (toString totalCount)
          (st.navSection == .allPhotos && st.activeTag.isEmpty && st.activeRecipe.isEmpty)
          (hov == some idNavAll) none activeBg hoverBg pal.fg pal.fgStrong pal.fgSubtle
    sy := sy + 30

    let favBadge := if pinCount > 0 then s!"{favCount} · {pinCount} pin" else toString favCount
    b ← drawSideRow b (if st.navSection == .favorites then rt.semiboldFont else rt.primaryFont) rt.monoFont
          idNavFavorites itemX sy itemW 28 "Favorites" favBadge
          (st.navSection == .favorites) (hov == some idNavFavorites) (some pal.amber)
          activeBg hoverBg pal.fg pal.fgStrong pal.fgSubtle
    sy := sy + 30

    b ← drawSideRow b (if st.navSection == .recentEdits then rt.semiboldFont else rt.primaryFont) rt.monoFont
          idNavRecentEdits itemX sy itemW 28 "Recent Edits" (if editCount > 0 then toString editCount else "")
          (st.navSection == .recentEdits) (hov == some idNavRecentEdits) none
          activeBg hoverBg pal.fg pal.fgStrong pal.fgSubtle
    sy := sy + 42

    -- SOURCES section
    b ← drawText b rt.primaryFont 10 18 sy pal.fgSubtle "SOURCES"
    sy := sy + 10
    let sources : List (EntityId × SourceFilter × String) :=
      [ (idSideSrcFuji, .fuji, "Fuji")
      , (idSideSrcPhone, .phone, "Phone")
      , (idSideSrcICloud, .icloud, "iCloud")
      , (idSideSrcGoogle, .google, "Google")
      , (idSideSrcCanon, .canon, "Canon")
      ]
    for (sid, sf, lbl) in sources do
      let cnt := (st.tiles.filter (fun t => sf.matchesSource t.source)).length
      let isAct := st.sourceFilter == sf
      b ← drawSideRow b (if isAct then rt.semiboldFont else rt.primaryFont) rt.monoFont
            sid itemX sy itemW 26 lbl (if cnt > 0 then toString cnt else "")
            isAct (hov == some sid) (if isAct then some pal.accent else none)
            activeBg hoverBg pal.fgMuted pal.fgStrong pal.fgSubtle
      sy := sy + 27

    -- FUJI RECIPES section (if vertical space permits)
    let bottomReserve : Int := 72
    if sy + 64 < vh - bottomReserve && !st.recipes.isEmpty then
      sy := sy + 14
      b ← drawText b rt.primaryFont 10 18 sy pal.fgSubtle "FUJI RECIPES"
      sy := sy + 10
      let mut rIdx := 0
      for rc in st.recipes.take 5 do
        if sy + 28 < vh - bottomReserve then
          let rid := idRecipeBase + rIdx
          let isAct := st.activeRecipe == rc.film
          b ← drawSideRow b (if isAct then rt.semiboldFont else rt.primaryFont) rt.monoFont
                rid itemX sy itemW 25 rc.film (toString rc.count)
                isAct (hov == some rid) (if isAct then some pal.amber else none)
                activeBg hoverBg pal.fgMuted pal.fgStrong pal.fgSubtle
          sy := sy + 26
        rIdx := rIdx + 1

    -- TAGS section (if vertical space permits)
    if sy + 60 < vh - bottomReserve && !st.tags.isEmpty then
      sy := sy + 14
      b ← drawText b rt.primaryFont 10 18 sy pal.fgSubtle "TAGS"
      sy := sy + 10
      let mut tIdx := 0
      for tc in st.tags.take 5 do
        if sy + 28 < vh - bottomReserve then
          let tid := idTagBase + tIdx
          let isAct := st.activeTag == tc.tag
          b ← drawSideRow b (if isAct then rt.semiboldFont else rt.primaryFont) rt.monoFont
                tid itemX sy itemW 25 s!"#{tc.tag}" (toString tc.count)
                isAct (hov == some tid) none
                activeBg hoverBg pal.fgMuted pal.fgStrong pal.fgSubtle
          sy := sy + 26
        tIdx := tIdx + 1

    -- Bottom B2 Sync pill (`#199E70` green dot)
    let pillH : Int := 44
    let pillY := vh - pillH - 12
    let pillHover := hov == some idBtnSyncPill
    b := pushQuad b 12 pillY (sidebarW - 24) pillH (if pillHover then hoverBg else pal.surface) 9 1 pal.border
    b := pushHit b idBtnSyncPill 12 pillY (sidebarW - 24) pillH
    let syncDotCol := if st.syncBusy then pal.amber else if st.daemonOnline || st.demoMode then pal.good else pal.fgSubtle
    b := pushQuad b 24 (pillY + 13) 8 8 syncDotCol 4
    let syncTitle :=
      if st.syncBusy then "Syncing B2..."
      else if st.daemonOnline then "B2 Vault Synced"
      else "Demo · Offline"
    b ← drawText b rt.semiboldFont 11 38 (pillY + 20) pal.fgStrong syncTitle
    let b2Cnt := max st.stats.archivedB2 (st.tiles.filter (·.archivedB2)).length
    let syncSub := s!"{b2Cnt}/{totalCount} B2 · {pinCount} pinned"
    b ← drawText b rt.monoFont 10 24 (pillY + 35) pal.fgMuted syncSub "tnum"

  -- ===========================================================================
  -- 2. MAIN CANVAS TOP TOOLBAR
  -- ===========================================================================
  let mainX := sidebarW
  let mainW := max 240 (vw - sidebarW)
  let topH : Int := 52
  b := pushRRect b mainX 0 mainW topH pal.bg 0 0 1 0 pal.border

  -- Source pills on left of toolbar
  let toolbarSources : List (EntityId × SourceFilter × Int) :=
    [ (idSrcAll, .all, 44)
    , (idSrcFuji, .fuji, 48)
    , (idSrcPhone, .phone, 56)
    , (idSrcICloud, .icloud, 58)
    , (idSrcGoogle, .google, 60)
    , (idSrcCanon, .canon, 56)
    ]
  let mut pxCursor := mainX + 16
  let rightReserve : Int := 314
  for (sid, sf, pw) in toolbarSources do
    if pxCursor + pw < mainX + mainW - rightReserve then
      let isAct := st.sourceFilter == sf
      b ← drawPill b (if isAct then rt.semiboldFont else rt.primaryFont) sid pxCursor 13 pw 26 sf.label
            isAct (hov == some sid) 0 activeBg hoverBg (if isAct then pal.border else 0) pal.fgMuted pal.fgStrong 11
      pxCursor := pxCursor + pw + 5

  -- Active recipe / tag filter chip (when selected and room permits)
  if (!st.activeTag.isEmpty || !st.activeRecipe.isEmpty) && pxCursor + 120 < mainX + mainW - rightReserve then
    let chipLbl := if !st.activeTag.isEmpty then s!"#{st.activeTag} ×" else s!"{truncateStr st.activeRecipe 14} ×"
    b ← drawButton b rt.monoFont idBtnClearFilter (pxCursor + 6) 13 116 26 chipLbl
          (hov == some idBtnClearFilter) pal.surfaceElevated hoverBg pal.accent pal.accent 10 6

  -- Right toolbar buttons: Cmd+K, Focus, Theme, Sync
  let rx := mainX + mainW - 16
  b ← drawButton b rt.primaryFont idBtnSync (rx - 56) 13 56 26 (if st.syncBusy then "..." else "Sync")
        (hov == some idBtnSync) pal.surface hoverBg pillBorder pal.fgStrong 11 6
  let themeLbl := if st.theme == .dark then "Paper" else "Obsidian"
  b ← drawButton b rt.primaryFont idBtnTheme (rx - 126) 13 64 26 themeLbl
        (hov == some idBtnTheme) pal.surface hoverBg pillBorder pal.fgMuted 11 6
  let focusLbl := if st.sidebarHidden then "Sidebar" else "Focus"
  b ← drawButton b rt.primaryFont idBtnFocus (rx - 190) 13 58 26 focusLbl
        (hov == some idBtnFocus) (if st.sidebarHidden then activeBg else pal.surface) hoverBg pillBorder
        (if st.sidebarHidden then pal.fgStrong else pal.fgMuted) 11 6
  b ← drawButton b rt.monoFont idBtnPalette (rx - 294) 13 98 26 "Search  ⌘K"
        (hov == some idBtnPalette) pal.surface hoverBg pillBorder pal.fgMuted 11 6

  -- ===========================================================================
  -- 3. MAIN CANVAS BODY (Justified Grid with Michelangelus Month Headers OR Sync View)
  -- ===========================================================================
  let mut scrollRegions : List Runtime.ScrollRegion := []
  let padX : Int := 20
  let bodyX := mainX + padX
  let bodyY := topH + 12
  let bodyW := max 180 (mainW - 2 * padX)
  let bodyH := max 120 (vh - bodyY - 12)

  if st.navSection == .sync then
    -- B2 Archive, Hub CRDT & Offline Favorites Vault dashboard
    let cardW := min 740 bodyW
    b ← drawText b headFont 22 bodyX (bodyY + 26) pal.fgStrong "Backblaze B2 & Favorites Vault"
    b ← drawText b rt.primaryFont 12 bodyX (bodyY + 48) pal.fgMuted
          "End-to-end content-addressed archive with HLC CRDT metadata sync and offline pinned favorites."

    let c1Y := bodyY + 68
    b := pushQuad b bodyX c1Y cardW 152 pal.surface 10 1 pal.border
    b := pushQuad b (bodyX + 18) (c1Y + 22) 10 10 (if st.daemonOnline then pal.good else pal.amber) 5
    b ← drawText b rt.semiboldFont 14 (bodyX + 36) (c1Y + 31) pal.fgStrong
          (if st.daemonOnline then s!"Connected to folio-photosd · {st.deviceId}" else "Offline / Curated Demo Mode")
    b ← drawText b rt.monoFont 11 (bodyX + 18) (c1Y + 56) pal.fgMuted
          s!"B2 Remote : {if st.b2Remote.isEmpty then "b2:folio-vault (local-first)" else st.b2Remote}"
    b ← drawText b rt.monoFont 11 (bodyX + 18) (c1Y + 76) pal.fgMuted
          s!"Hub URL   : {if st.hubUrl.isEmpty then "Local Unix socket ($XDG_RUNTIME_DIR/folio-photosd.sock)" else st.hubUrl}"
    b ← drawText b rt.monoFont 11 (bodyX + 18) (c1Y + 96) pal.fgMuted
          s!"Decoder   : {if st.turbojpeg then "libjpeg-turbo SIMD active" else "Pure Rust image decoder"}"
    b ← drawButton b rt.semiboldFont idBtnSyncNowBig (bodyX + 18) (c1Y + 108) 144 32
          (if st.syncBusy then "Syncing..." else "Sync Now")
          (hov == some idBtnSyncNowBig) primaryBtnBg primaryBtnHov 0 primaryBtnFg 12 7

    -- Metrics strip (`Lilex` monospace)
    let mY := c1Y + 170
    let boxW := (cardW - 24) / 3
    b := pushQuad b bodyX mY boxW 86 pal.surface 10 1 pal.border
    b ← drawText b rt.primaryFont 10 (bodyX + 14) (mY + 22) pal.fgSubtle "ARCHIVED ON B2"
    b ← drawText b rt.monoFont 20 (bodyX + 14) (mY + 52) pal.good s!"{st.stats.archivedB2} / {st.stats.totalAssets}" "tnum"
    b ← drawText b rt.monoFont 10 (bodyX + 14) (mY + 72) pal.fgMuted "immutable SHA-256"

    let m2X := bodyX + boxW + 12
    b := pushQuad b m2X mY boxW 86 pal.surface 10 1 pal.border
    b ← drawText b rt.primaryFont 10 (m2X + 14) (mY + 22) pal.fgSubtle "OFFLINE FAVORITES"
    b ← drawText b rt.monoFont 20 (m2X + 14) (mY + 52) pal.amber s!"{st.stats.pinnedFavorites} pinned" "tnum"
    b ← drawText b rt.monoFont 10 (m2X + 14) (mY + 72) pal.fgMuted (formatBytes st.stats.pinnedBytes) "tnum"

    let m3X := bodyX + 2 * (boxW + 12)
    b := pushQuad b m3X mY boxW 86 pal.surface 10 1 pal.border
    b ← drawText b rt.primaryFont 10 (m3X + 14) (mY + 22) pal.fgSubtle "CRDT OP-LOG"
    b ← drawText b rt.monoFont 20 (m3X + 14) (mY + 52) pal.accent s!"{st.stats.totalOps} ops" "tnum"
    b ← drawText b rt.monoFont 10 (m3X + 14) (mY + 72) pal.fgMuted (truncateStr st.stats.lastHlc 24)

    b ← drawText b rt.monoFont 11 bodyX (mY + 114) pal.fgMuted st.statusMessage
  else
    let vis := visibleTiles st
    if vis.isEmpty then
      b ← drawText b headFont 22 (bodyX + 12) (bodyY + 48) pal.fgStrong "No photos match the current view"
      b ← drawText b rt.primaryFont 13 (bodyX + 12) (bodyY + 76) pal.fgMuted
            "Press Esc to clear active filters or switch sources in the top bar."
    else
      let gridRes := layoutGroupedGrid vis st.rowHeightPx 10 42 22 bodyW.toNat
      let totalContentH := gridRes.totalHeight + 24
      let maxScrollPx : Nat := if totalContentH > bodyH.toNat then totalContentH - bodyH.toNat else 0
      let limitYSub : SubPx := maxScrollPx * subPerPx
      let scrollPx : Int := (min st.scrollYSub limitYSub) / subPerPx

      scrollRegions :=
        [{ id := idGridScroll
           bounds := subRect bodyX bodyY bodyW bodyH
           limitY := limitYSub
           offsetY := min st.scrollYSub limitYSub
           hasScrollbar := limitYSub > 0 }]

      b := { b with prims := b.prims.push (.clipPush (devRect sc bodyX bodyY bodyW bodyH)) }

      -- Month headers (`Michelangelus` editorial serif)
      for hdr in gridRes.headers do
        let hy : Int := bodyY + (hdr.y : Int) - scrollPx
        if hy + 40 >= bodyY && hy <= bodyY + bodyH + 20 then
          b ← drawText b headFont 20 bodyX (hy + 26) pal.fgStrong hdr.label
          let countTxt := if hdr.count == 1 then "1 photo" else s!"{hdr.count} photos"
          let labelEstW : Int := (hdr.label.length : Int) * 10 + 18
          b ← drawText b rt.monoFont 10 (bodyX + labelEstW) (hy + 25) pal.fgSubtle countTxt "tnum"

      -- Placed justified photo tiles (O(1) array indexing for 120 Hz scroll)
      let visArr := vis.toArray
      for p in gridRes.tiles do
        let tx : Int := bodyX + (p.x : Int)
        let ty : Int := bodyY + (p.y : Int) - scrollPx
        let tw : Int := p.w
        let th : Int := p.h
        if ty + th >= bodyY - 24 && ty <= bodyY + bodyH + 24 then
          let tileOpt := visArr[p.tileIdx]?
          let tileEnt : EntityId := idTileBase + p.tileIdx
          let isHov := hov == some tileEnt

          match tileOpt.bind (·.texId) with
          | some texIdx =>
            b := { b with prims := b.prims.push (.image texIdx ⟨0, 0, 0, 0⟩ (devRect sc tx ty tw th) (pxN sc pal.photoCornerPx)) }
          | none =>
            b := pushQuad b tx ty tw th pal.surfaceElevated pal.photoCornerPx 1 pal.border

          if isHov then
            b := pushQuad b tx ty tw th 0 pal.photoCornerPx 1 pal.fgStrong

          -- Clipped hit target
          let hitY0 := max bodyY ty
          let hitY1 := min (bodyY + bodyH) (ty + th)
          if hitY1 > hitY0 then
            b := pushHit b tileEnt tx hitY0 tw (hitY1 - hitY0)

          if let some t := tileOpt then
            -- Subtle coral-rose Favorite heart badge (top-left, matches Android Monolith UI)
            if t.favorite then
              b := pushQuad b (tx + 8) (ty + 8) 22 20 0x141414B8 10 1 0xEAE5DC38
              b ← drawText b rt.semiboldFont 11 (tx + 14) (ty + 22) 0xEF7F8BFF "♥"

            -- Optional edited indicator pill (rotation/crop)
            if t.hasEdits then
              let ex := if t.favorite then tx + 34 else tx + 8
              let editLbl := if (t.rotateCw % 360) != 0 then s!"{t.rotateCw % 360}°" else "CROP"
              b := pushQuad b ex (ty + 8) 34 20 0x0B0B0CCC 5
              b ← drawText b rt.monoFont 9 (ex + 6) (ty + 21) pal.accent editLbl

            -- Subtle green B2 / offline pin dot (top-right)
            if t.pinnedOffline || t.archivedB2 then
              b := pushQuad b (tx + tw - 18) (ty + 10) 10 10 0x0B0B0CCC 5
              b := pushQuad b (tx + tw - 16) (ty + 12) 6 6 pal.good 3

            -- Bottom film/stem caption on hover or when placeholder
            if isHov || t.texId.isNone then
              b := pushQuad b tx (ty + th - 26) tw 26 0x0B0B0CD4 0
              let maxChars := max 8 ((tw.toNat - 14) / 7)
              let capRaw :=
                if !t.recipeFilm.isEmpty then s!"{t.stem} · {t.recipeFilm}"
                else if !t.cameraModel.isEmpty then s!"{t.stem} · {t.cameraModel}"
                else t.stem
              b ← drawText b rt.monoFont 10 (tx + 8) (ty + th - 9) 0xE6E6E5FF (truncateStr capRaw maxChars)

      b := { b with prims := b.prims.push .clipPop }

      -- Overlay scrollbar
      if limitYSub > 0 then
        let barH : Int := max 28 ((bodyH * bodyH) / (max 1 totalContentH : Int))
        let barY : Int := bodyY + ((bodyH - barH) * scrollPx) / max 1 (maxScrollPx : Int)
        b := pushQuad b (bodyX + bodyW + 6) barY 4 barH pal.fgSubtle 2

  -- ===========================================================================
  -- 4. `#0B0B0C` PURE DARKROOM FULLSCREEN LIGHTBOX OVERLAY
  -- ===========================================================================
  if let some sha := st.viewerSha then
    let curTile := findTileBySha st.tiles sha
    let drBg := pal.darkroom -- 0x0B0B0CFF
    let drBarBg : Color := 0x121214F0
    let drBtnBg : Color := 0x1D1D20FF
    let drBtnHov : Color := 0x2B2B30FF
    let drBorder : Color := 0x2F2F34FF
    let drFg : Color := 0xE6E6E5FF
    let drMuted : Color := 0x8E8E93FF

    b := pushQuad b 0 0 vw vh drBg 0

    let inspW : Int := if st.inspectorOpen then min 320 (vw / 3) else 0
    let stageW := max 240 (vw - inspW)
    let vBarH : Int := 52

    -- Top darkroom bar
    b := pushRRect b 0 0 stageW vBarH drBarBg 0 0 1 0 drBorder
    let vTitle := match curTile with
      | some t =>
        let extra := if !t.recipeFilm.isEmpty then s!" · {t.recipeFilm}" else if !t.cameraModel.isEmpty then s!" · {t.cameraModel}" else ""
        truncateStr (t.stem ++ extra) 34
      | none => "Darkroom"
    b ← drawText b rt.semiboldFont 13 18 31 drFg vTitle

    -- Right-aligned lightbox action controls
    let mut cx := stageW - 14
    cx := cx - 44
    b ← drawButton b rt.primaryFont idViewerClose cx 12 44 28 "Esc"
          (hov == some idViewerClose) 0x2A1A13FF 0x3D2319FF pal.bad drFg 11 6
    cx := cx - 54
    b ← drawButton b rt.primaryFont idViewerInspector cx 12 48 28 "Info"
          (hov == some idViewerInspector) (if st.inspectorOpen then 0x2C3440FF else drBtnBg) drBtnHov
          (if st.inspectorOpen then pal.accent else drBorder) (if st.inspectorOpen then pal.accent else drFg) 11 6
    cx := cx - 54
    b ← drawButton b rt.primaryFont idViewerCopy cx 12 48 28 "Copy"
          (hov == some idViewerCopy) drBtnBg drBtnHov drBorder drFg 11 6
    cx := cx - 44
    b ← drawButton b rt.monoFont idViewerTag cx 12 38 28 "#Tag"
          (hov == some idViewerTag) drBtnBg drBtnHov drBorder drMuted 10 6
    cx := cx - 44
    let isFav := curTile.map (·.favorite) |>.getD false
    b ← drawButton b rt.semiboldFont idViewerFavorite cx 12 38 28 (if isFav then "★" else "☆")
          (hov == some idViewerFavorite) (if isFav then 0x2E2614FF else drBtnBg) drBtnHov
          (if isFav then pal.amber else drBorder) (if isFav then pal.amber else drFg) 13 6
    cx := cx - 54
    b ← drawButton b rt.primaryFont idViewerCrop cx 12 48 28 "Crop"
          (hov == some idViewerCrop) (if st.cropActive then 0x2C3440FF else drBtnBg) drBtnHov
          (if st.cropActive then pal.accent else drBorder) (if st.cropActive then pal.accent else drFg) 11 6
    cx := cx - 34
    b ← drawButton b rt.monoFont idViewerRotateCw cx 12 28 28 "]"
          (hov == some idViewerRotateCw) drBtnBg drBtnHov drBorder drFg 12 6
    cx := cx - 32
    b ← drawButton b rt.monoFont idViewerRotateCcw cx 12 28 28 "["
          (hov == some idViewerRotateCcw) drBtnBg drBtnHov drBorder drFg 12 6

    -- Zoom readout (`100%`–`500%`) + prev/next buttons if stage wide enough
    if cx > 340 then
      cx := cx - 34
      b ← drawButton b rt.monoFont idViewerZoomIn cx 12 26 28 "+"
            (hov == some idViewerZoomIn) drBtnBg drBtnHov drBorder drFg 12 6
      cx := cx - 52
      b ← drawButton b rt.monoFont idViewerZoomReset cx 12 48 28 s!"{st.viewerZoomPct}%"
            (hov == some idViewerZoomReset) drBtnBg drBtnHov drBorder pal.accent 10 6
      cx := cx - 30
      b ← drawButton b rt.monoFont idViewerZoomOut cx 12 26 28 "-"
            (hov == some idViewerZoomOut) drBtnBg drBtnHov drBorder drFg 12 6
    if cx > 340 then
      cx := cx - 40
      b ← drawButton b rt.monoFont idViewerNext cx 12 32 28 "->"
            (hov == some idViewerNext) drBtnBg drBtnHov drBorder drFg 11 6
      cx := cx - 36
      b ← drawButton b rt.monoFont idViewerPrev cx 12 32 28 "<-"
            (hov == some idViewerPrev) drBtnBg drBtnHov drBorder drFg 11 6

    -- Image stage (centered, aspect-preserving, scaled by `viewerZoomPct`)
    let padV : Int := if st.cropActive then 54 else 28
    let availW := max 120 (stageW - 2 * 32)
    let availH := max 120 (vh - vBarH - 2 * padV)
    let texToUse := st.viewerTexId.orElse (fun _ => curTile.bind (·.texId))
    let (natW, natH) : Nat × Nat :=
      match texToUse.bind (fun idx => b.ac.images[idx]?) with
      | some im => (max 1 im.width, max 1 im.height)
      | none => match curTile with
        | some t => t.effectiveDims
        | none => (3, 2)
    let fitByW_H : Int := (availW * (natH : Int)) / (natW : Int)
    let (baseW, baseH) :=
      if fitByW_H <= availH then (availW, max 40 fitByW_H)
      else (max 40 ((availH * (natW : Int)) / (natH : Int)), availH)
    let zoomMul : Int := st.viewerZoomPct
    let drawW := max 40 ((baseW * zoomMul) / 100)
    let drawH := max 40 ((baseH * zoomMul) / 100)
    let imgX := (stageW - drawW) / 2
    let imgY := vBarH + (vh - vBarH - drawH) / 2

    b := { b with prims := b.prims.push (.clipPush (devRect sc 0 vBarH stageW (vh - vBarH))) }
    match texToUse with
    | some tid =>
      b := { b with prims := b.prims.push (.image tid ⟨0, 0, 0, 0⟩ (devRect sc imgX imgY drawW drawH) (pxN sc pal.photoCornerPx)) }
    | none =>
      b := pushQuad b imgX imgY drawW drawH 0x161618FF 4 1 drBorder
      b ← drawText b rt.monoFont 12 (imgX + 20) (imgY + drawH / 2) drMuted "Rendering full-resolution photo..."

    -- Interactive rule-of-thirds crop overlay (`Shift+C`)
    if st.cropActive then
      let cb := st.cropBox.clamp
      let cropX := imgX + (drawW * (cb.xM : Int)) / 1000
      let cropY := imgY + (drawH * (cb.yM : Int)) / 1000
      let cropW := max 24 ((drawW * (cb.wM : Int)) / 1000)
      let cropH := max 24 ((drawH * (cb.hM : Int)) / 1000)
      let maskCol : Color := 0x000000A8
      -- Dim outside crop box (4 surrounding bands)
      if cropY > imgY then
        b := pushQuad b imgX imgY drawW (cropY - imgY) maskCol 0
      if cropY + cropH < imgY + drawH then
        b := pushQuad b imgX (cropY + cropH) drawW ((imgY + drawH) - (cropY + cropH)) maskCol 0
      if cropX > imgX then
        b := pushQuad b imgX cropY (cropX - imgX) cropH maskCol 0
      if cropX + cropW < imgX + drawW then
        b := pushQuad b (cropX + cropW) cropY ((imgX + drawW) - (cropX + cropW)) cropH maskCol 0
      -- Crisp outer crop border + rule-of-thirds lines
      b := pushQuad b cropX cropY cropW cropH 0 0 2 0xFFFFFFFF
      let thirdCol : Color := 0xFFFFFF66
      b := pushQuad b (cropX + cropW / 3) cropY 1 cropH thirdCol 0
      b := pushQuad b (cropX + (cropW * 2) / 3) cropY 1 cropH thirdCol 0
      b := pushQuad b cropX (cropY + cropH / 3) cropW 1 thirdCol 0
      b := pushQuad b cropX (cropY + (cropH * 2) / 3) cropW 1 thirdCol 0
      -- Corner handles
      let hSz : Int := 10
      b := pushQuad b (cropX - 2) (cropY - 2) hSz hSz pal.accent 2
      b := pushQuad b (cropX + cropW - hSz + 2) (cropY - 2) hSz hSz pal.accent 2
      b := pushQuad b (cropX - 2) (cropY + cropH - hSz + 2) hSz hSz pal.accent 2
      b := pushQuad b (cropX + cropW - hSz + 2) (cropY + cropH - hSz + 2) hSz hSz pal.accent 2

    b := { b with prims := b.prims.push .clipPop }

    -- Floating Crop Presets Bar (`Free`, `3:2`, `4:5`, `1:1`, `Reset`, `Save`)
    if st.cropActive then
      let barW : Int := 396
      let barH : Int := 42
      let barX := (stageW - barW) / 2
      let barY := vh - barH - 18
      b := pushQuad b barX barY barW barH 0x141416F2 10 1 drBorder
      b ← drawPill b rt.monoFont idCropFree (barX + 10) (barY + 7) 52 28 "Free"
            (st.cropPreset == .free) (hov == some idCropFree) drBtnBg 0x2C3440FF drBtnHov drBorder drMuted pal.accent 11
      b ← drawPill b rt.monoFont idCrop3x2 (barX + 68) (barY + 7) 46 28 "3:2"
            (st.cropPreset == .ratio3x2) (hov == some idCrop3x2) drBtnBg 0x2C3440FF drBtnHov drBorder drMuted pal.accent 11
      b ← drawPill b rt.monoFont idCrop4x5 (barX + 120) (barY + 7) 46 28 "4:5"
            (st.cropPreset == .ratio4x5) (hov == some idCrop4x5) drBtnBg 0x2C3440FF drBtnHov drBorder drMuted pal.accent 11
      b ← drawPill b rt.monoFont idCrop1x1 (barX + 172) (barY + 7) 46 28 "1:1"
            (st.cropPreset == .ratio1x1) (hov == some idCrop1x1) drBtnBg 0x2C3440FF drBtnHov drBorder drMuted pal.accent 11
      b ← drawButton b rt.primaryFont idCropReset (barX + 232) (barY + 7) 68 28 "Reset"
            (hov == some idCropReset) drBtnBg drBtnHov drBorder drMuted 11 6
      b ← drawButton b rt.semiboldFont idCropSave (barX + 308) (barY + 7) 78 28 "Save"
            (hov == some idCropSave) pal.good 0x22B482FF 0 0xFFFFFFFF 11 6

    -- Right-side EXIF + Fuji Recipe + B2 Provenance Inspector Drawer (`Lilex`)
    if inspW > 0 then
      let ix := stageW
      b := pushRRect b ix 0 inspW vh 0x131315FF 0 0 0 1 drBorder
      let mut ry : Int := 28
      b ← drawText b rt.primaryFont 10 (ix + 18) ry drMuted "EXIF & OPTICS"
      ry := ry + 22
      if let some t := curTile then
        let exifRows : List (String × String) :=
          [ ("Camera", if t.cameraModel.isEmpty then t.source else s!"{t.cameraMake} {t.cameraModel}".trimAscii.toString)
          , ("Lens / Exposure",
              let parts := [t.focalLength, t.aperture, t.shutter].filter (fun s => !s.isEmpty)
              if parts.isEmpty then "—" else String.intercalate " · " parts)
          , ("ISO", if t.iso > 0 then s!"ISO {t.iso}" else "—")
          , ("Dimensions", s!"{t.widthPx} × {t.heightPx}")
          , ("File Size", formatBytes t.sizeBytes)
          , ("Captured", formatMonthHeader t.monthKey)
          ]
        for (k, v) in exifRows do
          b ← drawText b rt.primaryFont 11 (ix + 18) ry drMuted k
          b ← drawText b rt.monoFont 11 (ix + 126) ry drFg (truncateStr v 22) "tnum"
          ry := ry + 21

        -- Fuji Recipe MakerNote section
        ry := ry + 10
        b := pushQuad b (ix + 18) ry (inspW - 36) 1 drBorder
        ry := ry + 22
        b ← drawText b rt.primaryFont 10 (ix + 18) ry drMuted "FUJIFILM RECIPE"
        ry := ry + 22
        if let some rec := t.recipe then
          let recRows : List (String × String) :=
            [ ("Film Sim", rec.film)
            , ("Dynamic Range", if rec.dynamicRange.isEmpty then "—" else rec.dynamicRange)
            , ("Tone (H / S)", s!"{formatTone rec.highlightTone} / {formatTone rec.shadowTone}")
            , ("Color / Sharp", s!"{formatTone rec.color} / {formatTone rec.sharpness}")
            , ("Grain", if rec.grainEffect.isEmpty then "Off" else rec.grainEffect)
            ]
          for (k, v) in recRows do
            b ← drawText b rt.primaryFont 11 (ix + 18) ry drMuted k
            b ← drawText b rt.monoFont 11 (ix + 126) ry pal.amber (truncateStr v 22)
            ry := ry + 21
        else
          let filmLbl := if t.recipeFilm.isEmpty then "No MakerNote recipe" else t.recipeFilm
          b ← drawText b rt.monoFont 11 (ix + 18) ry drMuted filmLbl
          ry := ry + 22

        -- B2 Provenance & Edit State section
        ry := ry + 10
        b := pushQuad b (ix + 18) ry (inspW - 36) 1 drBorder
        ry := ry + 22
        b ← drawText b rt.primaryFont 10 (ix + 18) ry drMuted "B2 PROVENANCE & EDITS"
        ry := ry + 22
        let provRows : List (String × String) :=
          [ ("Source", t.source)
          , ("B2 Archive", if t.archivedB2 then "Verified in B2" else "Pending upload")
          , ("Offline Vault", if t.pinnedOffline then "Pinned locally" else "On-demand cache")
          , ("SHA-256", truncateStr t.sha256 16)
          , ("B2 Key", truncateStr (if t.b2OriginalKey.isEmpty then "—" else t.b2OriginalKey) 22)
          , ("Rotation", s!"{t.rotateCw % 360}° CW")
          , ("Crop", match t.crop with | some c => s!"{c.wM / 10}%×{c.hM / 10}%" | none => "Full frame")
          ]
        for (k, v) in provRows do
          if ry < vh - 58 then
            b ← drawText b rt.primaryFont 11 (ix + 18) ry drMuted k
            let vCol := if k == "B2 Archive" && t.archivedB2 then pal.good else drFg
            b ← drawText b rt.monoFont 11 (ix + 126) ry vCol (truncateStr v 22) "tnum"
            ry := ry + 21

        -- Tags list
        if ry < vh - 36 then
          ry := ry + 8
          let tagsStr := if t.tags.isEmpty then "No tags (press #Tag)" else String.intercalate "  " (t.tags.map (s!"#{·}"))
          b ← drawText b rt.monoFont 11 (ix + 18) ry pal.accent (truncateStr tagsStr 34)

  -- ===========================================================================
  -- 5. COMMAND PALETTE OVERLAY (`Cmd/Ctrl+K`)
  -- ===========================================================================
  if st.paletteOpen then
    b := pushQuad b 0 0 vw vh 0x00000090 0
    b := pushHit b idPaletteBackdrop 0 0 vw vh
    let pw : Int := min 520 (vw - 64)
    let ph : Int := min 470 (vh - 80)
    let px0 := (vw - pw) / 2
    let py0 := max 48 ((vh - ph) / 3)
    b := pushQuad b px0 py0 pw ph pal.surface 12 1 pal.border
    b ← drawText b headFont 16 (px0 + 18) (py0 + 28) pal.fgStrong "Command Palette"
    b ← drawText b rt.monoFont 10 (px0 + pw - 52) (py0 + 26) pal.fgSubtle "Esc"
    b := pushQuad b px0 (py0 + 42) pw 1 pal.border
    let mut ay := py0 + 50
    let mut idx := 0
    for (label, shortcut) in paletteActions do
      if ay + 30 < py0 + ph then
        let aid := idPaletteActionBase + idx
        let isHov := hov == some aid
        if isHov then
          b := pushQuad b (px0 + 10) ay (pw - 20) 30 hoverBg 6
        b := pushHit b aid (px0 + 10) ay (pw - 20) 30
        b ← drawText b rt.primaryFont 12 (px0 + 20) (ay + 19) pal.fgStrong label
        if !shortcut.isEmpty then
          let scEst : Int := (shortcut.length : Int) * 7 + 8
          b ← drawText b rt.monoFont 10 (px0 + pw - scEst - 16) (ay + 19) pal.fgSubtle shortcut
        ay := ay + 31
      idx := idx + 1

  -- ===========================================================================
  -- 6. QUICK TAG PROMPT OVERLAY
  -- ===========================================================================
  if st.tagPromptOpen then
    b := pushQuad b 0 0 vw vh 0x00000088 0
    b := pushHit b idTagBackdrop 0 0 vw vh
    let tw : Int := min 420 (vw - 64)
    let th : Int := 180
    let tx0 := (vw - tw) / 2
    let ty0 := (vh - th) / 2
    b := pushQuad b tx0 ty0 tw th pal.surface 12 1 pal.border
    b ← drawText b headFont 16 (tx0 + 18) (ty0 + 28) pal.fgStrong "Add Tag"
    b ← drawText b rt.monoFont 10 (tx0 + tw - 52) (ty0 + 26) pal.fgSubtle "Esc"
    b ← drawText b rt.primaryFont 11 (tx0 + 18) (ty0 + 50) pal.fgMuted "Click a tag below to apply it to the active photo:"
    let mut chipX := tx0 + 18
    let mut chipY := ty0 + 68
    let mut qIdx := 0
    for tg in quickTagChoices do
      let cw : Int := max 68 ((tg.length : Int) * 8 + 26)
      if chipX + cw > tx0 + tw - 16 then
        chipX := tx0 + 18
        chipY := chipY + 34
      let qid := idQuickTagBase + qIdx
      b ← drawButton b rt.monoFont qid chipX chipY cw 26 s!"#{tg}"
            (hov == some qid) pal.surfaceElevated hoverBg pal.border pal.accent 11 6
      chipX := chipX + cw + 8
      qIdx := qIdx + 1

  return ((b.ac, pal.bg, b.prims, b.hits.toList, b.focus.toList), scrollRegions)

end FolioDesktop.Ui
