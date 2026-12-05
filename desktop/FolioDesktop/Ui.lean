import LeanUI.Defs
import LeanUI.Kernel
import LeanUI.Text
import LeanUI.Runtime
import FolioDesktop.Theme
import FolioDesktop.State
import FolioDesktop.GridLayout
/-!
# FolioDesktop.Ui — Orb-grade Translucent Sidebar, Justified Grid & Darkroom Lightbox (`LeanUI`)

Layout:
- Translucent blurred left sidebar (`224px`, exact Orb Linux opacity `78%` dark / `72%` light over
  Hyprland Kawase blur via `clearColor = 0x00000000` on live Wayland windows), clean sentence-case
  sections, supersampled vector icons, and minimal hairline-separated B2 footer.
- Seamless borderless main header bar with quiet pill source filters & ghost icon actions, above
  the justified month-grouped masonry grid (`Michelangelus` editorial headers, aspect-preserving
  thumbnail framing, exact `gridHitShas` click mapping).
- `#0B0B0C` pure darkroom Fullscreen Lightbox (completely isolated from grid hitRegions/rendering):
  - Compact top-left circular `(i)` button expanding into a sleek floating glass popover card with
    Date & Time, Location + mini dark map preview, and cleanly formatted Camera/Exposure/Fuji Recipe.
  - Pixel-centered top-right circular `×` close button using supersampled symmetric vector strokes.
  - Symmetric floating bottom dock with a dead-center Favorite Heart (subtle outline when unselected,
    supersampled 3D ruby-red glass heart texture when selected).
-/
namespace FolioDesktop.Ui

open LeanUI

-- =============================================================================
-- Reserved static texture slots in `GlyphAtlasCache.images`
-- =============================================================================

/-- Reserved texture slot for the procedural 3D ruby-red glass heart (`hasAlpha = true`). -/
def slotGlassHeart : Nat := 0

/-- Reserved texture slot for the procedural subtle translucent outline heart (`hasAlpha = true`). -/
def slotOutlineHeart : Nat := 1

-- =============================================================================
-- Stable EntityIds for interactive controls
-- =============================================================================

-- Navigation & Sidebar
def idNavAll : EntityId := 10
def idNavFavorites : EntityId := 11
def idNavRecentEdits : EntityId := 12
def idNavSync : EntityId := 13

-- Source filters (both sidebar & top toolbar)
def idSrcAll : EntityId := 20
def idSrcFuji : EntityId := 21
def idSrcCanon : EntityId := 22
def idSrcPhone : EntityId := 23
def idSrcScreenshot : EntityId := 24
def idSrcOther : EntityId := 25

def idSideSrcAll : EntityId := 30
def idSideSrcFuji : EntityId := 31
def idSideSrcCanon : EntityId := 32
def idSideSrcPhone : EntityId := 33
def idSideSrcScreenshot : EntityId := 34
def idSideSrcOther : EntityId := 35

-- Toolbar buttons
def idBtnPalette : EntityId := 40
def idBtnFocus : EntityId := 41
def idBtnTheme : EntityId := 42
def idBtnSync : EntityId := 43
def idBtnClearFilter : EntityId := 44
def idBtnSyncPill : EntityId := 45
def idBtnSyncNowBig : EntityId := 46
def idBtnWarmThumbs : EntityId := 47
def idBtnClearCache : EntityId := 48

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
def idViewerInfoCard : EntityId := 73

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
def idCtxBackdrop : EntityId := 93

-- Right-click context menu items
def idCtxOpenFolder : EntityId := 110
def idCtxSaveAs : EntityId := 111
def idCtxCopyImage : EntityId := 112
def idCtxCopyPath : EntityId := 113
def idCtxFavorite : EntityId := 114
def idCtxRotateCw : EntityId := 115
def idCtxTrash : EntityId := 116

-- Indexed dynamic ranges
def idRecipeBase : EntityId := 200        -- up to 249
def idTagBase : EntityId := 300           -- up to 349
def idPaletteActionBase : EntityId := 400 -- up to 449
def idQuickTagBase : EntityId := 500      -- up to 549
def idFilmstripBase : EntityId := 600     -- up to 649
def idTileBase : EntityId := 10000        -- 10000 + gridHitShas index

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
  , ("Filter Source: Canon", "")
  , ("Filter Source: Phone", "")
  , ("Filter Source: Local", "")
  , ("Filter Source: Other", "")
  , ("Clear All Filters", "Esc")
  , ("Sync Now with Hub & B2", "R")
  ]

-- =============================================================================
-- Supersampled Symmetric Vector Icons (`[0..160]` viewbox, matching Orb Chrome)
-- =============================================================================

/-- Crisp symmetric vector stroke paths in tenths of a 16px viewbox (`0..160`, center `80,80`). -/
def folioIconPaths (name : String) : List (List (Int × Int)) :=
  match name with
  | "close" =>
    [[(46, 46), (114, 114)], [(114, 46), (46, 114)]]
  | "info" =>
    -- Clean centered 'i' (dot + stem)
    [[(80, 44), (80, 48)], [(80, 70), (80, 118)], [(68, 70), (80, 70)], [(68, 118), (92, 118)]]
  | "chevron-left" =>
    [[(98, 36), (54, 80), (98, 124)]]
  | "chevron-right" =>
    [[(62, 36), (106, 80), (62, 124)]]
  | "sidebar" =>
    [[(36, 30), (124, 30), (138, 44), (138, 116), (124, 130), (36, 130), (22, 116), (22, 44), (36, 30)],
     [(62, 30), (62, 130)]]
  | "search" =>
    [[(114, 72), (108, 93), (93, 108), (72, 114), (51, 108), (36, 93), (30, 72), (36, 51), (51, 36), (72, 30), (93, 36), (108, 51), (114, 72)],
     [(104, 104), (136, 136)]]
  | "refresh" =>
    [[(130, 80), (124, 106), (106, 124), (80, 130), (54, 124), (36, 106), (30, 80), (36, 54), (54, 36), (80, 30), (106, 36), (122, 52)],
     [(126, 28), (126, 56), (98, 56)]]
  | "sun" =>
    [[(106, 80), (98, 98), (80, 106), (62, 98), (54, 80), (62, 62), (80, 54), (98, 62), (106, 80)],
     [(80, 22), (80, 36)], [(80, 124), (80, 138)],
     [(22, 80), (36, 80)], [(124, 80), (138, 80)],
     [(39, 39), (49, 49)], [(111, 111), (121, 121)],
     [(121, 39), (111, 49)], [(49, 111), (39, 121)]]
  | "moon" =>
    [[(124, 98), (110, 120), (86, 132), (58, 130), (36, 114), (26, 90), (28, 62), (44, 40), (68, 28),
      (60, 50), (64, 74), (80, 92), (102, 100), (124, 98)]]
  | "rotate-ccw" =>
    [[(34, 80), (40, 106), (58, 124), (84, 128), (108, 120), (124, 102), (128, 78), (120, 54), (102, 38), (78, 34), (52, 42), (38, 58)],
     [(34, 30), (34, 60), (64, 60)]]
  | "rotate-cw" =>
    [[(126, 80), (120, 106), (102, 124), (76, 128), (52, 120), (36, 102), (32, 78), (40, 54), (58, 38), (82, 34), (108, 42), (122, 58)],
     [(126, 30), (126, 60), (96, 60)]]
  | "crop" =>
    [[(46, 22), (46, 114), (138, 114)],
     [(22, 46), (114, 46), (114, 138)]]
  | "copy" =>
    [[(56, 56), (134, 56), (134, 134), (56, 134), (56, 56)],
     [(40, 106), (26, 106), (26, 26), (106, 26), (106, 40)]]
  | "tag" =>
    [[(28, 28), (78, 28), (134, 84), (84, 134), (28, 78), (28, 28)],
     [(54, 54), (58, 58)]]
  | "heart" =>
    [[(80, 130), (62, 116), (42, 98), (28, 80), (24, 62), (30, 44), (44, 34), (62, 34), (74, 44), (80, 54),
      (86, 44), (98, 34), (116, 34), (130, 44), (136, 62), (132, 80), (118, 98), (98, 116), (80, 130)]]
  | "images" =>
    [[(26, 34), (134, 34), (134, 126), (26, 126), (26, 34)],
     [(28, 110), (62, 76), (88, 102), (108, 84), (132, 110)],
     [(54, 58), (58, 58)]]
  | "sliders" =>
    [[(26, 46), (134, 46)], [(56, 34), (56, 58)],
     [(26, 80), (134, 80)], [(104, 68), (104, 92)],
     [(26, 114), (134, 114)], [(68, 102), (68, 126)]]
  | "camera" =>
    [[(24, 52), (48, 52), (60, 36), (100, 36), (112, 52), (136, 52), (136, 124), (24, 124), (24, 52)],
     [(102, 86), (96, 102), (80, 108), (64, 102), (58, 86), (64, 70), (80, 64), (96, 70), (102, 86)]]
  | "phone" =>
    [[(46, 22), (114, 22), (114, 138), (46, 138), (46, 22)],
     [(70, 122), (90, 122)]]
  | "cloud" =>
    [[(42, 122), (25, 118), (18, 104), (20, 88), (30, 76), (46, 72), (54, 52), (72, 44), (92, 46),
      (108, 58), (114, 74), (130, 76), (140, 88), (140, 106), (130, 120), (116, 122), (42, 122)]]
  | "globe" =>
    [[(134, 80), (126, 108), (108, 126), (80, 134), (52, 126), (34, 108), (26, 80), (34, 52), (52, 34), (80, 26), (108, 34), (126, 52), (134, 80)],
     [(28, 80), (132, 80)],
     [(80, 26), (98, 54), (98, 106), (80, 134)],
     [(80, 26), (62, 54), (62, 106), (80, 134)]]
  | "calendar" =>
    [[(26, 40), (134, 40), (134, 132), (26, 132), (26, 40)],
     [(26, 68), (134, 68)],
     [(54, 24), (54, 48)], [(106, 24), (106, 48)]]
  | "map-pin" =>
    [[(80, 136), (56, 104), (42, 80), (42, 58), (56, 36), (80, 28), (104, 36), (118, 58), (118, 80), (104, 104), (80, 136)],
     [(94, 66), (88, 76), (80, 80), (72, 76), (66, 66), (72, 56), (80, 52), (88, 56), (94, 66)]]
  | "zoom" =>
    [[(98, 28), (132, 28), (132, 62)], [(132, 28), (94, 66)],
     [(62, 132), (28, 132), (28, 98)], [(28, 132), (66, 94)]]
  | "screenshot" =>
    -- Clean four-corner capture viewfinder frame
    [[(28, 56), (28, 28), (56, 28)],
     [(104, 28), (132, 28), (132, 56)],
     [(132, 104), (132, 132), (104, 132)],
     [(56, 132), (28, 132), (28, 104)],
     [(58, 58), (102, 58), (102, 102), (58, 102), (58, 58)]]
  | "other" =>
    -- Clean 2x2 collection squares
    [[(28, 28), (72, 28), (72, 72), (28, 72), (28, 28)],
     [(88, 28), (132, 28), (132, 72), (88, 72), (88, 28)],
     [(28, 88), (72, 88), (72, 132), (28, 132), (28, 88)],
     [(88, 88), (132, 88), (132, 132), (88, 132), (88, 88)]]
  | _ =>
    [[(32, 32), (128, 32), (128, 128), (32, 128), (32, 32)]]

