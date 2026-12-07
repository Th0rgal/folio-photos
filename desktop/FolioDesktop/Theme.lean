/-!
# FolioDesktop.Theme — Orb Obsidian (Dark) + Warm Paper (Light) palette tokens (`0` FFI)

Aligned pixel-for-pixel with the Orb Obsidian Dark, Warm Paper Light, and `#0B0B0C` pure darkroom
photography aesthetic, paired with the 3-font triad (`IBM Plex Sans`, `Michelangelus`, `Lilex`).
-/
namespace FolioDesktop

abbrev Color := UInt32 -- 0xRRGGBBAA

inductive ThemeMode where
  | dark
  | light
  deriving DecidableEq, Repr, Inhabited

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

def palette : ThemeMode → Palette
  | .dark =>
    { bg := 0x141414FF
      bgSidebar := 0x121313C7   -- exact Orb Linux sidebar opacity: 78% (199/255) over Hyprland blur
      surface := 0x1A1918FF
      surfaceElevated := 0x222224FF
      darkroom := 0x0B0B0CFF
      border := 0x2C2C2CFF
      borderSoft := 0xFFFFFF10
      rowHover := 0xD8D8D70E
      rowActive := 0xD8D8D718
      pillFill := 0xD8D8D712
      fgStrong := 0xECECEBFF
      fg := 0xD8D8D7FF
      fgMuted := 0x8E8E93FF
      fgSubtle := 0x68686CFF
      good := 0x199E70FF
      accent := 0x86AEE4FF
      amber := 0xD9B23AFF
      rose := 0xE53955FF
      bad := 0xE05D5DFF
      photoCornerPx := 5 }
  | .light =>
    { bg := 0xFFFFFFFF          -- canonical Orb Light canvas (`orbLightPalette.canvas`)
      bgSidebar := 0xF6F6F4B8   -- exact Orb Linux light sidebar opacity: 72% (184/255) over Hyprland blur
      surface := 0xF6F5F2FF
      surfaceElevated := 0xF1F0EDFF
      darkroom := 0x0B0B0CFF
      border := 0xE0DFD9FF
      borderSoft := 0xE8E7E2FF
      rowHover := 0x2424230B
      rowActive := 0xEAEAE8FF
      pillFill := 0x2424230F
      fgStrong := 0x101010FF
      fg := 0x242423FF
      fgMuted := 0x535250FF
      fgSubtle := 0x7B7A76FF
      good := 0x1E7A45FF
      accent := 0x2F6BD8FF
      amber := 0x876A0AFF
      rose := 0xD42E4BFF
      bad := 0xC0283AFF
      photoCornerPx := 5 }

structure FontStack where
  uiSans : String := "IBM Plex Sans"
  editorialSerif : String := "Michelangelus"
  metricsMono : String := "Lilex"
  deriving DecidableEq, Repr, Inhabited

def defaultFonts : FontStack := {}

end FolioDesktop
