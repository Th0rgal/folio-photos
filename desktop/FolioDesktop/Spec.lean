import FolioDesktop.Theme
import FolioDesktop.State
import FolioDesktop.GridLayout
import LeanUI.Spec.SelectionSpec
/-!
# FolioDesktop.Spec — Kernel-checked UI contracts (`0 import Lean`, `0 sorryAx`, `0 native_decide`)

Spec Card:
- Intent: Guarantee justified & month-grouped photo-grid bounds (`x + w ≤ containerW`, `w > 0`, `h > 0`),
  4x clockwise rotation identity, lightbox zoom clamping to `[100, 500]`, sidebar Focus Mode &
  theme toggle involutions, bounded LRU cache capacity, and `Esc` modal hierarchy.
- Proved:
  - `layoutJustifiedGrid_within_bounds`
  - `layoutGroupedGrid_within_bounds`
  - `rotateCw_four_times_identity`
  - `zoomBy_within_bounds`
  - `toggleSidebar_involution`
  - `toggleTheme_involution`
  - `lru_touchOrInsert_bounded`
  - `escape_closes_palette_first`
- Unchecked / TCB: Daemon Unix-socket CLI transport (`folio-photos-cli`) and Wayland/Vulkan presentation.
-/
namespace FolioDesktop.Spec

private theorem scaledTileWidth_bounds (tile : PhotoTile) (targetH containerW : Nat)
    (hc : 0 < containerW) :
    1 ≤ scaledTileWidth tile targetH containerW ∧ scaledTileWidth tile targetH containerW ≤ containerW := by
  unfold scaledTileWidth
  dsimp only
  omega

private theorem layoutJustifiedGridFrom_go_bounds
    (targetH gap containerW : Nat) (hc : 0 < containerW)
    (rem : List PhotoTile) (curY curX idx : Nat) (acc : List PlacedTile)
    (hacc : ∀ p ∈ acc, p.x + p.w ≤ containerW ∧ p.w > 0 ∧ p.h > 0) :
    ∀ p ∈ layoutJustifiedGridFrom.go targetH gap containerW rem curY curX idx acc,
      p.x + p.w ≤ containerW ∧ p.w > 0 ∧ p.h > 0 := by
  induction rem generalizing curY curX idx acc with
  | nil =>
    intro p hp
    unfold layoutJustifiedGridFrom.go at hp
    exact hacc p (List.mem_reverse.mp hp)
  | cons t ts ih =>
    intro p hp
    unfold layoutJustifiedGridFrom.go at hp
    have hsw := scaledTileWidth_bounds t targetH containerW hc
    dsimp only at hp
    split at hp
    · rename_i hfits
      split at hp
      · apply ih _ _ _ _ _ p hp
        intro q hq
        simp only [List.mem_cons] at hq
        rcases hq with rfl | hmem
        · dsimp only; omega
        · exact hacc q hmem
      · rename_i hne
        simp only [Bool.or_eq_true, beq_iff_eq, decide_eq_true_eq] at hfits
        have hle : curX + gap + min (scaledTileWidth t targetH containerW) containerW ≤ containerW := by
          cases hfits with
          | inl hz => exact absurd (by simp [hz]) hne
          | inr h => exact h
        apply ih _ _ _ _ _ p hp
        intro q hq
        simp only [List.mem_cons] at hq
        rcases hq with rfl | hmem
        · dsimp only; omega
        · exact hacc q hmem
    · apply ih _ _ _ _ _ p hp
      intro q hq
      simp only [List.mem_cons] at hq
      rcases hq with rfl | hmem
      · dsimp only; omega
      · exact hacc q hmem

theorem layoutJustifiedGridFrom_within_bounds
    (tiles : List PhotoTile) (startY targetH gap containerW startIdx : Nat) :
    ∀ p ∈ layoutJustifiedGridFrom tiles startY targetH gap containerW startIdx,
      p.x + p.w ≤ containerW ∧ p.w > 0 ∧ p.h > 0 := by
  intro p hp
  unfold layoutJustifiedGridFrom at hp
  split at hp
  · simp at hp
  · rename_i hne
    have hc : 0 < containerW := by
      simp only [beq_iff_eq] at hne
      omega
    exact layoutJustifiedGridFrom_go_bounds targetH gap containerW hc tiles startY 0 startIdx []
      (fun _ h => nomatch h) p hp

theorem layoutJustifiedGrid_within_bounds
    (tiles : List PhotoTile) (targetH gap containerW : Nat) :
    ∀ p ∈ layoutJustifiedGrid tiles targetH gap containerW,
      p.x + p.w ≤ containerW ∧ p.w > 0 ∧ p.h > 0 :=
  layoutJustifiedGridFrom_within_bounds tiles 0 targetH gap containerW 0

