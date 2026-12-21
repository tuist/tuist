import MemoryPressure.Extraction

open Aeneas Aeneas.Std RustM CoreModels
open kura_laws

private theorem scalar_eq {ty} (x y : UScalar ty) : x = y ↔ x.val = y.val :=
  ⟨UScalar.val_eq_of_eq, UScalar.eq_of_val_eq⟩

private theorem subtract_exact {ty} (x y : UScalar ty) (h : y.val ≤ x.val) :
    ∃ z, x - y = ok z ∧ z.val = x.val - y.val := by
  have spec := UScalar.sub_spec (x := x) (y := y)
  cases result : x - y with
  | fail e => cases e <;> simp [result] at spec; omega
  | div => simp [result] at spec
  | ok z => exact ⟨z, rfl, (by simpa [result] using spec : _ ∧ y.val ≤ x.val).1⟩

private theorem add_exact (x y : U64) (h : x.val + y.val ≤ U64.max) :
    ∃ z, x + y = ok z ∧ z.val = x.val + y.val := by
  have spec := UScalar.add_spec (x := x) (y := y)
  cases result : x + y with
  | fail e => cases e <;> simp [result] at spec; omega
  | div => simp [result] at spec
  | ok z => exact ⟨z, rfl, by simpa [result] using spec⟩

theorem bounds_outside (start stop size : U64) (h : size.val ≤ start.val ∨ stop.val < start.val) :
    range.resolve_bounds start stop size = ok .Unsatisfiable := by
  unfold range.resolve_bounds
  simp only [ge_iff_le, UScalar.le_equiv, UScalar.lt_equiv]
  rcases h with h | h <;> simp [h]