private def sourceIconName : SourceFilter → String
  | .all        => "images"
  | .fuji       => "camera"
  | .canon      => "camera"
  | .phone      => "phone"
  | .screenshot => "screenshot"
  | .other      => "other"

-- =============================================================================
-- Scene Builder Helpers
-- =============================================================================

private structure Builder where
  sc : Nat
  ac : Text.GlyphAtlasCache
  prims : Scene := #[]
  hits : Array (EntityId × Rect) := #[]
  focus : Array EntityId := #[]

/-- Output of `buildFrame`: frame view, scroll regions, and exact SHA lookup arrays for grid & filmstrip hits. -/
structure BuildFrameResult where
  view : Runtime.FrameView
  scrollRegions : List Runtime.ScrollRegion
  gridHitShas : Array String
  filmstripHitShas : Array String
  missingThumbShas : Array String := #[]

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

/-- Fast darkroom frosted glass capsule (zero heavy CPU multi-pass Gaussian blur per zoom frame):
outer subtle shadow ring + translucent obsidian fill + crisp top glass sheen + 1px hairline border. -/
private def pushDarkroomGlass (b : Builder) (x y w h : Int) (fill border : Color) (rad : Nat) : Builder :=
  let r := devRect b.sc x y w h
  let radPx := pxN b.sc rad
  let bwPx := max 1 (pxN b.sc 1)
  let haloR : Rect := { x := r.x - 1, y := r.y + 1, w := r.w + 2, h := r.h + 2 }
  let b0 := { b with prims := b.prims.push (.quad haloR 0x00000048 (radPx + 1) 0 0) }
  let b1 := { b0 with prims := b0.prims.push (.quad r fill radPx bwPx border) }
  { b1 with prims := b1.prims.push (.linear r 0xFFFFFF12 0xFFFFFF00 180 radPx) }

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