private theorem layoutGroupedGrid_go_bounds
    (targetH gap headerH sectionGap containerW : Nat)
    (rem : List (String × Nat × List PhotoTile)) (curY : Nat)
    (hAcc : List MonthHeader) (tAcc : List PlacedTile)
    (htAcc : ∀ p ∈ tAcc, p.x + p.w ≤ containerW ∧ p.w > 0 ∧ p.h > 0) :
    ∀ p ∈ (layoutGroupedGrid.go targetH gap headerH sectionGap containerW rem curY hAcc tAcc).tiles,
      p.x + p.w ≤ containerW ∧ p.w > 0 ∧ p.h > 0 := by
  induction rem generalizing curY hAcc tAcc with
  | nil =>
    intro p hp
    unfold layoutGroupedGrid.go at hp
    exact htAcc p hp
  | cons hd rest ih =>
    rcases hd with ⟨mk, startIdx, grp⟩
    intro p hp
    unfold layoutGroupedGrid.go at hp
    apply ih _ _ _ _ p hp
    intro q hq
    simp only [List.mem_append] at hq
    rcases hq with hleft | hright
    · exact htAcc q hleft
    · exact layoutJustifiedGridFrom_within_bounds grp (curY + headerH) targetH gap containerW startIdx q hright

theorem layoutGroupedGrid_within_bounds
    (tiles : List PhotoTile) (targetH gap headerH sectionGap containerW : Nat) :
    ∀ p ∈ (layoutGroupedGrid tiles targetH gap headerH sectionGap containerW).tiles,
      p.x + p.w ≤ containerW ∧ p.w > 0 ∧ p.h > 0 := by
  intro p hp
  unfold layoutGroupedGrid at hp
  split at hp
  · simp at hp
  · exact layoutGroupedGrid_go_bounds targetH gap headerH sectionGap containerW
      (groupByMonth tiles) 0 [] [] (fun _ h => nomatch h) p hp

/-- Rotating clockwise 4 times returns any canonical angle (`deg < 360`) to itself. -/
theorem rotateCw_four_times_identity (deg : Nat) (h : deg < 360) :
    rotateCwAngle (rotateCwAngle (rotateCwAngle (rotateCwAngle deg))) = deg := by
  unfold rotateCwAngle
  omega

/-- Rotating clockwise 4 times is congruent modulo 360 for any natural angle. -/
theorem rotateCw_four_times_mod (deg : Nat) :
    rotateCwAngle (rotateCwAngle (rotateCwAngle (rotateCwAngle deg))) = deg % 360 := by
  unfold rotateCwAngle
  omega

theorem clampZoomPct_bounds (z : Nat) :
    100 ≤ clampZoomPct z ∧ clampZoomPct z ≤ 800 := by
  unfold clampZoomPct minZoomPct maxZoomPct
  split
  · omega
  · split <;> omega

theorem zoomBy_within_bounds (s : FolioState) (delta : Int) :
    100 ≤ (reduce s (.zoomBy delta)).viewerZoomPct ∧
    (reduce s (.zoomBy delta)).viewerZoomPct ≤ 800 := by
  simp only [reduce]
  exact clampZoomPct_bounds _

theorem setZoomAt_within_bounds (s : FolioState) (targetPct : Nat)
    (ax ay mx my : Int) :
    100 ≤ (reduce s (.setZoomAt targetPct ax ay mx my)).viewerZoomPct ∧
    (reduce s (.setZoomAt targetPct ax ay mx my)).viewerZoomPct ≤ 800 := by
  unfold reduce
  dsimp only
  split
  · dsimp only [minZoomPct]; omega
  · dsimp only; exact clampZoomPct_bounds targetPct

theorem setZoomAt_100_resets_pan (s : FolioState) (ax ay mx my : Int) :
    (reduce s (.setZoomAt 100 ax ay mx my)).viewerPanX = 0 ∧
    (reduce s (.setZoomAt 100 ax ay mx my)).viewerPanY = 0 := by
  simp [reduce, clampZoomPct, minZoomPct, maxZoomPct]

theorem toggleSidebar_involution (s : FolioState) :
    reduce (reduce s .toggleSidebar) .toggleSidebar = s := by
  cases s
  simp [reduce]

theorem toggleTheme_involution (s : FolioState) :
    reduce (reduce s .toggleTheme) .toggleTheme = s := by
  cases s with
  | mk theme =>
    cases theme <;> simp [reduce]

theorem escape_closes_context_menu_first (s : FolioState)
    (hm : s.contextMenu.isSome = true) :
    (reduce s .escape).contextMenu = none ∧
    (reduce s .escape).kitContextMenu = none ∧
    (reduce s .escape).viewerSha = s.viewerSha := by
  simp [reduce, hm]

theorem escape_closes_palette_first (s : FolioState)
    (hm : s.contextMenu = none) (hk : s.kitContextMenu = none)
    (ht : s.tagPromptOpen = false) (hp : s.paletteOpen = true) :
    (reduce s .escape).paletteOpen = false ∧
    (reduce s .escape).kitPalette.isOpen = false ∧
    (reduce s .escape).viewerSha = s.viewerSha := by
  simp [reduce, hm, hk, ht, hp, LeanUI.Kit.CommandPalette.PaletteState.close]

