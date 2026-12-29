import MemoryPressure.Extraction

open Aeneas Aeneas.Std RustM CoreModels
open kura_laws.action_cache_cascade

/-!
One eviction chunk of the action-cache cascade (`Store::stage_action_cache_cascade_for_blob`),
as a fold over the reverse rows `(entry, blob)` of the blobs it evicts. Every row is deleted
unconditionally before the decision, so only the entries cascaded and the reads matter.

`read e` is what one read of entry `e` finds and `refs e b` whether its decoded result
references blob `b`. Both are fixed for the chunk: the cascade drops its memo at every commit
(`cascade.kept.clear()`), and nothing is staged from a read older than the latest commit.
-/

/-- What the extracted `needs_read` returns, proved below. -/
private def readsUnder (m : Memo) : Bool :=
  match m with
  | .Unseen => true
  | _ => false

/-- What the extracted `step` returns, proved below. -/
private def stepFor (e : EntryRead) : RowStep :=
  match e with
  | .OtherRegion => .Keep
  | .Local => .Decode
  | _ => .RowOnly

theorem needs_read_exact (m : Memo) : needs_read m = ok (readsUnder m) := by
  cases m <;> simp [needs_read, readsUnder]

theorem step_exact (e : EntryRead) : step e = ok (stepFor e) := by
  cases e <;> simp [step, stepFor]

structure Chunk (E : Type) where
  cascaded : List E := []
  kept : List E := []
  reads : List E := []

variable {E B : Type} [DecidableEq E] (read : E → EntryRead) (refs : E → B → Bool)

private def memo (s : Chunk E) (e : E) : Memo :=
  if e ∈ s.cascaded then .Cascaded else if e ∈ s.kept then .Kept else .Unseen

/-- The cascade with the fix: it decides as the extracted `needs_read` and `step` do. -/
def newRow (s : Chunk E) (row : E × B) : Chunk E :=
  let (e, b) := row
  if readsUnder (memo s e) then
    let s := { s with reads := s.reads ++ [e] }
    match stepFor (read e) with
    | .RowOnly => s
    | .Keep => { s with kept := e :: s.kept }
    | .Decode => if refs e b then { s with cascaded := e :: s.cascaded } else s
  else s

/-- The cascade before the fix: only cascaded entries are remembered, and an entry another
region wrote is re-read for every row, then left in place. -/
def oldRow (s : Chunk E) (row : E × B) : Chunk E :=
  let (e, b) := row
  if e ∈ s.cascaded then s
  else
    let s := { s with reads := s.reads ++ [e] }
    match read e with
    | .Local => if refs e b then { s with cascaded := e :: s.cascaded } else s
    | _ => s

