import FolioDesktop.State
/-!
# FolioDesktop.GridLayout — Pure Lean 4 justified masonry photo-row layout grouped by month (`0` FFI)

Places photos into justified horizontal rows grouped under `monthKey` (`YYYY-MM`) editorial headers
(rendered in `Michelangelus`), guaranteeing every tile has positive `(w, h)` and `x + w ≤ containerW`.
-/
namespace FolioDesktop

structure PlacedTile where
  sha256 : String
  tileIdx : Nat
  x : Nat
  y : Nat
  w : Nat
  h : Nat
  deriving DecidableEq, Repr, Inhabited

structure MonthHeader where
  monthKey : String
  label : String
  count : Nat
  y : Nat
  deriving DecidableEq, Repr, Inhabited

structure GridLayoutResult where
  headers : List MonthHeader
  tiles : List PlacedTile
  totalHeight : Nat
  deriving DecidableEq, Repr, Inhabited

/-- Format `YYYY-MM` into an editorial month heading like `"November 2026"`. -/
def formatMonthHeader (monthKey : String) : String :=
  match monthKey.splitOn "-" with
  | [yr, mo] =>
    let name := match mo with
      | "01" => "January"
      | "02" => "February"
      | "03" => "March"
      | "04" => "April"
      | "05" => "May"
      | "06" => "June"
      | "07" => "July"
      | "08" => "August"
      | "09" => "September"
      | "10" => "October"
      | "11" => "November"
      | "12" => "December"
      | _ => mo
    s!"{name} {yr}"
  | _ => if monthKey.isEmpty then "Undated" else monthKey

/-- Scale a tile's width for a given `targetH`, respecting 90°/270° rotation, ensuring
`1 ≤ w ≤ max 1 maxW`. -/
def scaledTileWidth (tile : PhotoTile) (targetH maxW : Nat) : Nat :=
  let (effW, effH) := tile.effectiveDims
  let safeH := max 1 effH
  let safeW := max 1 effW
  let raw := (safeW * max 1 targetH) / safeH
  let w1 := max 1 raw
  min w1 (max 1 maxW)

/-- Partition tiles into justified rows starting at `startY` that fit within `containerW` without
horizontal overflow, returning tiles with positive width and height. -/
def layoutJustifiedGridFrom (tiles : List PhotoTile) (startY targetH gap containerW startIdx : Nat) :
    List PlacedTile :=
  let rec go (rem : List PhotoTile) (curY curX idx : Nat) (acc : List PlacedTile) : List PlacedTile :=
    match rem with
    | [] => acc.reverse
    | t :: ts =>
      let w0 := scaledTileWidth t targetH containerW
      let w := min w0 containerW
      let fitsOnLine := curX == 0 || (curX + gap + w <= containerW)
      let (nx, ny) :=
        if fitsOnLine then
          (if curX == 0 then 0 else curX + gap, curY)
        else
          (0, curY + max 1 targetH + gap)
      let placed : PlacedTile :=
        { sha256 := t.sha256, tileIdx := idx, x := nx, y := ny, w := w, h := max 1 targetH }
      go ts ny (nx + w) (idx + 1) (placed :: acc)
  if containerW == 0 then []
  else go tiles startY 0 startIdx []

/-- Partition tiles into justified rows starting at `y = 0` within `containerW`. -/
def layoutJustifiedGrid (tiles : List PhotoTile) (targetH gap containerW : Nat) : List PlacedTile :=
  layoutJustifiedGridFrom tiles 0 targetH gap containerW 0

/-- Group consecutive tiles sharing the same `monthKey` (`YYYY-MM`) while preserving tile indices. -/
def groupByMonth (tiles : List PhotoTile) : List (String × Nat × List PhotoTile) :=
  let rec go (rem : List PhotoTile) (idx : Nat) (curKey : String) (curStart : Nat)
      (curAcc : List PhotoTile) (groups : List (String × Nat × List PhotoTile)) :
      List (String × Nat × List PhotoTile) :=
    match rem with
    | [] =>
      let final := if curAcc.isEmpty then groups else (curKey, curStart, curAcc.reverse) :: groups
      final.reverse
    | t :: ts =>
      if curAcc.isEmpty then
        go ts (idx + 1) t.monthKey idx [t] groups
      else if t.monthKey == curKey then
        go ts (idx + 1) curKey curStart (t :: curAcc) groups
      else
        go ts (idx + 1) t.monthKey idx [t] ((curKey, curStart, curAcc.reverse) :: groups)
  go tiles 0 "" 0 [] []

/-- Lay out tiles grouped by `monthKey` (`YYYY-MM`) headers into justified rows within `containerW`. -/
def layoutGroupedGrid (tiles : List PhotoTile) (targetH gap headerH sectionGap containerW : Nat) :
    GridLayoutResult :=
  if containerW == 0 then
    { headers := [], tiles := [], totalHeight := 0 }
  else
    let groups := groupByMonth tiles
    let rec go (rem : List (String × Nat × List PhotoTile)) (curY : Nat)
        (hAcc : List MonthHeader) (tAcc : List PlacedTile) : GridLayoutResult :=
      match rem with
      | [] =>
        { headers := hAcc.reverse, tiles := tAcc, totalHeight := curY }
      | (mk, startIdx, grp) :: rest =>
        let hdr : MonthHeader :=
          { monthKey := mk
            label := formatMonthHeader mk
            count := grp.length
            y := curY }
        let rowY := curY + headerH
        let placed := layoutJustifiedGridFrom grp rowY targetH gap containerW startIdx
        let sectionBottom := placed.foldl (fun acc p => max acc (p.y + p.h)) rowY
        let nextY := sectionBottom + sectionGap
        go rest nextY (hdr :: hAcc) (tAcc ++ placed)
    go groups 0 [] []

/-- Pure `O(log N)` lower-bound binary search over an array of `PlacedTile`s sorted by non-decreasing
`p.y + p.h`: returns the smallest index `i ≤ tiles.size` such that `tiles[i].y + tiles[i].h ≥ minBottomY`
(or `tiles.size` if all tiles lie strictly above `minBottomY`). -/
def firstVisibleTileIdxAux (tiles : Array PlacedTile) (minBottomY : Int)
    (lo hi : Nat) : Nat :=
  if h : lo < hi then
    let mid := lo + (hi - lo) / 2
    let p := tiles[mid]!
    if (p.y : Int) + (p.h : Int) < minBottomY then
      firstVisibleTileIdxAux tiles minBottomY (mid + 1) hi
    else
      firstVisibleTileIdxAux tiles minBottomY lo mid
  else lo
termination_by hi - lo
decreasing_by
  all_goals omega

def firstVisibleTileIdx (tiles : Array PlacedTile) (minBottomY : Int) : Nat :=
  firstVisibleTileIdxAux tiles minBottomY 0 tiles.size

end FolioDesktop
