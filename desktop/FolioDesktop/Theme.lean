import LeanUI.Kit.Theme
/-!
# FolioDesktop.Theme — `LeanUI.Kit.Theme` Operational + `#0B0B0C` Darkroom tokens (`0` FFI)

Consumes `LeanUI.Kit.Theme` directly:
- **Library Chrome**: `PresetKind.operational` — Dark `#121313` @ `78%` (`0xC7`) / Light `#F6F6F4` @ `86%` (`0xDB`)
  frosted sidebar over `100%` opaque `#141414` / `#FFFFFF` canvas, `1px` `#2C2C2C` / `#E0DFD9` borders.
- **Fullscreen Lightbox**: `PresetKind.darkroom` (`#0B0B0C` pure darkroom canvas).
- **Canonical 3-Font Triad**: `IBM Plex Sans` (UI), `Michelangelus` (editorial month headers), `Lilex` (`tnum` metrics).
-/
namespace FolioDesktop

abbrev Color := LeanUI.Color -- 0xRRGGBBAA
abbrev ThemeMode := LeanUI.Kit.Theme.ThemeMode

structure Palette where
  bg : Color
  bgSidebar : Color
  surface : Color
  surfaceElevated : Color
  darkroom : Color
  border : Color
  borderSoft : Color
  rowHover : Color
  rowActive : Color
  pillFill : Color
  fgStrong : Color
  fg : Color
  fgMuted : Color
  fgSubtle : Color
  good : Color
  accent : Color
  amber : Color
  rose : Color
  bad : Color
  photoCornerPx : Nat
  deriving DecidableEq, Repr, Inhabited

def kitTheme (mode : ThemeMode) (frosted : Bool := true) : LeanUI.Theme :=
  LeanUI.Kit.Theme.resolveTheme .operational mode frosted

def darkroomKitTheme : LeanUI.Theme :=
  LeanUI.Kit.Theme.resolveTheme .darkroom .dark false

def palette (mode : ThemeMode) : Palette :=
  let t := kitTheme mode true
  let p := t.palette
  match mode with
  | .dark =>
    { bg := p.canvas               -- 0x141414FF
      bgSidebar := p.sidebar       -- 0x121313C7 (78% frosted)
      surface := p.surface
      surfaceElevated := p.elevatedSurface
      darkroom := LeanUI.Kit.Theme.darkroomPalette.canvas -- 0x0B0B0CFF
      border := p.border           -- 0x2C2C2CFF
      borderSoft := p.borderSubtle
      rowHover := 0xD8D8D710
      rowActive := p.rowActive
      pillFill := 0xD8D8D714
      fgStrong := p.textStrong
      fg := p.textPrimary
      fgMuted := p.textMuted
      fgSubtle := p.textFaint
      good := p.success            -- 0x199E70FF
      accent := p.accent           -- 0x86AEE4FF
      amber := 0xD9B23AFF
      rose := 0xE53955FF
      bad := p.danger
      photoCornerPx := 5 }
  | .light =>
    { bg := p.canvas               -- 0xFFFFFFFF
      bgSidebar := p.sidebar       -- 0xF6F6F4DB (86% frosted!)
      surface := p.surface
      surfaceElevated := p.elevatedSurface
      darkroom := LeanUI.Kit.Theme.darkroomPalette.canvas -- 0x0B0B0CFF
      border := p.border           -- 0xE0DFD9FF
      borderSoft := p.borderSubtle
      rowHover := 0x2424230D
      rowActive := p.rowActive
      pillFill := 0x24242312
      fgStrong := p.textStrong
      fg := p.textPrimary
      fgMuted := p.textMuted
      fgSubtle := p.textFaint
      good := p.success            -- 0x1E7A45FF
      accent := p.accent           -- 0x2F6BD8FF
      amber := 0x876A0AFF
      rose := 0xD42E4BFF
      bad := p.danger
      photoCornerPx := 5 }

structure FontStack where
  uiSans : String := LeanUI.Kit.Theme.canonicalFonts.uiSans
  editorialSerif : String := LeanUI.Kit.Theme.canonicalFonts.editorialSerif
  metricsMono : String := LeanUI.Kit.Theme.canonicalFonts.metricsMono
  deriving DecidableEq, Repr, Inhabited

def defaultFonts : FontStack := {}

end FolioDesktop
