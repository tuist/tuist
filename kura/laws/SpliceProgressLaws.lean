import MemoryPressure.Extraction

open Aeneas Aeneas.Std RustM
open kura_laws.splice_progress

-- Use precisely the capacity left in the submission queue or pipe, but never
-- take more than the number of ready operations or bytes left in the range.
theorem bounded_count_exact (available limit : U64) :
    ∃ count, bounded_count available limit = ok count ∧
      count.val = min available.val limit.val := by
  unfold bounded_count
  simp only [UScalar.lt_equiv]
  split <;> rename_i h
  · exact ⟨available, rfl, (min_eq_left (Nat.le_of_lt h)).symm⟩
  · exact ⟨limit, rfl, (min_eq_right (Nat.le_of_not_gt h)).symm⟩

-- After a partial write, the pipe accounts for precisely the undrained tail.
-- The total stays within the range, and reaching the last byte empties the pipe.
theorem drain_preserves_range (length sent pending drained : U64)
    (hwithin : sent.val + pending.val ≤ length.val)
    (hcount : drained.val ≤ pending.val) :
    ∃ nextSent nextPending, apply_drain sent pending drained = ok (nextSent, nextPending) ∧
      nextSent.val = sent.val + drained.val ∧ nextPending.val = pending.val - drained.val ∧
      nextSent.val + nextPending.val = sent.val + pending.val ∧
      (nextSent.val = length.val → nextPending.val = 0) := by
  have hsum : sent.val + drained.val ≤ length.val := by omega
  have hmax : sent.val + drained.val ≤ U64.max := by
    rw [U64.max_eq]
    exact Nat.le_trans hsum length.le_max
  have hadd := UScalar.add_spec (x := sent) (y := drained)
  have hsub := UScalar.sub_spec (x := pending) (y := drained)
  cases ha : sent + drained with
  | fail e => cases e <;> simp [ha] at hadd; omega
  | div => simp [ha] at hadd
  | ok s =>
    have hs : s.val = sent.val + drained.val := by simpa [ha] using hadd
    cases hb : pending - drained with
    | fail e => cases e <;> simp [hb] at hsub; omega
    | div => simp [hb] at hsub
    | ok p =>
      have ⟨hp, _⟩ : p.val = pending.val - drained.val ∧ drained.val ≤ pending.val := by
        simpa [hb] using hsub
      refine ⟨s, p, by simp [apply_drain, ha, hb, bind_tc_ok], hs, hp, ?_, ?_⟩ <;> omega

run_cmd do
  for law in [``bounded_count_exact, ``drain_preserves_range] do
    for axiomName in ← Lean.collectAxioms law do
      unless [``propext, ``Classical.choice, ``Quot.sound].contains axiomName do
        throwError "{law} depends on unexpected axiom {axiomName}"
