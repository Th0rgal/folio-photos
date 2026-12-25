import Std.Data.HashMap
import Std.Data.HashSet
import LeanUI.Defs
import LeanUI.Kernel
import LeanUI.Text
import LeanUI.Vulkan
import LeanUI.Runtime
import LeanUI.Kit
import FolioDesktop.Theme
import FolioDesktop.State
import FolioDesktop.GridLayout
import FolioDesktop.Rpc
import FolioDesktop.Ui
/-!
# FolioDesktop.Main — Pure Lean 4 `LeanUI.Kit` Wayland + Vulkan application for Folio Photos

Migrated onto `Th0rgal/lean-ui` (`LeanUI.Kit` + `LeanUI.Kit.Media`):
- Zero vendored `LeanUI/` or duplicated C shims; zero unused Font Awesome handles.
- Resizable `220px` (`160..420px`, `±4px` grab, double-click reset) frosted sidebar (`78%` `#121313`
  Dark / `86%` `#F6F6F4` Light), `35px` aligned topbars, and live XDG Desktop Portal theme sync.
- `TwoTierImageBank` packing up to `64` visible thumbnails into the Slot-0 Thumbnail Sheet (`ImageStore[0]`)
  for hardware Vulkan 1.3 GPU + CPU rendering, swapping cleanly to full-resolution viewer frames in Lightbox.
- `LeanUI.Kit.SelectionState` multi-photo selection (Shift-click contiguous range, Cmd/Ctrl-click toggle,
  right-click inside-preserve / outside-clear, Escape reset) with batch Favorite, Tag, Export, and Trash,
  paired with theme-adaptive 2-level `LeanUI.Kit.ContextMenu` and `560px` `CommandPalette`.
-/
namespace FolioDesktop

open LeanUI
open LeanUI.Kit
open LeanUI.Kit.Theme
open LeanUI.Kit.SidebarTree
open LeanUI.Kit.ContextMenu
open LeanUI.Kit.CommandPalette
open LeanUI.Kit.Media
open LeanUI.Kit.AppShell
open LeanUI.Kit.ShellController

-- =============================================================================
-- `TwoTierImageBank` Loader + Curated Demo Photographic Buffers
-- =============================================================================

private def loadRgbaIntoBank (bankRef : IO.Ref TwoTierImageBank) (path : String) (w h : Nat)
    (isViewer : Bool := false) : IO Bool := do
  if path.isEmpty || w == 0 || h == 0 then return false
  let cur ← bankRef.get
  if isViewer then
    if cur.hasViewer path then return true
  else
    if cur.hasThumb path then return true
  try
    let bytes ← IO.FS.readBinFile path
    if bytes.size < w * h * 4 then return false
    let img : RasterImage := { width := w, height := h, rgba := bytes, generation := 1 }
    bankRef.modify fun b =>
      if isViewer then (b.putViewer path img).1
      else (b.putThumb path img).1
    return true
  catch _ =>
    return false

/-- Decode a thumbnail batch, then commit it with one `putThumbsBatch` (one sheet copy, one generation). -/
private def loadThumbBatchIntoBank (bankRef : IO.Ref TwoTierImageBank)
    (items : Array (String × Nat × Nat)) : IO (Array (String × Nat × Nat)) := do
  let mut loaded : Array (String × RasterImage) := #[]
  let mut ready : Array (String × Nat × Nat) := #[]
  for (path, w, h) in items do
    if path.isEmpty || w == 0 || h == 0 then continue
    let cur ← bankRef.get
    if cur.hasThumb path then
      ready := ready.push (path, w, h)
      continue
    try
      let bytes ← IO.FS.readBinFile path
      if bytes.size >= w * h * 4 then
        let img : RasterImage := { width := w, height := h, rgba := bytes, generation := 1 }
        loaded := loaded.push (path, img)
        ready := ready.push (path, w, h)
    catch _ => pure ()
  if !loaded.isEmpty then
    bankRef.modify fun b => b.putThumbsBatch loaded
  return ready

/-- Synthesize a warm, film-inspired RGBA8 photographic scene buffer (with optional `animPhase`
motion for in-window `--demo` video playback!) for `--demo` / `--headless-golden`. -/
private def makeDemoPhotoImage (variant : Nat) (w h : Nat) (animPhase : Nat := 0) : RasterImage := Id.run do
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
  let drift : Nat := (animPhase * 2) % 36
  let sunShift : Int := if drift <= 18 then (drift : Int) - 9 else 27 - (drift : Int)
  let sxEff : Nat := (max 12 (min 88 ((sx : Int) + sunShift))).toNat
  let sunX := (w * sxEff) / 100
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
          let ridge := (((x + animPhase * 3) * 7 + variant * 19) % 23) / 3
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
      let grain := ((x * 13 + y * 29 + variant * 7 + animPhase) % 7)
      let r := min 255 (baseR + (aR * glow) / 255 + grain)
      let g := min 255 (baseG + (aG * glow) / 255 + grain)
      let b := min 255 (baseB + (aB * glow) / 255 + grain)
      bytes := bytes.push r.toUInt8 |>.push g.toUInt8 |>.push b.toUInt8 |>.push 255
  return { width := w, height := h, rgba := bytes, generation := max 1 (animPhase + 1) }

private def populateDemoBank (bankRef : IO.Ref TwoTierImageBank) (tiles : List PhotoTile) :
    IO (List PhotoTile) := do
  let mut out : Array PhotoTile := #[]
  let mut batch : Array (String × RasterImage) := #[]
  let mut idx := 0
  for t in tiles do
    let key := s!"demo://{t.sha256}"
    let (bw, bh) :=
      if t.heightPx > t.widthPx then (160, 240)
      else if t.widthPx * 10 > t.heightPx * 16 then (256, 144)
      else (240, 160)
    batch := batch.push (key, makeDemoPhotoImage idx bw bh)
    out := out.push { t with texId := some 0, thumbPath := key, thumbW := bw, thumbH := bh, thumbRotateCw := t.rotateCw }
    idx := idx + 1
  if !batch.isEmpty then
    bankRef.modify fun b => b.putThumbsBatch batch
  return out.toList

private def defaultThumbBankCap : Nat := 128
private def defaultViewerBankCap : Nat := 16

private def attachThumbsToTiles (bankRef : IO.Ref TwoTierImageBank) (tiles : List PhotoTile)
    (maxLoad : Nat := defaultThumbBankCap) : IO (List PhotoTile) := do
  let mut pending : Array (String × Nat × Nat) := #[]
  for t in tiles do
    if pending.size < maxLoad && !t.thumbPath.isEmpty && t.thumbW > 0 && t.thumbH > 0 then
      pending := pending.push (t.thumbPath, t.thumbW, t.thumbH)
  let ready ← loadThumbBatchIntoBank bankRef pending
  let readySet := ready.foldl (fun acc (p, _, _) => acc.insert p) ({} : Std.HashSet String)
  return tiles.map fun t =>
    { t with
      texId := if readySet.contains t.thumbPath then some 0 else none
      thumbRotateCw := t.rotateCw }

private def demoStateWithBank (mode : ThemeMode) (bankRef : IO.Ref TwoTierImageBank) : IO FolioState := do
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
  | openFolder (path : String)
  | renderLightbox (sha : String) (maxEdge : Nat) (prefetch : List String)
  | toggleFavorite (sha : String)
  | batchSetFavorite (shas : List String) (fav : Bool)
  | setEdit (sha : String) (rotateCw : Nat) (crop : Option CropBox)
  | addTag (sha : String) (tag : String)
  | batchAddTag (shas : List String) (tag : String)
  | copyClipboard (sha : String)
  | openInFolder (tile : PhotoTile)
  | openVideoPlayer (tile : PhotoTile)
  | openFujiBridge
  | startVideoStream (tile : PhotoTile) (startMs : Nat) (muted : Bool) (demoMode : Bool)
  | stopVideoStream
  | saveAs (tile : PhotoTile)
  | batchExport (tiles : List PhotoTile)
  | shareMedia (tiles : List PhotoTile)
  | copyText (txt : String)
  | setHidden (sha : String) (hidden : Bool)
  | batchTrash (shas : List String)
  | syncNow
  | loadViewportThumbs (shas : List String)
  | hydrateFilmstrip (tiles : List PhotoTile)
  | clearCache
  | warmThumbs
  deriving Repr

inductive BgUpdate where
  | status (st : StatusResponse)
  | library (lib : LibraryResponse) (isDemo : Bool)
  | folderLoaded (resp : OpenFolderResponse)
  | photoRendered (sha : String) (texKey : String) (asset : Option PhotoTile)
  | thumbsReady (items : List (String × String × Nat × Nat))
  | cacheUpdated (cache : CacheStats) (msg : String)
  | systemTheme (mode : ThemeMode)
  | syncFinished (msg : String)
  | message (msg : String)
  | deepLink (fujiFilter : Bool) (openStem : Option String)
  | syncBusy (busy : Bool)
  | videoFrame (sha : String) (texKey : String) (posMs durMs : Nat)
  | videoStopped (sha : String) (atEnd : Bool)

private def pushUpdate (qRef : IO.Ref (Array BgUpdate)) (notify : IO Unit) (u : BgUpdate) : IO Unit := do
  qRef.modify (·.push u)
  notify

private def readExactBytes (h : IO.FS.Stream) (count : Nat) : IO (Option ByteArray) := do
  let mut acc := ByteArray.emptyWithCapacity count
  while acc.size < count do
    let rem := count - acc.size
    let chunk ← h.read (USize.ofNat (min rem 65536))
    if chunk.isEmpty then
      return none
    acc := acc ++ chunk
  return some acc

private def runFfmpegStream (sourceUrl seekArg : String) (fw fh startMs durMs myGen : Nat)
    (sha liveKey : String) (muted : Bool)
    (videoGenRef : IO.Ref Nat) (qRef : IO.Ref (Array BgUpdate))
    (bankRef : IO.Ref TwoTierImageBank) (notify : IO Unit) : IO Bool := do
  let vChild? ←
    try
      let p ← IO.Process.spawn {
        cmd := "ffmpeg"
        args := #[
          "-nostdin", "-hide_banner", "-loglevel", "quiet",
          "-ss", seekArg, "-re", "-i", sourceUrl,
          "-vf", s!"scale={fw}:{fh}",
          "-r", "24", "-pix_fmt", "rgba", "-f", "rawvideo", "-"
        ]
        stdin := .null
        stdout := .piped
        stderr := .null
      }
      pure (some p)
    catch _ =>
      pure none
  match vChild? with
  | none => pure false
  | some vChild =>
    let aChild? ←
      if muted then
        pure none
      else
        try
          let ac ← IO.Process.spawn {
            cmd := "ffplay"
            args := #["-nodisp", "-autoexit", "-loglevel", "quiet", "-ss", seekArg, sourceUrl]
            stdin := .null, stdout := .null, stderr := .null
          }
          pure (some ac)
        catch _ =>
          pure none
    let frameBytes := fw * fh * 4
    let outStream := IO.FS.Stream.ofHandle vChild.stdout
    let mut frameIdx : Nat := 0
    let mut gotAnyFrame := false
    while (← videoGenRef.get) == myGen do
      let chunk? ←
        try
          readExactBytes outStream frameBytes
        catch _ =>
          pure none
      match chunk? with
      | none =>
        break
      | some buf =>
        gotAnyFrame := true
        frameIdx := frameIdx + 1
        let posNow := min durMs (startMs + (frameIdx * 1000) / 24)
        let img : RasterImage := { width := fw, height := fh, rgba := buf, generation := frameIdx + 1 }
        bankRef.modify fun b => (b.putViewer liveKey img).1
        pushUpdate qRef notify (.videoFrame sha liveKey posNow durMs)
    try
      vChild.kill
    catch _ =>
      pure ()
    try
      let _ ← vChild.wait
    catch _ =>
      pure ()
    if let some ac := aChild? then
      try
        ac.kill
      catch _ =>
        pure ()
      try
        let _ ← ac.wait
      catch _ =>
        pure ()
    pure gotAnyFrame

private def spawnVideoPlayback (tile : PhotoTile) (startMs : Nat) (muted demoMode : Bool)
    (videoGenRef : IO.Ref Nat) (qRef : IO.Ref (Array BgUpdate))
    (bankRef : IO.Ref TwoTierImageBank) (notify : IO Unit) : IO Unit := do
  let myGen ← videoGenRef.modifyGet fun g => (g + 1, g + 1)
  let _ ← IO.asTask (prio := .dedicated) do
    let sha := tile.sha256
    let liveKey := s!"video-live://{sha}"
    let mut sourceUrl := ""
    let mut durMs := max 1000 tile.durationMs
    let mut origW := if tile.widthPx > 0 then tile.widthPx else 1920
    let mut origH := if tile.heightPx > 0 then tile.heightPx else 1080
    if !demoMode then
      if (← System.FilePath.pathExists ⟨tile.localPath⟩) then
        sourceUrl := tile.localPath
      else
        match ← rpcResolveVideo sha with
        | .ok r =>
          sourceUrl := if !r.videoPath.isEmpty then r.videoPath else r.streamUrl
          if r.durationMs > 0 then durMs := r.durationMs
          if r.width > 0 && r.height > 0 then
            origW := r.width
            origH := r.height
        | .error _ => pure ()

    let mut streamedViaFfmpeg := false
    if !sourceUrl.isEmpty then
      let maxEdge : Nat := 960
      let (fw0, fh0) :=
        if origW >= origH then
          let w := min maxEdge origW
          (w, max 2 ((origH * w) / max 1 origW))
        else
          let h := min maxEdge origH
          (max 2 ((origW * h) / max 1 origH), h)
      let fw := max 2 ((fw0 / 2) * 2)
      let fh := max 2 ((fh0 / 2) * 2)
      let secWhole := startMs / 1000
      let secMillis := startMs % 1000
      let msPad :=
        if secMillis < 10 then s!"00{secMillis}"
        else if secMillis < 100 then s!"0{secMillis}"
        else toString secMillis
      let seekArg := s!"{secWhole}.{msPad}"
      streamedViaFfmpeg ←
        runFfmpegStream sourceUrl seekArg fw fh startMs durMs myGen sha liveKey muted videoGenRef qRef bankRef notify

    if !streamedViaFfmpeg then
      -- Offline `--demo` or no-ffmpeg host fallback: smooth 24 FPS animated cinema playback
      let variant := sha.toList.foldl (fun acc c => acc + c.toNat) 0
      let (dw, dh) := if origH > origW then (216, 320) else (320, 180)
      let mut pos := startMs
      let mut phase := startMs / 42
      while (← videoGenRef.get) == myGen && pos < durMs do
        phase := phase + 1
        let img := makeDemoPhotoImage variant dw dh phase
        bankRef.modify fun b => (b.putViewer liveKey img).1
        pushUpdate qRef notify (.videoFrame sha liveKey pos durMs)
        IO.sleep 42
        pos := min durMs (pos + 42)

    if (← videoGenRef.get) == myGen then
      pushUpdate qRef notify (.videoStopped sha true)

