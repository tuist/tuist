defmodule Tuist.Tests.Coverage.GapReasons do
  @moduledoc """
  Why some of a commit's reported coverage is unknown: the reasons its
  skipped tests (and the files no run compiled) could not be carried forward
  (`Tuist.Tests.Coverage.Reported`), or a scheme it measured that does not
  count (`Tuist.Tests.Coverage.Commits`), stored as a bitmask on
  `coverage_commits.gap_reasons`. The bitmask says which reasons occur, not
  how often; the tests behind each are computed again on demand.

  Bits are assigned once and never reused, so a stored mask keeps its meaning:
  append new reasons at the end.

  - `no_evidence`: the test has no per-test evidence in any ancestor run that
    collected evidence for its target (no `.coverageAttribution` trait, or
    the test didn't run there).
  - `collection_off`: no ancestor run collected evidence at all.
  - `not_linked`: ancestor runs collected evidence, but none of the test's
    target's tests recorded test-level evidence there, `own` or `external`
    (`test_case_runs.coverage_evidence`): the target doesn't link
    TestCoverageAttribution.
  - `test_failed`: the test failed in the run its evidence comes from.
  - `evidence_without_lines`: the evidence names files but not the lines.
  - `executed_file_changed`: a file the test executed changed since.
  - `tracked_file_changed`: a tracked file changed since.
  - `listing_missing`: the commit's or the source commit's file listing is
    missing, so what changed cannot be told.
  - `no_ancestor`: the commit has no repository or no ancestor run to carry
    from.
  - `unbuilt_file_changed`: a file an ancestor measured changed, and no run
    at the commit compiled it.
  - `unbuilt_file_unknown`: what the runs didn't compile is unknown (no
    listing, or no ancestor measured the schemes).
  - `unbuilt_file_uncarried`: a file no run at the commit compiled is
    unchanged, but some of what an ancestor covered in it wasn't carried,
    and not every test target that reaches it was skipped under the hash the
    ancestor ran it with.
  - `evidence_expired`: ancestor runs collected evidence, but no baseline
    that hasn't expired holds any of them
    (`Tuist.TestImpactAnalysis.Baseline`).
  - `overlapped`: an ancestor run recorded the test only as overlapping
    another test of its process (Swift Testing running in parallel), so
    nothing could be attributed to it.
  - `dirty_run_excluded`: no longer recorded. It meant a scheme's coverage
    only came from runs on a checkout with uncommitted changes, which didn't
    count then; they count like any other run now. Kept for the figures
    published before.
  - `target_without_history`: selective testing skipped a test target the
    commit's baseline did not execute, so which tests it holds is unknown. A target a passed
    baseline run built under the same hash without recording a test holds
    none, and isn't one.
  - `caller_selected_tests`: every run of a scheme executed only the tests
    its caller selected (`-only-testing`), so what the rest would have
    covered is unknown.
  - `uninstrumented_code`: a scheme's runs reused prebuilt code without
    coverage counters (a binary cache), and none of them ran every test from
    sources (`Tuist.Tests.Coverage.Instrumentation`).
  - `test_list_changed`: a skipped test target's test files changed since
    the commit's baseline, so which tests it holds now is unknown.
  - `run_data_unavailable`: some of a run's data never reached every
    database replica in time (`Tuist.Tests.Coverage.RunInputs`), so the
    commit was folded without it.
  - `missing_schemes`: nothing signalled the commit complete, and it lacks a
    scheme that the project's recent signalled commits all had
    (`Tuist.Tests.Coverage.Commits.complete_quiet/1`).
  """
  import Bitwise

  @reasons [
    :no_evidence,
    :collection_off,
    :not_linked,
    :test_failed,
    :evidence_without_lines,
    :executed_file_changed,
    :tracked_file_changed,
    :listing_missing,
    :no_ancestor,
    :unbuilt_file_changed,
    :unbuilt_file_unknown,
    :unbuilt_file_uncarried,
    :evidence_expired,
    :overlapped,
    :dirty_run_excluded,
    :target_without_history,
    :caller_selected_tests,
    :uninstrumented_code,
    :test_list_changed,
    :run_data_unavailable,
    :missing_schemes
  ]

  # What a reader can act on, in the order a commit's page lists them: each
  # group shares one explanation and one fix.
  @groups [
    missing_schemes: [:missing_schemes],
    uninstrumented: [:uninstrumented_code],
    caller_selected: [:caller_selected_tests],
    no_evidence: [:collection_off, :not_linked, :no_evidence, :overlapped],
    evidence_without_lines: [:evidence_without_lines],
    evidence_expired: [:evidence_expired],
    changed: [:executed_file_changed],
    unidentified_tests: [:tracked_file_changed, :test_list_changed, :target_without_history],
    unbuilt_files: [:unbuilt_file_changed, :unbuilt_file_uncarried],
    no_history: [:no_ancestor, :listing_missing, :unbuilt_file_unknown],
    test_failed: [:test_failed],
    run_data: [:run_data_unavailable],
    dirty: [:dirty_run_excluded]
  ]

  # A reason appended above must join a group, or the page would never say it.
  if Enum.sort(Enum.flat_map(@groups, &elem(&1, 1))) != Enum.sort(@reasons),
    do: raise(CompileError, description: "every gap reason must belong to exactly one group")

  @bits @reasons |> Enum.with_index() |> Map.new(fn {reason, index} -> {reason, 1 <<< index} end)

  @doc """
  The reasons grouped by what a reader can do about them, as
  `[{group, reasons}]` in the order a commit's page lists them, only the
  groups that occur.
  """
  def groups(reasons) do
    for {group, members} <- @groups, present = Enum.filter(members, &(&1 in reasons)), present != [] do
      {group, present}
    end
  end

  @doc "Every reason, in bit order."
  def all, do: @reasons

  @doc "The mask holding the given reasons."
  def encode(reasons), do: reasons |> Enum.uniq() |> Enum.reduce(0, &(Map.fetch!(@bits, &1) ||| &2))

  @doc "The reasons a mask holds, in bit order."
  def decode(mask) when is_integer(mask), do: Enum.filter(@reasons, &((mask &&& Map.fetch!(@bits, &1)) != 0))
end
