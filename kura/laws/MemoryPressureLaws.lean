import MemoryPressure.Extraction

open Aeneas Aeneas.Std RustM CoreModels
open kura_laws.pressure

-- Multiplication saturates at u64::MAX before division rounds down.
private def recoveryThreshold (limit : Nat) : Nat :=
  min (2 ^ 64 - 1) (9 * limit) / 10

theorem recovery_bytes_exact (limit : U64) :
    ∃ result, recovery_bytes limit = ok result ∧ result.val = recoveryThreshold limit.val := by
  unfold recovery_bytes RECOVERY_NUMERATOR RECOVERY_DENOMINATOR
  let scaled := CoreModels.usaturating_mul limit (9#u64)
  change ∃ result, scaled / (10#u64) = ok result ∧ _
  obtain ⟨result, hdiv, hval⟩ := UScalar.div_spec scaled (y := 10#u64) (by decide)
  refine ⟨result, hdiv, ?_⟩
  have hscaled : scaled.val = min (2 ^ 64 - 1) (limit.val * 9) := by
    have hnum : (9#u64 : U64).bv.toNat = 9 := by decide
    have hbits : UScalarTy.U64.numBits = 64 := by decide
    unfold scaled CoreModels.usaturating_mul
    simp only [UScalar.val, BitVec.toNat_ofNat, hnum, UScalar.max, hbits]
    apply Nat.mod_eq_of_lt
    exact Nat.lt_of_le_of_lt (min_le_left ..) (by decide)
  simpa [hscaled, recoveryThreshold, Nat.mul_comm] using hval

-- Which tier may be reported at this sample, as disjoint numeric intervals.
private def allowed (current next : MemoryPressure) (sample soft hard : Nat) : Prop :=
  match current, next with
  | .Normal, .Normal => sample < soft
  | .Normal, .Constrained => soft ≤ sample ∧ sample < hard
  | .Normal, .Critical => hard ≤ sample
  | .Constrained, .Normal => sample ≤ recoveryThreshold soft
  | .Constrained, .Constrained => recoveryThreshold soft < sample ∧ sample < hard
  | .Constrained, .Critical => hard ≤ sample
  | .Critical, .Normal => sample ≤ recoveryThreshold soft
  | .Critical, .Constrained => recoveryThreshold soft < sample ∧ sample ≤ recoveryThreshold hard
  | .Critical, .Critical => recoveryThreshold hard < sample

private theorem recoveryThreshold_lt {limit : Nat} (h : 0 < limit) :
    recoveryThreshold limit < limit := by
  have hmin := min_le_right (2 ^ 64 - 1) (9 * limit)
  unfold recoveryThreshold
  omega

private theorem recoveryThreshold_mono {soft hard : Nat} (h : soft ≤ hard) :
    recoveryThreshold soft ≤ recoveryThreshold hard := by
  unfold recoveryThreshold
  exact Nat.div_le_div_right (min_le_min_left _ (Nat.mul_le_mul_left 9 h))

theorem transition_respects_thresholds (current : MemoryPressure) (sample soft hard : U64)
    (hsoft : 0 < soft.val) (horder : soft.val < hard.val) :
    ∃ next, transition current sample soft hard = ok next ∧
      allowed current next sample.val soft.val hard.val := by
  obtain ⟨rs, hrs, hsv⟩ := recovery_bytes_exact soft
  obtain ⟨rh, hrh, hhv⟩ := recovery_bytes_exact hard
  have hsoftRecovery := recoveryThreshold_lt hsoft
  have hhardRecovery := recoveryThreshold_mono (Nat.le_of_lt horder)
  cases current <;> simp only [transition, hrs, hrh, bind_tc_ok, ge_iff_le, UScalar.le_equiv, hsv, hhv]
  all_goals
    repeat' split
    all_goals
      refine ⟨_, rfl, ?_⟩
      simp only [allowed]
      omega

-- Keeping the same sampled byte count cannot cause tier oscillation.
theorem transition_stable_at_same_sample (current : MemoryPressure) (sample soft hard : U64)
    (hsoft : 0 < soft.val) (horder : soft.val < hard.val) :
    ∃ next, transition current sample soft hard = ok next ∧
      transition next sample soft hard = ok next := by
  obtain ⟨next, hnext, hin⟩ := transition_respects_thresholds current sample soft hard hsoft horder
  obtain ⟨again, hagain, hout⟩ := transition_respects_thresholds next sample soft hard hsoft horder
  have hs := recoveryThreshold_lt hsoft
  have hh := recoveryThreshold_lt (by omega : 0 < hard.val)
  have hmono := recoveryThreshold_mono (Nat.le_of_lt horder)
  refine ⟨next, hnext, ?_⟩
  have heq : again = next := by
    cases current <;> cases next <;> cases again <;> simp only [allowed] at hin hout <;>
      first | rfl | omega
  simpa [heq] using hagain

-- A successful elaboration alone does not rule out an admitted dependency.
run_cmd do
  for law in [``recovery_bytes_exact, ``transition_respects_thresholds,
      ``transition_stable_at_same_sample] do
    for axiomName in ← Lean.collectAxioms law do
      unless [``propext, ``Classical.choice, ``Quot.sound].contains axiomName do
        throwError "{law} depends on unexpected axiom {axiomName}"