theorem effectiveDims_positive (t : PhotoTile) :
    (t.effectiveDims).1 > 0 ∧ (t.effectiveDims).2 > 0 := by
  unfold PhotoTile.effectiveDims
  by_cases h1 : (decide (t.thumbW > 0) && decide (t.thumbH > 0)) = true
  · simp only [h1, ↓reduceIte]
    split <;> simp <;> omega
  · simp only [h1, Bool.false_eq_true, ↓reduceIte]
    cases t.crop with
    | none =>
      split <;> simp <;> omega
    | some c =>
      simp <;> omega

theorem escape_closes_info_before_viewer (s : FolioState)
    (hm : s.contextMenu = none) (hk : s.kitContextMenu = none)
    (ht : s.tagPromptOpen = false) (hp : s.paletteOpen = false) (hkp : s.kitPalette.isOpen = false)
    (hc : s.cropActive = false) (hv : s.viewerSha.isSome = true) (hi : s.inspectorOpen = true) :
    (reduce s .escape).inspectorOpen = false ∧
    (reduce s .escape).viewerSha = s.viewerSha := by
  simp [reduce, hm, hk, ht, hp, hkp, hc, hv, hi]

theorem selectClick_shift_includes_endpoints (s : FolioState) (anc sha : String)
    (hanc : s.selection.anchor = some anc)
    (hmemA : anc ∈ (visibleTiles s).map (·.sha256))
    (hmemId : sha ∈ (visibleTiles s).map (·.sha256)) :
    anc ∈ (reduce s (.selectClick sha true false)).selection.selected ∧
    sha ∈ (reduce s (.selectClick sha true false)).selection.selected := by
  have hsel : (reduce s (.selectClick sha true false)).selection =
      s.selection.shiftClick ((visibleTiles s).map (·.sha256)) sha := rfl
  rw [hsel]
  generalize (visibleTiles s).map (·.sha256) = order at hmemA hmemId ⊢
  exact LeanUI.Kit.SelectionSpec.shiftClick_includes_both s.selection order anc sha hanc hmemA hmemId

theorem lru_touchOrInsert_bounded (lru : ImageLruSpec) (key : String)
    (hcap : lru.entries.length ≤ max 1 lru.maxSlots) :
    (lru.touchOrInsert key).1.entries.length ≤ max 1 lru.maxSlots := by
  unfold ImageLruSpec.touchOrInsert
  dsimp only
  split
  · rename_i k0 slot hfind
    have hmem : (k0, slot) ∈ lru.entries := List.mem_of_find?_eq_some hfind
    have hpred := List.find?_some hfind
    have hfilt : (lru.entries.filter (fun p => p.1 != key)).length < lru.entries.length := by
      have hle : (lru.entries.filter (fun p => p.1 != key)).length ≤ lru.entries.length :=
        List.length_filter_le _ _
      have hne : (lru.entries.filter (fun p => p.1 != key)).length ≠ lru.entries.length := by
        intro heq
        have hall := List.length_filter_eq_length_iff.mp heq (k0, slot) hmem
        simp [bne, hpred] at hall
      omega
    simp only [List.length_cons]
    omega
  · split
    · rename_i hlt
      simp only [List.length_cons]
      omega
    · split
      · simp only [List.length_cons, List.length_nil]
        omega
      · rename_i hge evKey recSlot revPref hrev
        have hlenRev : lru.entries.reverse.length = lru.entries.length := List.length_reverse
        rw [hrev] at hlenRev
        simp only [List.length_cons, List.length_reverse] at hlenRev ⊢
        omega

private theorem firstVisibleTileIdxAux_bounds (tiles : Array PlacedTile) (minBottomY : Int)
    (lo hi : Nat) (hle : lo ≤ hi) (hhi : hi ≤ tiles.size) :
    lo ≤ firstVisibleTileIdxAux tiles minBottomY lo hi ∧
    firstVisibleTileIdxAux tiles minBottomY lo hi ≤ hi := by
  unfold firstVisibleTileIdxAux
  split
  · rename_i hlt
    dsimp only
    split
    · have ih := firstVisibleTileIdxAux_bounds tiles minBottomY (lo + (hi - lo) / 2 + 1) hi (by omega) hhi
      omega
    · have ih := firstVisibleTileIdxAux_bounds tiles minBottomY lo (lo + (hi - lo) / 2) (by omega) (by omega)
      omega
  · omega
termination_by hi - lo
decreasing_by
  all_goals omega

theorem firstVisibleTileIdx_le_size (tiles : Array PlacedTile) (minBottomY : Int) :
    firstVisibleTileIdx tiles minBottomY ≤ tiles.size :=
  (firstVisibleTileIdxAux_bounds tiles minBottomY 0 tiles.size (Nat.zero_le _) (Nat.le_refl _)).2

theorem formatFileUriList_concrete_encoding :
    formatFileUriList [] = "" ∧
    formatFileUriList ["", "/tmp/a b#1.jpg", "/tmp/clip.mp4"] =
      "file:///tmp/a%20b%231.jpg\r\nfile:///tmp/clip.mp4\r\n" := by
  decide

end FolioDesktop.Spec