private def spawnCommand (cmd : BgCommand) (qRef : IO.Ref (Array BgUpdate))
    (bankRef : IO.Ref TwoTierImageBank) (inFlightRef : IO.Ref (Std.HashSet String))
    (failedRef : IO.Ref (Std.HashSet String)) (videoGenRef : IO.Ref Nat) (notify : IO Unit) : IO Unit := do
  match cmd with
  | .startVideoStream tile startMs muted demoMode =>
    spawnVideoPlayback tile startMs muted demoMode videoGenRef qRef bankRef notify
    return
  | .stopVideoStream =>
    let _ ← videoGenRef.modifyGet fun g => (g + 1, g + 1)
    return
  | _ => pure ()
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
          match ← fetchLibrary .all false "" "" "" 120 320 with
          | .ok fastLib =>
            let fastTiles ← attachThumbsToTiles bankRef fastLib.tiles defaultThumbBankCap
            pushUpdate qRef notify (.library { fastLib with tiles := fastTiles } false)
          | .error _ => pure ()
          match ← fetchLibrary .all false "" "" "" 5000 320 with
          | .ok lib =>
            let tiles ← attachThumbsToTiles bankRef lib.tiles defaultThumbBankCap
            pushUpdate qRef notify (.library { lib with tiles := tiles } false)
          | .error err =>
            pushUpdate qRef notify (.message s!"Library error: {err}")
        | .error _ =>
          let demo := curatedDemoLibrary
          let tiles ← populateDemoBank bankRef demo.tiles
          pushUpdate qRef notify (.library { demo with tiles := tiles } true)
    | .openFolder targetPath =>
      if let .ok st ← fetchStatus then
        pushUpdate qRef notify (.status st)
      match ← fetchFolder targetPath 320 with
      | .ok resp =>
        let tiles ← attachThumbsToTiles bankRef resp.library.tiles defaultThumbBankCap
        let resp' := { resp with library := { resp.library with tiles := tiles } }
        pushUpdate qRef notify (.folderLoaded resp')
        if !resp'.selectedSha.isEmpty then
          let shas := tiles.map (·.sha256)
          let prefetch := match shas.idxOf? resp'.selectedSha with
            | some idx =>
              let arr := shas.toArray
              let neighbors : List Int := [Int.ofNat idx - 2, Int.ofNat idx - 1, Int.ofNat idx + 1, Int.ofNat idx + 2]
              neighbors.filterMap fun (j : Int) =>
                if j >= 0 && j.toNat < arr.size then some arr[j.toNat]! else none
            | none => []
          match ← renderPhoto resp'.selectedSha 2048 prefetch with
          | .ok rresp =>
            let ok ← loadRgbaIntoBank bankRef rresp.rgbaPath rresp.width rresp.height true
            if ok then
              pushUpdate qRef notify (.photoRendered rresp.sha256 rresp.rgbaPath rresp.asset)
          | .error _ => pure ()
      | .error err =>
        pushUpdate qRef notify (.message s!"Open folder failed: {err}")
    | .renderLightbox sha maxEdge prefetch =>
      match ← renderPhoto sha maxEdge prefetch with
      | .ok resp =>
        let ok ← loadRgbaIntoBank bankRef resp.rgbaPath resp.width resp.height true
        if ok then
          pushUpdate qRef notify (.photoRendered resp.sha256 resp.rgbaPath resp.asset)
      | .error _ => pure ()
    | .toggleFavorite sha =>
      match ← rpcToggleFavorite sha with
      | .ok fav =>
        pushUpdate qRef notify (.message (if fav then "Added to Favorites & Offline Vault" else "Removed from Favorites"))
      | .error _ => pure ()
    | .batchSetFavorite shas _ =>
      for sha in shas do
        let _ ← rpcToggleFavorite sha
      pushUpdate qRef notify (.message s!"Updated Favorites for {shas.length} photos")
    | .setEdit sha rot crop =>
      match ← rpcSetEdit sha rot crop with
      | .ok () =>
        pushUpdate qRef notify (.message s!"Saved edit ({rot % 360}°)")
        match ← renderPhoto sha 2048 [] with
        | .ok resp =>
          let ok ← loadRgbaIntoBank bankRef resp.rgbaPath resp.width resp.height true
          if ok then pushUpdate qRef notify (.photoRendered resp.sha256 resp.rgbaPath resp.asset)
        | .error _ => pure ()
      | .error _ => pure ()
    | .addTag sha tag =>
      match ← rpcAddTag sha tag with
      | .ok () => pushUpdate qRef notify (.message s!"Tagged #{tag}")
      | .error _ => pure ()
    | .batchAddTag shas tag =>
      for sha in shas do
        let _ ← rpcAddTag sha tag
      pushUpdate qRef notify (.message s!"Tagged {shas.length} photos with #{tag}")
    | .copyClipboard sha =>
      match ← rpcCopyToClipboard sha with
      | .ok bytes => pushUpdate qRef notify (.message s!"Copied edited JPEG to clipboard ({Ui.formatBytes bytes})")
      | .error err => pushUpdate qRef notify (.message s!"Copy: {err}")
    | .openInFolder tile =>
      match ← openInFolder tile with
      | .ok msg => pushUpdate qRef notify (.message msg)
      | .error err => pushUpdate qRef notify (.message s!"Open folder: {err}")
    | .openVideoPlayer tile =>
      match ← openVideoExternal tile with
      | .ok msg => pushUpdate qRef notify (.message msg)
      | .error err => pushUpdate qRef notify (.message s!"Video player: {err}")
    | .openFujiBridge =>
      match ← openFujiBridge with
      | .ok msg => pushUpdate qRef notify (.message msg)
      | .error err => pushUpdate qRef notify (.message err)
    | .startVideoStream .. | .stopVideoStream =>
      pure ()
    | .saveAs tile =>
      match ← savePhotoAs tile with
      | .ok msg => pushUpdate qRef notify (.message msg)
      | .error err => pushUpdate qRef notify (.message s!"Save As: {err}")
    | .batchExport tiles =>
      let mut saved := 0
      for t in tiles do
        if let .ok _ ← savePhotoAs t then saved := saved + 1
      pushUpdate qRef notify (.message s!"Exported {saved}/{tiles.length} photos")
    | .shareMedia tiles =>
      match ← shareMediaTiles tiles with
      | .ok msg => pushUpdate qRef notify (.message msg)
      | .error err => pushUpdate qRef notify (.message s!"Share: {err}")
    | .copyText txt =>
      match ← copyTextToClipboard txt with
      | .ok msg => pushUpdate qRef notify (.message msg)
      | .error err => pushUpdate qRef notify (.message err)
    | .setHidden sha hidden =>
      match ← rpcSetHidden sha hidden with
      | .ok _ => pushUpdate qRef notify (.message (if hidden then "Moved photo to Trash (30d)" else "Restored photo"))
      | .error err => pushUpdate qRef notify (.message s!"Trash: {err}")
    | .batchTrash shas =>
      for sha in shas do
        let _ ← rpcSetHidden sha true
      pushUpdate qRef notify (.message s!"Moved {shas.length} photos to Trash (30d)")
    | .syncNow =>
      pushUpdate qRef notify (.syncBusy true)
      match ← rpcSyncNow with
      | .ok summary =>
        pushUpdate qRef notify (.syncBusy false)
        pushUpdate qRef notify (.syncFinished summary)
        if let .ok st ← fetchStatus then pushUpdate qRef notify (.status st)
        failedRef.set {}
        if let .ok lib ← fetchLibrary .all false "" "" "" 5000 320 then
          let tiles ← attachThumbsToTiles bankRef lib.tiles defaultThumbBankCap
          pushUpdate qRef notify (.library { lib with tiles := tiles } false)
      | .error err =>
        pushUpdate qRef notify (.syncBusy false)
        pushUpdate qRef notify (.message s!"Sync offline: {err}")
    | .loadViewportThumbs shas =>
      match ← rpcRenderThumbs shas 320 with
      | .ok items =>
        let batch := items.toArray.map fun it => (it.thumbPath, it.thumbW, it.thumbH)
        let loaded ← loadThumbBatchIntoBank bankRef batch
        let loadedSet := loaded.foldl (fun acc (p, _, _) => acc.insert p) ({} : Std.HashSet String)
        let mut ready : Array (String × String × Nat × Nat) := #[]
        let mut okSet : Std.HashSet String := {}
        for it in items do
          if loadedSet.contains it.thumbPath then
            okSet := okSet.insert it.sha256
            ready := ready.push (it.sha256, it.thumbPath, it.thumbW, it.thumbH)
        inFlightRef.modify fun s => shas.foldl (fun acc x => acc.erase x) s
        failedRef.modify fun s => shas.foldl (fun acc x => if okSet.contains x then acc else acc.insert x) s
        if !ready.isEmpty then pushUpdate qRef notify (.thumbsReady ready.toList)
      | .error _ =>
        inFlightRef.modify fun s => shas.foldl (fun acc x => acc.erase x) s
        failedRef.modify fun s => shas.foldl (fun acc x => acc.insert x) s
    | .hydrateFilmstrip stripTiles =>
      let mut ready : Array (String × String × Nat × Nat) := #[]
      let mut needRpc : Array String := #[]
      let mut onDisk : Array (String × String × Nat × Nat) := #[]
      for t in stripTiles do
        if !t.thumbPath.isEmpty && t.thumbW > 0 && t.thumbH > 0 then
          onDisk := onDisk.push (t.sha256, t.thumbPath, t.thumbW, t.thumbH)
        else
          needRpc := needRpc.push t.sha256
      let loadedLocal ← loadThumbBatchIntoBank bankRef (onDisk.map fun (_, p, w, h) => (p, w, h))
      let localSet := loadedLocal.foldl (fun acc (p, _, _) => acc.insert p) ({} : Std.HashSet String)
      for (sha, path, w, h) in onDisk do
        if localSet.contains path then
          ready := ready.push (sha, path, w, h)
        else
          needRpc := needRpc.push sha
      if !needRpc.isEmpty then
        if let .ok items ← rpcRenderThumbs needRpc.toList 320 then
          let loadedRpc ← loadThumbBatchIntoBank bankRef (items.toArray.map fun it => (it.thumbPath, it.thumbW, it.thumbH))
          let rpcSet := loadedRpc.foldl (fun acc (p, _, _) => acc.insert p) ({} : Std.HashSet String)
          for it in items do
            if rpcSet.contains it.thumbPath then
              ready := ready.push (it.sha256, it.thumbPath, it.thumbW, it.thumbH)
      if !ready.isEmpty then
        pushUpdate qRef notify (.thumbsReady ready.toList)
    | .clearCache =>
      match ← rpcClearCache with
      | .ok cache =>
        bankRef.set (TwoTierImageBank.create defaultThumbBankCap defaultViewerBankCap 256)
        failedRef.set {}
        pushUpdate qRef notify (.cacheUpdated cache "Cleared volatile viewer & RAM cache")
      | .error err =>
        pushUpdate qRef notify (.message s!"Clear cache failed: {err}")
    | .warmThumbs =>
      match ← rpcWarmThumbs 1000 320 with
      | .ok queued =>
        failedRef.set {}
        let msg := if queued == 0 then "All thumbnails are already cached" else s!"Warming {queued} thumbnails in background…"
        pushUpdate qRef notify (.message msg)
        if let .ok st ← fetchStatus then pushUpdate qRef notify (.status st)
      | .error err =>
        pushUpdate qRef notify (.message s!"Warm thumbs failed: {err}")

-- =============================================================================
-- Interactive Event Loop Model & Shortcuts
-- =============================================================================

private inductive CropDragMode where
  | none | move | tl | tr | bl | br
  deriving DecidableEq, Repr, Inhabited

private structure GridLayoutCache where
  tilesGen : Nat := 0
  navSection : NavSection := .favorites
  sourceFilter : SourceFilter := .all
  activeTag : String := ""
  activeRecipe : String := ""
  searchQuery : String := ""
  rowHeightPx : Nat := 0
  bodyW : Nat := 0
  visArr : Array PhotoTile := #[]
  gridRes : GridLayoutResult := { headers := [], tiles := [], totalHeight := 0 }
  placedArr : Array PlacedTile := #[]
  deriving Inhabited

instance : Inhabited ShellControllerState := ⟨{}⟩

private structure LiveModel where
  ui : FolioState
  shellCtrl : ShellControllerState := {}
  pendingCmds : List BgCommand := []
  modsHeld : UInt32 := 0
  lastPointerX : Int := 0
  lastPointerY : Int := 0
  demoForced : Bool := false
  lastEventMs : UInt32 := 0
  scrollOwner : Nat := 0 -- 0 = none, 1 = grid, 2 = sidebar
  scrollDirY : Int := 0
  gridLimitSub : SubPx := 0
  sidebarLimitSub : SubPx := 0
  tilesGen : Nat := 1
  lastSpinnerMs : Nat := 0
  lastClickMs : UInt32 := 0
  lastClickX : Int := 0
  lastClickY : Int := 0
  lastTileClickSha : String := ""
  lastTileClickMs : UInt32 := 0
  pressDownOnStage : Bool := false
  pressDownX : Int := 0
  pressDownY : Int := 0
  didDrag : Bool := false
  panDragging : Bool := false
  panStartX : Int := 0
  panStartY : Int := 0
  panOrigX : Int := 0
  panOrigY : Int := 0
  panStartSubX : Int := 0
  panStartSubY : Int := 0
  panOrigSubX : Int := 0
  panOrigSubY : Int := 0
  pinchActive : Bool := false
  pinchStartZoomBps : Nat := minZoomBps
  pinchStartRowHeight : Nat := 204
  threeFingerSwipeX : Int := 0
  threeFingerSwiped : Bool := false
  zoomAnimActive : Bool := false
  zoomAnimTargetBps : Nat := minZoomBps
  zoomAnimAnchorSubX : Int := 0
  zoomAnimAnchorSubY : Int := 0
  zoomAnimLastNs : Nat := 0
  swipeAccumX : Int := 0
  lastSwipeMs : UInt32 := 0
  cropDrag : CropDragMode := .none
  cropDragStartX : Int := 0
  cropDragStartY : Int := 0
  cropDragOrigBox : CropBox := {}
  videoScrubDragging : Bool := false
  viewerTexKey : Option String := none
  viewerHiResSha : Option String := none
  lightboxComp : Option Ui.LightboxComposite := none
  compSeq : Nat := 1
  sharpenPending : Bool := false
  zoomSeq : Nat := 0
  activitySeq : Nat := 0
  spinnerPhase : Nat := 0
  bankSnap : TwoTierImageBank := TwoTierImageBank.create defaultThumbBankCap defaultViewerBankCap 256
  lastPresentedImgGen : Nat := 0
  currentImages : ImageStore := #[]
  gridHitShas : Array String := #[]
  filmstripHitShas : Array String := #[]
  pendingOpenStem : Option String := none
  deriving Inhabited

/-- Copy live overlay flags onto the shell router, keeping the monotonic clock and a pending swallowed release. -/
private def projectFolioShell (base : ShellControllerState) (st : FolioState)
    (includeViewer : Bool := true) : ShellControllerState :=
  { base with
    darkTheme := st.theme.isDark
    -- The lightbox peels crop, zoom, then the viewer across several Escapes, so key routing
    -- keeps it out of the single-shot modal bit. Wheel and pointer still treat it as a modal.
    modalOpen := st.tagPromptOpen || (includeViewer && st.viewerSha.isSome)
    paletteOpen := st.kitPalette.isOpen || st.paletteOpen
    contextMenuOpen := st.kitContextMenu.isSome
    activeDividerDrag := st.shellLayout.resizingDivider }

/-- Monotonic shell clock. Wayland time and the frame clock share one `stepClock`, lockstepped with `ui.nowMs`. -/
private def folioNow (m : LiveModel) (st : FolioState) (raw : Nat) : LiveModel × Nat :=
  let base0 := projectFolioShell m.shellCtrl st
  let base := if base0.lastClockMs < st.nowMs then { base0 with lastClockMs := st.nowMs } else base0
  let (shell, nowMs) := base.stepClock raw
  ({ m with shellCtrl := shell }, nowMs)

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
    let stBase : FolioState :=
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
    let (stFinal, extraCmds, remPending) :=
      match m.pendingOpenStem with
      | some targetStem =>
        let upper := targetStem.toUpper
        match lib.tiles.find? (fun t => t.stem.toUpper == upper) with
        | some tile =>
          let opened := reduce stBase (.openViewer tile.sha256)
          let stripTiles := filmstripWindowTiles opened
          let stripCmds : List BgCommand :=
            if !opened.demoMode && !stripTiles.isEmpty then [BgCommand.hydrateFilmstrip stripTiles] else []
          let mainCmds : List BgCommand :=
            if tile.isVideo then [BgCommand.startVideoStream tile 0 opened.videoMuted false]
            else [BgCommand.renderLightbox tile.sha256 2048 []]
          (opened, mainCmds ++ stripCmds, none)
        | none => (stBase, [], none)
      | none => (stBase, [], none)
    { m with
      tilesGen := m.tilesGen + 1
      pendingOpenStem := remPending
      pendingCmds := m.pendingCmds ++ extraCmds
      ui := stFinal }
  | .folderLoaded resp =>
    let lib := resp.library
    let stBase : FolioState :=
      { st with
        daemonOnline := true
        demoMode := false
        navSection := .allPhotos
        sourceFilter := .all
        stats := lib.stats
        tags := lib.tags
        recipes := lib.recipes
        months := lib.months
        tiles := lib.tiles
        statusMessage := s!"{resp.folderPath} ({lib.tiles.length} items)" }
    let (stFinal, extraCmds) :=
      if !resp.selectedSha.isEmpty then
        let opened := reduce stBase (.openViewer resp.selectedSha)
        let stripTiles := filmstripWindowTiles opened
        let stripCmds : List BgCommand :=
          if !opened.demoMode && !stripTiles.isEmpty then [BgCommand.hydrateFilmstrip stripTiles] else []
        match findTileBySha lib.tiles resp.selectedSha with
        | some tile =>
          if tile.isVideo then
            ({ opened with videoPlaying := true }, [BgCommand.startVideoStream tile 0 opened.videoMuted false] ++ stripCmds)
          else
            (opened, stripCmds)
        | none => (opened, stripCmds)
      else
        (stBase, [])
    { m with
      tilesGen := m.tilesGen + 1
      viewerTexKey := none
      viewerHiResSha := none
      lightboxComp := none
      pendingCmds := m.pendingCmds ++ extraCmds
      ui := stFinal }
  | .photoRendered sha texKey assetOpt =>
    let tiles' := match assetOpt with
      | some a => mapTileBySha st.tiles sha fun old =>
          { a with texId := old.texId, thumbPath := old.thumbPath, thumbW := old.thumbW, thumbH := old.thumbH, thumbRotateCw := old.thumbRotateCw }
      | none => st.tiles
    if st.viewerSha == some sha then
      { m with
        tilesGen := if assetOpt.isSome then m.tilesGen + 1 else m.tilesGen
        viewerTexKey := if texKey.isEmpty then m.viewerTexKey else some texKey
        ui := { st with tiles := tiles' } }
    else
      { m with
        tilesGen := if assetOpt.isSome then m.tilesGen + 1 else m.tilesGen
        ui := { st with tiles := tiles' } }
  | .thumbsReady items =>
    let bySha : Std.HashMap String (String × Nat × Nat) :=
      items.foldl (fun acc (sha, tp, tw, th) => acc.insert sha (tp, tw, th)) {}
    let tiles' := st.tiles.map fun t =>
      match bySha[t.sha256]? with
      | some (tp, tw, th) => { t with thumbPath := tp, thumbW := tw, thumbH := th, texId := some 0, thumbRotateCw := t.rotateCw }
      | none => t
    { m with tilesGen := m.tilesGen + 1, ui := { st with tiles := tiles' } }
  | .cacheUpdated cache msg =>
    let tiles' := st.tiles.map fun t => { t with thumbPath := "", texId := none }
    { m with tilesGen := m.tilesGen + 1, ui := { st with cache := cache, tiles := tiles', statusMessage := msg } }
  | .systemTheme mode =>
    if st.theme == mode then m else { m with ui := { st with theme := mode } }
  | .syncFinished msg => { m with ui := { st with syncBusy := false, statusMessage := msg } }
  | .message msg => { m with ui := { st with statusMessage := msg } }
  | .deepLink fujiFilter stemOpt =>
    let st0 :=
      if fujiFilter then
        reduce (reduce st (.setNavSection .allPhotos)) (.setSourceFilter .fuji)
      else st
    match stemOpt with
    | some rawStem =>
      let upper := rawStem.trimAscii.toString.toUpper
      if upper.isEmpty then
        { m with ui := { st0 with viewerSha := none, statusMessage := "Showing Fujifilm photos" } }
      else
        match st0.tiles.find? (fun t => t.stem.toUpper == upper) with
        | some tile =>
          let opened := reduce st0 (.openViewer tile.sha256)
          let stripTiles := filmstripWindowTiles opened
          let stripCmds : List BgCommand :=
            if !opened.demoMode && !stripTiles.isEmpty then [BgCommand.hydrateFilmstrip stripTiles] else []
          let mainCmds : List BgCommand :=
            if tile.isVideo then [BgCommand.startVideoStream tile 0 opened.videoMuted false]
            else [BgCommand.renderLightbox tile.sha256 2048 []]
          { m with
            viewerTexKey := none
            viewerHiResSha := none
            lightboxComp := none
            pendingCmds := m.pendingCmds ++ mainCmds ++ stripCmds
            ui := opened }
        | none =>
          { m with
            pendingOpenStem := some upper
            pendingCmds := m.pendingCmds ++ [.refreshAll m.demoForced]
            ui := { st0 with statusMessage := s!"Loading {upper} from library…" } }
    | none =>
      { m with ui := { st0 with viewerSha := none } }
  | .syncBusy b => { m with ui := { st with syncBusy := b } }
  | .videoFrame sha texKey posMs durMs =>
    if st.viewerSha == some sha && st.videoPlaying then
      { m with
        viewerTexKey := some texKey
        compSeq := m.compSeq + 1
        ui := { st with videoPosMs := posMs, videoDurationMs := max st.videoDurationMs durMs } }
    else m
  | .videoStopped sha atEnd =>
    if st.viewerSha == some sha then
      let dur := st.videoDurationMs
      { m with ui := { st with
          videoPlaying := false
          videoPosMs := if atEnd && dur > 0 then dur else st.videoPosMs
          hudVisible := true } }
    else m

private def currentViewportLogical (rt : Runtime.RuntimeState LiveModel) : Int × Int :=
  let sc := rt.wayland.scale120
  let (bw, bh) := rt.wayland.deviceBufferSize
  (max 360 ((bw : Int) * (scaleDen : Int) / max 1 (sc : Int)),
   max 240 ((bh : Int) * (scaleDen : Int) / max 1 (sc : Int)))

private def currentLightboxNatDims (rt : Runtime.RuntimeState LiveModel) (st : FolioState) : Nat × Nat :=
  let curTile := st.viewerSha.bind (findTileBySha st.tiles)
  match rt.app.lightboxComp with
  | some c =>
    if c.mainW > 1 && c.mainH > 1 then (c.mainW, c.mainH)
    else (curTile.map (·.effectiveDims) |>.getD (3, 2))
  | none =>
    match rt.vulkan.images[0]? with
    | some im => if im.width > 1 && im.height > 1 then (im.width, im.height) else (curTile.map (·.effectiveDims) |>.getD (3, 2))
    | none => curTile.map (·.effectiveDims) |>.getD (3, 2)

private def currentLightboxGeom (rt : Runtime.RuntimeState LiveModel) (st : FolioState)
    (zoomOverride : Option Nat := none) : LightboxGeom :=
  let (vw, vh) := currentViewportLogical rt
  let (natW, natH) := currentLightboxNatDims rt st
  computeLightboxGeom vw vh st.inspectorOpen st.cropActive natW natH
    (zoomOverride.getD st.viewerZoomPct) st.viewerPanX st.viewerPanY

private def currentLightboxGeomDev (rt : Runtime.RuntimeState LiveModel) (st : FolioState)
    (zoomBpsOverride : Option Nat := none) : LightboxGeomDev :=
  let (bw, bh) := rt.wayland.deviceBufferSize
  let sc := rt.wayland.scale120
  let (natW, natH) := currentLightboxNatDims rt st
  computeLightboxGeomDev bw bh sc st.cropActive natW natH
    (zoomBpsOverride.getD st.viewerZoomBps) st.viewerPanSubX st.viewerPanSubY

/-- Cursor offset `(anchorSubX, anchorSubY)` from the Lightbox stage center in logical `SubPx` (`1/64` px). -/
private def stageAnchorSub (rt : Runtime.RuntimeState LiveModel) (xSub ySub : Int) : Int × Int :=
  let (bw, bh) := rt.wayland.deviceBufferSize
  let sc : Int := max 1 rt.wayland.scale120
  let stageDevW : Int := max 240 bw
  let stageDevH : Int := max 240 bh
  let centerSubX : Int := (stageDevW * 3840) / sc
  let centerSubY : Int := (stageDevH * 3840) / sc
  (xSub - centerSubX, ySub - centerSubY)

/-- Pure, framerate-independent critically-damped zoom/pan step for animated wheel/keyboard/double-click zoom.
Returns `(nextState, stillAnimating)`. -/
private def stepZoomAnimation (bw bh sc natW natH : Nat) (st : FolioState)
    (targetBps : Nat) (anchorSubX anchorSubY : Int) (dtMs : Nat) : FolioState × Bool :=
  if st.viewerSha.isNone || st.cropActive then
    (st, false)
  else
    let dt : Int := max 1 (min 48 dtMs)
    let curBps := st.viewerZoomBps
    let tgtBps := clampZoomBps targetBps
    let diff : Int := (tgtBps : Int) - (curBps : Int)
    if Int.natAbs diff <= 20 then
      let gTgt := computeLightboxGeomDev bw bh sc st.cropActive natW natH tgtBps 0 0
      let sSnap :=
        if tgtBps <= minZoomBps then reduce st .resetZoom
        else reduce st (.setZoomBpsAt tgtBps anchorSubX anchorSubY gTgt.maxPanSubX gTgt.maxPanSubY)
      (sSnap, false)
    else
      let alphaPermille : Int := min 750 (dt * 24)
      let rawStep : Int := (diff * alphaPermille) / 1000
      let stepDelta : Int :=
        if rawStep != 0 then rawStep
        else if diff > 0 then min diff 20
        else max diff (-20)
      let nextRaw : Int := (curBps : Int) + stepDelta
      let nextBps := clampZoomBps (if nextRaw < 0 then 0 else nextRaw.toNat)
      let gNext := computeLightboxGeomDev bw bh sc st.cropActive natW natH nextBps 0 0
      if tgtBps <= minZoomBps then
        let remSpan : Int := Int.ofNat (nextBps - minZoomBps)
        let prevSpan : Int := max 1 (Int.ofNat (curBps - minZoomBps))
        let pSubX : Int := (st.viewerPanSubX * remSpan) / prevSpan
        let pSubY : Int := (st.viewerPanSubY * remSpan) / prevSpan
        let s1 := { st with
          viewerZoomBps := nextBps
          viewerZoomPct := clampZoomPct ((nextBps + 50) / 100) }
        let s2 := reduce s1 (.setPanSub pSubX pSubY gNext.maxPanSubX gNext.maxPanSubY)
        (s2, nextBps > minZoomBps)
      else
        let s1 := reduce st (.setZoomBpsAt nextBps anchorSubX anchorSubY gNext.maxPanSubX gNext.maxPanSubY)
        (s1, nextBps != tgtBps)

private def releaseAllDrags (m : LiveModel) : LiveModel :=
  { m with
    panDragging := false
    pinchActive := false
    threeFingerSwipeX := 0
    threeFingerSwiped := false
    cropDrag := .none
    videoScrubDragging := false
    pressDownOnStage := false
    didDrag := false
    scrollOwner := 0
    ui := { m.ui with
      shellLayout := { m.ui.shellLayout with resizingDivider := false }
      gridScroll := m.ui.gridScroll.onScrollStop false m.ui.nowMs
      sidebarScroll := m.ui.sidebarScroll.onScrollStop false m.ui.nowMs } }

private def paletteFocusChange (before after : LiveModel) (_ : Event) : Option Nat :=
  if before.ui.kitPalette.isOpen == after.ui.kitPalette.isOpen then none
  else if after.ui.kitPalette.isOpen then some Ui.widSearchInput
  else none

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

private def scheduleSharpen (mm : LiveModel) : LiveModel :=
  match mm.ui.viewerSha with
  | some sha =>
    let isVid := (findTileBySha mm.ui.tiles sha).map (·.isVideo) |>.getD false
    if !isVid && mm.ui.viewerZoomBps >= 15000 && mm.viewerHiResSha != some sha && !mm.ui.demoMode then
      { mm with sharpenPending := true, zoomSeq := mm.zoomSeq + 1 }
    else mm
  | none => mm

private def handleEvent (rt : Runtime.RuntimeState LiveModel) (m : LiveModel) (ev : Event) :
    LiveModel × Damage :=
  let vp := rt.viewportDeviceRect
  let st := m.ui
  let (vw, vh) := currentViewportLogical rt
  let bump (mm : LiveModel) : LiveModel := { mm with activitySeq := mm.activitySeq + 1 }
  let onlyUi (nextUi : FolioState) (d : Damage := some vp) : LiveModel × Damage :=
    let genBump := if nextUi.tiles.length != st.tiles.length then 1 else 0
    (bump { m with ui := nextUi, tilesGen := m.tilesGen + genBump }, d)
  let withCmds (nextUi : FolioState) (cs : List BgCommand) : LiveModel × Damage :=
    (bump { m with ui := nextUi, tilesGen := m.tilesGen + 1, pendingCmds := m.pendingCmds ++ cs }, some vp)
  let withCmd (nextUi : FolioState) (c : BgCommand) : LiveModel × Damage :=
    withCmds nextUi [c]

  let startAnimatedZoom (s : FolioState) (targetBps : Nat) (anchorSubX anchorSubY : Int) : LiveModel × Damage :=
    let clamped := clampZoomBps targetBps
    if clamped == s.viewerZoomBps && (clamped > minZoomBps || (s.viewerPanSubX == 0 && s.viewerPanSubY == 0)) then
      (m, none)
    else
      (bump { m with
        ui := { s with hudVisible := true }
        zoomAnimActive := true
        zoomAnimTargetBps := clamped
        zoomAnimAnchorSubX := anchorSubX
        zoomAnimAnchorSubY := anchorSubY
        zoomAnimLastNs := 0
        swipeAccumX := 0 }, some vp)

  let openSha (s : FolioState) (sha : String) : LiveModel × Damage :=
    let s1 := reduce s (.openViewer sha)
    let prefetch := viewerNeighborShas s1
    let stripTiles := filmstripWindowTiles s1
    let stripCmds : List BgCommand :=
      if !s1.demoMode && !stripTiles.isEmpty then [.hydrateFilmstrip stripTiles] else []
    (bump { m with
      ui := s1
      viewerTexKey := none
      viewerHiResSha := none
      lightboxComp := none
      videoScrubDragging := false
      pinchActive := false
      zoomAnimActive := false
      sharpenPending := false
      pendingCmds := m.pendingCmds ++ [.stopVideoStream, .renderLightbox sha 2048 prefetch] ++ stripCmds }, some vp)

  let stepLightbox (s : FolioState) (delta : Int) : LiveModel × Damage :=
    let s1 := reduce s (.stepViewer delta)
    match s1.viewerSha with
    | some nextSha =>
      let stripTiles := filmstripWindowTiles s1
      let stripCmds : List BgCommand :=
        if !s1.demoMode && !stripTiles.isEmpty then [.hydrateFilmstrip stripTiles] else []
      (bump { m with
        ui := s1
        viewerTexKey := none
        viewerHiResSha := none
        lightboxComp := none
        videoScrubDragging := false
        pinchActive := false
        zoomAnimActive := false
        sharpenPending := false
        pendingCmds := m.pendingCmds ++ [.stopVideoStream, .renderLightbox nextSha 2048 (viewerNeighborShas s1)] ++ stripCmds }, some vp)
    | none => withCmd s1 .stopVideoStream

  let toggleVideoPlayCmd (s : FolioState) : LiveModel × Damage :=
    match s.viewerSha.bind (findTileBySha s.tiles) with
    | some tile =>
      if !tile.isVideo then (m, none)
      else
        let s1 := reduce s .toggleVideoPlay
        if s1.videoPlaying then
          withCmd s1 (.startVideoStream tile s1.videoPosMs s1.videoMuted s1.demoMode)
        else
          withCmd s1 .stopVideoStream
    | none => (m, none)

  let seekVideoCmd (s : FolioState) (nextPosMs : Nat) (restartIfPlaying : Bool := true) : LiveModel × Damage :=
    match s.viewerSha.bind (findTileBySha s.tiles) with
    | some tile =>
      if !tile.isVideo then (m, none)
      else
        let s1 := reduce s (.seekVideoTo nextPosMs)
        if s1.videoPlaying && restartIfPlaying then
          withCmd s1 (.startVideoStream tile s1.videoPosMs s1.videoMuted s1.demoMode)
        else
          onlyUi s1
    | none => (m, none)

  let scrubPosAtX (s : FolioState) (lx : Int) : Nat :=
    let g := currentLightboxGeom rt s
    let visCount := (visibleTiles s).length
    let hasStrip := visCount > 1 && g.stageW >= 420 && vh >= 480
    let tr := Ui.videoScrubTrackLogical g.stageW vh hasStrip
    let curTile := s.viewerSha.bind (findTileBySha s.tiles)
    let dur := max 1000 (max s.videoDurationMs (curTile.map (·.durationMs) |>.getD 0))
    let rel := clampInt 0 tr.w (lx - tr.x)
    ((rel * (dur : Int)) / max 1 tr.w).toNat

  let doToggleFav (s : FolioState) (sha : String) : LiveModel × Damage :=
    let s1 := reduce s (.toggleFavorite sha)
    withCmd s1 (.toggleFavorite sha)

  let doBatchFav (s : FolioState) (shas : List String) : LiveModel × Damage :=
    if shas.isEmpty then (m, none)
    else
      let allFav := shas.all fun sha => (findTileBySha s.tiles sha).map (·.favorite) |>.getD false
      let s1 := reduce s (.batchSetFavorite shas (!allFav))
      withCmd s1 (.batchSetFavorite shas (!allFav))

  let doRotate (s : FolioState) (sha : String) (cw : Bool) : LiveModel × Damage :=
    let s1 := reduce s (if cw then .rotateCw sha else .rotateCcw sha)
    let tile := findTileBySha s1.tiles sha
    let rot := tile.map (·.rotateCw) |>.getD 0
    let crop := tile.bind (·.crop)
    withCmd s1 (.setEdit sha rot crop)

  let executePaletteItem (s0 : FolioState) (it : PaletteItem) : LiveModel × Damage :=
    let s := { s0 with paletteOpen := false, kitPalette := s0.kitPalette.close }
    if it.id == "nav:all" then onlyUi (reduce s (.setNavSection .allPhotos))
    else if it.id == "nav:fav" then onlyUi (reduce s (.setNavSection .favorites))
    else if it.id == "nav:videos" then onlyUi (reduce s (.setNavSection .videos))
    else if it.id == "nav:edits" then onlyUi (reduce s (.setNavSection .recentEdits))
    else if it.id == "nav:sync" then onlyUi (reduce s (.setNavSection .sync))
    else if it.id == "cmd:focus" then onlyUi (reduce s .toggleSidebar)
    else if it.id == "cmd:theme" then onlyUi (reduce s .toggleTheme)
    else if it.id == "cmd:selectAll" then onlyUi (reduce s .selectAllVisible)
    else if it.id == "src:fuji" then onlyUi (reduce s (.setSourceFilter .fuji))
    else if it.id == "src:canon" then onlyUi (reduce s (.setSourceFilter .canon))
    else if it.id == "src:phone" then onlyUi (reduce s (.setSourceFilter .phone))
    else if it.id == "src:local" then onlyUi (reduce s (.setSourceFilter .screenshot))
    else if it.id == "cmd:clear" then
      onlyUi { s with sourceFilter := .all, activeTag := "", activeRecipe := "", searchQuery := "", selection := {}, navSection := .allPhotos }
    else if it.id == "cmd:sync" then withCmd s .syncNow
    else if it.id.startsWith "open:" then openSha s (it.id.drop 5).toString
    else onlyUi s

  let executeContextAction (s0 : FolioState) (it : MenuItem) : LiveModel × Damage :=
    let s := { s0 with kitContextMenu := none, contextMenu := none }
    let targets :=
      if !s.selection.selected.isEmpty then s.selection.selected
      else match s.viewerSha with | some v => [v] | none => []
    let primSha? := s.selection.primary.orElse (fun _ => targets.head?)
    if it.id == "ctx:open" then
      match primSha? with
      | some sha =>
        let (mOpen, dOpen) := openSha s sha
        if (findTileBySha s.tiles sha).map (·.isVideo) |>.getD false then
          match findTileBySha mOpen.ui.tiles sha with
          | some tile =>
            let sPlay := reduce mOpen.ui (.setVideoPlaying true)
            ({ mOpen with ui := sPlay, pendingCmds := mOpen.pendingCmds ++ [.startVideoStream tile 0 sPlay.videoMuted sPlay.demoMode] }, dOpen)
          | none => (mOpen, dOpen)
        else (mOpen, dOpen)
      | none => onlyUi s
    else if it.id == "ctx:extplayer" then
      match primSha?.bind (findTileBySha s.tiles) with
      | some tile => withCmd { s with statusMessage := s!"Opening {tile.stem} in video player…" } (.openVideoPlayer tile)
      | none => onlyUi s
    else if it.id == "ctx:folder" then
      match primSha?.bind (findTileBySha s.tiles) with
      | some tile => withCmd { s with statusMessage := s!"Opening {tile.stem} in folder…" } (.openInFolder tile)
      | none => onlyUi s
    else if it.id == "ctx:fav" then
      if targets.length == 1 then
        match targets.head? with | some sha => doToggleFav s sha | none => onlyUi s
      else doBatchFav s targets
    else if it.id.startsWith "tag:" then
      let tg := (it.id.drop 4).toString
      let s1 := reduce s (.batchAddTagLocal targets tg)
      withCmd s1 (.batchAddTag targets tg)
    else if it.id == "ctx:rotate" then
      let s1 := targets.foldl (fun acc sha => reduce acc (.rotateCw sha)) s
      let cmds := targets.filterMap fun sha =>
        (findTileBySha s1.tiles sha).map fun t => BgCommand.setEdit sha t.rotateCw t.crop
      withCmds s1 cmds
    else if it.id == "ctx:share" then
      let tiles := targets.filterMap (findTileBySha s.tiles)
      if tiles.isEmpty then onlyUi s
      else withCmd { s with statusMessage := s!"Preparing {tiles.length} item(s) to share…" } (.shareMedia tiles)
    else if it.id == "ctx:export" then
      let tiles := targets.filterMap (findTileBySha s.tiles)
      if tiles.length == 1 then
        match tiles.head? with | some t => withCmd s (.saveAs t) | none => onlyUi s
      else withCmd { s with statusMessage := s!"Exporting {tiles.length} photos…" } (.batchExport tiles)
    else if it.id == "ctx:copy" then
      match primSha? with | some sha => withCmd s (.copyClipboard sha) | none => onlyUi s
    else if it.id == "ctx:path" then
      match primSha?.bind (findTileBySha s.tiles) with
      | some tile =>
        let p := if !tile.localPath.isEmpty then tile.localPath else if !tile.b2OriginalKey.isEmpty then tile.b2OriginalKey else tile.stem
        withCmd s (.copyText p)
      | none => onlyUi s
    else if it.id == "ctx:trash" then
      let s1 := reduce s (.batchTrashLocal targets)
      withCmd { s1 with statusMessage := s!"Moved {targets.length} photo(s) to Trash (30d)" } (.batchTrash targets)
    else
      onlyUi s

  match ev with
  | .text txt =>
    if st.kitContextMenu.isSome || st.tagPromptOpen then (m, none)
    else if st.kitPalette.isOpen then
      let kp := st.kitPalette.insertText txt
      onlyUi { st with kitPalette := kp, paletteQuery := kp.query }
    else (m, none)

  | .preedit pre cb ce =>
    if st.kitContextMenu.isSome || st.tagPromptOpen then (m, none)
    else if st.kitPalette.isOpen then
      onlyUi { st with kitPalette := st.kitPalette.setPreeditWithCaret pre cb ce }
    else (m, none)

  | .imeBatch delBefore delAfter commit pre cb ce =>
    if st.kitContextMenu.isSome || st.tagPromptOpen then (m, none)
    else if st.kitPalette.isOpen then
      let kp := st.kitPalette.applyImeBatchWithCaret delBefore delAfter commit pre cb ce
      onlyUi { st with kitPalette := kp, paletteQuery := kp.query }
    else (m, none)

  | .activate eid =>
    if st.kitContextMenu.isSome then
      (m, none)
    else if st.tagPromptOpen && eid != Ui.idTagBackdrop &&
        !(eid >= Ui.idQuickTagBase && eid < Ui.idQuickTagBase + 50) then
      (m, none)
    else if st.kitPalette.isOpen then
      if eid >= paletteRowHitBase && eid < paletteRowHitBase + 100 then
        let idx := eid - paletteRowHitBase
        let filtered := st.kitPalette.filterItems (Ui.buildPaletteCatalog st)
        match filtered[idx]? with
        | some it => executePaletteItem st it
        | none => onlyUi { st with paletteOpen := false, kitPalette := st.kitPalette.close }
      else if eid == paletteCardHitId then
        (m, none)
      else
        onlyUi { st with paletteOpen := false, kitPalette := st.kitPalette.close }
    else if eid == topbarToggleHitId || eid == Ui.idBtnFocus then
      onlyUi (reduce st .toggleSidebar)
    else if eid == topbarSearchHitId || eid == Ui.idBtnPalette then
      onlyUi (reduce st .togglePalette)
    else if eid == Ui.idNavAll then
      onlyUi (reduce st (.setNavSection .allPhotos))
    else if eid == Ui.idNavFavorites then
      onlyUi (reduce st (.setNavSection .favorites))
    else if eid == Ui.idNavVideos then
      onlyUi (reduce st (.setNavSection .videos))
    else if eid == Ui.idNavRecentEdits then
      onlyUi (reduce st (.setNavSection .recentEdits))
    else if eid == Ui.idNavSync || eid == Ui.idBtnSyncPill then
      onlyUi (reduce st (.setNavSection .sync))
    else if eid == Ui.idSrcAll then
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
    else if eid == Ui.idBatchFav then
      doBatchFav st st.selection.selected
    else if eid == Ui.idBatchTag then
      let s1 := reduce st (.batchAddTagLocal st.selection.selected "kyoto")
      withCmd s1 (.batchAddTag st.selection.selected "kyoto")
    else if eid == Ui.idBatchShare then
      let tiles := st.selection.selected.filterMap (findTileBySha st.tiles)
      if tiles.isEmpty then (m, none)
      else withCmd { st with statusMessage := s!"Preparing {tiles.length} selected item(s) to share…" } (.shareMedia tiles)
    else if eid == Ui.idBatchExport then
      let tiles := st.selection.selected.filterMap (findTileBySha st.tiles)
      withCmd { st with statusMessage := s!"Exporting {tiles.length} selected photos…" } (.batchExport tiles)
    else if eid == Ui.idBatchTrash then
      let targets := st.selection.selected
      let s1 := reduce st (.batchTrashLocal targets)
      withCmd { s1 with statusMessage := s!"Moved {targets.length} photos to Trash (30d)" } (.batchTrash targets)
    else if eid == Ui.idBatchClear then
      onlyUi (reduce st .clearSelection)
    else if eid == Ui.idBtnTheme then
      onlyUi (reduce st .toggleTheme)
    else if eid == Ui.idBtnSync || eid == Ui.idBtnSyncNowBig then
      withCmd { st with statusMessage := "Syncing with hub & Backblaze B2…" } .syncNow
    else if eid == Ui.idBtnWarmThumbs then
      withCmd { st with statusMessage := "Warming thumbnail cache…" } .warmThumbs
    else if eid == Ui.idBtnClearCache then
      withCmd { st with statusMessage := "Clearing volatile image cache…" } .clearCache
    else if eid == Ui.idBtnOpenFujiBridge || eid == Ui.idViewerOpenFujiBridge then
      withCmd { st with statusMessage := "Opening Fuji Bridge…" } .openFujiBridge
    else if eid == Ui.idBtnClearFilter then
      onlyUi { st with activeTag := "", activeRecipe := "", navSection := .allPhotos }
    else if eid == Ui.idViewerClose then
      let sClose := { st with viewerSha := none, viewerTexId := none, viewerZoomPct := minZoomPct,
                              viewerZoomBps := minZoomBps, viewerPanX := 0, viewerPanY := 0,
                              viewerPanSubX := 0, viewerPanSubY := 0, hudVisible := true,
                              inspectorOpen := false, cropActive := false, videoPlaying := false, videoPosMs := 0 }
      (bump { m with ui := sClose, lightboxComp := none, zoomAnimActive := false, pinchActive := false,
                     pendingCmds := m.pendingCmds ++ [.stopVideoStream] }, some vp)
    else if eid == Ui.idVideoPlayPause || eid == Ui.idVideoCenterPlay then
      toggleVideoPlayCmd st
    else if eid == Ui.idVideoMute then
      let s1 := reduce st .toggleVideoMute
      match s1.viewerSha.bind (findTileBySha s1.tiles) with
      | some tile =>
        if s1.videoPlaying && !s1.demoMode then
          withCmd s1 (.startVideoStream tile s1.videoPosMs s1.videoMuted s1.demoMode)
        else onlyUi s1
      | none => onlyUi s1
    else if eid == Ui.idVideoExternal then
      match st.viewerSha.bind (findTileBySha st.tiles) with
      | some tile => withCmd { st with statusMessage := s!"Opening {tile.stem} in video player…" } (.openVideoPlayer tile)
      | none => (m, none)
    else if eid == Ui.idVideoScrubBar then
      (bump m, none)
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
    else if eid == Ui.idViewerShare then
      match st.viewerSha.bind (findTileBySha st.tiles) with
      | some tile => withCmd { st with statusMessage := s!"Preparing {tile.stem} to share…" } (.shareMedia [tile])
      | none => (m, none)
    else if eid == Ui.idViewerTag then
      onlyUi (reduce st .toggleTagPrompt)
    else if eid == Ui.idViewerInspector then
      onlyUi (reduce st .toggleInspector)
    else if eid == Ui.idViewerZoomIn then
      let baseBps := if m.zoomAnimActive then m.zoomAnimTargetBps else st.viewerZoomBps
      startAnimatedZoom st (baseBps + 10000) 0 0
    else if eid == Ui.idViewerZoomOut then
      let baseBps := if m.zoomAnimActive then m.zoomAnimTargetBps else st.viewerZoomBps
      startAnimatedZoom st (if baseBps > 5000 then baseBps - 5000 else minZoomBps) 0 0
    else if eid == Ui.idViewerZoomReset then
      startAnimatedZoom st minZoomBps 0 0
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
      | some sha => withCmd (reduce st (.resetEdits sha)) (.setEdit sha 0 none)
      | none => (m, none)
    else if eid == Ui.idCropSave then
      match st.viewerSha with
      | some sha =>
        let s1 := reduce st (.saveCrop sha)
        let tile := findTileBySha s1.tiles sha
        withCmd s1 (.setEdit sha (tile.map (·.rotateCw) |>.getD 0) (tile.bind (·.crop)))
      | none => (m, none)
    else if eid == Ui.idTagBackdrop then
      onlyUi (reduce st .escape)
    else if eid >= Ui.idRecipeBase && eid < Ui.idRecipeBase + 50 then
      match st.recipes[eid - Ui.idRecipeBase]? with
      | some rc => onlyUi (reduce st (.setRecipeFilter rc.film))
      | none => (m, none)
    else if eid >= Ui.idTagBase && eid < Ui.idTagBase + 50 then
      match st.tags[eid - Ui.idTagBase]? with
      | some tc => onlyUi (reduce st (.setTagFilter tc.tag))
      | none => (m, none)
    else if eid >= Ui.idQuickTagBase && eid < Ui.idQuickTagBase + 50 then
      match st.viewerSha, Ui.quickTagChoices[eid - Ui.idQuickTagBase]? with
      | some sha, some tg => withCmd (reduce st (.addTagLocal sha tg)) (.addTag sha tg)
      | _, _ => onlyUi (reduce st .escape)
    else if eid >= Ui.idFilmstripBase && eid < Ui.idFilmstripBase + 50 then
      match m.filmstripHitShas[eid - Ui.idFilmstripBase]? with
      | some targetSha =>
        if (visibleTiles st).any (·.sha256 == targetSha) then openSha st targetSha
        else (m, none)
      | none => (m, none)
    else if eid >= Ui.idTileBase then
      if st.viewerSha.isSome || st.kitContextMenu.isSome || st.gridScroll.brakeCaptured then (m, none)
      else
        let idx := eid - Ui.idTileBase
        let vis := visibleTiles st
        let shaOpt :=
          if !m.gridHitShas.isEmpty then m.gridHitShas[idx]?
          else (vis[idx]?).map (·.sha256)
        match shaOpt.filter (fun sha => vis.any (·.sha256 == sha)) with
        | some sha =>
          let shiftHeld := (m.modsHeld &&& 0x01) != 0
          let cmdOrCtrlHeld := (m.modsHeld &&& 0x0A) != 0
          if shiftHeld || cmdOrCtrlHeld then
            onlyUi (reduce st (.selectClick sha shiftHeld cmdOrCtrlHeld))
          else if st.selection.count > 1 then
            let isDbl := m.lastTileClickSha == sha && (m.lastEventMs - m.lastTileClickMs) <= 360
            if isDbl then
              openSha (reduce st (.selectClick sha false false)) sha
            else
              (bump { m with
                ui := reduce st (.selectClick sha false false)
                lastTileClickSha := sha
                lastTileClickMs := m.lastEventMs }, some vp)
          else
            openSha (reduce st (.selectClick sha false false)) sha
        | none => (m, none)
    else
      (m, none)

  | .time ms =>
    ({ m with lastEventMs := ms, ui := { st with nowMs := ms.toNat } }, none)

  | .pinchBegin _ _ _ =>
    if st.kitPalette.isOpen || st.tagPromptOpen || st.kitContextMenu.isSome then
      (m, none)
    else if st.viewerSha.isSome && !st.cropActive then
      (bump { m with
        pinchActive := true
        pinchStartZoomBps := st.viewerZoomBps
        zoomAnimActive := false
        panDragging := false
        pressDownOnStage := false
        swipeAccumX := 0 }, none)
    else if st.viewerSha.isNone && st.navSection != .sync then
      ({ m with
        pinchActive := true
        pinchStartRowHeight := st.rowHeightPx }, none)
    else
      (m, none)

  | .pinchUpdate x y dx dy scaleFixed256 _ =>
    if st.kitPalette.isOpen || st.tagPromptOpen || st.kitContextMenu.isSome then
      (m, none)
    else if st.viewerSha.isSome && !st.cropActive then
      let baseBps := if m.pinchActive then m.pinchStartZoomBps else st.viewerZoomBps
      let scaleNat : Nat := if scaleFixed256 <= 16 then 16 else scaleFixed256.toNat
      let targetBps := clampZoomBps ((baseBps * scaleNat + 128) / 256)
      let (anchorSubX, anchorSubY) := stageAnchorSub rt x y
      let gDev := currentLightboxGeomDev rt st (some targetBps)
      let sZoom := reduce { st with hudVisible := true }
        (.setZoomBpsAt targetBps anchorSubX anchorSubY gDev.maxPanSubX gDev.maxPanSubY)
      let sPan :=
        if targetBps > minZoomBps && (dx != 0 || dy != 0) then
          reduce sZoom (.panBySub dx dy gDev.maxPanSubX gDev.maxPanSubY)
        else sZoom
      if sPan.viewerZoomBps == st.viewerZoomBps &&
         sPan.viewerPanSubX == st.viewerPanSubX &&
         sPan.viewerPanSubY == st.viewerPanSubY then
        (m, none)
      else
        (scheduleSharpen (bump { m with
          ui := sPan
          pinchActive := true
          pinchStartZoomBps := baseBps
          zoomAnimActive := false
          swipeAccumX := 0 }), some vp)
    else if st.viewerSha.isNone && st.navSection != .sync then
      let baseH := if m.pinchActive then m.pinchStartRowHeight else st.rowHeightPx
      let scaleNat : Nat := if scaleFixed256 <= 32 then 32 else scaleFixed256.toNat
      let nextH := clampRowHeight ((baseH * scaleNat + 128) / 256)
      if nextH == st.rowHeightPx then
        ({ m with pinchActive := true, pinchStartRowHeight := baseH }, none)
      else
        (bump { m with
          ui := reduce st (.setRowHeight nextH)
          pinchActive := true
          pinchStartRowHeight := baseH }, some vp)
    else
      (m, none)

  | .pinchEnd _ =>
    if !m.pinchActive then (m, none)
    else if st.viewerSha.isSome && st.viewerZoomBps > minZoomBps && st.viewerZoomBps < 10300 then
      let (mSnap, dSnap) := startAnimatedZoom st minZoomBps 0 0
      ({ mSnap with pinchActive := false }, dSnap)
    else
      (scheduleSharpen { m with pinchActive := false }, none)

  | .swipeBegin _ _ fingers =>
    if fingers >= 3 && st.viewerSha.isSome && !st.cropActive && !st.kitPalette.isOpen && !st.tagPromptOpen then
      ({ m with threeFingerSwipeX := 0, threeFingerSwiped := false }, none)
    else
      (m, none)

  | .swipeUpdate _ _ dx dy =>
    if st.viewerSha.isSome && !st.cropActive && !st.kitPalette.isOpen && !st.tagPromptOpen && !m.threeFingerSwiped then
      if Int.natAbs dx > Int.natAbs dy then
        let acc := m.threeFingerSwipeX + dx
        if Int.natAbs acc >= 36 * 64 then
          let dir : Int := if acc < 0 then 1 else -1
          let (mNext, dNext) := stepLightbox st dir
          ({ mNext with threeFingerSwipeX := 0, threeFingerSwiped := true }, dNext)
        else
          ({ m with threeFingerSwipeX := acc }, none)
      else (m, none)
    else (m, none)

  | .swipeEnd _ =>
    ({ m with threeFingerSwipeX := 0, threeFingerSwiped := false }, none)

  | .scroll x y dx dy =>
    let lx : Int := x / (subPerPx : Int)
    let isFinger := rt.wayland.axisSource == 1 || rt.wayland.axisSource == 2
    let ctrlHeld := (m.modsHeld &&& 0x0A) != 0
    match (projectFolioShell m.shellCtrl st).routeWheel with
    | .swallowed | .divider => (m, none)
    | .overlay =>
      if st.kitPalette.isOpen then
        let filtered := st.kitPalette.filterItems (Ui.buildPaletteCatalog st)
        let kp' := st.kitPalette.onScroll filtered.size dy
        if kp' == st.kitPalette then (m, none)
        else onlyUi { st with kitPalette := kp' }
          (if kp'.selectedIdx == st.kitPalette.selectedIdx then none else some vp)
      else if st.viewerSha.isSome then
      if !st.cropActive && (ctrlHeld || (!isFinger && dx == 0 && dy != 0)) then
        let (anchorSubX, anchorSubY) := stageAnchorSub rt x y
        if isFinger then
          -- Touchpad `Ctrl + 2-finger scroll`: 1:1 continuous multiplicative zoom proportional to `dy`
          let clampedDy := clampInt (-8192) 8192 dy
          let factorNum : Nat := (16384 - clampedDy).toNat
          let targetBps := clampZoomBps ((st.viewerZoomBps * factorNum + 8192) / 16384)
          if targetBps == st.viewerZoomBps then (m, none)
          else
            let gDev := currentLightboxGeomDev rt st (some targetBps)
            let s1 := reduce { st with hudVisible := true }
              (.setZoomBpsAt targetBps anchorSubX anchorSubY gDev.maxPanSubX gDev.maxPanSubY)
            (scheduleSharpen (bump { m with ui := s1, zoomAnimActive := false, swipeAccumX := 0 }), some vp)
        else
          -- Discrete mouse wheel notch: compound target and glide smoothly on GPU via `stepZoomAnimation`
          let baseBps := if m.zoomAnimActive then m.zoomAnimTargetBps else st.viewerZoomBps
          let clampedDy := clampInt (-4096) 4096 dy
          let stepFactor : Nat :=
            if Int.natAbs clampedDy >= 384 then
              if dy < 0 then 1240 else 806
            else
              (1000 - (clampedDy * 240) / 384).toNat
          let targetBps := clampZoomBps ((baseBps * max 400 stepFactor + 500) / 1000)
          startAnimatedZoom st targetBps anchorSubX anchorSubY
      else if st.viewerZoomBps > minZoomBps && !st.cropActive then
        let gDev := currentLightboxGeomDev rt st
        let panDxSub : Int := -(dx * 3) / 2
        let panDySub : Int := -(dy * 3) / 2
        let s1 := reduce st (.panBySub panDxSub panDySub gDev.maxPanSubX gDev.maxPanSubY)
        if s1.viewerPanSubX == st.viewerPanSubX && s1.viewerPanSubY == st.viewerPanSubY then
          (m, none)
        else
          (bump { m with ui := s1, zoomAnimActive := false, swipeAccumX := 0 }, some vp)
      else if !st.cropActive && Int.natAbs dx > Int.natAbs dy && dx != 0 then
        let nextAcc := m.swipeAccumX + dx
        if Int.natAbs nextAcc >= 2200 then
          let dir : Int := if nextAcc > 0 then 1 else -1
          let (m1, d) := stepLightbox st dir
          ({ m1 with swipeAccumX := 0, lastSwipeMs := m.lastEventMs }, d)
        else ({ m with swipeAccumX := nextAcc }, none)
      else (m, none)
      else (m, none)
    | .content =>
      let (m, nowMs) := folioNow m st m.lastEventMs.toNat
      let st := { st with nowMs := nowMs }
      let sbW : Int := if st.sidebarHidden then 0 else st.shellLayout.effectiveSidebarWidthPx
      if lx < sbW then
        let sbLimitSub :=
          (rt.scrollRegions.find? (·.id == sidebarScrollId)).map (·.limitY) |>.getD m.sidebarLimitSub
        let sp0 := st.sidebarScroll.withLimitSub sbLimitSub
        let sp1 := sp0.applyScrollDelta dy nowMs isFinger
        let moved := sp1.offsetSub != st.sidebarScroll.offsetSub
        let sbBar := st.sidebarScrollbar.onScrollMoved moved nowMs
        let gStop := st.gridScroll.onScrollStop false nowMs
        let nextSt := { st with
          sidebarScroll := sp1
          sidebarScrollbar := sbBar
          gridScroll := gStop
          nowMs := nowMs }
        if moved || sbBar != st.sidebarScrollbar || gStop.coasting != st.gridScroll.coasting then
          (bump { m with ui := nextSt, scrollOwner := 2, sidebarLimitSub := sbLimitSub }, some vp)
        else ({ m with ui := nextSt, scrollOwner := 2, sidebarLimitSub := sbLimitSub }, none)
      else if ctrlHeld && st.navSection != .sync then
        let clampedDy := clampInt (-6144) 6144 dy
        let factorNum : Nat := if isFinger then (16384 - clampedDy).toNat else if dy < 0 then 18400 else 14600
        let nextH := clampRowHeight ((st.rowHeightPx * factorNum + 8192) / 16384)
        if nextH == st.rowHeightPx then (m, none)
        else onlyUi (reduce st (.setRowHeight nextH))
      else
        let limit := (rt.scrollRegions.find? (·.id == Ui.idGridScroll)).map (·.limitY) |>.getD m.gridLimitSub
        let sp0 := st.gridScroll.withLimitSub limit
        let sp1 := sp0.applyScrollDelta dy nowMs isFinger
        let nextOff := min limit sp1.offsetSub
        let moved := nextOff != st.scrollYSub
        let gBar := st.gridScrollbar.onScrollMoved moved nowMs
        let sbStop := st.sidebarScroll.onScrollStop false nowMs
        let dirY : Int := if dy > 0 then 1 else if dy < 0 then -1 else m.scrollDirY
        let nextSt := { st with
          scrollYSub := nextOff
          gridScroll := sp1
          gridScrollbar := gBar
          sidebarScroll := sbStop
          nowMs := nowMs }
        if moved || gBar != st.gridScrollbar || sbStop.coasting != st.sidebarScroll.coasting then
          (bump { m with ui := nextSt, scrollOwner := 1, scrollDirY := dirY, gridLimitSub := limit }, some vp)
        else ({ m with ui := nextSt, scrollOwner := 1, scrollDirY := dirY, gridLimitSub := limit }, none)

  | .scrollStop isFinger =>
    let (m, nowMs) := folioNow m st m.lastEventMs.toNat
    let st := { st with nowMs := nowMs }
    let modalOpen := st.tagPromptOpen || st.kitContextMenu.isSome || st.kitPalette.isOpen || st.viewerSha.isSome
    let launchGrid := isFinger && !modalOpen && m.scrollOwner == 1
    let launchSidebar := isFinger && !modalOpen && m.scrollOwner == 2
    let gNext := st.gridScroll.onScrollStop launchGrid nowMs
    let sNext := st.sidebarScroll.onScrollStop launchSidebar nowMs
    let nextSt := { st with gridScroll := gNext, sidebarScroll := sNext, nowMs := nowMs }
    let dmg := if gNext.coasting || sNext.coasting then some vp else none
    ({ m with ui := nextSt, scrollOwner := 0 }, dmg)

  | .scrollTo regId off =>
    let (m, nowMs) := folioNow m st m.lastEventMs.toNat
    let st := { st with nowMs := nowMs }
    if regId == sidebarScrollId then
      let lim := (rt.scrollRegions.find? (·.id == sidebarScrollId)).map (·.limitY) |>.getD m.sidebarLimitSub
      let sp' := st.sidebarScroll.setOffsetSub lim off
      let sbBar := (st.sidebarScrollbar.onScrollMoved true nowMs)
      ({ m with ui := { st with sidebarScroll := sp', sidebarScrollbar := sbBar, nowMs := nowMs } }, some vp)
    else
      let lim := (rt.scrollRegions.find? (·.id == Ui.idGridScroll)).map (·.limitY) |>.getD m.gridLimitSub
      let sp' := st.gridScroll.setOffsetSub lim off
      let clamped := min lim sp'.offsetSub
      let gBar := st.gridScrollbar.onScrollMoved true nowMs
      ({ m with ui := { st with scrollYSub := clamped, gridScroll := sp', gridScrollbar := gBar, nowMs := nowMs } }, some vp)

  | .pointerButton x y btn down =>
    let lx : Int := x / (subPerPx : Int)
    let ly : Int := y / (subPerPx : Int)
    let shell0 := projectFolioShell m.shellCtrl st
    let menuInside : Bool :=
      match st.kitContextMenu with
      | none => false
      | some cm =>
        (ContextMenu.primaryRect cm vw vh).contains lx ly
          || (ContextMenu.secondaryRect cm vw vh).any (·.contains lx ly)
          || (ContextMenu.tertiaryRect cm vw vh).any (·.contains lx ly)
    let hitsAt := rt.hitRegions.filter (fun (_, r) => r.contains x y)
    let paletteInside := hitsAt.any (fun (id, _) => id == paletteCardHitId || id >= paletteRowHitBase)
    let insideTop :=
      if shell0.paletteOpen then paletteInside
      else if shell0.contextMenuOpen then menuInside
      else false
    let commitShell (shell : ShellControllerState) (pair : LiveModel × Damage) : LiveModel × Damage :=
      let (m2, d) := pair
      ({ m2 with shellCtrl := shell }, d)
    -- Shell router for the top overlay. Lightbox presses stay on the legacy chain below.
    if btn == 0x110 && !down && shell0.swallowNextPointerUp then
      let (shell1, _) := shell0.routePointerUp
      ({ m with shellCtrl := shell1 }, none)
    else if btn == 0x110 && down && (shell0.paletteOpen || shell0.contextMenuOpen) then
      let (shell1, tgt) := shell0.routePointerDown insideTop false
      match tgt with
      | .swallowed =>
        let st1 := { st with
          kitContextMenu := if shell1.contextMenuOpen then st.kitContextMenu else none
          contextMenu := if shell1.contextMenuOpen then st.contextMenu else none
          paletteOpen := if shell1.paletteOpen then st.paletteOpen else false
          kitPalette := if shell1.paletteOpen then st.kitPalette else st.kitPalette.close }
        commitShell shell1 (onlyUi st1)
      | .overlay =>
        if shell0.paletteOpen then
          commitShell shell1 (m, none)
        else if let some cm := st.kitContextMenu then
          let (nextMenu?, activated?) := ContextMenu.onPointerClick cm vw vh lx ly
          match activated? with
          | some it =>
            let (m2, d) := executeContextAction { st with kitContextMenu := nextMenu? } it
            commitShell { shell1 with contextMenuOpen := m2.ui.kitContextMenu.isSome } (m2, d)
          | none =>
            commitShell { shell1 with contextMenuOpen := nextMenu?.isSome }
              (onlyUi { st with kitContextMenu := nextMenu? })
        else
          commitShell shell1 (m, none)
      | .divider | .content => commitShell shell1 (m, none)
    -- 2. Resizable 220px sidebar divider grab & double-click reset (when in Library view),
    --    plus fast-coast primary tap-to-brake (`LeanUI.Kernel.stepKineticButtonDown`)!
    else if btn == 0x110 && st.viewerSha.isNone && !st.kitPalette.isOpen && st.kitContextMenu.isNone then
      let sh := { st.shellLayout with sidebarVisible := !st.sidebarHidden }
      let (sh', consumedDiv) :=
        if !st.sidebarHidden then sh.onDividerButton lx down m.lastEventMs.toNat
        else (sh, false)
      if consumedDiv then
        onlyUi { st with shellLayout := sh' }
      else if down then
        let (g1, gBraked) := st.gridScroll.onPointerButtonDown true
        let (s1, sBraked) := st.sidebarScroll.onPointerButtonDown true
        if gBraked || sBraked then
          ({ m with ui := { st with gridScroll := g1, sidebarScroll := s1 } }, none)
        else
          (m, none)
      else
        let (g1, gSwallowed) := st.gridScroll.onPointerButtonUp true
        let (s1, sSwallowed) := st.sidebarScroll.onPointerButtonUp true
        if gSwallowed || sSwallowed then
          ({ m with ui := { st with gridScroll := g1, sidebarScroll := s1 } }, none)
        else
          (m, none)
    -- 3. Right-click (`0x111`) opens theme-adaptive `LeanUI.Kit.ContextMenu`
    else if btn == 0x111 && down && !st.kitPalette.isOpen && !st.tagPromptOpen then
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
      | some sha =>
        let s1 := reduce st (.selectContextClick sha)
        let menu := Ui.buildLibraryContextMenu s1 lx ly
        onlyUi { s1 with kitContextMenu := some menu }
      | none =>
        onlyUi { st with kitContextMenu := none }
    -- 4. Lightbox stage pan/crop/video-scrub/double-click zoom
    else if btn == 0x110 && st.viewerSha.isSome && !st.kitPalette.isOpen && !st.tagPromptOpen then
      let g := currentLightboxGeom rt st
      let curIsVid := (st.viewerSha.bind (findTileBySha st.tiles)).map (·.isVideo) |>.getD false
      if down then
        let hitOpt := hitTest rt.hitRegions x y
        if hitOpt == some Ui.idVideoScrubBar && curIsVid then
          let targetPos := scrubPosAtX st lx
          let (mSeek, dSeek) := seekVideoCmd st targetPos false
          ({ mSeek with videoScrubDragging := true, pressDownOnStage := false, panDragging := false, cropDrag := .none }, dSeek)
        else if hitOpt.isSome || lx >= g.stageW then
          (bump { m with pressDownOnStage := false, panDragging := false, cropDrag := .none, videoScrubDragging := false }, none)
        else if st.cropActive && !curIsVid then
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
          (bump { m with cropDrag := mode, cropDragStartX := lx, cropDragStartY := ly, cropDragOrigBox := cb, pressDownOnStage := false }, none)
        else
          (bump { m with pressDownOnStage := true, pressDownX := lx, pressDownY := ly, didDrag := false,
                         panDragging := st.viewerZoomBps > minZoomBps, panStartX := lx, panStartY := ly,
                         panOrigX := st.viewerPanX, panOrigY := st.viewerPanY,
                         panStartSubX := x, panStartSubY := y,
                         panOrigSubX := st.viewerPanSubX, panOrigSubY := st.viewerPanSubY,
                         zoomAnimActive := false }, none)
      else
        if m.videoScrubDragging then
          let targetPos := scrubPosAtX st lx
          let (mSeek, dSeek) := seekVideoCmd st targetPos true
          ({ mSeek with videoScrubDragging := false, pressDownOnStage := false }, dSeek)
        else if m.cropDrag != .none then
          (bump { m with cropDrag := .none, pressDownOnStage := false }, none)
        else if m.pressDownOnStage && !m.didDrag && !st.cropActive then
          if st.inspectorOpen then
            (bump { m with ui := { st with inspectorOpen := false }, pressDownOnStage := false, panDragging := false }, some vp)
          else if curIsVid && st.viewerZoomBps <= minZoomBps then
            let (mTog, dTog) := toggleVideoPlayCmd st
            ({ mTog with pressDownOnStage := false, panDragging := false }, dTog)
          else
            let elapsed : UInt32 := m.lastEventMs - m.lastClickMs
            let isDbl := m.lastClickMs != 0 && elapsed <= 340 &&
              Int.natAbs (lx - m.lastClickX) <= 14 && Int.natAbs (ly - m.lastClickY) <= 14
            if isDbl then
              let targetBps := if st.viewerZoomBps > minZoomBps then minZoomBps else 25000
              let (anchorSubX, anchorSubY) := stageAnchorSub rt x y
              let (mAnim, dAnim) := startAnimatedZoom st targetBps anchorSubX anchorSubY
              ({ mAnim with pressDownOnStage := false, panDragging := false, lastClickMs := 0 }, dAnim)
            else
              (bump { m with ui := reduce st .toggleHud, pressDownOnStage := false, panDragging := false,
                             lastClickMs := m.lastEventMs, lastClickX := lx, lastClickY := ly }, some vp)
        else
          ({ m with pressDownOnStage := false, panDragging := false, didDrag := false }, none)
    else
      (m, none)

  | .pointerMove x y =>
    let lx : Int := x / (subPerPx : Int)
    let ly : Int := y / (subPerPx : Int)
    let m := { m with lastPointerX := lx, lastPointerY := ly }
    if let some cm := st.kitContextMenu then
      let cm' := ContextMenu.onPointerMove cm vw vh lx ly
      let changed := cm' != cm
      ({ m with ui := { st with kitContextMenu := some cm' } }, if changed then some vp else none)
    else if st.shellLayout.resizingDivider then
      let (sh', changed) := st.shellLayout.onDividerDrag lx
      ({ m with ui := { st with shellLayout := sh' } }, if changed then some vp else none)
    else if st.viewerSha.isSome && !st.kitPalette.isOpen && !st.tagPromptOpen then
      let g := currentLightboxGeom rt st
      if m.videoScrubDragging then
        let targetPos := scrubPosAtX st lx
        if targetPos == st.videoPosMs then (m, none)
        else (bump { m with ui := reduce st (.seekVideoTo targetPos) }, some vp)
      else if m.cropDrag != .none && st.cropActive then
        let dxM : Int := ((lx - m.cropDragStartX) * 1000) / max 1 g.drawW
        let dyM : Int := ((ly - m.cropDragStartY) * 1000) / max 1 g.drawH
        (bump { m with ui := reduce st (.setCropBox (dragCropBox m.cropDrag m.cropDragOrigBox dxM dyM)) }, some vp)
      else if m.panDragging && st.viewerZoomBps > minZoomBps then
        let moved := Int.natAbs (x - m.panStartSubX) > 4 * 64 || Int.natAbs (y - m.panStartSubY) > 4 * 64
        let gDev := currentLightboxGeomDev rt st
        let rawSubX := m.panOrigSubX + (x - m.panStartSubX)
        let rawSubY := m.panOrigSubY + (y - m.panStartSubY)
        let sPan := reduce st (.setPanSub rawSubX rawSubY gDev.maxPanSubX gDev.maxPanSubY)
        if sPan.viewerPanSubX == st.viewerPanSubX && sPan.viewerPanSubY == st.viewerPanSubY then
          ({ m with didDrag := m.didDrag || moved }, none)
        else
          (bump { m with didDrag := m.didDrag || moved, zoomAnimActive := false, ui := sPan }, some vp)
      else
        let m1 := bump m
        if !st.hudVisible then ({ m1 with ui := { st with hudVisible := true } }, some vp)
        else (m1, none)
    else
      -- Idle pointer motion updates overlay scrollbar right-gutter proximity/expansion
      -- and only damages the viewport when scrollbar visibility/width actually transitions!
      let gBar' := match rt.scrollRegions.find? (·.id == Ui.idGridScroll) with
        | some r => st.gridScrollbar.onPointerMoveInBounds r.bounds x y
        | none => st.gridScrollbar.onPointerLeave
      let sBar' := match rt.scrollRegions.find? (·.id == sidebarScrollId) with
        | some r => st.sidebarScrollbar.onPointerMoveInBounds r.bounds x y
        | none => st.sidebarScrollbar.onPointerLeave
      if gBar' != st.gridScrollbar || sBar' != st.sidebarScrollbar then
        ({ m with ui := { st with gridScrollbar := gBar', sidebarScrollbar := sBar' } }, some vp)
      else
        (m, none)

  | .pointerLeave =>
    let m0 := releaseAllDrags m
    let gBar' := m0.ui.gridScrollbar.onPointerLeave
    let sBar' := m0.ui.sidebarScrollbar.onPointerLeave
    let changed := gBar' != m.ui.gridScrollbar || sBar' != m.ui.sidebarScrollbar
    ({ m0 with ui := { m0.ui with gridScrollbar := gBar', sidebarScrollbar := sBar' } },
     if changed then some vp else none)

  | .windowFocus focused =>
    if focused then (m, none)
    else
      let m0 := releaseAllDrags { m with modsHeld := 0 }
      let gBar' := m0.ui.gridScrollbar.onWindowBlur
      let sBar' := m0.ui.sidebarScrollbar.onWindowBlur
      let changed := gBar' != m.ui.gridScrollbar || sBar' != m.ui.sidebarScrollbar
      ({ m0 with ui := { m0.ui with gridScrollbar := gBar', sidebarScrollbar := sBar' } },
       if changed then some vp else none)

  | .modifiers mods =>
    ({ m with modsHeld := mods }, none)

  | .key sym mods .released =>
    let symBit : UInt32 :=
      if sym == 0xFFE1 || sym == 0xFFE2 then 0x01
      else if sym == 0xFFE3 || sym == 0xFFE4 then 0x02
      else if sym == 0xFFEB || sym == 0xFFEC then 0x08
      else 0
    ({ m with modsHeld := (mods ||| m.modsHeld) &&& (~~~symBit) }, none)

  | .key sym mods state =>
    let isRepeat := state == .repeated
    let symBit : UInt32 :=
      if sym == 0xFFE1 || sym == 0xFFE2 then 0x01
      else if sym == 0xFFE3 || sym == 0xFFE4 then 0x02
      else if sym == 0xFFEB || sym == 0xFFEC then 0x08
      else 0
    let nextMods := mods ||| symBit
    let m0 := bump { m with modsHeld := nextMods }
    let ctrl := (nextMods &&& 0x0A) != 0
    let shift := (nextMods &&& 0x01) != 0
    let onlyUi0 (nextUi : FolioState) : LiveModel × Damage := ({ m0 with ui := nextUi }, some vp)
    let shell0 := projectFolioShell m0.shellCtrl st false
    let (shell1, keyTgt) := shell0.routeKey true (sym == 0xFF1B)
      (shell0.paletteOpen && !st.kitPalette.preedit.isEmpty)
    if keyTgt == .swallowed then
      let mClean := releaseAllDrags m0
      let s1 :=
        if shell0.paletteOpen then
          { mClean.ui with paletteOpen := false, paletteQuery := "", kitPalette := mClean.ui.kitPalette.close }
        else if shell0.contextMenuOpen then
          { mClean.ui with contextMenu := none, kitContextMenu := none }
        else
          { mClean.ui with tagPromptOpen := false, tagDraft := "" }
      ({ mClean with shellCtrl := shell1, ui := s1 }, some vp)
    else if let some cm := st.kitContextMenu then
      let (nextCm, chosen?) := ContextMenu.onKey cm sym
      let s1 := { st with kitContextMenu := nextCm }
      match chosen? with
      | some it => executeContextAction s1 it
      | none => onlyUi0 s1
    else
      -- 2. Route to `LeanUI.Kit.CommandPalette` (only filtering catalog on navigation / activation keys)
      let navOrEnter := [0xff0d, 0xff8d, 0xff52, 0xff97, 0xff54, 0xff99, 0xff50, 0xff57].contains sym
      let filtered :=
        if st.kitPalette.isOpen && navOrEnter then st.kitPalette.filterItems (Ui.buildPaletteCatalog st)
        else #[]
      let logH : Nat := max 1 (((max 0 rt.viewportDeviceRect.h).toNat * 120) / max 1 rt.wayland.scale120)
      let pageRows := paletteMaxVisibleRows logH
      let (kpNext, activated?, palConsumed) := st.kitPalette.onKey filtered sym nextMods isRepeat pageRows
      if palConsumed then
        let mClean := releaseAllDrags m0
        let s1 := { mClean.ui with kitPalette := kpNext, paletteOpen := kpNext.isOpen, paletteQuery := kpNext.query }
        match activated? with
        | some it => executePaletteItem s1 it
        | none => ({ mClean with ui := s1 }, some vp)
      else if ctrl && !shift && (sym == 0x66 || sym == 0x46) then -- Cmd/Ctrl+F also opens search palette
        let mClean := releaseAllDrags m0
        ({ mClean with ui := reduce mClean.ui .togglePalette }, some vp)
      else if symBit != 0 then
        ({ m0 with ui := st }, none)
      else if sym == 0xFF1B then
        let mClean := releaseAllDrags m0
        let sEsc := reduce mClean.ui .escape
        let stopVid := mClean.ui.viewerSha.isSome && sEsc.viewerSha.isNone
        ({ mClean with
           ui := sEsc
           zoomAnimActive := false
           lightboxComp := if sEsc.viewerSha.isNone then none else mClean.lightboxComp
           pendingCmds := mClean.pendingCmds ++ (if stopVid then [.stopVideoStream] else []) }, some vp)
      else if ctrl && (sym == 0x62 || sym == 0x42) then -- Cmd/Ctrl+B sidebar toggle
        onlyUi0 (reduce st .toggleSidebar)
      else if ctrl && (sym == 0x61 || sym == 0x41) && st.viewerSha.isNone then -- Cmd/Ctrl+A select all
        onlyUi0 (reduce st .selectAllVisible)
      else if sym == 0xFF0D && st.viewerSha.isNone && !st.selection.selected.isEmpty then -- Return opens primary selected
        match st.selection.primary.orElse (fun _ => st.selection.selected.head?) with
        | some sha => openSha st sha
        | none => (m0, none)
      else if (sym == 0xFFFF || sym == 0xFF08) && st.viewerSha.isNone && !st.selection.selected.isEmpty then -- Delete/Backspace batch trash
        let targets := st.selection.selected
        let s1 := reduce st (.batchTrashLocal targets)
        ({ m0 with ui := { s1 with statusMessage := s!"Moved {targets.length} items to Trash (30d)" },
                   pendingCmds := m0.pendingCmds ++ [.batchTrash targets] }, some vp)
      else if ctrl && shift && (sym == 0x73 || sym == 0x53) then -- Shift+Cmd/Ctrl+S shares selected or active media
        let targets :=
          if !st.selection.selected.isEmpty then st.selection.selected
          else match st.viewerSha with | some sha => [sha] | none => []
        let tiles := targets.filterMap (findTileBySha st.tiles)
        if tiles.isEmpty then (m0, none)
        else ({ m0 with ui := { st with statusMessage := s!"Preparing {tiles.length} item(s) to share…" },
                        pendingCmds := m0.pendingCmds ++ [.shareMedia tiles] }, some vp)
      else if ctrl && (sym == 0x63 || sym == 0x43) && st.viewerSha.isSome then
        match st.viewerSha with
        | some sha => ({ m0 with pendingCmds := m0.pendingCmds ++ [.copyClipboard sha] }, some vp)
        | none => (m0, none)
      else if shift && (sym == 0x63 || sym == 0x43) && st.viewerSha.isSome then
        onlyUi0 (reduce st .toggleCrop)
      else if sym == 0xFF0D && st.cropActive then
        match st.viewerSha with
        | some sha =>
          let s1 := reduce st (.saveCrop sha)
          let tile := findTileBySha s1.tiles sha
          ({ m0 with ui := s1, pendingCmds := m0.pendingCmds ++ [.setEdit sha (tile.map (·.rotateCw) |>.getD 0) (tile.bind (·.crop))] }, some vp)
        | none => (m0, none)
      else if (sym == 0x20 || sym == 0x6B || sym == 0x4B) && st.viewerSha.isSome && !st.cropActive then
        let curIsVid := (st.viewerSha.bind (findTileBySha st.tiles)).map (·.isVideo) |>.getD false
        if curIsVid then toggleVideoPlayCmd st
        else if sym == 0x20 then onlyUi0 (reduce st .toggleHud)
        else (m0, none)
      else if (sym == 0x6D || sym == 0x4D) && st.viewerSha.isSome then -- M toggles video mute
        let curIsVid := (st.viewerSha.bind (findTileBySha st.tiles)).map (·.isVideo) |>.getD false
        if curIsVid then
          let s1 := reduce st .toggleVideoMute
          match s1.viewerSha.bind (findTileBySha s1.tiles) with
          | some tile =>
            if s1.videoPlaying && !s1.demoMode then
              ({ m0 with ui := s1, pendingCmds := m0.pendingCmds ++ [.startVideoStream tile s1.videoPosMs s1.videoMuted s1.demoMode] }, some vp)
            else onlyUi0 s1
          | none => onlyUi0 s1
        else (m0, none)
      else if (sym == 0x6A || sym == 0x4A) && st.viewerSha.isSome then -- J seeks -5s on video
        let s1 := reduce st (.seekVideoBy (-5000))
        seekVideoCmd st s1.videoPosMs true
      else if (sym == 0x66 || sym == 0x46) && st.viewerSha.isSome then
        match st.viewerSha with | some sha => doToggleFav st sha | none => (m0, none)
      else if (sym == 0x66 || sym == 0x46) && st.viewerSha.isNone then
        if st.selection.count > 1 then doBatchFav st st.selection.selected
        else onlyUi0 (reduce st (.setSourceFilter (if st.sourceFilter == .fuji then .all else .fuji)))
      else if sym == 0x5B && st.viewerSha.isSome then
        let curIsVid := (st.viewerSha.bind (findTileBySha st.tiles)).map (·.isVideo) |>.getD false
        if curIsVid then
          let s1 := reduce st (.seekVideoBy (-5000))
          seekVideoCmd st s1.videoPosMs true
        else match st.viewerSha with | some sha => doRotate st sha false | none => (m0, none)
      else if sym == 0x5D && st.viewerSha.isSome then
        let curIsVid := (st.viewerSha.bind (findTileBySha st.tiles)).map (·.isVideo) |>.getD false
        if curIsVid then
          let s1 := reduce st (.seekVideoBy 5000)
          seekVideoCmd st s1.videoPosMs true
        else match st.viewerSha with | some sha => doRotate st sha true | none => (m0, none)
      else if (sym == 0x69 || sym == 0x49) && st.viewerSha.isSome then
        onlyUi0 (reduce st .toggleInspector)
      else if (sym == 0xFF51 || sym == 0x68) && st.viewerSha.isSome then
        stepLightbox st (-1)
      else if (sym == 0xFF53 || sym == 0x6C) && st.viewerSha.isSome then
        stepLightbox st 1
      else if sym == 0x2B || sym == 0x3D then
        if st.viewerSha.isSome then
          let baseBps := if m.zoomAnimActive then m.zoomAnimTargetBps else st.viewerZoomBps
          startAnimatedZoom st (baseBps + 5000) 0 0
        else onlyUi0 (reduce st (.gridZoomBy 24))
      else if sym == 0x2D then
        if st.viewerSha.isSome then
          let baseBps := if m.zoomAnimActive then m.zoomAnimTargetBps else st.viewerZoomBps
          startAnimatedZoom st (if baseBps > 5000 then baseBps - 5000 else minZoomBps) 0 0
        else onlyUi0 (reduce st (.gridZoomBy (-24)))
      else if sym == 0x30 && st.viewerSha.isSome then
        startAnimatedZoom st minZoomBps 0 0
      else if sym == 0x74 || sym == 0x54 then
        onlyUi0 (reduce st .toggleTheme)
      else if sym == 0x72 || sym == 0x52 then
        ({ m0 with pendingCmds := m0.pendingCmds ++ [.refreshAll m0.demoForced] }, some vp)
      else if sym == 0x31 && st.viewerSha.isNone then
        onlyUi0 (reduce st (.setNavSection .allPhotos))
      else if sym == 0x32 && st.viewerSha.isNone then
        onlyUi0 (reduce st (.setNavSection .favorites))
      else if sym == 0x33 && st.viewerSha.isNone then
        onlyUi0 (reduce st (.setNavSection .videos))
      else if sym == 0x34 && st.viewerSha.isNone then
        onlyUi0 (reduce st (.setNavSection .recentEdits))
      else if sym == 0x35 && st.viewerSha.isNone then
        onlyUi0 (reduce st (.setNavSection .sync))
      else
        (m0, none)

  | .resize _ _ | .scale _ =>
    (releaseAllDrags m, some vp)
  | _ => (m, none)

-- =============================================================================
-- Self-Test (`--self-test`)
-- =============================================================================

/-- Extract a file/folder path passed via `--open <path>` or a positional `%U` argument. -/
private def parseOpenTarget (args : List String) : Option String :=
  let rec go : List String → Option String
    | [] => none
    | "--open" :: p :: _ => some p
    | "--open-stem" :: _ :: rest
    | "--width" :: _ :: rest
    | "--height" :: _ :: rest
    | "--scale" :: _ :: rest
    | "--gpu" :: _ :: rest
    | "--headless-golden" :: _ :: rest => go rest
    | a :: rest =>
      if a.startsWith "-" then go rest else some a
  go args

/-- Extract a Fujifilm/photo stem passed via `--open-stem <DSCFxxxx>` for deep-linking into the library. -/
private def parseOpenStem (args : List String) : Option String :=
  let rec go : List String → Option String
    | [] => none
    | "--open-stem" :: s :: _ =>
      let trimmed := s.trimAscii.toString
      if trimmed.isEmpty then none else some trimmed
    | _ :: rest => go rest
  go args

def runSelfTest : IO UInt32 := do
  -- 1. Verify exact `LeanUI.Kit.Theme` Operational Dark (`78%` `0xC7`), Operational Light (`86%` `0xDB`!),
  --    and `#0B0B0C` Darkroom tokens + canonical 3-font triad
  let dark := palette .dark
  let light := palette .light
  if dark.bg != 0x141414FF || dark.bgSidebar != 0x121313C7 || dark.darkroom != 0x0B0B0CFF ||
     dark.border != 0x2C2C2CFF || dark.good != 0x80B28DFF then
    IO.eprintln s!"FAIL: Dark palette token mismatch (bgSidebar=0x{String.ofList (Nat.toDigits 16 dark.bgSidebar.toNat)})"
    return 1
  if light.bg != 0xFFFFFFFF || light.bgSidebar != 0xF6F6F4DB || light.darkroom != 0x0B0B0CFF ||
     light.border != 0xE0DFD9FF || light.good != 0x1E7A45FF then
    IO.eprintln s!"FAIL: Light palette token mismatch (expected 0xF6F6F4DB 86%, got 0x{String.ofList (Nat.toDigits 16 light.bgSidebar.toNat)})"
    return 1
  if defaultFonts.uiSans != "IBM Plex Sans" || defaultFonts.editorialSerif != "Michelangelus" ||
     defaultFonts.metricsMono != "Lilex" then
    IO.eprintln "FAIL: Font triad mismatch"
    return 1

  -- 2. Verify float rounding, date formatting & effectiveDims
  if formatCleanDecimal1 "6.400000095367432" != "6.4" ||
     formatCleanDecimal1 "23.0000001" != "23" ||
     formatCleanDecimal1 "1.9999999" != "2" then
    IO.eprintln "FAIL: formatCleanDecimal1 rounding mismatch"
    return 1
  if formatEpochDateTime 1795799820 != "Nov 27, 2026 · 17:17" then
    IO.eprintln s!"FAIL: formatEpochDateTime got {formatEpochDateTime 1795799820}"
    return 1

  -- 3. Verify justified & month-grouped grid layout invariants
  let demo := curatedDemoLibrary
  let containerW : Nat := 960
  let grouped := layoutGroupedGrid demo.tiles 204 10 42 22 containerW
  if grouped.headers.length != 3 || grouped.tiles.length != demo.tiles.length then
    IO.eprintln "FAIL: layoutGroupedGrid header/tile mismatch"
    return 1
  for p in grouped.tiles do
    if p.x + p.w > containerW || p.w == 0 || p.h == 0 then
      IO.eprintln s!"FAIL: grouped tile out of bounds: {reprStr p}"
      return 1

  -- 4. Verify `LeanUI.Kit.SelectionState` multi-select Shift-click range, Cmd-click toggle,
  --    right-click inside-preserve / outside-clear, Escape reset, and batch actions!
  let sAll := reduce { tiles := demo.tiles, stats := demo.stats } (.setNavSection .allPhotos)
  let vis := visibleTiles sAll
  let sha0 := (vis[0]!).sha256
  let sha1 := (vis[1]!).sha256
  let sha2 := (vis[2]!).sha256
  let sha4 := (vis[4]!).sha256
  let sPlain := reduce sAll (.selectClick sha0 false false)
  let sRange := reduce sPlain (.selectClick sha2 true false)
  if sRange.selection.selected != [sha0, sha1, sha2] then
    IO.eprintln s!"FAIL: Shift-click range selection expected 3 contiguous tiles, got {sRange.selection.selected.length}"
    return 1
  let sTog := reduce sRange (.selectClick sha4 false true)
  if sTog.selection.count != 4 || !sTog.selection.isSelected sha4 then
    IO.eprintln "FAIL: Cmd/Ctrl-click toggle selection failed"
    return 1
  let sCtxInside := reduce sTog (.selectContextClick sha1)
  if sCtxInside.selection.count != 4 then
    IO.eprintln "FAIL: Right-click inside selection failed to preserve multi-selection"
    return 1
  let sha5 := (vis[5]!).sha256
  let sCtxOutside := reduce sTog (.selectContextClick sha5)
  if sCtxOutside.selection.selected != [sha5] then
    IO.eprintln "FAIL: Right-click outside selection failed to auto-clear to target"
    return 1
  let sEscSel := reduce sTog .escape
  if !sEscSel.selection.selected.isEmpty then
    IO.eprintln "FAIL: Escape did not clear multi-photo selection"
    return 1

  -- 5. Verify `ShellLayoutState` 220px default, 160..420px clamp, and double-click reset
  let sh0 : ShellLayoutState := {}
  if sh0.effectiveSidebarWidthPx != 220 then
    IO.eprintln "FAIL: expected default 220px sidebar width"
    return 1
  let (sh1, _) := sh0.onDividerButton 220 true 1000
  let (sh2, _) := sh1.onDividerDrag 310
  let (sh3, _) := sh2.onDividerButton 310 false 1100
  if sh3.effectiveSidebarWidthPx != 310 then
    IO.eprintln "FAIL: sidebar resize drag failed"
    return 1
  let (sh4, _) := sh3.onDividerButton 310 true 1200
  let (sh5, _) := sh4.onDividerButton 310 false 1250
  let (sh6, _) := sh5.onDividerButton 310 true 1400
  if sh6.effectiveSidebarWidthPx != 220 then
    IO.eprintln "FAIL: double-click divider did not reset sidebar width to 220px"
    return 1

  -- 6. Verify `TwoTierImageBank` Slot-0 Thumbnail Sheet packing, Lightbox filmstrip composite atlas, & Video state
  let bank0 := TwoTierImageBank.create 16 4 128
  let sampleImg := makeDemoPhotoImage 0 120 80
  let (bank1, _) := bank0.putThumb "demo://1" sampleImg
  let storeGrid := bank1.toImageStore none
  if storeGrid.size != 1 || storeGrid[0]!.width == 0 || (bank1.thumbs.peekSheetCrop? "demo://1" 180 120).isNone then
    IO.eprintln "FAIL: TwoTierImageBank Slot-0 Thumbnail Sheet failed"
    return 1

  -- 7. Verify Lightbox 9-slot filmstrip composite atlas (`[Image #1]` fix) & video filtering/formatting
  if formatDurationMs 24000 != "0:24" || formatDurationMs 3909000 != "1:05:09" then
    IO.eprintln s!"FAIL: formatDurationMs mismatch ({formatDurationMs 24000}, {formatDurationMs 3909000})"
    return 1
  let demoBankRef ← IO.mkRef (TwoTierImageBank.create 64 12 256)
  let demoSt ← demoStateWithBank .dark demoBankRef
  let sVids := reduce demoSt (.setNavSection .videos)
  let visVids := visibleTiles sVids
  if visVids.length != 2 || !visVids.all (·.isVideo) then
    IO.eprintln s!"FAIL: NavSection.videos expected 2 demo videos, got {visVids.length}"
    return 1
  let sOpenLb := reduce (reduce demoSt (.setNavSection .allPhotos)) (.openViewer (demoSt.tiles[2]!).sha256)
  let demoBank ← demoBankRef.get
  let comp? := Ui.buildLightboxComposite none sOpenLb demoBank none 1
  match comp? with
  | none =>
    IO.eprintln "FAIL: buildLightboxComposite returned none for multi-photo Lightbox"
    return 1
  | some comp =>
    if !comp.image.hasPixels || comp.filmstripRects.size != 9 || comp.filmstripRects.any (·.isNone) then
      IO.eprintln s!"FAIL: Lightbox filmstrip composite expected 9 populated thumbnail rects, got {comp.filmstripRects.size}"
      return 1

  -- 8. Verify sub-percent focal-point zoom invariance, Wayland touchpad pinch/swipe gestures,
  --    critically-damped GPU zoom animation convergence, and uncached-neighbor filmstrip fallback
  let anchorSubX : Int := 180 * 64
  let anchorSubY : Int := -95 * 64
  let gBig := computeLightboxGeomDev 1920 1200 180 false 3000 2000 50000 0 0
  let sZ1 := reduce sOpenLb (.setZoomBpsAt 23550 anchorSubX anchorSubY gBig.maxPanSubX gBig.maxPanSubY)
  -- Coordinate of feature under `(anchorSubX, anchorSubY)` relative to image center in normalized units:
  -- `(anchorSub - panSub) * 10000 / zoomBps` must stay invariant across successive zooms!
  let featX1 : Int := ((anchorSubX - sZ1.viewerPanSubX) * 10000) / (sZ1.viewerZoomBps : Int)
  let featY1 : Int := ((anchorSubY - sZ1.viewerPanSubY) * 10000) / (sZ1.viewerZoomBps : Int)
  if Int.natAbs (featX1 - anchorSubX) > 2 || Int.natAbs (featY1 - anchorSubY) > 2 then
    IO.eprintln s!"FAIL: Focal zoom step 1 drifted ({featX1} vs {anchorSubX}, {featY1} vs {anchorSubY})"
    return 1
  -- Move cursor to a second feature while already panned and zoom again (`235.50% -> 412.75%`)
  let anchor2X : Int := -110 * 64
  let anchor2Y : Int := 70 * 64
  let before2X : Int := ((anchor2X - sZ1.viewerPanSubX) * 10000) / (sZ1.viewerZoomBps : Int)
  let before2Y : Int := ((anchor2Y - sZ1.viewerPanSubY) * 10000) / (sZ1.viewerZoomBps : Int)
  let sZ2 := reduce sZ1 (.setZoomBpsAt 41275 anchor2X anchor2Y gBig.maxPanSubX gBig.maxPanSubY)
  let after2X : Int := ((anchor2X - sZ2.viewerPanSubX) * 10000) / (sZ2.viewerZoomBps : Int)
  let after2Y : Int := ((anchor2Y - sZ2.viewerPanSubY) * 10000) / (sZ2.viewerZoomBps : Int)
  if Int.natAbs (after2X - before2X) > 2 || Int.natAbs (after2Y - before2Y) > 2 then
    IO.eprintln s!"FAIL: Focal zoom from panned state drifted ({after2X} vs {before2X}, {after2Y} vs {before2Y})"
    return 1

  -- Verify touchpad `Event.pinchBegin` -> `Event.pinchUpdate` -> `Event.pinchEnd` & 3-finger `Event.swipeUpdate`
  let rtTest : Runtime.RuntimeState LiveModel := {
    app := { ui := sOpenLb, bankSnap := demoBank }
    wayland := { headless := true, pendingW := 1280, pendingH := 800, scale120 := 120, axisSource := 1 }
  }
  let (mPb, _) := handleEvent rtTest rtTest.app (.pinchBegin (740 * 64) (360 * 64) 2)
  let (mPu, dPu) := handleEvent { rtTest with app := mPb } mPb (.pinchUpdate (740 * 64) (360 * 64) 128 (-64) 448 0)
  if mPu.ui.viewerZoomBps != 17500 || dPu.isNone then
    IO.eprintln s!"FAIL: Touchpad pinchUpdate expected 17500 bps (1.75x) + redraw, got {mPu.ui.viewerZoomBps}"
    return 1
  -- Verify `Ctrl + touchpad 2-finger scroll` (`axisSource == 1`) micro-zooms smoothly (`dy = -64` -> `~100.39%`, NOT `128%`)
  let mCtrl : LiveModel := { rtTest.app with modsHeld := 0x02 }
  let (mMicro, _) := handleEvent { rtTest with app := mCtrl } mCtrl (.scroll (640 * 64) (400 * 64) 0 (-64))
  if mMicro.ui.viewerZoomBps < 10025 || mMicro.ui.viewerZoomBps > 10060 then
    IO.eprintln s!"FAIL: Touchpad Ctrl+scroll micro-zoom expected ~10039 bps, got {mMicro.ui.viewerZoomBps}"
    return 1
  -- Verify touchpad pinch in Library Grid scales `rowHeightPx` smoothly
  let mGrid0 : LiveModel := { ui := reduce demoSt (.setNavSection .allPhotos), bankSnap := demoBank }
  let (mGPb, _) := handleEvent { rtTest with app := mGrid0 } mGrid0 (.pinchBegin (600 * 64) (400 * 64) 2)
  let (mGPu, _) := handleEvent { rtTest with app := mGPb } mGPb (.pinchUpdate (600 * 64) (400 * 64) 0 0 320 0)
  if mGPu.ui.rowHeightPx != 255 then
    IO.eprintln s!"FAIL: Grid touchpad pinch expected rowHeightPx=255 (204 * 1.25), got {mGPu.ui.rowHeightPx}"
    return 1
  -- Verify 3-finger touchpad swipe steps Lightbox to next photo
  let (mSb, _) := handleEvent rtTest rtTest.app (.swipeBegin (640 * 64) (400 * 64) 3)
  let (mSu, _) := handleEvent { rtTest with app := mSb } mSb (.swipeUpdate (640 * 64) (400 * 64) (-48 * 64) 0)
  if mSu.ui.viewerSha == sOpenLb.viewerSha then
    IO.eprintln "FAIL: 3-finger touchpad swipe did not advance Lightbox photo"
    return 1
  -- Verify critically-damped `stepZoomAnimation` converges smoothly (`100% -> 250%` and `250% -> 100%`)
  let mut sAnim := sOpenLb
  let mut animOn := true
  for _ in [0:40] do
    if animOn then
      let (sn, keep) := stepZoomAnimation 1920 1200 120 2400 1600 sAnim 25000 anchorSubX anchorSubY 16
      sAnim := sn
      animOn := keep
  if animOn || sAnim.viewerZoomBps != 25000 then
    IO.eprintln s!"FAIL: stepZoomAnimation did not converge to 25000 bps (got {sAnim.viewerZoomBps}, animOn={animOn})"
    return 1
  animOn := true
  for _ in [0:40] do
    if animOn then
      let (sn, keep) := stepZoomAnimation 1920 1200 120 2400 1600 sAnim minZoomBps 0 0 16
      sAnim := sn
      animOn := keep
  if animOn || sAnim.viewerZoomBps != minZoomBps || sAnim.viewerPanSubX != 0 || sAnim.viewerPanSubY != 0 then
    IO.eprintln s!"FAIL: stepZoomAnimation reset did not converge cleanly to 100% centered (got {sAnim.viewerZoomBps})"
    return 1

  if parseOpenTarget ["--dark", "/home/thomas/Pictures/a.jpg"] != some "/home/thomas/Pictures/a.jpg" ||
     parseOpenTarget ["--width", "1280", "--open", "file:///tmp/clip.mp4"] != some "file:///tmp/clip.mp4" ||
     parseOpenTarget ["--width", "1280", "--light"] != none then
    IO.eprintln "FAIL: parseOpenTarget CLI parsing mismatch"
    return 1

  -- Verify `.folderLoaded` resets stale `lightboxComp` and queues `.hydrateFilmstrip` for neighbor thumbnails
  let staleComp := Ui.buildLightboxComposite none sOpenLb demoBank none 1
  let folderResp : OpenFolderResponse := {
    library := { demo with tiles := demo.tiles }
    folderPath := "/tmp/album"
    selectedSha := (demo.tiles[1]!).sha256
  }
  let mAfterFolder := applyUpdateModel { ui := demoSt, lightboxComp := staleComp } (.folderLoaded folderResp)
  let hasHydrate := mAfterFolder.pendingCmds.any fun c => match c with | .hydrateFilmstrip ts => !ts.isEmpty | _ => false
  if mAfterFolder.lightboxComp.isSome || !hasHydrate || mAfterFolder.ui.viewerSha != some (demo.tiles[1]!).sha256 then
    IO.eprintln "FAIL: folderLoaded did not reset lightboxComp and enqueue hydrateFilmstrip"
    return 1

  -- 9. Verify `firstVisibleTileIdx` binary search, `formatFileUriList`, kinetic scroll coasting,
  --    fast-coast tap-to-brake, and overlay scrollbar fade/gutter hygiene
  let placedArr := grouped.tiles.toArray
  let bsIdx := firstVisibleTileIdx placedArr 300
  let linIdx := match placedArr.findIdx? (fun p => (p.y : Int) + (p.h : Int) >= 300) with
    | some i => i | none => placedArr.size
  if bsIdx != linIdx then
    IO.eprintln s!"FAIL: firstVisibleTileIdx mismatch (bs={bsIdx} vs lin={linIdx})"
    return 1
  let uriPayload := formatFileUriList ["/tmp/my photo #1.jpg", "/tmp/clip.mp4"]
  if uriPayload != "file:///tmp/my%20photo%20%231.jpg\r\nfile:///tmp/clip.mp4\r\n" then
    IO.eprintln s!"FAIL: formatFileUriList mismatch: {reprStr uriPayload}"
    return 1
  let gridReg : Runtime.ScrollRegion :=
    { id := Ui.idGridScroll, bounds := ⟨pxToSub 220, pxToSub 45, pxToSub 1060, pxToSub 740⟩, limitY := pxToSub 3000 }
  let rtScroll : Runtime.RuntimeState LiveModel := {
    app := { ui := { demoSt with navSection := .allPhotos, nowMs := 1000 }, lastEventMs := 1000, gridLimitSub := pxToSub 3000 }
    wayland := { headless := true, pendingW := 1280, pendingH := 800, scale120 := 120, axisSource := 1 }
    scrollRegions := [gridReg]
  }
  let (mSc1, _) := handleEvent rtScroll rtScroll.app (.scroll (600 * 64) (400 * 64) 0 (48 * 64))
  let (mScLift, _) := handleEvent { rtScroll with app := mSc1 } mSc1 (.scrollStop true)
  if !mScLift.ui.gridScroll.coasting || mScLift.ui.scrollYSub == 0 || mScLift.ui.gridScrollbar.opacity true 1050 != 255 then
    IO.eprintln "FAIL: Grid touchpad flick did not launch kinetic coasting and reveal overlay scrollbar"
    return 1
  let (mBrakeDown, _) := handleEvent { rtScroll with app := { mScLift with ui := { mScLift.ui with gridScroll := { mScLift.ui.gridScroll with velPxPerMs := 1.5, coasting := true } } } }
    { mScLift with ui := { mScLift.ui with gridScroll := { mScLift.ui.gridScroll with velPxPerMs := 1.5, coasting := true } } }
    (.pointerButton (600 * 64) (400 * 64) 0x110 true)
  if mBrakeDown.ui.gridScroll.coasting || !mBrakeDown.ui.gridScroll.brakeCaptured then
    IO.eprintln "FAIL: Fast-coast primary tap did not brake cleanly"
    return 1

  IO.println s!"folio-photos-desktop self-test ok (tiles={grouped.tiles.length}, videos={visVids.length}, months={grouped.headers.length}, filmstrip9=ok, touchpadPinchSwipe=ok, gpuZoomAnim=ok, kineticScroll=ok, shareUriList=ok, multiSelect=ok, sidebar220=ok)"
  return 0

-- =============================================================================
-- Main Entry Point (`--self-test`, `--headless-golden`, Live Wayland + Vulkan)
-- =============================================================================

/-- Open ONLY `Michelangelus` editorial serif (zero unused Font Awesome handles!). -/
private def openExtraFonts : IO Ui.ExtraFonts := do
  let serif ← Text.openFont 6 canonicalFonts.serifFontconfig
  return { serif }

private def closeExtraFonts (f : Ui.ExtraFonts) : IO Unit := do
  Text.closeFont f.serif

private def activeViewerImageKey (st : FolioState) (viewerTexKey : Option String) : Option String :=
  match st.viewerSha with
  | none => none
  | some sha =>
    viewerTexKey.orElse fun _ =>
      (findTileBySha st.tiles sha).map (·.thumbPath) |>.filter (!·.isEmpty)

/-- Bind `ImageStore[0]` and consume sheet dirty rects (`takeImageStore`), so the next frame
sub-uploads only the cells `putThumbsBatch` rewrote. Lightbox composites copy those rects onto
the atlas; the grid path returns the cleared bank so it can be written back. -/
private def resolveSlot0Images (prevComp : Option Ui.LightboxComposite) (st : FolioState)
    (bank : TwoTierImageBank) (viewerTexKey : Option String) (genBump : Nat := 1) :
    Option Ui.LightboxComposite × ImageStore × TwoTierImageBank :=
  if st.viewerSha.isNone then
    let (store, bank') := bank.takeImageStore none
    (none, store, bank')
  else
    match Ui.buildLightboxComposite prevComp st bank viewerTexKey genBump with
    | some comp =>
      let (sheet, bank') := bank.takeImageStore none
      let img := match sheet[0]? with
        | some s =>
          if s.width == comp.image.width && s.height == comp.image.height then
            { comp.image with dirtyRects := s.dirtyRects }
          else comp.image
        | none => comp.image
      (some { comp with image := img }, #[img], bank')
    | none =>
      let (store, bank') := bank.takeImageStore (activeViewerImageKey st viewerTexKey)
      (none, store, bank')

private def spawnSystemThemeWatcher (initial : ThemeMode)
    (qRef : IO.Ref (Array BgUpdate)) (notify : IO Unit) : IO Unit := do
  let _ ← IO.asTask do
    let mut last := initial
    while true do
      IO.sleep 1800
      let cur ← detectSystemThemeMode last
      if cur != last then
        last := cur
        pushUpdate qRef notify (.systemTheme cur)

private def spawnUiDeepLinkWatcher (qRef : IO.Ref (Array BgUpdate)) (notify : IO Unit) : IO Unit := do
  let _ ← IO.asTask do
    let cmdPath ← folioUiCmdPath
    while true do
      IO.sleep 250
      if ← cmdPath.pathExists then
        try
          let raw := (← IO.FS.readFile cmdPath).trimAscii.toString
          let _ ← IO.Process.output { cmd := "rm", args := #["-f", cmdPath.toString] }
          if !raw.isEmpty then
            let parts := raw.splitOn "\t"
            let fuji := parts.head? == some "fuji"
            let stem? := match parts with
              | _ :: s :: _ => if s.trimAscii.toString.isEmpty then none else some s.trimAscii.toString
              | _ => none
            pushUpdate qRef notify (.deepLink fuji stem?)
        catch _ =>
          pure ()

def main (args : List String) : IO UInt32 := do
  if args.contains "--self-test" then
    return ← runSelfTest

  let baseCfg := Runtime.parseRuntimeArgs args
  let explicitTheme := args.contains "--light" || args.contains "--dark"
  let mode : ThemeMode ←
    if args.contains "--light" then pure .light
    else if args.contains "--dark" then pure .dark
    else detectSystemThemeMode .dark
  let demoForced := args.contains "--demo"
  let openTarget := parseOpenTarget args
  let openStem := parseOpenStem args
  let openViewerFlag := args.contains "--viewer"
  let videosFlag := args.contains "--videos"
  let videoViewerFlag := args.contains "--video-viewer"
  let fujiFlag := args.contains "--fuji"
  let allNavFlag := args.contains "--all-photos"
  let multiSelectFlag := args.contains "--multi-select"
  let ctxMenuFlag := args.contains "--context-menu"
  let paletteFlag := args.contains "--palette"

  if baseCfg.headlessGolden.isNone && (fujiFlag || openStem.isSome) && openTarget.isNone then
    if ← tryForwardDeepLinkToRunningFolio fujiFlag openStem then
      return 0

  -- Use `baseCfg.gpuMode` (`.auto`) so `LeanUI.Vulkan` activates Phase 2 Vulkan 1.3 Instanced GPU
  -- SDF + hardware `uImage` texture rendering (`backend := .vkInstanced`) with 0 texture re-uploads per zoom/pan tick.
  let gpuMode := baseCfg.gpuMode
  let rcfg : Runtime.RuntimeConfig :=
    { baseCfg with
      title := "Folio Photos"
      gpuMode := gpuMode
      fontPattern := canonicalFonts.sansFontconfig }

  if let some outPath := rcfg.headlessGolden then
    let bankRef ← IO.mkRef (TwoTierImageBank.create defaultThumbBankCap defaultViewerBankCap 256)
    let mut initSt ← demoStateWithBank mode bankRef
    if allNavFlag || multiSelectFlag || ctxMenuFlag then
      initSt := reduce initSt (.setNavSection .allPhotos)
    if videosFlag then
      initSt := reduce initSt (.setNavSection .videos)
    if fujiFlag then
      initSt := reduce initSt (.setSourceFilter .fuji)
    if multiSelectFlag || ctxMenuFlag then
      let vis := visibleTiles initSt
      if let (some t0, some t1, some t3) := (vis[0]?, vis[1]?, vis[3]?) then
        initSt := reduce initSt (.selectClick t0.sha256 false false)
        initSt := reduce initSt (.selectClick t1.sha256 true false)
        initSt := reduce initSt (.selectClick t3.sha256 false true)
    if ctxMenuFlag then
      let cm0 := Ui.buildLibraryContextMenu initSt 380 210
      initSt := { initSt with kitContextMenu := some { cm0 with hovered := some 4, subOpen := some 4, subHovered := some 0, inSub := true } }
    if paletteFlag then
      initSt := reduce initSt .togglePalette
      initSt := { initSt with kitPalette := { initSt.kitPalette with query := "Kyoto", selectedIdx := 0 } }
    if videoViewerFlag then
      initSt := reduce initSt (.setNavSection .allPhotos)
      if let some vTile := (visibleTiles initSt).find? (·.isVideo) then
        initSt := { (reduce initSt (.openViewer vTile.sha256)) with videoPosMs := 9000, inspectorOpen := args.contains "--inspector" }
    else if openViewerFlag then
      let vis := visibleTiles initSt
      let target? := (vis.drop 2).head?.orElse (fun _ => vis.head?.orElse (fun _ => initSt.tiles.head?))
      if let some chosen := target? then
        initSt := { (reduce initSt (.openViewer chosen.sha256)) with inspectorOpen := args.contains "--inspector" }
        if args.contains "--zoom" then
          initSt := reduce initSt (.setZoomAt 220 90 (-40) 600 400)
        if args.contains "--crop" then
          initSt := reduce initSt (.applyCropPreset .ratio3x2)
    let bank0 ← bankRef.get
    let (lbComp, imgStore, bank) := resolveSlot0Images none initSt bank0 none 1
    bankRef.set bank
    let rt0 ← Runtime.initRuntime { rcfg with headless := true } initSt
    let extraFonts ← openExtraFonts
    let rtWithImgs := { rt0 with vulkan := { rt0.vulkan with images := imgStore } }
    let rt1 ← Runtime.stepFrameWithRegions rtWithImgs (fun _ s _ => (s, none)) fun rt => do
      let res ← Ui.buildFrame rt extraFonts bank none 12 lbComp
      return (res.view, res.scrollRegions)
    if let some parent := outPath.parent then
      IO.FS.createDirAll parent
    Vulkan.writeFramebufferPNG rt1.vulkan outPath
    closeExtraFonts extraFonts
    Runtime.shutdownRuntime rt1
    IO.println s!"wrote golden {outPath} ({rcfg.width}x{rcfg.height}, theme={reprStr mode}, thumbEntries={bank.thumbs.entries.size})"
    return 0

  -- Interactive live Wayland + Vulkan window
  try
    let pidPath ← folioUiPidPath
    let myPid ← IO.Process.getPID
    try IO.FS.writeFile pidPath s!"{myPid}\n" catch _ => pure ()
    let initSt : FolioState :=
      { theme := mode
        demoMode := demoForced
        sourceFilter := if fujiFlag then .fuji else .all
        statusMessage :=
          match openTarget with
          | some p => s!"Opening {p}…"
          | none =>
            match openStem with
            | some st => s!"Opening {st}…"
            | none => if demoForced then "Loading curated demo library…" else "Connecting to folio-photosd…" }
    let initModel : LiveModel := { ui := initSt, demoForced := demoForced, pendingOpenStem := openStem }
    let rt0 ← Runtime.openWindowRuntime rcfg "folio-photos" initModel
    let extraFonts ← openExtraFonts
    let qRef ← IO.mkRef (#[] : Array BgUpdate)
    let bankRef ← IO.mkRef (TwoTierImageBank.create defaultThumbBankCap defaultViewerBankCap 256)
    let inFlightThumbsRef ← IO.mkRef ({} : Std.HashSet String)
    let failedThumbsRef ← IO.mkRef ({} : Std.HashSet String)
    let videoGenRef ← IO.mkRef (0 : Nat)
    let hitMapsRef ← IO.mkRef ((#[] : Array String), (#[] : Array String), (#[] : Array String))
    let imgStoreRef ← IO.mkRef (#[] : ImageStore)
    let lbCompRef ← IO.mkRef (none : Option Ui.LightboxComposite)
    let gridCacheRef ← IO.mkRef (none : Option GridLayoutCache)
    let sbRowsCacheRef ← IO.mkRef (none : Option (Nat × SourceFilter × Bool × Bool × Nat × Nat × Array SidebarRow))
    let lastActSeqRef ← IO.mkRef (0 : Nat)
    let lastActMsRef ← IO.mkRef (← IO.monoMsNow)
    let hudTimerGenRef ← IO.mkRef (0 : Nat)
    let lastZoomSeqRef ← IO.mkRef (0 : Nat)
    let lastZoomMsRef ← IO.mkRef (← IO.monoMsNow)
    let sharpenTimerGenRef ← IO.mkRef (0 : Nat)

    let rt ← Runtime.withProducerWake fun wakeFd notify => do
      match openTarget with
      | some targetPath =>
        spawnCommand (.openFolder targetPath) qRef bankRef inFlightThumbsRef failedThumbsRef videoGenRef notify
      | none =>
        spawnCommand (.refreshAll demoForced) qRef bankRef inFlightThumbsRef failedThumbsRef videoGenRef notify
      if !explicitTheme then
        spawnSystemThemeWatcher mode qRef notify
      spawnUiDeepLinkWatcher qRef notify
      Runtime.runWindow rt0
        handleEvent
        (fun rt => do
          let bank0 := rt.app.bankSnap
          let st := rt.app.ui
          let (lbComp, curStore, _bank) := resolveSlot0Images rt.app.lightboxComp st bank0 rt.app.viewerTexKey rt.app.compSeq
          lbCompRef.set lbComp
          imgStoreRef.set curStore
          -- Reuse cached `visibleTiles` + `layoutGroupedGrid` across scroll/hover frames (O(1) on 120 Hz scroll!)
          let (vw, _) := currentViewportLogical rt
          let sbW : Int := if st.sidebarHidden then 0 else st.shellLayout.effectiveSidebarWidthPx
          let mainW : Int := max 240 (vw - sbW)
          let bodyW : Nat := (max 180 (mainW - 40)).toNat
          let (visOpt, gridOpt) ←
            if st.viewerSha.isSome || st.navSection == .sync then
              pure (none, none)
            else
              match ← gridCacheRef.get with
              | some c =>
                if c.tilesGen == rt.app.tilesGen && c.navSection == st.navSection &&
                   c.sourceFilter == st.sourceFilter && c.activeTag == st.activeTag &&
                   c.activeRecipe == st.activeRecipe && c.searchQuery == st.searchQuery &&
                   c.rowHeightPx == st.rowHeightPx && c.bodyW == bodyW then
                  pure (some c.visArr, some (c.gridRes, c.placedArr))
                else
                  let visArr := (visibleTiles st).toArray
                  let gridRes := layoutGroupedGrid visArr.toList st.rowHeightPx 10 42 22 bodyW
                  let placedArr := gridRes.tiles.toArray
                  gridCacheRef.set (some {
                    tilesGen := rt.app.tilesGen, navSection := st.navSection, sourceFilter := st.sourceFilter,
                    activeTag := st.activeTag, activeRecipe := st.activeRecipe, searchQuery := st.searchQuery,
                    rowHeightPx := st.rowHeightPx, bodyW := bodyW, visArr := visArr,
                    gridRes := gridRes, placedArr := placedArr })
                  pure (some visArr, some (gridRes, placedArr))
              | none =>
                let visArr := (visibleTiles st).toArray
                let gridRes := layoutGroupedGrid visArr.toList st.rowHeightPx 10 42 22 bodyW
                let placedArr := gridRes.tiles.toArray
                gridCacheRef.set (some {
                  tilesGen := rt.app.tilesGen, navSection := st.navSection, sourceFilter := st.sourceFilter,
                  activeTag := st.activeTag, activeRecipe := st.activeRecipe, searchQuery := st.searchQuery,
                  rowHeightPx := st.rowHeightPx, bodyW := bodyW, visArr := visArr,
                  gridRes := gridRes, placedArr := placedArr })
                pure (some visArr, some (gridRes, placedArr))
          let sbKey := (rt.app.tilesGen, st.sourceFilter, st.syncBusy, st.daemonOnline, st.stats.totalAssets, st.stats.archivedB2)
          let sbRows ← match ← sbRowsCacheRef.get with
            | some (g, sf, sb, dom, ta, ab, rows) =>
              if (g, sf, sb, dom, ta, ab) == sbKey then pure rows
              else
                let rows := Ui.buildFolioSidebarRows st
                sbRowsCacheRef.set (some (rt.app.tilesGen, st.sourceFilter, st.syncBusy, st.daemonOnline, st.stats.totalAssets, st.stats.archivedB2, rows))
                pure rows
            | none =>
              let rows := Ui.buildFolioSidebarRows st
              sbRowsCacheRef.set (some (rt.app.tilesGen, st.sourceFilter, st.syncBusy, st.daemonOnline, st.stats.totalAssets, st.stats.archivedB2, rows))
              pure rows
          let rtUi : Runtime.RuntimeState FolioState :=
            { app := st
              wayland := rt.wayland
              vulkan := { rt.vulkan with images := curStore }
              atlas := rt.atlas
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
          let res ← Ui.buildFrame rtUi extraFonts bank0 rt.app.viewerTexKey rt.app.spinnerPhase lbComp
            visOpt gridOpt (some sbRows) rt.app.scrollDirY
          hitMapsRef.set (res.gridHitShas, res.filmstripHitShas, res.missingThumbShas)
          if !res.missingThumbShas.isEmpty && !st.demoMode && st.daemonOnline then
            let inFlight ← inFlightThumbsRef.get
            let failed ← failedThumbsRef.get
            if res.missingThumbShas.any (fun s => !inFlight.contains s && !failed.contains s) then
              notify
          return (res.view, res.scrollRegions))
        (fun rt => do
          let mut model := rt.app
          let mut dmg : Damage := none
          let (gShas, fShas, missingShas) ← hitMapsRef.get
          model := { model with gridHitShas := gShas, filmstripHitShas := fShas }

          let bank0 ← bankRef.get
          let prevComp ← lbCompRef.get
          let (lbComp, nextStore, bank) := resolveSlot0Images prevComp model.ui bank0 model.viewerTexKey model.compSeq
          bankRef.set bank
          lbCompRef.set lbComp
          imgStoreRef.set nextStore
          let nextGen := (nextStore[0]?).map (·.generation) |>.getD 0
          if nextGen != model.lastPresentedImgGen then
            dmg := some rt.viewportDeviceRect
          model := { model with
            bankSnap := bank
            lastPresentedImgGen := nextGen
            currentImages := nextStore
            lightboxComp := lbComp }

          if model.zoomAnimActive then
            let nowNs ← IO.monoNanosNow
            let dtMs : Nat :=
              if model.zoomAnimLastNs == 0 then 16
              else max 1 (min 48 ((nowNs - model.zoomAnimLastNs) / 1000000))
            let (bw, bh) := rt.wayland.deviceBufferSize
            let sc := rt.wayland.scale120
            let (natW, natH) := currentLightboxNatDims rt model.ui
            let (sNext, keepGoing) :=
              stepZoomAnimation bw bh sc natW natH model.ui
                model.zoomAnimTargetBps model.zoomAnimAnchorSubX model.zoomAnimAnchorSubY dtMs
            model := { model with
              ui := sNext
              zoomAnimActive := keepGoing
              zoomAnimLastNs := nowNs }
            if !keepGoing then
              model := scheduleSharpen { model with zoomSeq := model.zoomSeq + 1 }
            dmg := some rt.viewportDeviceRect

          let rawNowMs ← IO.monoMsNow
          let (modelClock, nowMs) := folioNow model model.ui rawNowMs
          model := modelClock
          let prevNowMs := model.ui.nowMs
          let gLim := (rt.scrollRegions.find? (·.id == Ui.idGridScroll)).map (·.limitY) |>.getD model.gridLimitSub
          let sLim := (rt.scrollRegions.find? (·.id == sidebarScrollId)).map (·.limitY) |>.getD model.sidebarLimitSub
          let gDrag := rt.activeScrollbarDrag.any (·.regionId == Ui.idGridScroll)
          let sDrag := rt.activeScrollbarDrag.any (·.regionId == sidebarScrollId)
          let prevGridOp := model.ui.gridScrollbar.opacity (gLim > 0) prevNowMs gDrag
          let prevSbOp := model.ui.sidebarScrollbar.opacity (sLim > 0) prevNowMs sDrag
          model := { model with gridLimitSub := gLim, sidebarLimitSub := sLim, ui := { model.ui with nowMs := nowMs } }

          -- Step sub-pixel kinetic inertia for grid & sidebar at display refresh rate (`tau = 380 ms`)
          if model.ui.gridScroll.coasting then
            let sp0 := model.ui.gridScroll.withLimitSub gLim
            let (sp1, moved) := sp0.stepCoastSub nowMs
            let nextOff := min gLim sp1.offsetSub
            let gBar := model.ui.gridScrollbar.onScrollMoved moved nowMs
            model := { model with ui := { model.ui with scrollYSub := nextOff, gridScroll := sp1, gridScrollbar := gBar } }
            if moved then dmg := some rt.viewportDeviceRect
          if model.ui.sidebarScroll.coasting then
            let sp0 := model.ui.sidebarScroll.withLimitSub sLim
            let (sp1, moved) := sp0.stepCoastSub nowMs
            let sBar := model.ui.sidebarScrollbar.onScrollMoved moved nowMs
            model := { model with ui := { model.ui with sidebarScroll := sp1, sidebarScrollbar := sBar } }
            if moved then dmg := some rt.viewportDeviceRect

          -- Repaint only while an overlay scrollbar fade opacity actually changes (`0` idle wakeups once faded!)
          let curGridOp := model.ui.gridScrollbar.opacity (gLim > 0) nowMs gDrag
          let curSbOp := model.ui.sidebarScrollbar.opacity (sLim > 0) nowMs sDrag
          if curGridOp != prevGridOp || curSbOp != prevSbOp then
            dmg := some rt.viewportDeviceRect

          -- Viewport- & focus-gated 12 fps (`83 ms`) spinner animation (`Orb #2892`)
          if model.ui.syncBusy && rt.windowFocused && !model.ui.sidebarHidden && model.ui.viewerSha.isNone then
            if nowMs >= model.lastSpinnerMs + 83 then
              model := { model with spinnerPhase := (model.spinnerPhase + 5) % 60, lastSpinnerMs := nowMs }
              dmg := some rt.viewportDeviceRect

          if !missingShas.isEmpty && !model.ui.demoMode && model.ui.daemonOnline then
            let inFlight ← inFlightThumbsRef.get
            let failed ← failedThumbsRef.get
            let mut batch : Array String := #[]
            for sha in missingShas do
              if batch.size < 32 && !inFlight.contains sha && !failed.contains sha then
                batch := batch.push sha
            if !batch.isEmpty then
              inFlightThumbsRef.modify fun s => batch.foldl (fun acc x => acc.insert x) s
              spawnCommand (.loadViewportThumbs batch.toList) qRef bankRef inFlightThumbsRef failedThumbsRef videoGenRef notify

          let prevZoomSeq ← lastZoomSeqRef.get
          if model.zoomSeq != prevZoomSeq then
            lastZoomSeqRef.set model.zoomSeq
            lastZoomMsRef.set nowMs
            if model.sharpenPending then
              let sgen ← sharpenTimerGenRef.modifyGet fun g => (g + 1, g + 1)
              let _ ← IO.asTask do
                IO.sleep 240
                if (← sharpenTimerGenRef.get) == sgen then notify
          else if model.sharpenPending && nowMs >= (← lastZoomMsRef.get) + 220 then
            match model.ui.viewerSha with
            | some sha =>
              let isVid := (findTileBySha model.ui.tiles sha).map (·.isVideo) |>.getD false
              if !isVid && model.ui.viewerZoomBps >= 15000 && model.viewerHiResSha != some sha && !model.ui.demoMode then
                model := { model with viewerHiResSha := some sha, sharpenPending := false,
                                      pendingCmds := model.pendingCmds ++ [.renderLightbox sha 3864 []] }
              else model := { model with sharpenPending := false }
            | none => model := { model with sharpenPending := false }

          if !model.pendingCmds.isEmpty then
            for c in model.pendingCmds do
              spawnCommand c qRef bankRef inFlightThumbsRef failedThumbsRef videoGenRef notify
            model := { model with pendingCmds := [] }
          let ups ← qRef.modifyGet (fun arr => (arr, #[]))
          if !ups.isEmpty then
            model := ups.foldl applyUpdateModel model
            let bank2 ← bankRef.get
            let prevComp2 ← lbCompRef.get
            let (lbComp2, nextStore2, bank2') := resolveSlot0Images prevComp2 model.ui bank2 model.viewerTexKey model.compSeq
            bankRef.set bank2'
            lbCompRef.set lbComp2
            imgStoreRef.set nextStore2
            let nextGen2 := (nextStore2[0]?).map (·.generation) |>.getD 0
            model := { model with
              bankSnap := bank2'
              lastPresentedImgGen := nextGen2
              currentImages := nextStore2
              lightboxComp := lbComp2 }
            dmg := some rt.viewportDeviceRect

          let prevSeq ← lastActSeqRef.get
          if model.activitySeq != prevSeq then
            lastActSeqRef.set model.activitySeq
            lastActMsRef.set nowMs
            if model.ui.viewerSha.isSome && model.ui.hudVisible && !model.ui.cropActive && !model.ui.inspectorOpen then
              let gen ← hudTimerGenRef.modifyGet fun g => (g + 1, g + 1)
              let _ ← IO.asTask do
                IO.sleep 2500
                if (← hudTimerGenRef.get) == gen then notify
          else if model.ui.viewerSha.isSome && model.ui.hudVisible && !model.ui.cropActive &&
                  !model.ui.inspectorOpen && !model.panDragging && !model.pinchActive &&
                  !model.zoomAnimActive && !model.videoScrubDragging &&
                  rt.hoveredEntity.isNone then
            if nowMs >= (← lastActMsRef.get) + 2400 then
              model := { model with ui := reduce model.ui (.setHudVisible false) }
              dmg := some rt.viewportDeviceRect
          return (model, dmg))
        (fun _ => true)
        paletteFocusChange
        (some wakeFd)
        (fun m => !m.pendingCmds.isEmpty)
        (animationVisible := fun rt =>
          let m := rt.app
          let st := m.ui
          let gDrag := rt.activeScrollbarDrag.any (·.regionId == Ui.idGridScroll)
          let sDrag := rt.activeScrollbarDrag.any (·.regionId == sidebarScrollId)
          let spinnerVis := st.syncBusy && rt.windowFocused && !st.sidebarHidden && st.viewerSha.isNone
          let gSb := if m.gridLimitSub > 0 then st.gridScrollbar else {}
          let sSb := if m.sidebarLimitSub > 0 then st.sidebarScrollbar else {}
          st.videoPlaying || m.zoomAnimActive ||
          needsFrameFromShell st.gridScroll gSb st.nowMs gDrag false spinnerVis false false false ||
          needsFrameFromShell st.sidebarScroll sSb st.nowMs sDrag false false false false false)
        (animationPeriodMs := fun rt =>
          let m := rt.app
          let st := m.ui
          if st.gridScroll.coasting || st.sidebarScroll.coasting || m.zoomAnimActive || st.videoPlaying then 8
          else if st.gridScrollbar.needsAnimationTick (m.gridLimitSub > 0) st.nowMs false ||
                  st.sidebarScrollbar.needsAnimationTick (m.sidebarLimitSub > 0) st.nowMs false then 16
          else 83)
        (images := fun m => (resolveSlot0Images m.lightboxComp m.ui m.bankSnap m.viewerTexKey m.compSeq).2.1)
        (cursorShape := fun rt =>
          let st := rt.app.ui
          if st.viewerSha.isNone && !st.sidebarHidden then
            let sh := { st.shellLayout with sidebarVisible := !st.sidebarHidden }
            if let some c := sh.cursorOverride rt.app.lastPointerX then
              some c
            else if st.kitContextMenu.isSome then some 4
            else match rt.hoveredEntity with
              | some hid =>
                if hid == Ui.widSearchInput then some 9
                else if hid == paletteCardHitId then some 1
                else some 4
              | none => some 1
          else if st.kitContextMenu.isSome then some 4
          else match rt.hoveredEntity with
            | some hid =>
              if hid == Ui.widSearchInput then some 9
              else if hid == paletteCardHitId || hid == Ui.idViewerInfoCard || hid == Ui.idTagBackdrop then some 1
              else some 4
            | none => some 1)
    let _ ← videoGenRef.modifyGet fun g => (g + 1, g + 1)
    closeExtraFonts extraFonts
    Runtime.shutdownRuntime rt
    return 0
  catch e =>
    IO.eprintln s!"folio-photos-desktop: cannot open Wayland window: {e}"
    return 1

end FolioDesktop

def main := FolioDesktop.main
