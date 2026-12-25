import LeanUI.Defs
import LeanUI.Kernel
import LeanUI.Text
import LeanUI.Runtime
import LeanUI.Kit
import LeanUI.Kit.Shaper
import FolioDesktop.Theme
import FolioDesktop.State
import FolioDesktop.GridLayout
/-!
# FolioDesktop.Ui — `LeanUI.Kit.AppShell` + Justified Month Grid + `#0B0B0C` Darkroom Lightbox

Migrated onto `Th0rgal/lean-ui` (`LeanUI.Kit` + `LeanUI.Kit.Media`):
- **Resizable `220px` Frosted Sidebar** (`160..420px`, `4px` divider grab, double-click reset to `220px`),
  exact `ui-style` translucency (`78%` `#121313` `0xC7` Dark / `86%` `#F6F6F4` `0xDB` Light), `35px`
  aligned topbar, and uniform `30px` / `9px`-radius `SidebarTree` rows (zero manual `sy` coordinates!).
- **HarfBuzz-Measured Centering Everywhere**: zero `(label.length * pt * 55 / 100)` ASCII heuristics
  and zero unused Font Awesome handles (`faSolid`/`faRegular`/`faBrands` removed).
- **Theme-Adaptive `LeanUI.Kit.ContextMenu` & `560px` `CommandPalette`**: readable Light & Dark surfaces
  with cascading `Add Tag ▸` submenu in Library view, keeping `#0B0B0C` strictly for the Fullscreen Lightbox.
- **Multi-Photo Selection (`LeanUI.Kit.SelectionState`) + Slot-0 Packed `TwoTierImageBank`**:
  Shift-click range, Cmd/Ctrl-click toggle, right-click inside-preserve / outside-clear, batch Favorite /
  Tag / Export / Move to Trash, and hardware Vulkan 1.3 GPU + CPU full-color thumbnail rendering.
-/
namespace FolioDesktop.Ui

open LeanUI
open LeanUI.Kit
open LeanUI.Kit.Theme
open LeanUI.Kit.Icons
open LeanUI.Kit.SidebarTree
open LeanUI.Kit.Toolbar
open LeanUI.Kit.ContextMenu
open LeanUI.Kit.CommandPalette
open LeanUI.Kit.Media
open LeanUI.Kit.AppShell
open LeanUI.Kit.Shaper

-- =============================================================================
-- Stable EntityIds for interactive controls
-- =============================================================================

-- LeanUI reserved native text-input entity for search / CommandPalette IME & caret focus
def widSearchInput : EntityId := 701

-- Navigation & Sidebar (`SidebarTree` rows)
def idNavAll : EntityId := 10
def idNavFavorites : EntityId := 11
def idNavRecentEdits : EntityId := 12
def idNavSync : EntityId := 13
def idNavVideos : EntityId := 14

-- Source filters (both topbar segmented tabs & sidebar rows)
def idSrcAll : EntityId := 20
def idSrcFuji : EntityId := 21
def idSrcCanon : EntityId := 22
def idSrcPhone : EntityId := 23
def idSrcScreenshot : EntityId := 24
def idSrcOther : EntityId := 25

def idSideSrcFuji : EntityId := 31
def idSideSrcCanon : EntityId := 32
def idSideSrcPhone : EntityId := 33
def idSideSrcScreenshot : EntityId := 34
def idSideSrcOther : EntityId := 35

-- Stage toolbar & batch selection pills
def idBtnPalette : EntityId := 40
def idBtnFocus : EntityId := 41
def idBtnTheme : EntityId := 42
def idBtnSync : EntityId := 43
def idBtnClearFilter : EntityId := 44
def idBtnSyncPill : EntityId := 45
def idBtnSyncNowBig : EntityId := 46
def idBtnWarmThumbs : EntityId := 47
def idBtnClearCache : EntityId := 48
def idBtnOpenFujiBridge : EntityId := 49

-- Multi-selection batch action pills in stage topbar
def idBatchFav : EntityId := 50
def idBatchTag : EntityId := 51
def idBatchExport : EntityId := 52
def idBatchTrash : EntityId := 53
def idBatchClear : EntityId := 54
def idBatchShare : EntityId := 55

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
def idVideoPlayPause : EntityId := 74
def idVideoCenterPlay : EntityId := 75
def idVideoMute : EntityId := 76
def idVideoScrubBar : EntityId := 77
def idVideoExternal : EntityId := 78
def idViewerShare : EntityId := 79
def idViewerOpenFujiBridge : EntityId := 93

-- Crop overlay preset bar
def idCropFree : EntityId := 80
def idCrop3x2 : EntityId := 81
def idCrop4x5 : EntityId := 82
def idCrop1x1 : EntityId := 83
def idCropReset : EntityId := 84
def idCropSave : EntityId := 85

-- Scroll & modal backdrops
def idGridScroll : EntityId := 90
def idTagBackdrop : EntityId := 92

-- Indexed dynamic ranges
def idRecipeBase : EntityId := 200        -- up to 249
def idTagBase : EntityId := 300           -- up to 349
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

/-- Catalog of `LeanUI.Kit.CommandPalette` actions & quick jumps. -/
def buildPaletteCatalog (st : FolioState) : Array PaletteItem := Id.run do
  let mut items : Array PaletteItem := #[
    { id := "nav:all", title := "All Photos & Videos", subtitle := "Browse full timeline grouped by month", icon := "grid", shortcut := "1" },
    { id := "nav:fav", title := "Favorites & Offline Vault", subtitle := "Pinned high-resolution favorites", icon := "heart", shortcut := "2" },
    { id := "nav:videos", title := "Videos", subtitle := "Filter timeline to video clips with native playback", icon := "play", shortcut := "3" },
    { id := "nav:edits", title := "Recent Edits", subtitle := "Photos with crop or 90° rotation", icon := "sliders", shortcut := "4" },
    { id := "nav:sync", title := "Backblaze B2 & Hub Sync", subtitle := "CRDT op-log, vault stats & cache", icon := "cloud", shortcut := "5" },
    { id := "cmd:focus", title := "Toggle Focus Mode (Hide Sidebar)", subtitle := "Resizable 220px frosted sidebar", icon := "sidebar", shortcut := "⌘B" },
    { id := "cmd:theme", title := "Toggle Dark / Light Appearance", subtitle := "Syncs live with XDG Desktop Portal", icon := if st.theme.isDark then "sun" else "moon", shortcut := "T" },
    { id := "cmd:selectAll", title := "Select All Visible Items", subtitle := "Batch Favorite, Tag, Export, or Trash", icon := "check", shortcut := "⌘A" },
    { id := "src:fuji", title := "Filter Source: Fujifilm", subtitle := "X-series RAF, MOV + MakerNote recipes", icon := "camera", shortcut := "F" },
    { id := "src:canon", title := "Filter Source: Canon", subtitle := "EOS / RF library frames & clips", icon := "camera" },
    { id := "src:phone", title := "Filter Source: Phone", subtitle := "Android / Razr synced photos & videos", icon := "phone" },
    { id := "src:local", title := "Filter Source: Local", subtitle := "Imported desktop screenshots & recordings", icon := "photo" },
    { id := "cmd:clear", title := "Clear Active Filters & Selection", subtitle := "Return to full unfiltered library", icon := "close", shortcut := "Esc" },
    { id := "cmd:sync", title := "Sync Now with Hub & Backblaze B2", subtitle := st.b2Remote, icon := "refresh", shortcut := "R" }
  ]
  for t in (visibleTiles st).take 16 do
    let vidBadge := if t.isVideo then s!"Video ({formatDurationMs t.durationMs}) · " else ""
    let metaTail := if !t.recipeFilm.isEmpty then t.recipeFilm else t.monthKey
    let camPart := if t.cameraModel.isEmpty then t.source else t.cameraModel
    items := items.push {
      id := s!"open:{t.sha256}"
      title := t.stem
      subtitle := s!"{vidBadge}{camPart} · {metaTail}"
      icon := if t.isVideo then "play" else if t.favorite then "heart" else "photo"
      keywords := s!"{if t.isVideo then "video " else "photo "}{t.ext} {String.intercalate " " t.tags}"
    }
  return items

/-- Build the theme-adaptive 2-level `LeanUI.Kit.ContextMenu` for one or `N` selected photos/videos. -/
def buildLibraryContextMenu (st : FolioState) (x y : Int) : LeanUI.Kit.ContextMenu.ContextMenuState := Id.run do
  let selShas :=
    if !st.selection.selected.isEmpty then st.selection.selected
    else match st.viewerSha with | some v => [v] | none => []
  let count := max 1 selShas.length
  let suffix := if count > 1 then s!" ({count})" else ""
  let selTiles := selShas.filterMap (findTileBySha st.tiles)
  let allVideos := !selTiles.isEmpty && selTiles.all (·.isVideo)
  let anyVideo := selTiles.any (·.isVideo)
  let allFav := !selTiles.isEmpty && selTiles.all (·.favorite)
  let tagChildren : Array MenuItem :=
    (quickTagChoices.map fun tg =>
      MenuItem.action s!"tag:{tg}" s!"#{tg}" "tag").toArray
  let openLbl :=
    if count > 1 then "Open Primary Item"
    else if allVideos then "Play Video"
    else "Open Photo"
  let mut menuItems : Array MenuItem := #[
    MenuItem.action "ctx:open" openLbl (if allVideos then "play" else "expand") "↵"
  ]
  if count == 1 && allVideos then
    menuItems := menuItems.push (MenuItem.action "ctx:extplayer" "Open in Video Player" "play")
  menuItems := menuItems.push (MenuItem.action "ctx:folder" "Open in Folder" "folder")
  menuItems := menuItems.push MenuItem.separator
  menuItems := menuItems.push (MenuItem.action "ctx:fav" ((if allFav then "Unfavorite" else "Favorite") ++ suffix) "heart" "F")
  menuItems := menuItems.push (MenuItem.folderSubmenu "ctx:tagMenu" ("Add Tag" ++ suffix) tagChildren "tag")
  if !allVideos then
    menuItems := menuItems.push (MenuItem.action "ctx:rotate" ("Rotate 90°" ++ suffix) "refresh" "R")
  menuItems := menuItems.push MenuItem.separator
  menuItems := menuItems.push (MenuItem.action "ctx:share" ("Share" ++ suffix) "upload" "⇧⌘S")
  menuItems := menuItems.push (MenuItem.action "ctx:export" ("Export / Save As" ++ suffix ++ "…") "download" "⌘E")
  menuItems := menuItems.push (MenuItem.action "ctx:copy" (if anyVideo then "Copy Poster JPEG" else "Copy Edited JPEG") "copy" "⌘C")
  menuItems := menuItems.push (MenuItem.action "ctx:path" "Copy File Path" "note")
  menuItems := menuItems.push MenuItem.separator
  menuItems := menuItems.push (MenuItem.action "ctx:trash" ("Move" ++ suffix ++ " to Trash") "trash" "⌫" (danger := true))
  return { x := x, y := y, items := menuItems }