private def drawTextAdv (b : Builder) (font : Text.FontHandle) (pt : Nat)
    (x y : Int) (col : Color) (txt : String) (features : String := "") : IO (Builder × Int) := do
  if txt.isEmpty || font.facePtr == 0 then return (b, 0)
  let (ac', advSub, glyphs) ← Text.layoutTextRun b.ac font (pt * subPerPx) b.sc (sub x) (sub y) col txt features
  return ({ b with ac := ac', prims := b.prims ++ glyphs }, advSub / (subPerPx : Int))

/-- Draw a supersampled vector icon centered mathematically in device pixels inside logical rect `(x, y, w, h)`. -/
private def drawVectorIconInBox (b : Builder) (name : String) (x y w h : Int)
    (sizeLogical : Nat) (col : Color) (strokeTenths : Nat := 14) : Builder :=
  let box := devRect b.sc x y w h
  let iconPx := max 8 (pxN b.sc sizeLogical)
  -- `strokeTenths` is in tenths of a 16px logical stroke (e.g. 14 = 1.4px);
  -- convert to tenths of the 160-unit icon viewbox radius for crisp SF-Symbols weight.
  let stViewbox := max 44 (min 84 (strokeTenths * 4))
  let (ac', entry) := b.ac.getOrRasterizeIcon (folioIconPaths name) iconPx iconPx stViewbox
  let ix := box.x + (box.w - (iconPx : Int)) / 2
  let iy := box.y + (box.h - (iconPx : Int)) / 2
  let dst : Rect := { x := ix, y := iy, w := iconPx, h := iconPx }
  { b with ac := ac', prims := b.prims.push (.mask entry.page entry.uv dst col) }

/-- Compute an aspect-preserving centered source sub-rect inside `im` for destination size `(dstW, dstH)`.
Prevents any thumbnail or filmstrip image from ever appearing stretched or squished. -/
private def aspectCropSrc (ac : Text.GlyphAtlasCache) (texIdx : Nat) (dstW dstH : Int) : Rect :=
  if dstW <= 0 || dstH <= 0 then ⟨0, 0, 0, 0⟩
  else
    match ac.images[texIdx]? with
    | none => ⟨0, 0, 0, 0⟩
    | some im =>
      let iw : Int := im.width
      let ih : Int := im.height
      if iw <= 1 || ih <= 1 then ⟨0, 0, 0, 0⟩
      else
        let lhs := iw * dstH
        let rhs := ih * dstW
        -- Tolerance ~3% avoids unnecessary cropping on exact-ratio thumbnails
        if lhs * 100 > rhs * 103 then
          let cropW := max 1 ((ih * dstW) / dstH)
          let sx := max 0 ((iw - cropW) / 2)
          ⟨sx, 0, min iw cropW, ih⟩
        else if rhs * 100 > lhs * 103 then
          let cropH := max 1 ((iw * dstH) / dstW)
          let sy := max 0 ((ih - cropH) / 2)
          ⟨0, sy, iw, min ih cropH⟩
        else
          ⟨0, 0, 0, 0⟩

structure ExtraFonts where
  serif : Text.FontHandle
  faSolid : Text.FontHandle
  faRegular : Text.FontHandle
  faBrands : Text.FontHandle

private def drawButton (b : Builder) (font : Text.FontHandle) (id : EntityId)
    (x y w h : Int) (label : String) (hovered : Bool)
    (fill fillHov border fg : Color) (pt : Nat := 12) (rad : Nat := 7) : IO Builder := do
  let f := if hovered then fillHov else fill
  let b1 := if f != 0 || border != 0 then pushQuad b x y w h f rad (if border == 0 then 0 else 1) border else b
  let b2 := pushHit b1 id x y w h
  let estW : Int := (label.length : Int) * (pt : Int) * 55 / 100
  let tx := max (x + 6) (x + (w - estW) / 2)
  let ty := y + (h / 2) + 4
  drawText b2 font pt tx ty fg label

private def drawVectorIconButton (b : Builder) (id : EntityId)
    (x y w h : Int) (iconName : String) (hovered : Bool)
    (fill fillHov border fg : Color) (iconSize : Nat := 15) (rad : Nat := 18)
    (strokeTenths : Nat := 14) (glass : Bool := false) : Builder :=
  let f := if hovered then fillHov else fill
  let b1 :=
    if glass then pushDarkroomGlass b x y w h f border rad
    else if f != 0 || border != 0 then pushQuad b x y w h f rad (if border == 0 then 0 else 1) border
    else b
  let b2 := pushHit b1 id x y w h
  drawVectorIconInBox b2 iconName x y w h iconSize fg strokeTenths

private def drawPill (b : Builder) (font : Text.FontHandle) (id : EntityId)
    (x y w h : Int) (label : String) (active hovered : Bool)
    (bgNorm bgAct bgHov border fgNorm fgAct : Color) (pt : Nat := 11) (rad : Nat := 6) : IO Builder := do
  let fill := if active then bgAct else if hovered then bgHov else bgNorm
  let fg := if active then fgAct else fgNorm
  let bw := if border != 0 then 1 else 0
  let b1 := if fill != 0 || bw > 0 then pushQuad b x y w h fill rad bw border else b
  let b2 := pushHit b1 id x y w h
  let estW : Int := (label.length : Int) * (pt : Int) * 55 / 100
  let tx := max (x + 6) (x + (w - estW) / 2)
  let ty := y + (h / 2) + 4
  drawText b2 font pt tx ty fg label

private def drawSideRow (b : Builder) (labelFont badgeFont : Text.FontHandle)
    (id : EntityId) (x y w h : Int) (label badge : String)
    (active hovered : Bool) (iconName : Option String) (iconCol : Color)
    (dotCol : Option Color) (actBg hovBg pillBg fgNorm fgAct fgSubtle : Color) : IO Builder := do
  let mut b0 := b
  let fill := if active then actBg else if hovered then hovBg else 0
  if fill != 0 then
    b0 := pushQuad b0 x y w h fill 6
  b0 := pushHit b0 id x y w h
  let mut textX := x + 10
  match iconName with
  | some nm =>
    b0 := drawVectorIconInBox b0 nm (x + 8) y 18 h 14 iconCol 15
    textX := x + 31
  | none =>
    if let some dc := dotCol then
      b0 := pushQuad b0 (x + 11) (y + (h - 7) / 2) 7 7 dc 4
      textX := x + 25
  b0 ← drawText b0 labelFont 12 textX (y + (h / 2) + 4) (if active then fgAct else fgNorm) (truncateStr label 20)
  if !badge.isEmpty then
    let bw : Int := max 20 ((badge.length : Int) * 6 + 10)
    let bx := x + w - bw - 6
    let by_ := y + (h - 17) / 2
    if active || pillBg != 0 then
      b0 := pushQuad b0 bx by_ bw 17 (if active then pillBg else 0) 5
    b0 ← drawText b0 badgeFont 10 (bx + 5) (y + (h / 2) + 3) fgSubtle badge "tnum"
  return b0

private def formatTone (opt : Option Int) : String :=
  match opt with
  | none => "0"
  | some v => if v > 0 then s!"+{v}" else toString v

/-- Render a crisp minimalist dark map preview widget inside the floating `(i)` info card,
deterministically anchored to `(latMicro, lonMicro)` with stylized coastline/roads, coordinate grid,
compass marker, and glowing ruby location pin. -/
private def drawMiniMapPreview (b : Builder) (monoFont : Text.FontHandle)
    (x y w h : Int) (latMicro lonMicro : Int) (accentRose : Color) : IO Builder := do
  let mut b0 := b
  let r := devRect b0.sc x y w h
  let radPx := pxN b0.sc 9
  -- Map background (deep dark cartographic slate)
  b0 := { b0 with prims := b0.prims.push (.clipPush r) }
  b0 := pushQuad b0 x y w h 0x111720FF 9 1 0xFFFFFF1C

  -- Deterministic local terrain / land blocks & coastal contours seeded by coordinates
  let seedLat : Int := (Int.natAbs latMicro / 4000) % 97
  let seedLon : Int := (Int.natAbs lonMicro / 4000) % 89
  let shiftX : Int := ((seedLon * 13) % 64) - 32
  let shiftY : Int := ((seedLat * 11) % 36) - 18

  -- Subtle land mass shapes
  b0 := pushQuad b0 (x - 18 + shiftX) (y - 10 + shiftY) (w * 58 / 100) (h * 74 / 100) 0x1A232EFF 22
  b0 := pushQuad b0 (x + w * 42 / 100 + shiftX / 2) (y + h * 26 / 100 - shiftY / 2) (w * 64 / 100) (h * 78 / 100) 0x18212BFF 18
  -- Subtle green park patch
  b0 := pushQuad b0 (x + w * 18 / 100 + shiftX / 3) (y + h * 54 / 100) 56 26 0x162925FF 8

  -- Latitude / longitude graticule hairlines
  let stepX : Int := 34
  let stepY : Int := 26
  let offX : Int := (seedLon * 5) % stepX
  let offY : Int := (seedLat * 7) % stepY
  for i in [0:9] do
    let gx := x + offX + (i : Int) * stepX
    if gx > x && gx < x + w then
      b0 := pushQuad b0 gx y 1 h 0xFFFFFF0B 0
  for j in [0:5] do
    let gy := y + offY + (j : Int) * stepY
    if gy > y && gy < y + h then
      b0 := pushQuad b0 x gy w 1 0xFFFFFF0B 0

  -- Stylized primary & secondary roads crossing near the pin
  let cx := x + w / 2
  let cy := y + h / 2 - 2
  b0 := pushQuad b0 x (cy + 14) w 2 0x86AEE424 0
  b0 := pushQuad b0 (cx - 28 + shiftX / 4) y 2 h 0x86AEE420 0
  b0 := pushQuad b0 x (cy - 22) w 1 0xFFFFFF16 0
  b0 := pushQuad b0 (cx + 38 - shiftX / 5) y 1 h 0xFFFFFF16 0

  -- Radial glowing pin aura + crisp ruby pin marker centered at (cx, cy)
  b0 := pushQuad b0 (cx - 18) (cy - 18) 36 36 0xE5395522 18
  b0 := pushQuad b0 (cx - 10) (cy - 10) 20 20 0xE5395544 10
  b0 := pushQuad b0 (cx - 5) (cy - 5) 10 10 accentRose 5 1 0xFFFFFFFF
  b0 := pushQuad b0 (cx - 2) (cy - 2) 4 4 0xFFFFFFFF 2

  -- Mini 'N' compass badge at top-right
  b0 := pushQuad b0 (x + w - 24) (y + 7) 17 17 0x0B0B0CB8 8 1 0xFFFFFF1E
  b0 ← drawText b0 monoFont 9 (x + w - 19) (y + 19) 0xD8D8D7CC "N"

  -- Compact coordinate pill at bottom-left
  let coordTxt := formatGpsCoords latMicro lonMicro
  let pillW := min (w - 14) (max 112 ((coordTxt.length : Int) * 6 + 14))
  b0 := pushQuad b0 (x + 7) (y + h - 22) pillW 16 0x0B0B0CC8 5 1 0xFFFFFF18
  b0 ← drawText b0 monoFont 9 (x + 13) (y + h - 11) 0xE6E6E5DD coordTxt "tnum"

  b0 := { b0 with prims := b0.prims.push .clipPop }
  -- Clean rounded outer hairline over clipped map
  b0 := { b0 with prims := b0.prims.push (.quad r 0 radPx (max 1 (pxN b0.sc 1)) 0xFFFFFF20) }
  return b0

/-- Resolve a tile's texture slot safely by its exact `thumbPath` string key (never via stale raw slots). -/
private def resolveTileTex (resolveTex : String → Option Nat) (t : PhotoTile) : Option Nat :=
  if !t.thumbPath.isEmpty then
    (resolveTex t.thumbPath).orElse (fun _ => t.texId)
  else
    t.texId

/-- Build the complete scene, hit-test list, focus order, scroll regions, and exact tile SHA maps. -/
def buildFrame (rt : Runtime.RuntimeState FolioState) (fonts : ExtraFonts)
    (resolveTex : String → Option Nat := fun _ => none)
    (viewerTexKey : Option String := none) : IO BuildFrameResult := do
  let st := rt.app
  let pal := palette st.theme
  let sc := rt.wayland.scale120
  let (bw, bh) := rt.wayland.deviceBufferSize
  let vw : Int := max 360 ((bw : Int) * (scaleDen : Int) / max 1 (sc : Int))
  let vh : Int := max 240 ((bh : Int) * (scaleDen : Int) / max 1 (sc : Int))
  let hov := rt.hoveredEntity
  let headFont := if fonts.serif.facePtr != 0 then fonts.serif else rt.semiboldFont
  let isLiveWindow := !rt.wayland.headless

  let mut b : Builder := { sc := sc, ac := rt.atlas }
  let mut scrollRegions : List Runtime.ScrollRegion := []
  let mut gridHitShas : Array String := #[]
  let mut filmstripHitShas : Array String := #[]
  let mut missingThumbShas : Array String := #[]

  -- ===========================================================================
  -- A. FULLSCREEN DARKROOM LIGHTBOX (isolated: skips grid/sidebar build & hits!)
  -- ===========================================================================
  if let some sha := st.viewerSha then
    let curTile := findTileBySha st.tiles sha
    let visForViewer := visibleTiles st
    let visArrV := visForViewer.toArray
    let curIdxOpt : Option Nat :=
      let rec findI (xs : List PhotoTile) (i : Nat) : Option Nat :=
        match xs with
        | [] => none
        | x :: rest => if x.sha256 == sha then some i else findI rest (i + 1)
      findI visForViewer 0

    let drBg := pal.darkroom -- 0x0B0B0CFF
    let drBtnBg : Color := 0x1D1D20FF
    let drBtnHov : Color := 0x2C2C32FF
    let drBorder : Color := 0x2F2F34FF
    let drFg : Color := 0xF4F4F5FF
    let drMuted : Color := 0xA1A1AAFF
    let glassBg : Color := 0x151518D4
    let glassHov : Color := 0x2B2B31E8
    let glassBorder : Color := 0xFFFFFF24
    let glassActBg : Color := 0x24364DE6

    -- Resolve viewer texture safely by key first, then explicit slot, then tile thumbnail key
    let texToUse : Option Nat :=
      (viewerTexKey.bind resolveTex)
      |>.orElse (fun _ => st.viewerTexId)
      |>.orElse (fun _ => curTile.bind (resolveTileTex resolveTex))

    let (natW, natH) : Nat × Nat :=
      match texToUse.bind (fun idx => b.ac.images[idx]?) with
      | some im => (max 1 im.width, max 1 im.height)
      | none => match curTile with
        | some t => t.effectiveDims
        | none => (3, 2)

    let g := computeLightboxGeom vw vh st.inspectorOpen st.cropActive natW natH
      st.viewerZoomPct st.viewerPanX st.viewerPanY
    let stageW := g.stageW
    let drawW := g.drawW
    let drawH := g.drawH
    let imgX := g.imgX
    let imgY := g.imgY

    -- Photo stage
    b := { b with prims := b.prims.push (.clipPush (devRect sc 0 0 stageW vh)) }
    match texToUse with
    | some tid =>
      b := { b with prims := b.prims.push (.image tid ⟨0, 0, 0, 0⟩ (devRect sc imgX imgY drawW drawH) (pxN sc 4)) }
      -- Subtle 1px darkroom hairline so dark edges never melt into #0B0B0C
      b := pushQuad b imgX imgY drawW drawH 0 4 1 0xFFFFFF18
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
      let maskCol : Color := 0x000000AC
      if cropY > imgY then
        b := pushQuad b imgX imgY drawW (cropY - imgY) maskCol 0
      if cropY + cropH < imgY + drawH then
        b := pushQuad b imgX (cropY + cropH) drawW ((imgY + drawH) - (cropY + cropH)) maskCol 0
      if cropX > imgX then
        b := pushQuad b imgX cropY (cropX - imgX) cropH maskCol 0
      if cropX + cropW < imgX + drawW then
        b := pushQuad b (cropX + cropW) cropY ((imgX + drawW) - (cropX + cropW)) cropH maskCol 0
      b := pushQuad b cropX cropY cropW cropH 0 0 1 0xFFFFFFE6
      let thirdCol : Color := 0xFFFFFF58
      b := pushQuad b (cropX + cropW / 3) cropY 1 cropH thirdCol 0
      b := pushQuad b (cropX + (cropW * 2) / 3) cropY 1 cropH thirdCol 0
      b := pushQuad b cropX (cropY + cropH / 3) cropW 1 thirdCol 0
      b := pushQuad b cropX (cropY + (cropH * 2) / 3) cropW 1 thirdCol 0
      let arm : Int := 16
      let thk : Int := 3
      let hCol : Color := 0xFFFFFFFF
      b := pushQuad b (cropX - 1) (cropY - 1) arm thk hCol 1
      b := pushQuad b (cropX - 1) (cropY - 1) thk arm hCol 1
      b := pushQuad b (cropX + cropW - arm + 1) (cropY - 1) arm thk hCol 1
      b := pushQuad b (cropX + cropW - thk + 1) (cropY - 1) thk arm hCol 1
      b := pushQuad b (cropX - 1) (cropY + cropH - thk + 1) arm thk hCol 1
      b := pushQuad b (cropX - 1) (cropY + cropH - arm + 1) thk arm hCol 1
      b := pushQuad b (cropX + cropW - arm + 1) (cropY + cropH - thk + 1) arm thk hCol 1
      b := pushQuad b (cropX + cropW - thk + 1) (cropY + cropH - arm + 1) thk arm hCol 1

    b := { b with prims := b.prims.push .clipPop }

    let showHud := st.hudVisible || st.cropActive || st.inspectorOpen
    if showHud then
      -- -----------------------------------------------------------------------
      -- Top-left: Compact circular expandable `(i)` button (Item 7)
      -- -----------------------------------------------------------------------
      b := drawVectorIconButton b idViewerInspector 16 14 36 36 "info"
            (hov == some idViewerInspector)
            (if st.inspectorOpen then glassActBg else glassBg) glassHov
            (if st.inspectorOpen then pal.accent else glassBorder)
            (if st.inspectorOpen then pal.accent else drFg)
            16 18 15 true

      -- Expanded sleek floating Info Popover Card (Date, Location + Mini Map, Camera/Exposure)
      if st.inspectorOpen then
        if let some t := curTile then
          let cardW : Int := min 296 (stageW - 32)
          let hasGps := t.gpsLatMicro.isSome && t.gpsLonMicro.isSome
          let hasRecipe := t.recipe.isSome
          let hasTags := !t.tags.isEmpty
          let cardH : Int :=
            168
            + (if hasGps then 134 else 0)
            + (if hasRecipe then 24 else 0)
            + (if hasTags then 22 else 0)
          let cardH := min cardH (vh - 130)
          let cardX : Int := 16
          let cardY : Int := 58
          b := pushDarkroomGlass b cardX cardY cardW cardH 0x131317EC 0xFFFFFF26 14
          b := pushHit b idViewerInfoCard cardX cardY cardW cardH

          let innerX := cardX + 16
          let innerW := cardW - 32
          let mut cy := cardY + 26

          -- 1. Stem + Index counter + Resolution/size subline
          let counterTxt := match curIdxOpt with
            | some i => s!"{i + 1}/{visForViewer.length}"
            | none => ""
          b ← drawText b rt.semiboldFont 13 innerX cy drFg (truncateStr t.stem 22)
          if !counterTxt.isEmpty then
            let cw : Int := (counterTxt.length : Int) * 6 + 4
            b ← drawText b rt.monoFont 10 (cardX + cardW - cw - 14) cy drMuted counterTxt "tnum"
          cy := cy + 16
          let (dw, dh) :=
            if t.widthPx > 1 && t.heightPx > 1 then
              let rot := t.rotateCw % 360
              if rot == 90 || rot == 270 then (t.heightPx, t.widthPx) else (t.widthPx, t.heightPx)
            else t.effectiveDims
          let dimSub :=
            if t.sizeBytes > 0 then s!"{dw} × {dh} · {formatBytes t.sizeBytes}"
            else s!"{dw} × {dh}"
          b ← drawText b rt.monoFont 10 innerX cy 0x8E8E96FF dimSub "tnum"

          -- 2. Date & Time row
          cy := cy + 12
          b := pushQuad b innerX cy innerW 1 0xFFFFFF12 0
          cy := cy + 14
          let dateStr :=
            let dt := formatEpochDateTime t.capturedAt
            if !dt.isEmpty then dt else formatMonthHeader t.monthKey
          b := drawVectorIconInBox b "calendar" innerX (cy - 11) 14 14 13 drMuted 13
          b ← drawText b rt.primaryFont 11 (innerX + 20) cy drFg dateStr

          -- 3. Location + Little Map Preview (when GPS present)
          if let (some latM, some lonM) := (t.gpsLatMicro, t.gpsLonMicro) then
            cy := cy + 20
            let placeStr := if !t.locationLabel.isEmpty then t.locationLabel else lookupPlaceName latM lonM
            b := drawVectorIconInBox b "map-pin" innerX (cy - 11) 14 14 13 pal.rose 13
            b ← drawText b rt.primaryFont 11 (innerX + 20) cy drFg (truncateStr placeStr 28)
            cy := cy + 10
            b ← drawMiniMapPreview b rt.monoFont innerX cy innerW 100 latM lonM pal.rose
            cy := cy + 108

          -- 4. Camera & Exposure (cleanly rounded f/6.4, 23mm, 1/2900s, ISO 500)
          cy := cy + 10
          b := pushQuad b innerX cy innerW 1 0xFFFFFF12 0
          cy := cy + 16
          let camStr :=
            if !t.cameraModel.isEmpty then s!"{t.cameraMake} {t.cameraModel}".trimAscii.toString
            else t.source
          b := drawVectorIconInBox b "camera" innerX (cy - 11) 14 14 13 drMuted 13
          b ← drawText b rt.semiboldFont 11 (innerX + 20) cy drFg (truncateStr camStr 22)
          if !t.recipeFilm.isEmpty then
            let rLbl := truncateStr t.recipeFilm 15
            let rW : Int := (rLbl.length : Int) * 6 + 12
            let rx := cardX + cardW - rW - 14
            if rx > innerX + 128 then
              b := pushQuad b rx (cy - 11) rW 17 0xD9B23A24 5 1 0xD9B23A58
              b ← drawText b rt.monoFont 9 (rx + 6) cy pal.amber rLbl

          cy := cy + 20
          let isoStr := if t.iso > 0 then s!"ISO {t.iso}" else ""
          let expParts := [t.focalLength, t.aperture, t.shutter, isoStr].filter (fun s => !s.isEmpty)
          let expLine := if expParts.isEmpty then "No exposure data" else String.intercalate "  ·  " expParts
          b := pushQuad b innerX (cy - 13) innerW 22 0xFFFFFF0A 6
          b ← drawText b rt.monoFont 10 (innerX + 8) (cy + 1) 0xE6E6E5EE (truncateStr expLine 38) "tnum"

          if let some rec := t.recipe then
            cy := cy + 22
            let drStr := if rec.dynamicRange.isEmpty then "DR100" else rec.dynamicRange
            let recSum := s!"{drStr} · H{formatTone rec.highlightTone} S{formatTone rec.shadowTone} · Col {formatTone rec.color}"
            b ← drawText b rt.monoFont 10 innerX cy pal.amber (truncateStr recSum 38) "tnum"

          -- 5. Compact Archive & Tags footer
          cy := cy + 16
          let b2Dot := if t.archivedB2 then pal.good else pal.amber
          b := pushQuad b innerX (cy - 7) 6 6 b2Dot 3
          let archTxt :=
            if t.archivedB2 && t.pinnedOffline then "Backblaze B2 · Pinned offline"
            else if t.archivedB2 then "Stored in Backblaze B2"
            else if t.pinnedOffline then "Queued for B2 · Pinned offline"
            else "Queued for Backblaze B2"
          b ← drawText b rt.monoFont 9 (innerX + 12) cy 0x8E8E96FF archTxt
          if hasTags && cy + 18 < cardY + cardH then
            cy := cy + 16
            let tagLine := String.intercalate "  " (t.tags.take 4 |>.map (s!"#{·}"))
            b ← drawText b rt.monoFont 10 innerX cy pal.accent (truncateStr tagLine 38)

      -- -----------------------------------------------------------------------
      -- Top-right: Pixel-centered circular `×` Close button (Item 4) + Zoom % pill
      -- -----------------------------------------------------------------------
      let closeX := stageW - 16 - 36
      b := drawVectorIconButton b idViewerClose closeX 14 36 36 "close"
            (hov == some idViewerClose) glassBg glassHov glassBorder drFg 16 18 18 true
      if st.viewerZoomPct != 100 then
        let zpX := closeX - 62
        b := pushDarkroomGlass b zpX 14 54 36 glassBg glassBorder 18
        b ← drawButton b rt.monoFont idViewerZoomReset zpX 14 54 36 s!"{st.viewerZoomPct}%"
              (hov == some idViewerZoomReset) 0 glassHov 0 pal.accent 10 18

      -- Left & right edge floating Prev / Next circular glass chevrons
      if visForViewer.length > 1 then
        let navY := (vh - 38) / 2
        b := drawVectorIconButton b idViewerPrev 16 navY 38 38 "chevron-left"
              (hov == some idViewerPrev) glassBg glassHov glassBorder drFg 16 19 15 true
        b := drawVectorIconButton b idViewerNext (stageW - 16 - 38) navY 38 38 "chevron-right"
              (hov == some idViewerNext) glassBg glassHov glassBorder drFg 16 19 15 true

      -- -----------------------------------------------------------------------
      -- Bottom-Center: Apple Photos–style Edit Toolbar OR Minimal Action Dock
      -- -----------------------------------------------------------------------
      if st.cropActive then
        -- Unified Apple Photos Edit Bar: [ ↺ ] [ ↻ ] | [ Free ] [ 3:2 ] [ 4:5 ] [ 1:1 ] | [ Reset ] [ Done ]
        let barW : Int := 488
        let barH : Int := 44
        let barX := (stageW - barW) / 2
        let barY := vh - barH - 18
        b := pushDarkroomGlass b barX barY barW barH 0x131214DC glassBorder 22
        b := drawVectorIconButton b idViewerRotateCcw (barX + 10) (barY + 6) 32 32 "rotate-ccw"
              (hov == some idViewerRotateCcw) 0 glassHov 0 drFg 15 16 14
        b := drawVectorIconButton b idViewerRotateCw (barX + 44) (barY + 6) 32 32 "rotate-cw"
              (hov == some idViewerRotateCw) 0 glassHov 0 drFg 15 16 14
        b := pushQuad b (barX + 84) (barY + 12) 1 20 0xFFFFFF1C 0
        b ← drawPill b rt.monoFont idCropFree (barX + 94) (barY + 8) 50 28 "Free"
              (st.cropPreset == .free) (hov == some idCropFree) drBtnBg glassActBg drBtnHov glassBorder drMuted pal.accent 11 14
        b ← drawPill b rt.monoFont idCrop3x2 (barX + 150) (barY + 8) 44 28 "3:2"
              (st.cropPreset == .ratio3x2) (hov == some idCrop3x2) drBtnBg glassActBg drBtnHov glassBorder drMuted pal.accent 11 14
        b ← drawPill b rt.monoFont idCrop4x5 (barX + 200) (barY + 8) 44 28 "4:5"
              (st.cropPreset == .ratio4x5) (hov == some idCrop4x5) drBtnBg glassActBg drBtnHov glassBorder drMuted pal.accent 11 14
        b ← drawPill b rt.monoFont idCrop1x1 (barX + 250) (barY + 8) 44 28 "1:1"
              (st.cropPreset == .ratio1x1) (hov == some idCrop1x1) drBtnBg glassActBg drBtnHov glassBorder drMuted pal.accent 11 14
        b := pushQuad b (barX + 304) (barY + 12) 1 20 0xFFFFFF1C 0
        b ← drawButton b rt.primaryFont idCropReset (barX + 314) (barY + 8) 68 28 "Reset"
              (hov == some idCropReset) drBtnBg drBtnHov glassBorder drMuted 11 14
        b ← drawButton b rt.semiboldFont idCropSave (barX + 390) (barY + 8) 86 28 "Done"
              (hov == some idCropSave) pal.accent 0x3D9EFF 0 0xFFFFFFFF 11 14
      else
        let dockW : Int := 268
        let dockH : Int := 44
        let dockX := (stageW - dockW) / 2
        let dockY := vh - dockH - 18
        let btnY := dockY + 5

        -- Aspect-preserving floating Filmstrip Scrubber right above the action dock
        if let some curIdx := curIdxOpt then
          if visArrV.size > 1 && stageW >= 420 && vh >= 480 then
            let halfWin : Nat := 4
            let startIdx : Nat := if curIdx >= halfWin then curIdx - halfWin else 0
            let endIdx : Nat := min visArrV.size (startIdx + 9)
            let startIdx := if endIdx - startIdx < 9 && endIdx >= 9 then endIdx - 9 else startIdx
            let count := endIdx - startIdx
            if count > 1 then
              let thumbW : Int := 38
              let thumbH : Int := 26
              let curW : Int := 46
              let curH : Int := 32
              let gap : Int := 5
              let stripInnerW : Int := ((count - 1 : Nat) : Int) * (thumbW + gap) + curW
              let stripW : Int := stripInnerW + 18
              let stripH : Int := 44
              let stripX := (stageW - stripW) / 2
              let stripY := dockY - stripH - 8
              b := pushDarkroomGlass b stripX stripY stripW stripH glassBg glassBorder 14
              let mut fx := stripX + 9
              for k in [0:count] do
                let tidx := startIdx + k
                let isCur := tidx == curIdx
                let fw := if isCur then curW else thumbW
                let fh := if isCur then curH else thumbH
                let fy := stripY + (stripH - fh) / 2
                let fid : EntityId := idFilmstripBase + filmstripHitShas.size
                let isFHov := hov == some fid
                if let some ft := visArrV[tidx]? then
                  match resolveTileTex resolveTex ft with
                  | some tslot =>
                    let srcCrop := aspectCropSrc b.ac tslot fw fh
                    b := { b with prims := b.prims.push (.image tslot srcCrop (devRect sc fx fy fw fh) (pxN sc 4)) }
                  | none =>
                    b := pushQuad b fx fy fw fh 0x242428FF 4
                  if isCur then
                    b := pushQuad b fx fy fw fh 0 4 2 0xFFFFFFFF
                  else if isFHov then
                    b := pushQuad b fx fy fw fh 0 4 1 pal.accent
                  else
                    b := pushQuad b fx fy fw fh 0 4 1 0xFFFFFF28
                  b := pushHit b fid fx fy fw fh
                  filmstripHitShas := filmstripHitShas.push ft.sha256
                fx := fx + fw + gap

        -- Minimal Apple Photos frosted action capsule (`268×44`):
        -- [ 🎚 Edit ]  |  [ ♡ ]  |  [ Tag ] [ Copy ] [ Zoom ]
        b := pushDarkroomGlass b dockX dockY dockW dockH glassBg glassBorder 22

        -- Left: Clean Apple Photos "Edit" toggle pill (opens Rotate + Crop toolbar)
        let editHov := hov == some idViewerCrop
        let editX := dockX + 8
        let editW : Int := 76
        if editHov then
          b := pushQuad b editX btnY editW 34 glassHov 17
        b := pushHit b idViewerCrop editX btnY editW 34
        b := drawVectorIconInBox b "sliders" (editX + 10) btnY 16 34 15 drFg 14
        b ← drawText b rt.semiboldFont 12 (editX + 32) (btnY + 21) drFg "Edit"

        -- Subtle vertical divider
        b := pushQuad b (dockX + 92) (dockY + 12) 1 20 0xFFFFFF1C 0

        -- Clean Apple SF-style Heart (subtle outline when unselected, crisp crimson when favorited)
        let isFav := curTile.map (·.favorite) |>.getD false
        let favHov := hov == some idViewerFavorite
        let heartBoxX := dockX + 98
        let heartBoxY := dockY + 4
        let heartBoxW : Int := 36
        let heartBoxH : Int := 36
        if favHov then
          b := pushQuad b heartBoxX heartBoxY heartBoxW heartBoxH (if isFav then 0xFF3B5C22 else 0xFFFFFF16) 18
        b := pushHit b idViewerFavorite heartBoxX heartBoxY heartBoxW heartBoxH
        let hSz : Int := 20
        let hx := heartBoxX + (heartBoxW - hSz) / 2
        let hy := heartBoxY + (heartBoxH - hSz) / 2
        let hSlot := if isFav then slotGlassHeart else slotOutlineHeart
        b := { b with prims := b.prims.push (.image hSlot ⟨0, 0, 0, 0⟩ (devRect sc hx hy hSz hSz) 0) }

        -- Subtle vertical divider
        b := pushQuad b (dockX + 140) (dockY + 12) 1 20 0xFFFFFF1C 0

        -- Right: Crisp Tag, Copy, Zoom controls
        b := drawVectorIconButton b idViewerTag (dockX + 148) btnY 34 34 "tag"
              (hov == some idViewerTag) (if st.tagPromptOpen then glassActBg else 0) glassHov
              0 (if st.tagPromptOpen then pal.accent else drFg) 15 17 14
        b := drawVectorIconButton b idViewerCopy (dockX + 186) btnY 34 34 "copy"
              (hov == some idViewerCopy) 0 glassHov 0 drFg 15 17 14
        let zoomBtnId := if st.viewerZoomPct > minZoomPct then idViewerZoomReset else idViewerZoomIn
        b := drawVectorIconButton b zoomBtnId (dockX + 224) btnY 34 34 "zoom"
              (hov == some zoomBtnId)
              (if st.viewerZoomPct > minZoomPct then glassActBg else 0) glassHov
              0 (if st.viewerZoomPct > minZoomPct then pal.accent else drFg) 15 17 14

    -- Mini Zoom Navigator Inset (bottom-right when zoomed > 125%)
    if st.viewerZoomPct > 125 && !st.cropActive && stageW >= 540 then
      let navMaxW : Int := 116
      let navMaxH : Int := 78
      let navFitH : Int := (navMaxW * (natH : Int)) / (max 1 natW : Int)
      let (nw, nh) :=
        if navFitH <= navMaxH then (navMaxW, max 32 navFitH)
        else (max 32 ((navMaxH * (natW : Int)) / (max 1 natH : Int)), navMaxH)
      let pad : Int := 6
      let boxW := nw + pad * 2
      let boxH := nh + pad * 2
      let bx := stageW - boxW - 16
      let by_ := vh - boxH - 18
      b := pushDarkroomGlass b bx by_ boxW boxH glassBg glassBorder 10
      let tx := bx + pad
      let ty := by_ + pad
      if let some tid := texToUse then
        b := { b with prims := b.prims.push (.image tid ⟨0, 0, 0, 0⟩ (devRect sc tx ty nw nh) (pxN sc 4)) }
      let visX0 := clampInt 0 drawW (-imgX)
      let visY0 := clampInt 0 drawH (-imgY)
      let visX1 := clampInt 0 drawW (stageW - imgX)
      let visY1 := clampInt 0 drawH (vh - imgY)
      let rx := tx + (visX0 * nw) / max 1 drawW
      let ry := ty + (visY0 * nh) / max 1 drawH
      let rw := max 8 (((visX1 - visX0) * nw) / max 1 drawW)
      let rh := max 8 (((visY1 - visY0) * nh) / max 1 drawH)
      b := pushQuad b rx ry rw rh 0xFFFFFF1C 2 1 pal.accent

    -- Quick Tag Prompt Overlay inside Lightbox
    if st.tagPromptOpen then
      b := pushQuad b 0 0 vw vh 0x00000088 0
      b := pushHit b idTagBackdrop 0 0 vw vh
      let tw : Int := min 420 (vw - 64)
      let th : Int := 180
      let tx0 := (vw - tw) / 2
      let ty0 := (vh - th) / 2
      b := pushDarkroomGlass b tx0 ty0 tw th 0x16161AF0 0xFFFFFF28 14
      b ← drawText b headFont 16 (tx0 + 18) (ty0 + 28) drFg "Add Tag"
      b ← drawText b rt.monoFont 10 (tx0 + tw - 42) (ty0 + 26) drMuted "Esc"
      b ← drawText b rt.primaryFont 11 (tx0 + 18) (ty0 + 50) drMuted "Click a tag below to apply it to the active photo:"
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
              (hov == some qid) 0x222228FF 0x2E2E36FF 0xFFFFFF22 pal.accent 11 7
        chipX := chipX + cw + 8
        qIdx := qIdx + 1

    if let some cm := st.contextMenu then
      let targetTile := st.tiles.find? (fun t => t.sha256 == cm.sha)
      let isFav := targetTile.map (·.favorite) |>.getD false
      b := pushHit b idCtxBackdrop 0 0 vw vh
      let mw : Int := 224
      let mh : Int := 252
      let mx := clampInt 10 (max 10 (vw - mw - 10)) cm.x
      let my := clampInt 10 (max 10 (vh - mh - 10)) cm.y
      b := pushDarkroomGlass b mx my mw mh 0x16161AF2 0xFFFFFF26 12
      let mut cy := my + 8
      let drawCtxRow (b0 : Builder) (eid : EntityId) (y : Int) (lbl : String) (shortcut : String) (fg : Color) : IO Builder := do
        let mut b1 := b0
        if hov == some eid then
          b1 := pushQuad b1 (mx + 6) y (mw - 12) 30 0xFFFFFF18 7
        b1 := pushHit b1 eid (mx + 6) y (mw - 12) 30
        b1 ← drawText b1 rt.primaryFont 12 (mx + 14) (y + 19) fg lbl
        if !shortcut.isEmpty then
          let scW : Int := (shortcut.length : Int) * 7 + 8
          b1 ← drawText b1 rt.monoFont 10 (mx + mw - scW - 10) (y + 19) 0x9A9A98FF shortcut
        return b1
      b ← drawCtxRow b idCtxOpenFolder cy "Open in Folder" "" 0xF0EFEAFF
      cy := cy + 32
      b ← drawCtxRow b idCtxSaveAs cy "Save As..." "" 0xF0EFEAFF
      cy := cy + 34
      b := pushQuad b (mx + 10) cy (mw - 20) 1 0xFFFFFF16 0
      cy := cy + 6
      b ← drawCtxRow b idCtxCopyImage cy "Copy Image" "Cmd+C" 0xF0EFEAFF
      cy := cy + 32
      b ← drawCtxRow b idCtxCopyPath cy "Copy File Path" "" 0xF0EFEAFF
      cy := cy + 34
      b := pushQuad b (mx + 10) cy (mw - 20) 1 0xFFFFFF16 0
      cy := cy + 6
      b ← drawCtxRow b idCtxFavorite cy (if isFav then "Unfavorite" else "Favorite") "F" (if isFav then 0xEF7F8BFF else 0xF0EFEAFF)
      cy := cy + 32
      b ← drawCtxRow b idCtxRotateCw cy "Rotate 90°" "R" 0xF0EFEAFF
      cy := cy + 34
      b := pushQuad b (mx + 10) cy (mw - 20) 1 0xFFFFFF16 0
      cy := cy + 6
      b ← drawCtxRow b idCtxTrash cy "Move to Trash" "" 0xE55B5BFF

    return {
      view := (b.ac, drBg, b.prims, b.hits.toList, b.focus.toList)
      scrollRegions := []
      gridHitShas := #[]
      filmstripHitShas := filmstripHitShas
    }

  -- ===========================================================================
  -- B. LIBRARY VIEW (Orb-grade Translucent Blurred Sidebar + Main Photo Grid)
  -- ===========================================================================
  let clearCol : Color := if isLiveWindow then 0x00000000 else pal.bg
  let sidebarW : Int := if st.sidebarHidden then 0 else min 224 (vw / 3)
  let mainX := sidebarW
  let mainW := max 240 (vw - sidebarW)
  let topH : Int := 46
  let primaryBtnBg := pal.fgStrong
  let primaryBtnHov : Color := if st.theme == .dark then 0xFFFFFFFF else 0x2B2823FF
  let primaryBtnFg := pal.bg

  -- Paint opaque main canvas (`mainX..vw`) so main area stays 100% solid while sidebar stays translucent!
  b := pushQuad b mainX 0 mainW vh pal.bg 0

  -- ===========================================================================
  -- 1. TRANSLUCENT FROSTED LEFT SIDEBAR (`224px`, matching Orb Linux vibrancy)
  -- ===========================================================================
  if sidebarW > 0 then
    -- Translucent sidebar surface (`0x121313C7` dark = 78% / `0xF6F6F4B8` light = 72%) + 1px hairline border
    b := pushRRect b 0 0 sidebarW vh pal.bgSidebar 0 1 0 0 pal.border

    -- Top utility row (matching Orb: refined title on left + quiet borderless search & sidebar-toggle icons)
    b ← drawText b headFont 16 16 28 pal.fgStrong "Folio"
    b := drawVectorIconButton b idBtnPalette (sidebarW - 64) 10 26 26 "search"
          (hov == some idBtnPalette) 0 pal.rowHover 0 pal.fgMuted 14 6 16
    b := drawVectorIconButton b idBtnFocus (sidebarW - 34) 10 26 26 "sidebar"
          (hov == some idBtnFocus) 0 pal.rowHover 0 pal.fgMuted 14 6 16

    let itemX : Int := 8
    let itemW : Int := sidebarW - 16
    let mut sy : Int := 52

    -- Library section (sentence-case muted heading matching Orb)
    b ← drawText b rt.primaryFont 11 16 sy pal.fgSubtle "Library"
    sy := sy + 10
    let totalCount := max st.stats.totalAssets st.tiles.length
    let favCount := max st.stats.favorites (st.tiles.filter (·.favorite)).length
    let pinCount := max st.stats.pinnedFavorites (st.tiles.filter (·.pinnedOffline)).length
    let editCount := (st.tiles.filter (·.hasEdits)).length

    let allActive := st.navSection == .allPhotos && st.activeTag.isEmpty && st.activeRecipe.isEmpty
    b ← drawSideRow b (if allActive then rt.semiboldFont else rt.primaryFont) rt.monoFont
          idNavAll itemX sy itemW 30 "All Photos" (toString totalCount)
          allActive (hov == some idNavAll) (some "images")
          (if allActive then pal.fgStrong else pal.fgMuted) none
          pal.rowActive pal.rowHover pal.pillFill pal.fg pal.fgStrong pal.fgSubtle
    sy := sy + 31

    let favBadge := if pinCount > 0 then s!"{favCount}" else toString favCount
    let favActive := st.navSection == .favorites
    b ← drawSideRow b (if favActive then rt.semiboldFont else rt.primaryFont) rt.monoFont
          idNavFavorites itemX sy itemW 30 "Favorites" favBadge
          favActive (hov == some idNavFavorites) (some "heart")
          (if favActive then pal.rose else pal.rose) none
          pal.rowActive pal.rowHover pal.pillFill pal.fg pal.fgStrong pal.fgSubtle
    sy := sy + 31

    let editsActive := st.navSection == .recentEdits
    b ← drawSideRow b (if editsActive then rt.semiboldFont else rt.primaryFont) rt.monoFont
          idNavRecentEdits itemX sy itemW 30 "Recent Edits" (if editCount > 0 then toString editCount else "")
          editsActive (hov == some idNavRecentEdits) (some "sliders")
          (if editsActive then pal.fgStrong else pal.fgMuted) none
          pal.rowActive pal.rowHover pal.pillFill pal.fg pal.fgStrong pal.fgSubtle
    sy := sy + 44

    -- Sources section
    b ← drawText b rt.primaryFont 11 16 sy pal.fgSubtle "Sources"
    sy := sy + 10
    let sources : List (EntityId × SourceFilter × String) :=
      [ (idSideSrcFuji, .fuji, "Fuji")
      , (idSideSrcCanon, .canon, "Canon")
      , (idSideSrcPhone, .phone, "Phone")
      , (idSideSrcScreenshot, .screenshot, "Local")
      , (idSideSrcOther, .other, "Other")
      ]
    for (sid, sf, lbl) in sources do
      let cnt := (st.tiles.filter (fun t => sf.matchesSource t.source)).length
      let isAct := st.sourceFilter == sf
      let icCol := if isAct then pal.accent else pal.fgMuted
      b ← drawSideRow b (if isAct then rt.semiboldFont else rt.primaryFont) rt.monoFont
            sid itemX sy itemW 28 lbl (if cnt > 0 then toString cnt else "")
            isAct (hov == some sid) (some (sourceIconName sf)) icCol none
            pal.rowActive pal.rowHover pal.pillFill pal.fgMuted pal.fgStrong pal.fgSubtle
      sy := sy + 29

    -- Fuji Recipes section (shown only when Fuji source is selected)
    let bottomReserve : Int := 56
    if st.sourceFilter == .fuji && sy + 64 < vh - bottomReserve && !st.recipes.isEmpty then
      sy := sy + 16
      b ← drawText b rt.primaryFont 11 16 sy pal.fgSubtle "Fuji Recipes"
      sy := sy + 10
      let mut rIdx := 0
      for rc in st.recipes.take 5 do
        if sy + 28 < vh - bottomReserve then
          let rid := idRecipeBase + rIdx
          let isAct := st.activeRecipe == rc.film
          b ← drawSideRow b (if isAct then rt.semiboldFont else rt.primaryFont) rt.monoFont
                rid itemX sy itemW 26 rc.film (toString rc.count)
                isAct (hov == some rid) none pal.fgMuted (if isAct then some pal.amber else none)
                pal.rowActive pal.rowHover pal.pillFill pal.fgMuted pal.fgStrong pal.fgSubtle
          sy := sy + 27
        rIdx := rIdx + 1

    -- Tags section
    if sy + 60 < vh - bottomReserve && !st.tags.isEmpty then
      sy := sy + 16
      b ← drawText b rt.primaryFont 11 16 sy pal.fgSubtle "Tags"
      sy := sy + 10
      let mut tIdx := 0
      for tc in st.tags.take 5 do
        if sy + 28 < vh - bottomReserve then
          let tid := idTagBase + tIdx
          let isAct := st.activeTag == tc.tag
          b ← drawSideRow b (if isAct then rt.semiboldFont else rt.primaryFont) rt.monoFont
                tid itemX sy itemW 26 s!"#{tc.tag}" (toString tc.count)
                isAct (hov == some tid) none pal.fgMuted none
                pal.rowActive pal.rowHover pal.pillFill pal.fgMuted pal.fgStrong pal.fgSubtle
          sy := sy + 27
        tIdx := tIdx + 1

    -- Minimal hairline-separated bottom B2 Vault footer (matching Orb's bottom Settings footer!)
    let footH : Int := 44
    let footY := vh - footH
    b := pushQuad b 10 footY (sidebarW - 20) 1 pal.borderSoft 0
    let footHover := hov == some idBtnSyncPill
    if footHover || st.navSection == .sync then
      b := pushQuad b 8 (footY + 6) (sidebarW - 16) 32 (if st.navSection == .sync then pal.rowActive else pal.rowHover) 6
    b := pushHit b idBtnSyncPill 8 (footY + 6) (sidebarW - 16) 32
    let syncDotCol := if st.syncBusy then pal.amber else if st.daemonOnline || st.demoMode then pal.good else pal.fgSubtle
    b := pushQuad b 18 (footY + 19) 7 7 syncDotCol 4
    let syncTitle :=
      if st.syncBusy then "Syncing B2..."
      else if st.daemonOnline then "B2 Vault"
      else "Demo · Offline"
    b ← drawText b rt.primaryFont 12 32 (footY + 26) pal.fg syncTitle
    let b2Cnt := max st.stats.archivedB2 (st.tiles.filter (·.archivedB2)).length
    let syncSub := s!"{b2Cnt}/{totalCount}"
    let subW : Int := (syncSub.length : Int) * 6 + 6
    b ← drawText b rt.monoFont 10 (sidebarW - subW - 14) (footY + 26) pal.fgSubtle syncSub "tnum"

  -- ===========================================================================
  -- 2. SEAMLESS ORB-STYLE MAIN TOP HEADER BAR
  -- ===========================================================================
  b := pushRRect b mainX 0 mainW topH pal.bg 0 0 1 0 pal.borderSoft

  let mut pxCursor := mainX + 16
  -- When sidebar is collapsed, show Orb's sidebar-expand icon on the far left of the header
  if st.sidebarHidden then
    b := drawVectorIconButton b idBtnFocus pxCursor 10 26 26 "sidebar"
          (hov == some idBtnFocus) 0 pal.rowHover 0 pal.fgMuted 14 6 13
    pxCursor := pxCursor + 34

  -- Quiet borderless-feel source filter tabs (subtle translucent pill ONLY on active / hover)
  let toolbarSources : List (EntityId × SourceFilter × Int) :=
    [ (idSrcAll, .all, 42)
    , (idSrcFuji, .fuji, 48)
    , (idSrcCanon, .canon, 58)
    , (idSrcPhone, .phone, 58)
    , (idSrcScreenshot, .screenshot, 56)
    , (idSrcOther, .other, 56)
    ]
  let rightReserve : Int := 124
  for (sid, sf, pw) in toolbarSources do
    if pxCursor + pw < mainX + mainW - rightReserve then
      let isAct := st.sourceFilter == sf
      b ← drawPill b (if isAct then rt.semiboldFont else rt.primaryFont) sid pxCursor 10 pw 26 sf.label
            isAct (hov == some sid) 0 pal.rowActive pal.rowHover 0 pal.fgMuted pal.fgStrong 12 6
      pxCursor := pxCursor + pw + 4

  -- Active recipe / tag filter chip (when selected and room permits)
  if (!st.activeTag.isEmpty || !st.activeRecipe.isEmpty) && pxCursor + 116 < mainX + mainW - rightReserve then
    let chipLbl := if !st.activeTag.isEmpty then s!"#{st.activeTag} ×" else s!"{truncateStr st.activeRecipe 14} ×"
    b ← drawButton b rt.monoFont idBtnClearFilter (pxCursor + 8) 10 110 26 chipLbl
          (hov == some idBtnClearFilter) pal.pillFill pal.rowActive 0 pal.accent 10 6

  -- Right quiet ghost icon controls (matching Orb's restrained header icons — crisp 16pt stroke)
  let rx := mainX + mainW - 14
  b := drawVectorIconButton b idBtnSync (rx - 28) 10 28 26 "refresh"
        (hov == some idBtnSync) 0 pal.rowHover 0 (if st.syncBusy then pal.amber else pal.fgMuted) 15 6 16
  let themeIcon := if st.theme == .dark then "sun" else "moon"
  b := drawVectorIconButton b idBtnTheme (rx - 60) 10 28 26 themeIcon
        (hov == some idBtnTheme) 0 pal.rowHover 0 pal.fgMuted 15 6 16
  if st.sidebarHidden then
    b := drawVectorIconButton b idBtnPalette (rx - 92) 10 28 26 "search"
          (hov == some idBtnPalette) 0 pal.rowHover 0 pal.fgMuted 15 6 16

  -- ===========================================================================
  -- 3. MAIN CANVAS BODY (Justified Grid with Michelangelus Month Headers OR Sync View)
  -- ===========================================================================
  let padX : Int := 22
  let bodyX := mainX + padX
  let bodyY := topH + 10
  let bodyW := max 180 (mainW - 2 * padX)
  let bodyH := max 120 (vh - bodyY - 12)

  if st.navSection == .sync then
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

    let mY := c1Y + 170
    let boxW := (cardW - 24) / 3
    b := pushQuad b bodyX mY boxW 86 pal.surface 10 1 pal.border
    b ← drawText b rt.primaryFont 10 (bodyX + 14) (mY + 22) pal.fgSubtle "ARCHIVED ON B2"
    b ← drawText b rt.monoFont 20 (bodyX + 14) (mY + 52) pal.good s!"{st.stats.archivedB2} / {st.stats.totalAssets}" "tnum"
    b ← drawText b rt.monoFont 10 (bodyX + 14) (mY + 72) pal.fgMuted "immutable SHA-256"

    let m2X := bodyX + boxW + 12
    b := pushQuad b m2X mY boxW 86 pal.surface 10 1 pal.border
    b ← drawText b rt.primaryFont 10 (m2X + 14) (mY + 22) pal.fgSubtle "OFFLINE FAVORITES"
    b ← drawText b rt.monoFont 20 (m2X + 14) (mY + 52) pal.rose s!"{st.stats.pinnedFavorites} pinned" "tnum"
    b ← drawText b rt.monoFont 10 (m2X + 14) (mY + 72) pal.fgMuted (formatBytes st.stats.pinnedBytes) "tnum"

    let m3X := bodyX + 2 * (boxW + 12)
    b := pushQuad b m3X mY boxW 86 pal.surface 10 1 pal.border
    b ← drawText b rt.primaryFont 10 (m3X + 14) (mY + 22) pal.fgSubtle "CRDT OP-LOG"
    b ← drawText b rt.monoFont 20 (m3X + 14) (mY + 52) pal.accent s!"{st.stats.totalOps} ops" "tnum"
    b ← drawText b rt.monoFont 10 (m3X + 14) (mY + 72) pal.fgMuted (truncateStr st.stats.lastHlc 24)

    -- Local Image Cache card (parity with Android VaultSyncScreen)
    let c2Y := mY + 102
    let volatileBytes := st.cache.tier1Bytes + st.cache.origBytes + st.cache.rgbaBytes
    b := pushQuad b bodyX c2Y cardW 128 pal.surface 10 1 pal.border
    b ← drawText b rt.semiboldFont 14 (bodyX + 18) (c2Y + 28) pal.fgStrong "Local Image Cache"
    b ← drawText b rt.monoFont 11 (bodyX + 18) (c2Y + 52) pal.fgMuted
          s!"Thumbnails (t0) : {st.cache.tier0Count} cached · {formatBytes st.cache.tier0Bytes} (persistent)" "tnum"
    b ← drawText b rt.monoFont 11 (bodyX + 18) (c2Y + 72) pal.fgMuted
          s!"Viewer & RAM    : {st.cache.tier1Count} full-res · {formatBytes volatileBytes} (cap {formatBytes (st.cache.maxOrigBytes + st.cache.maxRgbaBytes)})" "tnum"
    b ← drawButton b rt.semiboldFont idBtnWarmThumbs (bodyX + 18) (c2Y + 86) 156 30
          "Warm All Thumbs"
          (hov == some idBtnWarmThumbs) pal.surfaceElevated pal.rowHover pal.border pal.fgStrong 12 7
    b ← drawButton b rt.semiboldFont idBtnClearCache (bodyX + 186) (c2Y + 86) 136 30
          "Clear Cache"
          (hov == some idBtnClearCache) pal.surfaceElevated pal.rowHover pal.border pal.bad 12 7

    b ← drawText b rt.monoFont 11 bodyX (c2Y + 148) pal.fgMuted st.statusMessage
  else
    let vis := visibleTiles st
    if vis.isEmpty then
      let stillLoading :=
        st.tiles.isEmpty && st.stats.totalAssets > 0 && st.sourceFilter == .all &&
        st.activeTag.isEmpty && st.activeRecipe.isEmpty && st.searchQuery.isEmpty
      if stillLoading then
        b ← drawText b headFont 22 (bodyX + 12) (bodyY + 48) pal.fgStrong s!"Loading {st.stats.totalAssets} photos…"
        b ← drawText b rt.primaryFont 13 (bodyX + 12) (bodyY + 76) pal.fgMuted
              "Connecting to local catalog & thumbnail cache…"
      else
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

      -- Month headers (`Michelangelus` editorial serif + exact measured advance so count never collides!)
      for hdr in gridRes.headers do
        let hy : Int := bodyY + (hdr.y : Int) - scrollPx
        if hy + 40 >= bodyY && hy <= bodyY + bodyH + 20 then
          let (bNext, advW) ← drawTextAdv b headFont 20 bodyX (hy + 26) pal.fgStrong hdr.label
          b := bNext
          let countTxt := if hdr.count == 1 then "1 photo" else s!"{hdr.count} photos"
          b ← drawText b rt.monoFont 10 (bodyX + advW + 12) (hy + 25) pal.fgSubtle countTxt "tnum"

      -- Placed justified photo tiles with aspect-preserving crop + exact `gridHitShas` mapping
      -- Also collect visible + lookahead tiles missing a loaded texture for instant viewport loading.
      let visArr := vis.toArray
      for p in gridRes.tiles do
        let tx : Int := bodyX + (p.x : Int)
        let ty : Int := bodyY + (p.y : Int) - scrollPx
        let tw : Int := p.w
        let th : Int := p.h
        if ty + th >= bodyY - 420 && ty <= bodyY + bodyH + 840 then
          if let some t := visArr[p.tileIdx]? then
            if (resolveTileTex resolveTex t).isNone && missingThumbShas.size < 64 then
              missingThumbShas := missingThumbShas.push t.sha256
        if ty + th >= bodyY - 24 && ty <= bodyY + bodyH + 24 then
          if let some t := visArr[p.tileIdx]? then
            let hitIdx := gridHitShas.size
            let tileEnt : EntityId := idTileBase + hitIdx
            let isHov := hov == some tileEnt

            match resolveTileTex resolveTex t with
            | some texIdx =>
              let srcCrop := aspectCropSrc b.ac texIdx tw th
              b := { b with prims := b.prims.push (.image texIdx srcCrop (devRect sc tx ty tw th) (pxN sc pal.photoCornerPx)) }
            | none =>
              b := pushQuad b tx ty tw th pal.surfaceElevated pal.photoCornerPx 1 pal.border

            if isHov then
              b := pushQuad b tx ty tw th 0 pal.photoCornerPx 1 0xFFFFFF99

            -- Clipped hit target paired 1-to-1 with `gridHitShas[hitIdx] = t.sha256`
            let hitY0 := max bodyY ty
            let hitY1 := min (bodyY + bodyH) (ty + th)
            if hitY1 > hitY0 then
              b := pushHit b tileEnt tx hitY0 tw (hitY1 - hitY0)
              gridHitShas := gridHitShas.push t.sha256

            -- Subtle Favorite glass heart badge (top-left)
            if t.favorite then
              b := pushQuad b (tx + 8) (ty + 8) 22 22 0x101013B8 11 1 0xFFFFFF22
              b := { b with prims := b.prims.push (.image slotGlassHeart ⟨0, 0, 0, 0⟩ (devRect sc (tx + 12) (ty + 12) 14 14) 0) }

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
            if isHov || (resolveTileTex resolveTex t).isNone then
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
  -- 4. COMMAND PALETTE OVERLAY (`Cmd/Ctrl+K`, with backdropBlur)
  -- ===========================================================================
  if st.paletteOpen then
    b := { b with prims := b.prims.push (.backdropBlur 6) }
    b := pushQuad b 0 0 vw vh 0x00000078 0
    b := pushHit b idPaletteBackdrop 0 0 vw vh
    let pw : Int := min 520 (vw - 64)
    let ph : Int := min 470 (vh - 80)
    let px0 := (vw - pw) / 2
    let py0 := max 48 ((vh - ph) / 3)
    b := pushQuad b px0 py0 pw ph pal.surface 12 1 pal.border
    b ← drawText b headFont 16 (px0 + 18) (py0 + 28) pal.fgStrong "Command Palette"
    b ← drawText b rt.monoFont 10 (px0 + pw - 42) (py0 + 26) pal.fgSubtle "Esc"
    b := pushQuad b px0 (py0 + 42) pw 1 pal.border
    let mut ay := py0 + 50
    let mut idx := 0
    for (label, shortcut) in paletteActions do
      if ay + 30 < py0 + ph then
        let aid := idPaletteActionBase + idx
        let isHov := hov == some aid
        if isHov then
          b := pushQuad b (px0 + 10) ay (pw - 20) 30 pal.rowHover 6
        b := pushHit b aid (px0 + 10) ay (pw - 20) 30
        b ← drawText b rt.primaryFont 12 (px0 + 20) (ay + 19) pal.fgStrong label
        if !shortcut.isEmpty then
          let scEst : Int := (shortcut.length : Int) * 7 + 8
          b ← drawText b rt.monoFont 10 (px0 + pw - scEst - 16) (ay + 19) pal.fgSubtle shortcut
        ay := ay + 31
      idx := idx + 1

  -- ===========================================================================
  -- 5. RIGHT-CLICK CONTEXT MENU OVERLAY (Grid)
  -- ===========================================================================
  if let some cm := st.contextMenu then
    let targetTile := st.tiles.find? (fun t => t.sha256 == cm.sha)
    let isFav := targetTile.map (·.favorite) |>.getD false
    b := pushHit b idCtxBackdrop 0 0 vw vh
    let mw : Int := 224
    let mh : Int := 252
    let mx := clampInt 10 (max 10 (vw - mw - 10)) cm.x
    let my := clampInt 10 (max 10 (vh - mh - 10)) cm.y
    let menuBg : Color := if st.theme == .dark then 0x1A1A1DF4 else 0xFBFAF6F6
    let menuBorder : Color := if st.theme == .dark then 0xFFFFFF22 else 0x17161422
    let menuHov : Color := if st.theme == .dark then 0xFFFFFF16 else 0x17161412
    b := pushQuad b mx my mw mh menuBg 12 1 menuBorder
    let mut cy := my + 8
    let drawCtxRow (b0 : Builder) (eid : EntityId) (y : Int) (lbl : String) (shortcut : String) (fg : Color) : IO Builder := do
      let mut b1 := b0
      if hov == some eid then
        b1 := pushQuad b1 (mx + 6) y (mw - 12) 30 menuHov 7
      b1 := pushHit b1 eid (mx + 6) y (mw - 12) 30
      b1 ← drawText b1 rt.primaryFont 12 (mx + 14) (y + 19) fg lbl
      if !shortcut.isEmpty then
        let scW : Int := (shortcut.length : Int) * 7 + 8
        b1 ← drawText b1 rt.monoFont 10 (mx + mw - scW - 10) (y + 19) pal.fgSubtle shortcut
      return b1
    b ← drawCtxRow b idCtxOpenFolder cy "Open in Folder" "" pal.fgStrong
    cy := cy + 32
    b ← drawCtxRow b idCtxSaveAs cy "Save As..." "" pal.fgStrong
    cy := cy + 34
    b := pushQuad b (mx + 10) cy (mw - 20) 1 pal.border 0
    cy := cy + 6
    b ← drawCtxRow b idCtxCopyImage cy "Copy Image" "Cmd+C" pal.fgStrong
    cy := cy + 32
    b ← drawCtxRow b idCtxCopyPath cy "Copy File Path" "" pal.fgStrong
    cy := cy + 34
    b := pushQuad b (mx + 10) cy (mw - 20) 1 pal.border 0
    cy := cy + 6
    b ← drawCtxRow b idCtxFavorite cy (if isFav then "Unfavorite" else "Favorite") "F" (if isFav then 0xEF7F8BFF else pal.fgStrong)
    cy := cy + 32
    b ← drawCtxRow b idCtxRotateCw cy "Rotate 90°" "R" pal.fgStrong
    cy := cy + 34
    b := pushQuad b (mx + 10) cy (mw - 20) 1 pal.border 0
    cy := cy + 6
    b ← drawCtxRow b idCtxTrash cy "Move to Trash" "" pal.bad

  return {
    view := (b.ac, clearCol, b.prims, b.hits.toList, b.focus.toList)
    scrollRegions := scrollRegions
    gridHitShas := gridHitShas
    filmstripHitShas := filmstripHitShas
    missingThumbShas := missingThumbShas
  }

end FolioDesktop.Ui
