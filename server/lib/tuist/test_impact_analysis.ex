defmodule Tuist.TestImpactAnalysis do
  @moduledoc """
  Coverage-based test selection: which of the tests in scope a run can skip
  because nothing they executed at the baseline changed.

  The baseline is the nearest ancestor with full runs of the scope
  (`Tuist.TestImpactAnalysis.Baselines`), whose tests are the ones in scope.
  A changed tracked file runs every test (`tracked_file_changed`,
  `Tuist.TestImpactAnalysis.TrackedFiles`). Otherwise each test is matched
  against its newest versions of content-addressed evidence
  (`Tuist.TestImpactAnalysis.TestEvidence`): a version matches when every
  file it executed has the same blob at the checkout. The newest
  confirmation of a matching version decides
  (`Tuist.TestImpactAnalysis.Decision`):

  1. `unaffected`: it passed there, so it's skipped;
  2. `failed_last_run`: it failed or was flaky there.

  A test no version matches is selected, explained by the version its
  baseline runs confirmed:

  3. `test_file_changed`: a test file of its suite changed;
  4. `impacted`: a file it or its suite's setup executed changed;
  5. `failed_last_run`: the baseline runs failed it;
  6. `no_evidence`: it has no evidence there.

  The order is code, versioned by `rules_version/0`, and every run records
  how many tests each rule decided (`rule_trace/1`).
  """

  # Bump when a rule's behaviour or the order changes, so a stored decision
  # can be traced to the rules that made it.
  @rules_version "5"

  @reasons [:test_file_changed, :failed_last_run, :no_evidence, :impacted, :unaffected]

  @doc "The version of the rules that decide a run."
  def rules_version, do: @rules_version

  @doc "Why a test is decided, in the rules' order."
  def reasons, do: @reasons

  @doc """
  The trace of a decision (`Decision.decide/4`): one `%{rule:, selected:,
  skipped:, verdict:}` per rule in order, the last one `done`.
  """
  def rule_trace(decisions) do
    counts = decisions |> Map.values() |> Enum.frequencies_by(&{&1.reason, &1.decision})
    last = length(@reasons) - 1

    @reasons
    |> Enum.with_index()
    |> Enum.map(fn {reason, i} ->
      %{
        rule: to_string(reason),
        selected: Map.get(counts, {reason, :selected}, 0),
        skipped: Map.get(counts, {reason, :skipped}, 0),
        verdict: if(i == last, do: "done", else: "continue")
      }
    end)
  end

  @doc "The trace of a run every test of which runs because a tracked file changed."
  def tracked_trace, do: [%{rule: "tracked_files", selected: 0, skipped: 0, verdict: "abort"}]
end