private def sourceIconName : SourceFilter → String
  | .all        => "grid"
  | .fuji       => "camera"
  | .canon      => "camera"
  | .phone      => "phone"
  | .screenshot => "photo"
  | .other      => "folder"

/-- Extra editorial serif font handle (`Michelangelus` — zero unused Font Awesome handles!). -/
structure ExtraFonts where
  serif : Text.FontHandle
  deriving Inhabited

def kitFontsOf {σ : Type} (rt : Runtime.RuntimeState σ) (extra : ExtraFonts) : KitFontBank :=
  { sans := rt.primaryFont
    sansMedium := rt.mediumFont
    sansSemibold := rt.semiboldFont
    sansBold := rt.boldFont
    serif := extra.serif
    mono := rt.monoFont }

/-- Fast O(log n) zero-filled `ByteArray` construction via doubling (`++` in C `memcpy`),
avoiding `Array.replicate` boxed-`UInt8` heap allocation on multi-megabyte image buffers. -/
private def zeroByteArray (n : Nat) : ByteArray := Id.run do
  if n == 0 then return ByteArray.empty
  let mut chunk := ByteArray.mk #[
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
  ]
  while chunk.size < n do
    let next := min n (chunk.size * 2)
    if next == chunk.size * 2 then
      chunk := chunk ++ chunk
    else
      chunk := chunk ++ chunk.extract 0 (next - chunk.size)
  return if chunk.size == n then chunk else chunk.extract 0 n

/-- Composite Slot-0 Lightbox `RasterImage` packing both the full-resolution viewer frame
at `(0, 0, mainW, mainH)` and up to 9 padded filmstrip neighbor thumbnails at `y >= mainH + 4`
so `LeanUI.Vulkan`'s single-slot `ImageStore[0]` renders both the stage and the filmstrip simultaneously. -/
structure LightboxComposite where
  viewerSha : String := ""
  mainW : Nat := 0
  mainH : Nat := 0
  mainGen : Nat := 0
  thumbsGen : Nat := 0
  filmstripKeys : Array String := #[]
  filmstripMask : UInt32 := 0
  filmstripRects : Array (Option Rect) := #[]
  image : RasterImage := default
  deriving Inhabited

/-- Build or reuse a cached `LightboxComposite` for the active Lightbox item and its 9-slot filmstrip window. -/
def buildLightboxComposite (prev : Option LightboxComposite) (st : FolioState)
    (bank : TwoTierImageBank) (viewerTexKey : Option String) (genBump : Nat := 1) :
    Option LightboxComposite := Id.run do
  let some sha := st.viewerSha | return none
  let curTile := findTileBySha st.tiles sha
  let activeKey : Option String :=
    viewerTexKey.orElse (fun _ => curTile.map (·.thumbPath) |>.filter (!·.isEmpty))
  let mainImg? : Option RasterImage :=
    activeKey.bind (fun k => (bank.viewers.peekImage? k).orElse (fun _ => bank.thumbs.peekImage? k))
  let visArr := (visibleTiles st).toArray
  let curIdxOpt := visArr.findIdx? (·.sha256 == sha)
  let (startIdx, count) := match curIdxOpt with
    | some ci => computeFilmstripWindow visArr.size ci
    | none => (0, 0)
  let mut fKeys : Array String := Array.mkEmpty count
  let mut fShas : Array String := Array.mkEmpty count
  let mut presentMask : UInt32 := 0
  for k in [0:count] do
    if let some ft := visArr[startIdx + k]? then
      let fk := if !ft.thumbPath.isEmpty then ft.thumbPath else ft.sha256
      fKeys := fKeys.push fk
      fShas := fShas.push ft.sha256
      let hasPix : Bool :=
        match bank.thumbs.peekImage? fk with
        | some im => im.hasPixels
        | none => ft.sha256 == sha && (mainImg?.map (fun im => im.hasPixels) |>.getD false)
      if hasPix then
        presentMask := presentMask ||| ((1 : UInt32) <<< k.toUInt32)
  let (mainW, mainH, mainGen) := match mainImg? with
    | some im => if im.hasPixels then (im.width, im.height, im.generation) else (0, 0, 0)
    | none => (0, 0, 0)
  let thumbsGen := bank.thumbs.nextGeneration

  if let some p := prev then
    if p.viewerSha == sha && p.mainW == mainW && p.mainH == mainH &&
       p.mainGen == mainGen && p.thumbsGen == thumbsGen &&
       p.filmstripKeys == fKeys && p.filmstripMask == presentMask then
      return some p

  if count <= 1 then
    match mainImg? with
    | some im =>
      if im.hasPixels then
        let gen := 0x100000 + im.generation * 31 + genBump
        return some {
          viewerSha := sha, mainW := im.width, mainH := im.height,
          mainGen := im.generation, thumbsGen := thumbsGen,
          filmstripKeys := fKeys, filmstripMask := presentMask, filmstripRects := #[],
          image := { im with generation := gen }
        }
      else return none
    | none => return none

  let cellW : Nat := 96
  let cellH : Nat := 68
  let pad : Nat := 2
  let maxInnerW : Nat := cellW - 2 * pad
  let maxInnerH : Nat := cellH - 2 * pad
  let stripW : Nat := count * cellW
  let atlasW : Nat := max (max 1 mainW) stripW
  let stripY : Nat := if mainW > 0 && mainH > 0 then mainH + 4 else 0
  let atlasH : Nat := stripY + cellH

  let mut slots : Array (Option (RasterImage × Nat × Nat)) := Array.mkEmpty count
  let mut fRects : Array (Option Rect) := Array.mkEmpty count
  let mut anyThumb := false
  for k in [0:count] do
    let fk := fKeys[k]!
    let fSha := fShas[k]!
    let srcOpt : Option RasterImage :=
      match bank.thumbs.peekImage? fk with
      | some im => if im.hasPixels then some im else none
      | none =>
        if fSha == sha then mainImg?.filter (·.hasPixels) else none
    match srcOpt with
    | none =>
      slots := slots.push none
      fRects := fRects.push none
    | some src =>
      anyThumb := true
      let (dw, dh) : Nat × Nat :=
        if src.width * maxInnerH >= src.height * maxInnerW then
          (maxInnerW, max 1 ((src.height * maxInnerW) / max 1 src.width))
        else
          (max 1 ((src.width * maxInnerH) / max 1 src.height), maxInnerH)
      let ox := k * cellW + pad
      let oy := stripY + pad
      slots := slots.push (some (src, dw, dh))
      fRects := fRects.push (some ⟨(ox : Int), (oy : Int), (dw : Int), (dh : Int)⟩)

  if mainW == 0 && !anyThumb then
    return none

  let topBytes : ByteArray :=
    if mainW > 0 && mainH > 0 then
      match mainImg? with
      | some im =>
        if atlasW == mainW then
          let mainBytes := mainW * mainH * 4
          im.rgba.extract 0 mainBytes ++ zeroByteArray (4 * atlasW * 4)
        else Id.run do
          let mut rows := ByteArray.emptyWithCapacity ((mainH + 4) * atlasW * 4)
          let rowBytes := mainW * 4
          let padRight := zeroByteArray ((atlasW - mainW) * 4)
          for y in [0:mainH] do
            let sOff := y * rowBytes
            rows := rows ++ im.rgba.extract sOff (sOff + rowBytes) ++ padRight
          return rows ++ zeroByteArray (4 * atlasW * 4)
      | none => ByteArray.empty
    else ByteArray.empty

  let zeroCellRow := zeroByteArray (cellW * 4)
  let padLeftZeros := zeroByteArray (pad * 4)
  let tailRowZeros := zeroByteArray ((atlasW - stripW) * 4)
  let mut stripBand := ByteArray.emptyWithCapacity (cellH * atlasW * 4)
  for y in [0:cellH] do
    for k in [0:count] do
      match slots[k]! with
      | some (src, dw, dh) =>
        if y >= pad && y < pad + dh then
          let dy := y - pad
          let sy := min (src.height - 1) (((2 * dy + 1) * src.height) / (2 * dh))
          let srcRowOff := (sy * src.width) * 4
          stripBand := stripBand ++ padLeftZeros
          for dx in [0:dw] do
            let sx := min (src.width - 1) (((2 * dx + 1) * src.width) / (2 * dw))
            let sIdx := srcRowOff + sx * 4
            stripBand := stripBand.push (src.rgba.get! sIdx)
              |>.push (src.rgba.get! (sIdx + 1))
              |>.push (src.rgba.get! (sIdx + 2))
              |>.push (src.rgba.get! (sIdx + 3))
          let remPx := cellW - pad - dw
          if remPx > 0 then
            stripBand := stripBand ++ zeroCellRow.extract 0 (remPx * 4)
        else
          stripBand := stripBand ++ zeroCellRow
      | none =>
        stripBand := stripBand ++ zeroCellRow
    if tailRowZeros.size > 0 then
      stripBand := stripBand ++ tailRowZeros

  let rgba := topBytes ++ stripBand
  let compGen := 0x300000 + mainGen * 97 + thumbsGen * 13 + presentMask.toNat * 3 + genBump
  return some {
    viewerSha := sha
    mainW := mainW
    mainH := mainH
    mainGen := mainGen
    thumbsGen := thumbsGen
    filmstripKeys := fKeys
    filmstripMask := presentMask
    filmstripRects := fRects
    image := { width := atlasW, height := atlasH, rgba := rgba, generation := compGen }
  }