private theorem same_cascade_from (rows : List (E × B)) (s t : Chunk E)
    (hc : s.cascaded = t.cascaded) (hk : ∀ e ∈ s.kept, read e = .OtherRegion) :
    (rows.foldl (newRow read refs) s).cascaded = (rows.foldl (oldRow read refs) t).cascaded := by
  induction rows generalizing s t with
  | nil => exact hc
  | cons row rows ih =>
    obtain ⟨e, b⟩ := row
    simp only [List.foldl_cons]
    apply ih
    · by_cases hin : e ∈ s.cascaded
      · have hin' : e ∈ t.cascaded := hc ▸ hin
        simp [newRow, oldRow, memo, readsUnder, hin', hc]
      · have hin' : e ∉ t.cascaded := hc ▸ hin
        by_cases hkept : e ∈ s.kept
        · have hr := hk e hkept
          simp [newRow, oldRow, memo, readsUnder, hin', hkept, hr, hc]
        · cases hr : read e <;> by_cases hb : refs e b <;>
            simp [newRow, oldRow, memo, readsUnder, stepFor, hin', hkept, hr, hb, hc]
    · intro x hx
      by_cases hin : e ∈ s.cascaded
      · simp [newRow, memo, readsUnder, hin] at hx
        exact hk x hx
      · by_cases hkept : e ∈ s.kept
        · simp [newRow, memo, readsUnder, hin, hkept] at hx
          exact hk x hx
        · cases hr : read e <;> by_cases hb : refs e b <;>
            simp [newRow, memo, readsUnder, stepFor, hin, hkept, hr, hb] at hx <;>
            first
            | exact hk x hx
            | (rcases hx with rfl | hx
               · exact hr
               · exact hk x hx)

/-- The fix cascades exactly the entries the old cascade did, in the same order. -/
theorem kept_entries_cascade_the_same (rows : List (E × B)) :
    (rows.foldl (newRow read refs) {}).cascaded = (rows.foldl (oldRow read refs) {}).cascaded :=
  same_cascade_from read refs rows {} {} rfl (by simp)

/-- What the fix keeps true of an entry another region wrote, row after row. -/
private def ReadOnce (s : Chunk E) (e : E) : Prop :=
  e ∉ s.cascaded ∧ (s.reads.count e = 0 ∨ e ∈ s.kept) ∧ s.reads.count e ≤ 1

private theorem new_row_reads_once (s : Chunk E) (row : E × B) (e : E)
    (hr : read e = .OtherRegion) (h : ReadOnce s e) :
    ReadOnce (newRow read refs s row) e := by
  obtain ⟨e', b⟩ := row
  obtain ⟨hc, hz, hle⟩ := h
  by_cases he : e' = e
  · subst he
    by_cases hk : e' ∈ s.kept
    · simp [ReadOnce, newRow, memo, readsUnder, hc, hk, hle]
    · have h0 : s.reads.count e' = 0 := by tauto
      simp [ReadOnce, newRow, memo, readsUnder, stepFor, hc, hk, hr, h0, List.count_append]
  · have hne : e ≠ e' := Ne.symm he
    have hcount : (s.reads ++ [e']).count e = s.reads.count e := by
      simp [List.count_append, he]
    simp only [ReadOnce, newRow]
    by_cases hu : readsUnder (memo s e') = true
    · cases hre : read e' <;> simp only [hu, if_true, stepFor] <;> (try split) <;> simp_all
    · simp only [hu]
      exact ⟨hc, hz, hle⟩

/-- With the fix, an entry another region wrote is read at most once per chunk,
however many of its blobs the chunk evicts. -/
theorem kept_entry_read_once (rows : List (E × B)) (e : E) (hr : read e = .OtherRegion) :
    (rows.foldl (newRow read refs) {}).reads.count e ≤ 1 := by
  suffices h : ∀ s : Chunk E, ReadOnce s e → ReadOnce (rows.foldl (newRow read refs) s) e from
    (h {} (by simp [ReadOnce])).2.2
  induction rows with
  | nil => exact fun _ h => h
  | cons row rows ih => exact fun s h => ih _ (new_row_reads_once read refs s row e hr h)

private theorem old_row_reads (t : Chunk E) (row : E × B) (e : E)
    (hr : read e = .OtherRegion) (hc : e ∉ t.cascaded) :
    e ∉ (oldRow read refs t row).cascaded ∧
      (oldRow read refs t row).reads.count e = t.reads.count e + if row.1 = e then 1 else 0 := by
  obtain ⟨e', b⟩ := row
  by_cases he : e' = e
  · subst he
    simp [oldRow, hc, hr, List.count_append]
  · have hne : e ≠ e' := Ne.symm he
    simp only [oldRow]
    by_cases hin : e' ∈ t.cascaded
    · simp [hin, hc, he]
    · cases hre : read e' <;> simp only [hin, if_false] <;> (try split) <;>
        simp_all [List.count_append]

/-- Before the fix, the same entry was read once for every one of its rows in the chunk:
F reads for an entry whose F referenced blobs share a segment, F² across the cascade. -/
theorem old_kept_entry_read_every_row (rows : List (E × B)) (e : E)
    (hr : read e = .OtherRegion) :
    (rows.foldl (oldRow read refs) {}).reads.count e = rows.countP (fun row => row.1 = e) := by
  suffices h : ∀ t : Chunk E, e ∉ t.cascaded →
      (rows.foldl (oldRow read refs) t).reads.count e =
        t.reads.count e + rows.countP (fun row => row.1 = e) by
    simpa using h {} (by simp)
  induction rows with
  | nil => simp
  | cons row rows ih =>
    intro t hc
    obtain ⟨hc', hcount⟩ := old_row_reads read refs t row e hr hc
    rw [List.foldl_cons, ih _ hc', hcount, List.countP_cons]
    by_cases he : row.1 = e <;> simp [he]; omega

run_cmd do
  for law in [``needs_read_exact, ``step_exact, ``kept_entries_cascade_the_same, ``kept_entry_read_once,
      ``old_kept_entry_read_every_row] do
    for axiomName in ← Lean.collectAxioms law do
      unless [``propext, ``Classical.choice, ``Quot.sound].contains axiomName do
        throwError "{law} depends on unexpected axiom {axiomName}"