theorem bounds_exact (start stop size : U64) (hstart : start.val < size.val)
    (hstop : start.val ≤ stop.val) :
    ∃ length, range.resolve_bounds start stop size = ok (.Partial ⟨start, length, true⟩) ∧
      length.val = min stop.val (size.val - 1) - start.val + 1 ∧
      0 < length.val ∧ start.val + length.val ≤ size.val := by
  have hone : (1#u64 : U64).val = 1 := by decide
  obtain ⟨last, hlast, hlastVal⟩ := subtract_exact size (1#u64) (by rw [hone]; omega)
  have hlastVal : last.val = size.val - 1 := by simpa only [hone] using hlastVal
  have hmax : size.val ≤ U64.max := by rw [U64.max_eq]; exact size.le_max
  have bound (lim : U64) (hlo : start.val ≤ lim.val) (hhi : lim.val ≤ last.val) :
      ∃ span length, lim - start = ok span ∧ span + (1#u64) = ok length ∧
        length.val = lim.val - start.val + 1 := by
    obtain ⟨span, hs, hspan⟩ := subtract_exact lim start hlo
    obtain ⟨length, hl, hv⟩ := add_exact span (1#u64) (by rw [hone]; omega)
    exact ⟨span, length, hs, hl, by simpa only [hspan, hone] using hv⟩
  unfold range.resolve_bounds
  simp only [ge_iff_le, UScalar.le_equiv, UScalar.lt_equiv, if_neg (Nat.not_le_of_lt hstart),
    if_neg (Nat.not_lt_of_ge hstop), hlast, bind_tc_ok]
  by_cases h : stop.val < last.val
  · obtain ⟨span, length, hs, hl, hv⟩ := bound stop hstop (Nat.le_of_lt h)
    refine ⟨length, ?_, ?_, by omega, by omega⟩
    · simp only [if_pos h, bind_tc_ok, hs, hl]
    · rw [← hlastVal, min_eq_left (Nat.le_of_lt h)]; exact hv
  · obtain ⟨span, length, hs, hl, hv⟩ := bound last (by omega) (Nat.le_refl _)
    refine ⟨length, ?_, ?_, by omega, by omega⟩
    · simp only [if_neg h, bind_tc_ok, hs, hl]
    · rw [← hlastVal, min_eq_right (Nat.le_of_not_gt h)]; exact hv

theorem suffix_exact (suffix size : U64) :
    if suffix.val = 0 ∨ size.val = 0 then range.resolve_suffix suffix size = ok .Unsatisfiable
    else ∃ start length, range.resolve_suffix suffix size = ok (.Partial ⟨start, length, true⟩) ∧
      length.val = min suffix.val size.val ∧ start.val + length.val = size.val := by
  have hzero : (0#u64 : U64).val = 0 := by decide
  unfold range.resolve_suffix
  simp only [scalar_eq, hzero, UScalar.lt_equiv]
  by_cases hs : suffix.val = 0 <;> by_cases hz : size.val = 0 <;> simp [hs, hz]
  by_cases h : suffix.val < size.val
  · obtain ⟨start, hr, hv⟩ := subtract_exact size suffix (Nat.le_of_lt h)
    exact ⟨start, suffix, by simp [h, hr, bind_tc_ok], (min_eq_left (Nat.le_of_lt h)).symm, by omega⟩
  · obtain ⟨start, hr, hv⟩ := subtract_exact size size (Nat.le_refl _)
    exact ⟨start, size, by simp [h, hr, bind_tc_ok], (min_eq_right (Nat.le_of_not_gt h)).symm, by omega⟩

theorem staging_prefix (buffered window input : Usize) (h : buffered.val ≤ window.val) :
    ∃ count, staging_plan.take_bytes buffered window input = ok count ∧
      count.val = min input.val (window.val - buffered.val) ∧
      buffered.val + count.val ≤ window.val ∧
      (buffered.val < window.val → 0 < input.val → 0 < count.val) := by
  obtain ⟨room, hr, hv⟩ := subtract_exact window buffered h
  unfold staging_plan.take_bytes
  simp only [hr, bind_tc_ok, UScalar.lt_equiv]
  by_cases hroom : input.val < room.val
  · exact ⟨input, if_pos hroom, by omega, by omega, by omega⟩
  · exact ⟨room, if_neg hroom, by omega, by omega, by omega⟩

-- Splitting off the selected bytes preserves the entire ordered payload, even
-- when a message crosses the window boundary. The syscall and Vec are outside Lean.
theorem staging_preserves_payload {α : Type} (buffered window input : Usize)
    (h : buffered.val ≤ window.val) (bytes : List α) (hin : bytes.length = input.val) :
    ∃ count, staging_plan.take_bytes buffered window input = ok count ∧
      (bytes.take count.val).length = count.val ∧
      bytes.take count.val ++ bytes.drop count.val = bytes := by
  obtain ⟨count, hc, hv, _, _⟩ := staging_prefix buffered window input h
  exact ⟨count, hc, by simp [hin, min_eq_left (by omega : count.val ≤ input.val)], List.take_append_drop ..⟩

theorem reservation_split (requested held : Usize) :
    ∃ first rest, charges.split requested held = ok (first, rest) ∧
      first.val = min requested.val held.val ∧ first.val + rest.val = requested.val ∧
      (rest.val > 0 → first.val = held.val) := by
  unfold charges.split
  simp only [UScalar.lt_equiv]
  by_cases h : requested.val < held.val
  · obtain ⟨rest, hr, hv⟩ := subtract_exact requested requested (Nat.le_refl _)
    exact ⟨requested, rest, by simp [h, hr, bind_tc_ok], by omega, by omega, by omega⟩
  · obtain ⟨rest, hr, hv⟩ := subtract_exact requested held (by omega)
    exact ⟨held, rest, by simp [h, hr, bind_tc_ok], by omega, by omega, by omega⟩

theorem backfill_underfilled (count total margin : Usize)
    (h : count.val = 0 ∨ count.val < total.val) :
    backfill.horizon_slot count total margin = ok .None := by
  have hzero : (0#usize : Usize).val = 0 := by decide
  unfold backfill.horizon_slot
  simp only [scalar_eq, hzero, UScalar.lt_equiv]
  rcases h with h | h <;> simp [h]

theorem backfill_capacity (count total : Usize) (evictee : core.option.Option U64) (cursor : U64) :
    backfill.capacity_complete count total evictee cursor =
      ok (match evictee with
        | .None => false
        | .Some stat => decide (total.val ≤ count.val ∧ cursor.val ≤ stat.val)) := by
  unfold backfill.capacity_complete
  simp only [UScalar.lt_equiv]
  by_cases h : count.val < total.val
  · cases evictee <;> simp [h, Nat.not_le_of_lt h]
  · cases evictee <;> simp [h, Nat.le_of_not_gt h, ge_iff_le]

private theorem version_key_exact (version : U64) :
    ∃ key, backfill_cursor.version_key version = ok key ∧ key.val = U64.max - version.val := by
  have hmax : (core.num.U64.MAX).val = U64.max := by rw [U64.max_eq]; rfl
  have hv : version.val ≤ U64.max := by rw [U64.max_eq]; exact version.le_max
  obtain ⟨key, hk, hkv⟩ := subtract_exact core.num.U64.MAX version (by rw [hmax]; exact hv)
  exact ⟨key, hk, by simpa only [hmax] using hkv⟩

-- The adapter writes this scalar big-endian. The fixed-width part of every
-- eligible key is strictly below the seek ceiling, regardless of its suffix.
theorem ascending_seek_includes_watermark (watermark : U64) :
    if watermark.val = 0 then backfill_cursor.ascending_ceiling watermark = ok .None
    else ∃ ceiling, backfill_cursor.ascending_ceiling watermark = ok (.Some ceiling) ∧
      ∀ version : U64, ∃ key, backfill_cursor.version_key version = ok key ∧
        (key.val < ceiling.val ↔ watermark.val ≤ version.val) := by
  have hzero : (0#u64 : U64).val = 0 := by decide
  have hone : (1#u64 : U64).val = 1 := by decide
  have hw : watermark.val ≤ U64.max := by rw [U64.max_eq]; exact watermark.le_max
  unfold backfill_cursor.ascending_ceiling
  simp only [scalar_eq, hzero]
  by_cases h : watermark.val = 0
  · simp only [if_pos h]
  · obtain ⟨prev, hprev, hp⟩ := subtract_exact watermark (1#u64) (by rw [hone]; omega)
    obtain ⟨ceiling, hc, hcv⟩ := version_key_exact prev
    simp only [if_neg h, hprev, hc, bind_tc_ok]
    refine ⟨ceiling, rfl, ?_⟩
    intro version
    obtain ⟨key, hk, hkv⟩ := version_key_exact version
    exact ⟨key, hk, by omega⟩

theorem resume_is_strict (order : core.option.Option core.cmp.Ordering) :
    backfill_cursor.before_cursor order = ok true ↔ order = .None ∨ order = .Some .Less := by
  cases order with
  | none => simp [backfill_cursor.before_cursor]
  | some order => cases order <;> simp [backfill_cursor.before_cursor]

theorem file_bounds_checked (base start length maxOffset : U64) :
    if base.val + start.val + length.val ≤ maxOffset.val then
      ∃ first stop, file_range.bounds base start length maxOffset = ok (.Some (first, stop)) ∧
        first.val = base.val + start.val ∧ stop.val = first.val + length.val ∧
        stop.val ≤ maxOffset.val ∧
        (∀ ty, (maxOffset.val : Int) ≤ IScalar.max ty →
          (UScalar.hcast ty first).val = (first.val : Int))
    else file_range.bounds base start length maxOffset = ok .None := by
  have hm : maxOffset.val ≤ U64.max := by rw [U64.max_eq]; exact maxOffset.le_max
  unfold file_range.bounds
  simp only [gt_iff_lt, UScalar.lt_equiv]
  by_cases hb : maxOffset.val < base.val
  · simp only [if_pos hb, if_neg (show ¬ base.val + start.val + length.val ≤ maxOffset.val by omega)]
  · obtain ⟨room, hr, hrv⟩ := subtract_exact maxOffset base (by omega)
    simp only [if_neg hb, hr, bind_tc_ok]
    by_cases hs : room.val < start.val
    · simp only [if_pos hs, if_neg (show ¬ base.val + start.val + length.val ≤ maxOffset.val by omega)]
    · obtain ⟨first, hf, hfv⟩ := add_exact base start (by omega)
      obtain ⟨tail, ht, htv⟩ := subtract_exact maxOffset first (by omega)
      simp only [if_neg hs, hf, ht, bind_tc_ok]
      by_cases hl : tail.val < length.val
      · simp only [if_pos hl, if_neg (show ¬ base.val + start.val + length.val ≤ maxOffset.val by omega)]
      · obtain ⟨stop, he, hev⟩ := add_exact first length (by omega)
        simp only [if_neg hl, he, bind_tc_ok,
          if_pos (show base.val + start.val + length.val ≤ maxOffset.val by omega)]
        refine ⟨first, stop, rfl, hfv, hev, by omega, ?_⟩
        intro ty hSigned
        have hcast := UScalar.hcast_inBounds_spec ty first (by omega)
        simpa only [lift, WP.spec_ok] using hcast

-- The syscall may report fewer bytes than requested. Every such completion
-- advances by at most the part of the file range remaining in this call.
theorem file_chunk_progress (offset stop limit : U64) (h : offset.val ≤ stop.val) :
    ∃ chunk, file_range.chunk offset stop limit = ok chunk ∧
      chunk.val = min (stop.val - offset.val) limit.val ∧
      (∀ completed : Nat, completed ≤ chunk.val → offset.val + completed ≤ stop.val) := by
  obtain ⟨remaining, hr, hv⟩ := subtract_exact stop offset h
  unfold file_range.chunk
  simp only [hr, bind_tc_ok, UScalar.lt_equiv]
  by_cases hlt : remaining.val < limit.val
  · exact ⟨remaining, if_pos hlt, by omega, by omega⟩
  · exact ⟨limit, if_neg hlt, by omega, by omega⟩

theorem full_ring_horizon (count total margin : Usize) (hc : 0 < count.val)
    (ht : total.val ≤ count.val) (hm : margin.val ≤ 100) :
    ∃ slot, backfill.horizon_slot count total margin = ok (.Some slot) ∧
      slot.val = min (count.val - count.val * margin.val / 100) (count.val - 1) ∧
      slot.val < count.val ∧ (count.val * margin.val / 100 = 0 → slot.val = count.val - 1) := by
  have hzero : (0#usize : Usize).val = 0 := by decide
  have hone : (1#usize : Usize).val = 1 := by decide
  have hundred : (100#u128 : U128).val = 100 := by decide
  have hfit : Usize.max ≤ U64.max := by
    rcases Usize.bounds_eq with h | h
    · rw [h, U32.max_eq, U64.max_eq]; decide
    · rw [h]
  rw [U64.max_eq] at hfit
  have countFit : count.val ≤ Usize.max := by scalar_tac
  let wideCount := UScalar.cast .U128 count
  let wideMargin := UScalar.cast .U128 margin
  have wideCountValue : wideCount.val = count.val :=
    UScalar.cast_val_mod_pow_of_inBounds_eq _ _ (by change count.val < 2^128; omega)
  have wideMarginValue : wideMargin.val = margin.val :=
    UScalar.cast_val_mod_pow_of_inBounds_eq _ _ (by change margin.val < 2^128; omega)
  have productBound := Nat.mul_le_mul_left count.val hm
  have hprod : wideCount.val * wideMargin.val ≤ U128.max := by
    rw [wideCountValue, wideMarginValue, U128.max_eq]
    omega
  have spec := UScalar.mul_spec (x := wideCount) (y := wideMargin)
    (by simpa only [UScalar.max_UScalarTy_U128_eq] using hprod)
  cases hp : wideCount * wideMargin with
  | fail e => simp [hp] at spec
  | div => simp [hp] at spec
  | ok product =>
    have hproduct : product.val = count.val * margin.val := by
      simpa [hp, wideCountValue, wideMarginValue] using spec
    obtain ⟨quota, hquota, hq⟩ := UScalar.div_spec product (y := 100#u128) (by rw [hundred]; decide)
    have hqv : quota.val = count.val * margin.val / 100 := by simpa only [hproduct, hundred] using hq
    have hqc : quota.val ≤ count.val := by
      rw [hqv]
      exact Nat.div_le_of_le_mul (by simpa only [Nat.mul_comm 100 count.val] using productBound)
    let marginSegments := UScalar.cast .Usize quota
    have hmv : marginSegments.val = quota.val := by
      have cast := UScalar.cast_inBounds_spec .Usize quota (by rw [UScalar.max_USize_eq]; omega)
      simpa only [lift, WP.spec_ok] using cast
    obtain ⟨boundary, hb, hbv⟩ := subtract_exact count marginSegments (by omega)
    obtain ⟨last, hl, hlv⟩ := subtract_exact count (1#usize) (by rw [hone]; omega)
    unfold backfill.horizon_slot
    simp only [scalar_eq, hzero, UScalar.lt_equiv, if_neg (Nat.ne_of_gt hc),
      if_neg (Nat.not_lt_of_ge ht), lift, bind_tc_ok,
      show UScalar.cast .U128 count = wideCount from rfl,
      show UScalar.cast .U128 margin = wideMargin from rfl, hp, hquota,
      show UScalar.cast .Usize quota = marginSegments from rfl, hb, hl]
    by_cases hs : boundary.val < last.val
    · exact ⟨boundary, if_pos hs, by omega, by omega, by omega⟩
    · exact ⟨last, if_neg hs, by omega, by omega, by omega⟩

theorem horizon_respects_watermark (horizon watermark : core.option.Option U64) :
    backfill.lower_bound horizon watermark = ok (match horizon, watermark with
      | .Some h, .Some w => .Some (max h w)
      | .None, w => w
      | h, .None => h) := by
  cases horizon <;> cases watermark <;> simp only [backfill.lower_bound]
  rename_i h w
  by_cases hlt : h < w
  · rw [if_pos hlt, max_eq_right (le_of_lt hlt)]
  · rw [if_neg hlt, max_eq_left (le_of_not_gt hlt)]

run_cmd do
  for law in [``bounds_outside, ``bounds_exact, ``suffix_exact, ``staging_prefix,
      ``staging_preserves_payload, ``reservation_split, ``backfill_underfilled, ``backfill_capacity,
      ``ascending_seek_includes_watermark, ``resume_is_strict, ``file_bounds_checked,
      ``file_chunk_progress, ``full_ring_horizon, ``horizon_respects_watermark] do
    for axiomName in ← Lean.collectAxioms law do
      unless [``propext, ``Classical.choice, ``Quot.sound].contains axiomName do
        throwError "{law} depends on unexpected axiom {axiomName}"