/-- Shared logical coordinates `(x, y, w, h)` of the interactive video scrub timeline track in Lightbox. -/
def videoScrubTrackLogical (stageW vh : Int) (hasFilmstrip : Bool) : Rect :=
  let dockY := vh - 44 - 18
  let baseAbove := if hasFilmstrip then dockY - 44 - 8 else dockY
  let barW : Int := min 436 (stageW - 40)
  let barH : Int := 38
  let barX := (stageW - barW) / 2
  let barY := baseAbove - barH - 8
  let trackX := barX + 46
  let trackW := max 80 (barW - 186)
  { x := trackX, y := barY + 9, w := trackW, h := 20 }

/-- Output of `buildFrame`: frame view, scroll regions, and exact SHA lookup arrays for grid & filmstrip hits. -/
structure BuildFrameResult where
  view : Runtime.FrameView
  scrollRegions : List Runtime.ScrollRegion
  gridHitShas : Array String
  filmstripHitShas : Array String
  missingThumbShas : Array String := #[]

-- =============================================================================
-- Scene Builder Helpers (for custom grid tiles & `#0B0B0C` Darkroom Lightbox)
-- =============================================================================

private structure Builder where
  sc : Nat
  ac : Text.GlyphAtlasCache
  prims : Scene := #[]
  hits : Array (EntityId × Rect) := #[]
  focus : Array EntityId := #[]

private def px (sc : Nat) (n : Int) : Int :=
  let num := n * (sc : Int)
  if num >= 0 then (num + (scaleDen : Int) / 2) / (scaleDen : Int)
  else -(((-num) + (scaleDen : Int) / 2) / (scaleDen : Int))

private def pxN (sc : Nat) (n : Nat) : Nat := (n * sc + scaleDen / 2) / scaleDen
private def sub (n : Int) : Int := n * (subPerPx : Int)

private def devRect (sc : Nat) (x y w h : Int) : Rect :=
  let x0 := px sc x
  let y0 := px sc y
  let x1 := px sc (x + w)
  let y1 := px sc (y + h)
  { x := x0, y := y0, w := max 0 (x1 - x0), h := max 0 (y1 - y0) }

private def subRect (x y w h : Int) : Rect :=
  { x := sub x, y := sub y, w := sub w, h := sub h }

private def pushQuad (b : Builder) (x y w h : Int) (fill : Color) (rad : Nat := 0)
    (bw : Nat := 0) (border : Color := 0) : Builder :=
  let bwPx := if bw > 0 then max 1 (pxN b.sc bw) else 0
  { b with prims := b.prims.push (.quad (devRect b.sc x y w h) fill (pxN b.sc rad) bwPx border) }

private def pushDarkroomGlass (b : Builder) (x y w h : Int) (fill border : Color) (rad : Nat) : Builder :=
  let r := devRect b.sc x y w h
  let radPx := pxN b.sc rad
  let bwPx := max 1 (pxN b.sc 1)
  let haloR : Rect := { x := r.x - 1, y := r.y + 1, w := r.w + 2, h := r.h + 2 }
  let b0 := { b with prims := b.prims.push (.quad haloR 0x00000048 (radPx + 1) 0 0) }
  let b1 := { b0 with prims := b0.prims.push (.quad r fill radPx bwPx border) }
  { b1 with prims := b1.prims.push (.linear r 0xFFFFFF12 0xFFFFFF00 180 radPx) }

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

/-- Exact HarfBuzz-measured horizontal text centering inside logical box `(x, y, w, h)`!
Zero `label.length * pt * 55 / 100` heuristics! -/
private def drawCenteredText (b : Builder) (font : Text.FontHandle) (pt : Nat)
    (x y w h : Int) (col : Color) (txt : String) (features : String := "") : IO Builder := do
  if txt.isEmpty || font.facePtr == 0 then return b
  let (ac1, advSub, _) ← Text.layoutTextRun b.ac font (pt * subPerPx) b.sc 0 0 col txt features
  let boxWSub := sub w
  let txSub := sub x + max (sub 6) ((boxWSub - advSub) / 2)
  let tySub := sub y + (sub h) / 2 + sub (pt / 3 + 1)
  let (ac2, _, glyphs) ← Text.layoutTextRun ac1 font (pt * subPerPx) b.sc txSub tySub col txt features
  return { b with ac := ac2, prims := b.prims ++ glyphs }

/-- Draw a supersampled `LeanUI.Kit.Icons` vector icon centered mathematically inside `(x, y, w, h)`. -/
private def drawKitIconInBox (b : Builder) (name : String) (x y w h : Int)
    (sizeLogical : Nat) (col : Color) (strokeTenths : Nat := 14) : Builder :=
  let box := devRect b.sc x y w h
  let iconPx := max 8 (pxN b.sc sizeLogical)
  let stViewbox := max 44 (min 84 (strokeTenths * 4))
  let (ac', entry) := b.ac.getOrRasterizeIcon (LeanUI.Kit.Icons.iconPaths name) iconPx iconPx stViewbox
  let ix := box.x + (box.w - (iconPx : Int)) / 2
  let iy := box.y + (box.h - (iconPx : Int)) / 2
  let dst : Rect := { x := ix, y := iy, w := iconPx, h := iconPx }
  { b with ac := ac', prims := b.prims.push (.mask entry.page entry.uv dst col) }

private def drawButton (b : Builder) (font : Text.FontHandle) (id : EntityId)
    (x y w h : Int) (label : String) (hovered : Bool)
    (fill fillHov border fg : Color) (pt : Nat := 12) (rad : Nat := 7) : IO Builder := do
  let f := if hovered then fillHov else fill
  let b1 := if f != 0 || border != 0 then pushQuad b x y w h f rad (if border == 0 then 0 else 1) border else b
  let b2 := pushHit b1 id x y w h
  drawCenteredText b2 font pt x y w h fg label

private def drawPill (b : Builder) (font : Text.FontHandle) (id : EntityId)
    (x y w h : Int) (label : String) (active hovered : Bool)
    (bgNorm bgAct bgHov border fgNorm fgAct : Color) (pt : Nat := 11) (rad : Nat := 6) : IO Builder := do
  let fill := if active then bgAct else if hovered then bgHov else bgNorm
  let fg := if active then fgAct else fgNorm
  let bw := if border != 0 then 1 else 0
  let b1 := if fill != 0 || bw > 0 then pushQuad b x y w h fill rad bw border else b
  let b2 := pushHit b1 id x y w h
  drawCenteredText b2 font pt x y w h fg label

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
  drawKitIconInBox b2 iconName x y w h iconSize fg strokeTenths

private def formatTone (opt : Option Int) : String :=
  match opt with
  | none => "0"
  | some v => if v > 0 then s!"+{v}" else toString v

/-- Render the darkroom cartographic GPS mini-map inside the Lightbox `(i)` popover card. -/
private def drawMiniMapPreview (b : Builder) (monoFont : Text.FontHandle)
    (x y w h : Int) (latMicro lonMicro : Int) (accentRose : Color) : IO Builder := do
  let mut b0 := b
  let r := devRect b0.sc x y w h
  let radPx := pxN b0.sc 9
  b0 := { b0 with prims := b0.prims.push (.clipPush r) }
  b0 := pushQuad b0 x y w h 0x111720FF 9 1 0xFFFFFF1C
  let seedLat : Int := (Int.natAbs latMicro / 4000) % 97
  let seedLon : Int := (Int.natAbs lonMicro / 4000) % 89
  let shiftX : Int := ((seedLon * 13) % 64) - 32
  let shiftY : Int := ((seedLat * 11) % 36) - 18
  b0 := pushQuad b0 (x - 18 + shiftX) (y - 10 + shiftY) (w * 58 / 100) (h * 74 / 100) 0x1A232EFF 22
  b0 := pushQuad b0 (x + w * 42 / 100 + shiftX / 2) (y + h * 26 / 100 - shiftY / 2) (w * 64 / 100) (h * 78 / 100) 0x18212BFF 18
  b0 := pushQuad b0 (x + w * 18 / 100 + shiftX / 3) (y + h * 54 / 100) 56 26 0x162925FF 8
  let stepX : Int := 34
  let stepY : Int := 26
  let offX : Int := (seedLon * 5) % stepX
  let offY : Int := (seedLat * 7) % stepY
  for i in [0:9] do
    let gx := x + offX + (i : Int) * stepX
    if gx > x && gx < x + w then b0 := pushQuad b0 gx y 1 h 0xFFFFFF0B 0
  for j in [0:5] do
    let gy := y + offY + (j : Int) * stepY
    if gy > y && gy < y + h then b0 := pushQuad b0 x gy w 1 0xFFFFFF0B 0
  let cx := x + w / 2
  let cy := y + h / 2 - 2
  b0 := pushQuad b0 x (cy + 14) w 2 0x86AEE424 0
  b0 := pushQuad b0 (cx - 28 + shiftX / 4) y 2 h 0x86AEE420 0
  b0 := pushQuad b0 (cx - 18) (cy - 18) 36 36 0xE5395522 18
  b0 := pushQuad b0 (cx - 10) (cy - 10) 20 20 0xE5395544 10
  b0 := pushQuad b0 (cx - 5) (cy - 5) 10 10 accentRose 5 1 0xFFFFFFFF
  b0 := pushQuad b0 (cx - 2) (cy - 2) 4 4 0xFFFFFFFF 2
  let coordTxt := formatGpsCoords latMicro lonMicro
  let (bTmp, coordW) ← drawTextAdv b0 monoFont 9 0 0 0 coordTxt "tnum"
  let pillW := min (w - 14) (max 104 (coordW + 16))
  b0 := { b0 with ac := bTmp.ac }
  b0 := pushQuad b0 (x + 7) (y + h - 22) pillW 16 0x0B0B0CC8 5 1 0xFFFFFF18
  b0 ← drawText b0 monoFont 9 (x + 13) (y + h - 11) 0xE6E6E5DD coordTxt "tnum"
  b0 := { b0 with prims := b0.prims.push .clipPop }
  b0 := { b0 with prims := b0.prims.push (.quad r 0 radPx (max 1 (pxN b0.sc 1)) 0xFFFFFF20) }
  return b0

-- =============================================================================
-- `LeanUI.Kit.SidebarTree` & `LeanUI.Kit.Toolbar` Builders for Library View
-- =============================================================================

private def activeSidebarRowId (st : FolioState) : String :=
  if st.navSection == .sync then "footer:sync"
  else if !st.activeRecipe.isEmpty then s!"rec:{st.activeRecipe}"
  else if !st.activeTag.isEmpty then s!"tag:{st.activeTag}"
  else if st.sourceFilter != .all then s!"src:{st.sourceFilter.toRpcString}"
  else match st.navSection with
    | .favorites => "nav:favorites"
    | .videos => "nav:videos"
    | .recentEdits => "nav:edits"
    | _ => "nav:all"

def buildFolioSidebarRows (st : FolioState) : Array SidebarRow := Id.run do
  let totalCount := max st.stats.totalAssets st.tiles.length
  let favCount := max st.stats.favorites (st.tiles.filter (·.favorite)).length
  let vidCount := max st.stats.videos (st.tiles.filter (·.isVideo)).length
  let editCount := (st.tiles.filter (·.hasEdits)).length
  let mut rows : Array SidebarRow := #[
    { widgetId := idNavAll, id := "nav:all", kind := .nav, title := "All Photos", icon := "grid", badge := some totalCount },
    { widgetId := idNavFavorites, id := "nav:favorites", kind := .nav, title := "Favorites", icon := "heart", badge := some favCount },
    { widgetId := idNavVideos, id := "nav:videos", kind := .nav, title := "Videos", icon := "play", badge := if vidCount > 0 then some vidCount else none },
    { widgetId := idNavRecentEdits, id := "nav:edits", kind := .nav, title := "Recent Edits", icon := "sliders", badge := if editCount > 0 then some editCount else none },
    { widgetId := 9001, id := "sec:sources", kind := .sectionHeader, title := "SOURCES" }
  ]
  let sources : List (EntityId × SourceFilter × String) :=
    [ (idSideSrcFuji, .fuji, "Fuji")
    , (idSideSrcCanon, .canon, "Canon")
    , (idSideSrcPhone, .phone, "Phone")
    , (idSideSrcScreenshot, .screenshot, "Local")
    , (idSideSrcOther, .other, "Other")
    ]
  for (sid, sf, lbl) in sources do
    let cnt := (st.tiles.filter (fun t => sf.matchesSource t.source)).length
    rows := rows.push {
      widgetId := sid
      id := s!"src:{sf.toRpcString}"
      kind := .item
      title := lbl
      icon := sourceIconName sf
      badge := if cnt > 0 then some cnt else none
    }
  if st.sourceFilter == .fuji && !st.recipes.isEmpty then
    rows := rows.push { widgetId := 9002, id := "sec:recipes", kind := .sectionHeader, title := "FUJI RECIPES" }
    let mut rIdx := 0
    for rc in st.recipes.take 5 do
      rows := rows.push {
        widgetId := idRecipeBase + rIdx
        id := s!"rec:{rc.film}"
        kind := .item
        title := rc.film
        icon := "film"
        badge := some rc.count
      }
      rIdx := rIdx + 1
  if !st.tags.isEmpty then
    rows := rows.push { widgetId := 9003, id := "sec:tags", kind := .sectionHeader, title := "TAGS" }
    let mut tIdx := 0
    for tc in st.tags.take 5 do
      rows := rows.push {
        widgetId := idTagBase + tIdx
        id := s!"tag:{tc.tag}"
        kind := .item
        title := s!"#{tc.tag}"
        icon := "tag"
        badge := some tc.count
      }
      tIdx := tIdx + 1
  let b2Cnt := max st.stats.archivedB2 (st.tiles.filter (·.archivedB2)).length
  let syncTitle :=
    if st.syncBusy then "Syncing B2…"
    else if st.daemonOnline then "B2 Vault"
    else "B2 Vault · Demo"
  rows := rows.push {
    widgetId := idBtnSyncPill
    id := "footer:sync"
    kind := .footer
    title := syncTitle
    icon := "cloud"
    isRunning := st.syncBusy
    shortcut := s!"{b2Cnt}/{totalCount}"
  }
  return rows

private def buildFolioStageTopbar (theme : LeanUI.Theme) (st : FolioState)
    (stageW : Nat) (hovered : Option EntityId) (visArr : Array PhotoTile) : WidgetNode :=
  let tabs : List SegmentedTab := [
    { widgetId := idSrcAll, id := "all", label := "All" },
    { widgetId := idSrcFuji, id := "fuji", label := "Fuji", icon := "camera" },
    { widgetId := idSrcCanon, id := "canon", label := "Canon" },
    { widgetId := idSrcPhone, id := "phone", label := "Phone" },
    { widgetId := idSrcScreenshot, id := "screenshot", label := "Local" },
    { widgetId := idSrcOther, id := "other", label := "Other" }
  ]
  let leadNodes : List WidgetNode :=
    if st.sidebarHidden then
      [buildActionPill theme {
        widgetId := idBtnFocus, icon := "sidebar", variant := .quiet, hovered := hovered == some idBtnFocus }]
    else []
  let selCount := st.selection.count
  let titleStr :=
    match st.navSection with
    | .allPhotos => "All Photos"
    | .favorites => "Favorites"
    | .videos => "Videos"
    | .recentEdits => "Recent Edits"
    | .tags => if st.activeTag.isEmpty then "Tags" else s!"#{st.activeTag}"
    | .recipes => if st.activeRecipe.isEmpty then "Recipes" else st.activeRecipe
    | .sync => "B2 Vault"
  let visVidCount := visArr.foldl (fun acc t => if t.isVideo then acc + 1 else acc) 0
  let visPhotoCount := visArr.size - visVidCount
  let subStr :=
    if selCount > 0 then s!"{selCount} selected"
    else if st.navSection == .videos then
      if visVidCount == 1 then "1 video" else s!"{visVidCount} videos"
    else if visVidCount > 0 && visPhotoCount > 0 then
      s!"{visPhotoCount} photos · {visVidCount} videos"
    else if visVidCount > 0 then
      if visVidCount == 1 then "1 video" else s!"{visVidCount} videos"
    else
      if visArr.size == 1 then "1 photo" else s!"{visArr.size} photos"
  let centerNodes : List WidgetNode :=
    if stageW >= 720 && st.navSection != .sync then
      [buildSegmentedTabs theme tabs st.sourceFilter.toRpcString hovered]
    else []
  let trailNodes : List WidgetNode :=
    if selCount > 1 then
      [ buildActionPill theme { widgetId := idBatchFav, label := "Favorite", icon := "heart", variant := .subtle, hovered := hovered == some idBatchFav }
      , buildActionPill theme { widgetId := idBatchTag, label := "Tag", icon := "tag", variant := .subtle, hovered := hovered == some idBatchTag }
      , buildActionPill theme { widgetId := idBatchShare, label := s!"Share {selCount}", icon := "upload", variant := .primary, hovered := hovered == some idBatchShare }
      , buildActionPill theme { widgetId := idBatchExport, label := "Export", icon := "download", variant := .subtle, hovered := hovered == some idBatchExport }
      , buildActionPill theme { widgetId := idBatchTrash, icon := "trash", variant := .danger, hovered := hovered == some idBatchTrash }
      , buildActionPill theme { widgetId := idBtnTheme, icon := if st.theme.isDark then "sun" else "moon", variant := .quiet, hovered := hovered == some idBtnTheme }
      ]
    else
      (if !st.activeTag.isEmpty || !st.activeRecipe.isEmpty then
        let chip := if !st.activeTag.isEmpty then s!"#{st.activeTag} ×" else s!"{truncateStr st.activeRecipe 14} ×"
        [buildActionPill theme { widgetId := idBtnClearFilter, label := chip, variant := .subtle, active := true, hovered := hovered == some idBtnClearFilter }]
       else []) ++
      (if st.sourceFilter == .fuji then
        [buildActionPill theme { widgetId := idBtnOpenFujiBridge, label := "Fuji Bridge", icon := "camera", variant := .subtle, hovered := hovered == some idBtnOpenFujiBridge }]
       else []) ++
      [ buildActionPill theme { widgetId := idBtnSync, icon := "refresh", variant := .quiet, hovered := hovered == some idBtnSync }
      , buildActionPill theme { widgetId := idBtnTheme, icon := if st.theme.isDark then "sun" else "moon", variant := .quiet, hovered := hovered == some idBtnTheme }
      ]
  buildStageTopbar theme stageW titleStr subStr leadNodes centerNodes trailNodes

-- =============================================================================
-- Main `buildFrame` Entry Point
-- =============================================================================

/-- Build the complete scene, hit-test list, focus order, scroll regions, and exact tile SHA maps. -/
def buildFrame (rt : Runtime.RuntimeState FolioState) (fonts : ExtraFonts)
    (bank : TwoTierImageBank)
    (viewerTexKey : Option String := none)
    (spinnerPhase : Nat := 0)
    (lightboxComp : Option LightboxComposite := none)
    (precomputedVis : Option (Array PhotoTile) := none)
    (precomputedGrid : Option (GridLayoutResult × Array PlacedTile) := none)
    (precomputedSidebarRows : Option (Array SidebarRow) := none)
    (scrollDirY : Int := 0) : IO BuildFrameResult := do
  let st := rt.app
  let pal := palette st.theme
  let sc := rt.wayland.scale120
  let (bw, bh) := rt.wayland.deviceBufferSize
  let vw : Int := max 360 ((bw : Int) * (scaleDen : Int) / max 1 (sc : Int))
  let vh : Int := max 240 ((bh : Int) * (scaleDen : Int) / max 1 (sc : Int))
  let hov := rt.hoveredEntity
  let effFocus : FocusState := if !rt.windowFocused then {} else rt.focus
  let headFont := if fonts.serif.facePtr != 0 then fonts.serif else rt.semiboldFont
  let kFonts := kitFontsOf rt fonts

  -- ===========================================================================
  -- A. FULLSCREEN `#0B0B0C` DARKROOM LIGHTBOX (`PresetKind.darkroom`)
  -- ===========================================================================
  if let some sha := st.viewerSha then
    let mut b : Builder := { sc := sc, ac := rt.atlas }
    let mut missingThumbShas : Array String := #[]
    let curTile := findTileBySha st.tiles sha
    let curIsVideo := curTile.map (·.isVideo) |>.getD false
    let visForViewer := visibleTiles st
    let visArrV := visForViewer.toArray
    let curIdxOpt : Option Nat := visArrV.findIdx? (·.sha256 == sha)
    let comp? := lightboxComp.orElse (fun _ => buildLightboxComposite none st bank viewerTexKey 1)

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

    let activeKey : Option String :=
      viewerTexKey.orElse (fun _ => curTile.map (·.thumbPath) |>.filter (!·.isEmpty))
    let mainImg? : Option RasterImage :=
      activeKey.bind (fun k => (bank.viewers.peekImage? k).orElse (fun _ => bank.thumbs.peekImage? k))

    let (natW, natH) : Nat × Nat :=
      match comp? with
      | some c =>
        if c.mainW > 1 && c.mainH > 1 then (c.mainW, c.mainH)
        else (curTile.map (·.effectiveDims) |>.getD (3, 2))
      | none =>
        match mainImg? with
        | some im => if im.width > 1 && im.height > 1 then (im.width, im.height) else (curTile.map (·.effectiveDims) |>.getD (3, 2))
        | none => curTile.map (·.effectiveDims) |>.getD (3, 2)

    let g := computeLightboxGeom vw vh st.inspectorOpen st.cropActive natW natH
      st.viewerZoomPct st.viewerPanX st.viewerPanY
    let gDev := computeLightboxGeomDev bw bh sc st.cropActive natW natH
      st.viewerZoomBps st.viewerPanSubX st.viewerPanSubY
    let stageW := g.stageW
    let drawW := g.drawW
    let drawH := g.drawH
    let imgX := g.imgX
    let imgY := g.imgY
    let imgDstDev : Rect := { x := gDev.imgDevX, y := gDev.imgDevY, w := gDev.drawDevW, h := gDev.drawDevH }
    let imgRadDev := pxN sc 4
    let imgBwDev := max 1 (pxN sc 1)

    b := { b with prims := b.prims.push (.clipPush ⟨0, 0, gDev.stageDevW, gDev.stageDevH⟩) }
    let hasMainPixels : Bool :=
      match comp? with
      | some c => decide (c.mainW > 0) && decide (c.mainH > 0) && c.image.hasPixels
      | none => mainImg?.map (fun im => im.hasPixels) |>.getD false
    if hasMainPixels then
      let (srcW, srcH, vGen) := match comp? with
        | some c => (c.mainW, c.mainH, c.image.generation)
        | none =>
          let im : RasterImage := mainImg?.getD default
          (im.width, im.height, im.generation + 0x100000)
      b := { b with prims := b.prims.push (.image 0 ⟨0, 0, (srcW : Int), (srcH : Int)⟩ imgDstDev imgRadDev vGen) }
      b := { b with prims := b.prims.push (.quad imgDstDev 0 imgRadDev imgBwDev 0xFFFFFF18) }
    else
      b := { b with prims := b.prims.push (.quad imgDstDev 0x161618FF imgRadDev imgBwDev drBorder) }
      let loadingTxt := if curIsVideo then "Loading video frame…" else "Rendering full-resolution photo…"
      b ← drawCenteredText b rt.monoFont 12 imgX imgY drawW drawH drMuted loadingTxt

    if st.cropActive then
      let cb := st.cropBox.clamp
      let cropX := imgX + (drawW * (cb.xM : Int)) / 1000
      let cropY := imgY + (drawH * (cb.yM : Int)) / 1000
      let cropW := max 24 ((drawW * (cb.wM : Int)) / 1000)
      let cropH := max 24 ((drawH * (cb.hM : Int)) / 1000)
      let maskCol : Color := 0x000000AC
      if cropY > imgY then b := pushQuad b imgX imgY drawW (cropY - imgY) maskCol 0
      if cropY + cropH < imgY + drawH then b := pushQuad b imgX (cropY + cropH) drawW ((imgY + drawH) - (cropY + cropH)) maskCol 0
      if cropX > imgX then b := pushQuad b imgX cropY (cropX - imgX) cropH maskCol 0
      if cropX + cropW < imgX + drawW then b := pushQuad b (cropX + cropW) cropY ((imgX + drawW) - (cropX + cropW)) cropH maskCol 0
      b := pushQuad b cropX cropY cropW cropH 0 0 1 0xFFFFFFE6
      let thirdCol : Color := 0xFFFFFF58
      b := pushQuad b (cropX + cropW / 3) cropY 1 cropH thirdCol 0
      b := pushQuad b (cropX + (cropW * 2) / 3) cropY 1 cropH thirdCol 0
      b := pushQuad b cropX (cropY + cropH / 3) cropW 1 thirdCol 0
      b := pushQuad b cropX (cropY + (cropH * 2) / 3) cropW 1 thirdCol 0

    b := { b with prims := b.prims.push .clipPop }

    let mut filmstripHitShas : Array String := #[]
    let showHud := st.hudVisible || st.cropActive || st.inspectorOpen
    if showHud then
      b := drawVectorIconButton b idViewerInspector 16 14 36 36 "info"
            (hov == some idViewerInspector)
            (if st.inspectorOpen then glassActBg else glassBg) glassHov
            (if st.inspectorOpen then pal.accent else glassBorder)
            (if st.inspectorOpen then pal.accent else drFg)
            16 18 15 true

      if st.inspectorOpen then
        if let some t := curTile then
          let cardW : Int := min 296 (stageW - 32)
          let hasGps := t.gpsLatMicro.isSome && t.gpsLonMicro.isSome
          let hasRecipe := t.recipe.isSome
          let hasTags := !t.tags.isEmpty
          let cardH := min (168 + (if hasGps then 134 else 0) + (if hasRecipe then 24 else 0) + (if hasTags then 22 else 0)) (vh - 130)
          let cardX : Int := 16
          let cardY : Int := 58
          b := pushDarkroomGlass b cardX cardY cardW cardH 0x131317EC 0xFFFFFF26 14
          b := pushHit b idViewerInfoCard cardX cardY cardW cardH
          let innerX := cardX + 16
          let innerW := cardW - 32
          let mut cy := cardY + 26
          let counterTxt := match curIdxOpt with | some i => s!"{i + 1}/{visForViewer.length}" | none => ""
          b ← drawText b rt.semiboldFont 13 innerX cy drFg (truncateStr t.stem 22)
          if !counterTxt.isEmpty then
            let (bTmp, cw) ← drawTextAdv b rt.monoFont 10 0 0 0 counterTxt "tnum"
            b := { b with ac := bTmp.ac }
            b ← drawText b rt.monoFont 10 (cardX + cardW - cw - 14) cy drMuted counterTxt "tnum"
          cy := cy + 16
          let (dw, dh) := t.effectiveDims
          let dimSub := if t.sizeBytes > 0 then s!"{dw} × {dh} · {formatBytes t.sizeBytes}" else s!"{dw} × {dh}"
          b ← drawText b rt.monoFont 10 innerX cy 0x8E8E96FF dimSub "tnum"
          cy := cy + 12
          b := pushQuad b innerX cy innerW 1 0xFFFFFF12 0
          cy := cy + 14
          let dt := formatEpochDateTime t.capturedAt
          let dateStr := if !dt.isEmpty then dt else formatMonthHeader t.monthKey
          b := drawKitIconInBox b "clock" innerX (cy - 11) 14 14 13 drMuted 13
          b ← drawText b rt.primaryFont 11 (innerX + 20) cy drFg dateStr
          if let (some latM, some lonM) := (t.gpsLatMicro, t.gpsLonMicro) then
            cy := cy + 20
            let placeStr := if !t.locationLabel.isEmpty then t.locationLabel else lookupPlaceName latM lonM
            b := drawKitIconInBox b "globe" innerX (cy - 11) 14 14 13 pal.rose 13
            b ← drawText b rt.primaryFont 11 (innerX + 20) cy drFg (truncateStr placeStr 28)
            cy := cy + 10
            b ← drawMiniMapPreview b rt.monoFont innerX cy innerW 100 latM lonM pal.rose
            cy := cy + 108
          cy := cy + 10
          b := pushQuad b innerX cy innerW 1 0xFFFFFF12 0
          cy := cy + 16
          let camStr := if !t.cameraModel.isEmpty then s!"{t.cameraMake} {t.cameraModel}".trimAscii.toString else t.source
          b := drawKitIconInBox b "camera" innerX (cy - 11) 14 14 13 drMuted 13
          b ← drawText b rt.semiboldFont 11 (innerX + 20) cy drFg (truncateStr camStr 22)
          cy := cy + 20
          let isoStr := if t.iso > 0 then s!"ISO {t.iso}" else ""
          let expParts := [t.focalLength, t.aperture, t.shutter, isoStr].filter (!·.isEmpty)
          let expLine :=
            if t.isVideo then
              s!"VIDEO · {t.ext.toUpper} · {formatDurationMs (max st.videoDurationMs t.durationMs)}"
            else if expParts.isEmpty then "No exposure data"
            else String.intercalate "  ·  " expParts
          b := pushQuad b innerX (cy - 13) innerW 22 0xFFFFFF0A 6
          b ← drawText b rt.monoFont 10 (innerX + 8) (cy + 1) 0xE6E6E5EE (truncateStr expLine 38) "tnum"
          if let some rec := t.recipe then
            cy := cy + 22
            let drStr := if rec.dynamicRange.isEmpty then "DR100" else rec.dynamicRange
            let recSum := s!"{drStr} · H{formatTone rec.highlightTone} S{formatTone rec.shadowTone} · Col {formatTone rec.color}"
            b ← drawText b rt.monoFont 10 innerX cy pal.amber (truncateStr recSum 38) "tnum"
          if hasTags && cy + 18 < cardY + cardH then
            cy := cy + 16
            let tagLine := String.intercalate "  " (t.tags.take 4 |>.map (s!"#{·}"))
            b ← drawText b rt.monoFont 10 innerX cy pal.accent (truncateStr tagLine 38)

      let closeX := stageW - 16 - 36
      b := drawVectorIconButton b idViewerClose closeX 14 36 36 "close"
            (hov == some idViewerClose) glassBg glassHov glassBorder drFg 16 18 18 true
      let mut rightCursorX := closeX
      if curTile.any (fun t => t.source == "fuji") then
        rightCursorX := rightCursorX - 104
        b := pushDarkroomGlass b rightCursorX 14 96 36 glassBg glassBorder 18
        b ← drawButton b rt.primaryFont idViewerOpenFujiBridge rightCursorX 14 96 36 "Fuji Bridge"
              (hov == some idViewerOpenFujiBridge) 0 glassHov 0 drFg 11 18
      if st.viewerZoomBps != minZoomBps then
        let zpX := rightCursorX - 62
        let dispPct := max 100 ((st.viewerZoomBps + 50) / 100)
        b := pushDarkroomGlass b zpX 14 54 36 glassBg glassBorder 18
        b ← drawButton b rt.monoFont idViewerZoomReset zpX 14 54 36 s!"{dispPct}%"
              (hov == some idViewerZoomReset) 0 glassHov 0 pal.accent 10 18

      if visForViewer.length > 1 then
        let navY := (vh - 38) / 2
        let prevX : Int := if st.inspectorOpen then min 326 (stageW / 2 - 48) else 16
        b := drawVectorIconButton b idViewerPrev prevX navY 38 38 "chevron-left"
              (hov == some idViewerPrev) glassBg glassHov glassBorder drFg 16 19 15 true
        b := drawVectorIconButton b idViewerNext (stageW - 16 - 38) navY 38 38 "chevron-right"
              (hov == some idViewerNext) glassBg glassHov glassBorder drFg 16 19 15 true

      if curIsVideo && !st.videoPlaying && !st.tagPromptOpen then
        let cBtnSz : Int := 64
        let cBtnX := imgX + (drawW - cBtnSz) / 2
        let cBtnY := imgY + (drawH - cBtnSz) / 2
        if cBtnX >= 0 && cBtnY >= 56 && cBtnY + cBtnSz <= vh - 120 then
          b := drawVectorIconButton b idVideoCenterPlay cBtnX cBtnY cBtnSz cBtnSz "play"
                (hov == some idVideoCenterPlay) 0x131317C8 0x26262EE6 0xFFFFFF44 0xFFFFFFFF 24 32 18 true

      if st.cropActive && !curIsVideo then
        let barW : Int := 488
        let barH : Int := 44
        let barX := (stageW - barW) / 2
        let barY := vh - barH - 18
        b := pushDarkroomGlass b barX barY barW barH 0x131214DC glassBorder 22
        b := drawVectorIconButton b idViewerRotateCcw (barX + 10) (barY + 6) 32 32 "arrow-left"
              (hov == some idViewerRotateCcw) 0 glassHov 0 drFg 15 16 14
        b := drawVectorIconButton b idViewerRotateCw (barX + 44) (barY + 6) 32 32 "refresh"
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
              (hov == some idCropSave) pal.accent 0x3D9EFFFF 0 0xFFFFFFFF 11 14
      else
        let dockW : Int := 306
        let dockH : Int := 44
        let dockX := (stageW - dockW) / 2
        let dockY := vh - dockH - 18
        let btnY := dockY + 5
        let mut hasFilmstrip := false

        if let some curIdx := curIdxOpt then
          if visArrV.size > 1 && stageW >= 420 && vh >= 480 then
            let (startIdx, count) := computeFilmstripWindow visArrV.size curIdx
            if count > 1 then
              hasFilmstrip := true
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
                  let fCol : Color := if isCur then 0x343844FF else 0x242428FF
                  let dstDev := devRect sc fx fy fw fh
                  let radDev := pxN sc 4
                  let ftKey := if !ft.thumbPath.isEmpty then ft.thumbPath else ft.sha256
                  if !bank.hasThumb ftKey && missingThumbShas.size < 32 then
                    missingThumbShas := missingThumbShas.push ft.sha256
                  let cellRect? : Option Rect :=
                    match comp? with
                    | some c => (c.filmstripRects[k]?).join
                    | none => none
                  match cellRect?, comp? with
                  | some rCell, some c =>
                    let localCrop := aspectCropSrc rCell.w.toNat rCell.h.toNat (max 1 dstDev.w.toNat) (max 1 dstDev.h.toNat)
                    let srcRect : Rect := {
                      x := rCell.x + localCrop.x
                      y := rCell.y + localCrop.y
                      w := localCrop.w
                      h := localCrop.h
                    }
                    b := { b with prims := b.prims.push (.image 0 srcRect dstDev radDev c.image.generation) }
                    if !isCur && !isFHov then
                      b := pushQuad b fx fy fw fh 0x0B0B0C30 4
                  | _, _ =>
                    b := pushQuad b fx fy fw fh fCol 4
                  if ft.isVideo then
                    b := pushQuad b (fx + fw - 12) (fy + fh - 11) 10 9 0x0B0B0CCC 3
                    b := drawKitIconInBox b "play" (fx + fw - 12) (fy + fh - 11) 10 9 7 0xFFFFFFFF 18
                  if isCur then b := pushQuad b fx fy fw fh 0 4 2 0xFFFFFFFF
                  else if isFHov then b := pushQuad b fx fy fw fh 0 4 1 pal.accent
                  else b := pushQuad b fx fy fw fh 0 4 1 0xFFFFFF30
                  b := pushHit b fid fx fy fw fh
                  filmstripHitShas := filmstripHitShas.push ft.sha256
                fx := fx + fw + gap

        if curIsVideo && stageW >= 380 && vh >= 420 then
          let scrubHit := videoScrubTrackLogical stageW vh hasFilmstrip
          let barW : Int := min 436 (stageW - 40)
          let barH : Int := 38
          let barX := (stageW - barW) / 2
          let barY := scrubHit.y - 9
          let durMs := max 1000 (max st.videoDurationMs (curTile.map (·.durationMs) |>.getD 0))
          let posMs := min durMs st.videoPosMs
          b := pushDarkroomGlass b barX barY barW barH glassBg glassBorder 19
          b := drawVectorIconButton b idVideoPlayPause (barX + 7) (barY + 4) 30 30
                (if st.videoPlaying then "pause" else "play")
                (hov == some idVideoPlayPause) (if st.videoPlaying then glassActBg else 0) glassHov
                0 (if st.videoPlaying then pal.accent else drFg) 14 15 16
          let trackX := scrubHit.x
          let trackW := scrubHit.w
          let trackLineY := barY + 17
          b := pushQuad b trackX trackLineY trackW 4 0xFFFFFF26 2
          let fillW : Int := clampInt 0 trackW ((trackW * (posMs : Int)) / (durMs : Int))
          if fillW > 0 then
            b := pushQuad b trackX trackLineY fillW 4 pal.accent 2
          let knobX := clampInt (trackX - 3) (trackX + trackW - 7) (trackX + fillW - 5)
          b := pushQuad b knobX (barY + 14) 10 10 0xFFFFFFFF 5 1 0x0B0B0C88
          b := pushHit b idVideoScrubBar trackX (barY + 6) trackW 26
          let timeTxt := s!"{formatDurationMs posMs} / {formatDurationMs durMs}"
          b ← drawText b rt.monoFont 10 (trackX + trackW + 10) (barY + 23) drFg timeTxt "tnum"
          b := drawVectorIconButton b idVideoMute (barX + barW - 36) (barY + 4) 30 30
                (if st.videoMuted then "minus" else "waveform")
                (hov == some idVideoMute) (if st.videoMuted then 0x3A1E22B8 else 0) glassHov
                0 (if st.videoMuted then pal.rose else drFg) 14 15 15

        b := pushDarkroomGlass b dockX dockY dockW dockH glassBg glassBorder 22
        if curIsVideo then
          let extHov := hov == some idVideoExternal
          let extX := dockX + 8
          let extW : Int := 76
          if extHov then b := pushQuad b extX btnY extW 34 glassHov 17
          b := pushHit b idVideoExternal extX btnY extW 34
          b := drawKitIconInBox b "play" (extX + 10) btnY 16 34 14 drFg 15
          b ← drawText b rt.semiboldFont 12 (extX + 30) (btnY + 21) drFg "Player"
        else
          let editHov := hov == some idViewerCrop
          let editX := dockX + 8
          let editW : Int := 76
          if editHov then b := pushQuad b editX btnY editW 34 glassHov 17
          b := pushHit b idViewerCrop editX btnY editW 34
          b := drawKitIconInBox b "sliders" (editX + 10) btnY 16 34 15 drFg 14
          b ← drawText b rt.semiboldFont 12 (editX + 32) (btnY + 21) drFg "Edit"
        b := pushQuad b (dockX + 92) (dockY + 12) 1 20 0xFFFFFF1C 0

        let isFav := curTile.map (·.favorite) |>.getD false
        b := drawVectorIconButton b idViewerFavorite (dockX + 98) (dockY + 4) 36 36
              "heart"
              (hov == some idViewerFavorite)
              (if isFav then 0xFF3B5C30 else 0) (if isFav then 0xFF3B5C48 else 0xFFFFFF18)
              0 (if isFav then pal.rose else drFg) 17 18 (if isFav then 20 else 15)

        b := pushQuad b (dockX + 140) (dockY + 12) 1 20 0xFFFFFF1C 0
        b := drawVectorIconButton b idViewerTag (dockX + 148) btnY 34 34 "tag"
              (hov == some idViewerTag) (if st.tagPromptOpen then glassActBg else 0) glassHov
              0 (if st.tagPromptOpen then pal.accent else drFg) 15 17 14
        b := drawVectorIconButton b idViewerCopy (dockX + 186) btnY 34 34 "copy"
              (hov == some idViewerCopy) 0 glassHov 0 drFg 15 17 14
        b := drawVectorIconButton b idViewerShare (dockX + 224) btnY 34 34 "upload"
              (hov == some idViewerShare) 0 glassHov 0 drFg 15 17 14
        let isZoomed := st.viewerZoomBps > minZoomBps
        let zoomBtnId := if isZoomed then idViewerZoomReset else idViewerZoomIn
        b := drawVectorIconButton b zoomBtnId (dockX + 262) btnY 34 34 "expand"
              (hov == some zoomBtnId)
              (if isZoomed then glassActBg else 0) glassHov
              0 (if isZoomed then pal.accent else drFg) 15 17 14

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
      b ← drawText b rt.primaryFont 11 (tx0 + 18) (ty0 + 50) drMuted "Click a tag below to apply it:"
      let mut chipX := tx0 + 18
      let mut chipY := ty0 + 68
      let mut qIdx := 0
      for tg in quickTagChoices do
        let lbl := s!"#{tg}"
        let (bTmp, lw) ← drawTextAdv b rt.monoFont 11 0 0 0 lbl
        b := { b with ac := bTmp.ac }
        let cw : Int := max 68 (lw + 22)
        if chipX + cw > tx0 + tw - 16 then
          chipX := tx0 + 18
          chipY := chipY + 34
        let qid := idQuickTagBase + qIdx
        b ← drawButton b rt.monoFont qid chipX chipY cw 26 lbl
              (hov == some qid) 0x222228FF 0x2E2E36FF 0xFFFFFF22 pal.accent 11 7
        chipX := chipX + cw + 8
        qIdx := qIdx + 1

    let mut outHits : List (EntityId × Rect) := b.hits.toList
    let mut outFocus : List EntityId := b.focus.toList
    if let some cm := st.kitContextMenu then
      let panels := buildContextMenuPanels darkroomKitTheme cm vw vh
      let mut menuHits : List (EntityId × Rect) := []
      for (r, pNode) in panels do
        let (acM, mOut) ← renderPlacedWidget (toTreeShaper kFonts) b.ac sc darkroomKitTheme effFocus
          r.x r.y r.w.toNat r.h.toNat pNode
        b := { b with ac := acM, prims := b.prims ++ mOut.prims }
        menuHits := menuHits ++ mOut.hitRegionsSub
      outHits := menuHits

    if st.kitPalette.isOpen then
      let filtered := st.kitPalette.filterItems (buildPaletteCatalog st)
      let palNode := buildCommandPaletteWidget darkroomKitTheme vw.toNat vh.toNat st.kitPalette filtered
      let (acP, pOut) ← renderPlacedWidget (toTreeShaper kFonts) b.ac sc darkroomKitTheme effFocus
        0 0 vw.toNat vh.toNat palNode
      b := { b with ac := acP, prims := b.prims ++ pOut.prims }
      outHits := pOut.hitRegionsSub
      outFocus := [widSearchInput]

    return {
      view := (b.ac, drBg, b.prims, outHits, outFocus)
      scrollRegions := []
      gridHitShas := #[]
      filmstripHitShas := filmstripHitShas
      missingThumbShas := missingThumbShas
    }

  -- ===========================================================================
  -- B. LIBRARY VIEW (`LeanUI.Kit.AppShell` + `SidebarTree` + `Toolbar` + Grid)
  -- ===========================================================================
  let theme := kitTheme st.theme (frosted := true)
  let shellLayout : ShellLayoutState := { st.shellLayout with sidebarVisible := !st.sidebarHidden }
  let sbW : Int := shellLayout.effectiveSidebarWidthPx
  let mainX : Int := sbW
  let mainW : Int := max 240 (vw - sbW)
  let topH : Int := topbarHeightPx -- exact 35px aligned topbar!

  let mut b : Builder := { sc := sc, ac := rt.atlas }
  let mut scrollRegions : List Runtime.ScrollRegion := []
  let mut gridHitShas : Array String := #[]
  let mut missingThumbShas : Array String := #[]

  let padX : Int := 20
  let bodyX := mainX + padX
  let bodyY := topH + 10
  let bodyW := max 180 (mainW - 2 * padX)
  let bodyH := max 120 (vh - bodyY - 12)
  let primaryBtnBg := pal.fgStrong
  let primaryBtnHov : Color := if st.theme.isDark then 0xFFFFFFFF else 0x2B2823FF
  let primaryBtnFg := pal.bg

  let visArr : Array PhotoTile := precomputedVis.getD (visibleTiles st).toArray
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
          (if st.syncBusy then "Syncing…" else "Sync Now")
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

    let c2Y := mY + 102
    let volatileBytes := st.cache.tier1Bytes + st.cache.origBytes + st.cache.rgbaBytes
    b := pushQuad b bodyX c2Y cardW 128 pal.surface 10 1 pal.border
    b ← drawText b rt.semiboldFont 14 (bodyX + 18) (c2Y + 28) pal.fgStrong "Local Image Cache"
    b ← drawText b rt.monoFont 11 (bodyX + 18) (c2Y + 52) pal.fgMuted
          s!"Thumbnails (t0) : {st.cache.tier0Count} cached · {formatBytes st.cache.tier0Bytes} (persistent)" "tnum"
    b ← drawText b rt.monoFont 11 (bodyX + 18) (c2Y + 72) pal.fgMuted
          s!"Viewer & RAM    : {st.cache.tier1Count} full-res · {formatBytes volatileBytes}" "tnum"
    b ← drawButton b rt.semiboldFont idBtnWarmThumbs (bodyX + 18) (c2Y + 86) 156 30
          "Warm All Thumbs"
          (hov == some idBtnWarmThumbs) pal.surfaceElevated pal.rowHover pal.border pal.fgStrong 12 7
    b ← drawButton b rt.semiboldFont idBtnClearCache (bodyX + 186) (c2Y + 86) 136 30
          "Clear Cache"
          (hov == some idBtnClearCache) pal.surfaceElevated pal.rowHover pal.border pal.bad 12 7
    b ← drawText b rt.monoFont 11 bodyX (c2Y + 148) pal.fgMuted st.statusMessage
  else
    if visArr.isEmpty then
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
      let (gridRes, placedArr) :=
        match precomputedGrid with
        | some pair => pair
        | none =>
          let g := layoutGroupedGrid visArr.toList st.rowHeightPx 10 42 22 bodyW.toNat
          (g, g.tiles.toArray)
      let totalContentH := gridRes.totalHeight + 24
      let maxScrollPx : Nat := if totalContentH > bodyH.toNat then totalContentH - bodyH.toNat else 0
      let limitYSub : SubPx := maxScrollPx * subPerPx
      let effScrollSub : SubPx := min st.scrollYSub limitYSub
      let scrollPx : Int := effScrollSub / subPerPx
      -- Register `idGridScroll` over the full stage width `[mainX, mainX + mainW)` so the 12px
      -- right-edge scrollbar hit gutter sits cleanly in the 20px margin (disjoint from photo tiles)
      -- and matches `overlayScrollbarPrims` 1-to-1!
      let gridBoundsSub : Rect := subRect mainX bodyY mainW bodyH
      let gridDragActive : Bool := rt.activeScrollbarDrag.any (·.regionId == idGridScroll)

      scrollRegions :=
        [{ id := idGridScroll
           bounds := gridBoundsSub
           limitY := limitYSub
           offsetY := effScrollSub
           hasScrollbar := limitYSub > 0 }]

      b := { b with prims := b.prims.push (.clipPush (devRect sc bodyX bodyY bodyW bodyH)) }

      -- Month headers (`Michelangelus` editorial serif + HarfBuzz-measured advance!)
      for hdr in gridRes.headers do
        let hy : Int := bodyY + (hdr.y : Int) - scrollPx
        if hy + 40 >= bodyY && hy <= bodyY + bodyH + 20 then
          let (bNext, advW) ← drawTextAdv b headFont 20 bodyX (hy + 26) pal.fgStrong hdr.label
          b := bNext
          let unitWord := if st.navSection == .videos then (if hdr.count == 1 then "video" else "videos")
                          else (if hdr.count == 1 then "item" else "items")
          let countTxt := s!"{hdr.count} {unitWord}"
          b ← drawText b rt.monoFont 10 (bodyX + advW + 12) (hy + 25) pal.fgSubtle countTxt "tnum"

      -- O(log N + visible) binary-search slice + directional thumbnail prefetch (`Orb #2905`)
      -- Idle (no direction) keeps 360 above / 540 below; lead/trail swap only while scrolling.
      let (lookTop, lookBot) :=
        if scrollDirY < 0 then directionalPrefetchWindow scrollPx bodyH true 960 540
        else if scrollDirY > 0 then directionalPrefetchWindow scrollPx bodyH false 960 360
        else directionalPrefetchWindow scrollPx bodyH false 540 360
      let prefetchAbove : Int := scrollPx - lookTop
      let prefetchBelow : Int := lookBot - scrollPx - bodyH
      let minTileBottomY : Int := lookTop
      let maxTileTopY : Int := lookBot
      let startIdx : Nat := firstVisibleTileIdx placedArr minTileBottomY
      let multiActive := !st.selection.selected.isEmpty
      let mut idx := startIdx
      while idx < placedArr.size do
        let p := placedArr[idx]!
        if (p.y : Int) > maxTileTopY then
          break
        let tx : Int := bodyX + (p.x : Int)
        let ty : Int := bodyY + (p.y : Int) - scrollPx
        let tw : Int := p.w
        let th : Int := p.h
        if ty + th >= bodyY - prefetchAbove && ty <= bodyY + bodyH + prefetchBelow then
          if let some t := visArr[p.tileIdx]? then
            let key := if !t.thumbPath.isEmpty then t.thumbPath else t.sha256
            if !bank.hasThumb key && missingThumbShas.size < 64 then
              missingThumbShas := missingThumbShas.push t.sha256
        if ty + th >= bodyY - 24 && ty <= bodyY + bodyH + 24 then
          if let some t := visArr[p.tileIdx]? then
            let hitIdx := gridHitShas.size
            let tileEnt : EntityId := idTileBase + hitIdx
            let isHov := hov == some tileEnt
            let isSel := st.selection.isSelected t.sha256
            let key := if !t.thumbPath.isEmpty then t.thumbPath else t.sha256
            let dstDev := devRect sc tx ty tw th
            let radDev := pxN sc pal.photoCornerPx

            match bank.thumbs.peekSheetCrop? key dstDev.w.toNat dstDev.h.toNat with
            | some (sheetCrop, sheetGen) =>
              b := { b with prims := b.prims.push (.image 0 sheetCrop dstDev radDev sheetGen) }
            | none =>
              b := pushQuad b tx ty tw th pal.surfaceElevated pal.photoCornerPx 1 pal.border

            -- Multi-selection 2px accent ring + selection check pill, or subtle 1px hover hairline
            if isSel then
              b := pushQuad b tx ty tw th 0 pal.photoCornerPx 2 pal.accent
              b := pushQuad b (tx + 8) (ty + 8) 20 20 pal.accent 10 2 0xFFFFFFFF
              b := drawKitIconInBox b "check" (tx + 8) (ty + 8) 20 20 12 0xFFFFFFFF 18
            else if isHov || multiActive then
              if isHov then
                b := pushQuad b tx ty tw th 0 pal.photoCornerPx 1 0xFFFFFF99
              if multiActive || isHov then
                b := pushQuad b (tx + 8) (ty + 8) 20 20 0x0B0B0C68 10 1 0xFFFFFFB8

            -- Clipped hit target paired 1-to-1 with `gridHitShas[hitIdx] = t.sha256`
            let hitY0 := max bodyY ty
            let hitY1 := min (bodyY + bodyH) (ty + th)
            if hitY1 > hitY0 then
              b := pushHit b tileEnt tx hitY0 tw (hitY1 - hitY0)
              gridHitShas := gridHitShas.push t.sha256

            -- Crisp supersampled vector crimson Favorite heart badge
            if t.favorite then
              let hx := if isSel || multiActive || isHov then tx + 32 else tx + 8
              b := pushQuad b hx (ty + 8) 22 22 0x101013C4 11 1 0xFFFFFF24
              b := drawKitIconInBox b "heart" hx (ty + 8) 22 22 13 pal.rose 19

            if t.hasEdits then
              let ex := tx + tw - 46
              let editLbl := if (t.rotateCw % 360) != 0 then s!"{t.rotateCw % 360}°" else "CROP"
              b := pushQuad b ex (ty + 8) 38 19 0x0B0B0CD0 5
              b ← drawCenteredText b rt.monoFont 9 ex (ty + 8) 38 19 pal.accent editLbl
            else if t.pinnedOffline || t.archivedB2 then
              b := pushQuad b (tx + tw - 18) (ty + 10) 10 10 0x0B0B0CCC 5
              b := pushQuad b (tx + tw - 16) (ty + 12) 6 6 pal.good 3

            let showCaption := isHov || !bank.hasThumb key
            if t.isVideo then
              let durTxt := formatDurationMs (if t.durationMs > 0 then t.durationMs else 0)
              let (bTmp, durAdv) ← drawTextAdv b rt.monoFont 10 0 0 0 durTxt "tnum"
              b := { b with ac := bTmp.ac }
              let badgeW : Int := max 52 (durAdv + 26)
              let badgeH : Int := 21
              let bx := tx + tw - badgeW - 7
              let by0 := if showCaption then ty + th - 26 - badgeH - 5 else ty + th - badgeH - 7
              if by0 > ty + 28 then
                b := pushQuad b bx by0 badgeW badgeH 0x0B0B0CDD 6 1 0xFFFFFF2A
                b := drawKitIconInBox b "play" (bx + 5) (by0 + 2) 14 17 10 0xF4F4F5FF 17
                b ← drawText b rt.monoFont 10 (bx + 20) (by0 + 15) 0xF4F4F5FF durTxt "tnum"

            if showCaption then
              b := pushQuad b tx (ty + th - 26) tw 26 0x0B0B0CD4 0
              let maxChars := max 8 ((tw.toNat - 14) / 7)
              let capRaw :=
                if !t.recipeFilm.isEmpty then s!"{t.stem} · {t.recipeFilm}"
                else if !t.cameraModel.isEmpty then s!"{t.stem} · {t.cameraModel}"
                else t.stem
              b ← drawText b rt.monoFont 10 (tx + 8) (ty + th - 9) 0xE6E6E5FF (truncateStr capRaw maxChars)
        idx := idx + 1

      b := { b with prims := b.prims.push .clipPop }

      -- Auto-hiding, gutter-hover-expanding overlay scrollbar aligned 1-to-1 with `idGridScroll`!
      if limitYSub > 0 then
        let sbPrims := overlayScrollbarPrims sc st.theme.isDark gridBoundsSub limitYSub effScrollSub
          st.gridScrollbar st.nowMs gridDragActive
        if !sbPrims.isEmpty then
          b := { b with prims := b.prims ++ sbPrims }

  -- Compose the full `LeanUI.Kit.AppShell` scene (`220px` frosted sidebar + `35px` stage topbar +
  -- custom photo grid prims/hits + adaptive Dark/Light `ContextMenu` + `560px` `CommandPalette`)!
  let sbSel := ({} : SelectionState String).plainClick (activeSidebarRowId st)
  let stageTopbar := buildFolioStageTopbar theme st mainW.toNat hov visArr
  let stageRoot :=
    WidgetNode.box
      (BoxStyle.col 0 |>.withFixedSize (pxToSub mainW.toNat) (pxToSub vh.toNat))
      [stageTopbar]
  let topbarCfg : SidebarTopbarConfig := {
    showToggle := true
    showBackForward := false
    showSearch := true
    showNew := false
  }
  let palItems := if st.kitPalette.isOpen then st.kitPalette.filterItems (buildPaletteCatalog st) else #[]
  let sbRows := precomputedSidebarRows.getD (buildFolioSidebarRows st)
  let sbDragActive := rt.activeScrollbarDrag.any (·.regionId == sidebarScrollId)
  let shellSpec : AppShellFrameSpec := {
    theme := theme
    layout := shellLayout
    topbar := topbarCfg
    sidebarRows := sbRows
    sidebarSelection := sbSel
    sidebarScrollYPx := st.sidebarScroll.offsetPx
    sidebarScrollSub := some st.sidebarScroll.offsetSub
    sidebarScrollbar := st.sidebarScrollbar
    sidebarScrollbarDragging := sbDragActive
    nowMs := st.nowMs
    hoveredHitId := hov
    spinnerPhase := spinnerPhase
    stageWidget := some stageRoot
    stageCustomPrims := b.prims
    stageCustomHitsSub := b.hits.toList
    contextMenu := st.kitContextMenu
    palette := st.kitPalette
    paletteItems := palItems
    focus := effFocus
  }

  let ((acFinal, clearCol, shellPrims, shellHits, shellFocus), shellScrollBoxes) ←
    composeAppShellSceneWithScroll (toTreeShaper kFonts) b.ac bw bh sc shellSpec
  let allScrollRegions :=
    if st.kitContextMenu.isSome || st.kitPalette.isOpen then []
    else toScrollRegions shellScrollBoxes ++ scrollRegions

  -- In headless golden renders (`rt.wayland.headless`), paint a subtle desktop wallpaper gradient
  -- behind the frosted sidebar (`0..sbDevW`) so `78%` (`0xC7`) Dark / `86%` (`0xDB`) Light
  -- translucency renders realistically instead of blending against raw `0x00000000`!
  let finalPrims : Scene :=
    if rt.wayland.headless && shellLayout.sidebarVisible then
      let sbDevW := shellLayout.effectiveSidebarWidthDev sc
      let c0 : Color := if st.theme.isDark then 0x1E2430FF else 0xEAE6DCFF
      let c1 : Color := if st.theme.isDark then 0x151820FF else 0xDFDBD0FF
      #[.linear ⟨0, 0, (sbDevW : Int), (bh : Int)⟩ c0 c1 135 0] ++ shellPrims
    else
      shellPrims
  let finalClear : Color := if rt.wayland.headless then pal.bg else clearCol

  let finalFocus : List EntityId :=
    if st.kitPalette.isOpen then [widSearchInput]
    else shellFocus ++ b.focus.toList

  return {
    view := (acFinal, finalClear, finalPrims, shellHits, finalFocus)
    scrollRegions := allScrollRegions
    gridHitShas := gridHitShas
    filmstripHitShas := #[]
    missingThumbShas := missingThumbShas
  }

end FolioDesktop.Ui
