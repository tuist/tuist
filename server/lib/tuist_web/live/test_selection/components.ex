defmodule TuistWeb.TestSelection.Components do
  @moduledoc """
  The cells and words test selection shares across the Test Selection page,
  a test run's Selective Testing tab and a test case run's Selective
  Testing tab: a decision as a badge, the reasons behind it, a test's
  outcome, why an impact run fell back to default selective testing, and how
  a changed file changed.
  """
  use TuistWeb, :html
  use Noora

  attr :decision, :string, required: true

  def decision_cell(assigns) do
    ~H"""
    <.badge_cell
      label={decision_label(@decision)}
      color={decision_color(@decision)}
      icon={decision_icon(@decision)}
      style="light-fill"
    />
    """
  end

  attr :decision, :string, required: true
  attr :size, :string, default: "large"

  def decision_badge(assigns) do
    ~H"""
    <.badge
      label={decision_label(@decision)}
      color={decision_color(@decision)}
      style="light-fill"
      size={@size}
    >
      <:icon><.icon name={decision_icon(@decision)} /></:icon>
    </.badge>
    """
  end

  def decision_label("selected"), do: dgettext("dashboard_tests", "Selected")
  def decision_label("skipped"), do: dgettext("dashboard_tests", "Skipped")
  def decision_label(_decision), do: dgettext("dashboard_tests", "Unknown")

  defp decision_color("selected"), do: "primary"
  defp decision_color(_decision), do: "neutral"

  defp decision_icon("selected"), do: "player_play"
  defp decision_icon(_decision), do: "player_track_next"

  @doc "A test's reason, short enough for a table cell: the rule that decided it."
  def reason_label("test_file_changed"), do: dgettext("dashboard_tests", "Test file changed")
  def reason_label("failed_last_run"), do: dgettext("dashboard_tests", "Failed last run")
  def reason_label("no_evidence"), do: dgettext("dashboard_tests", "No evidence")
  def reason_label("impacted"), do: dgettext("dashboard_tests", "Executed a changed file")
  def reason_label("owned_without_evidence"), do: dgettext("dashboard_tests", "Uncovered file changed")
  def reason_label("undecided"), do: dgettext("dashboard_tests", "Undecided")
  def reason_label("unaffected"), do: dgettext("dashboard_tests", "No executed file changed")
  def reason_label("module_skipped"), do: dgettext("dashboard_tests", "Module skipped")
  def reason_label(reason), do: fallback_label(reason)

  @doc "A test's reason, as the sentence its page explains it with."
  def reason_description("test_file_changed", path),
    do:
      dgettext(
        "dashboard_tests",
        "%{path} is test code of its suite and changed since the baseline, so every test of the suite runs.", path: path)

  def reason_description("failed_last_run", _path),
    do:
      dgettext(
        "dashboard_tests",
        "Its newest run in the evidence window failed or flaked, so a past pass can't vouch for it."
      )

  def reason_description("no_evidence", _path),
    do:
      dgettext(
        "dashboard_tests",
        "No run in the evidence window recorded coverage evidence of its own for it, so Tuist can't tell what it depends on. That happens for a new test, a test that ran at the same time as others, or one whose runs don't record per-test coverage."
      )

  def reason_description("impacted", path),
    do:
      dgettext("dashboard_tests", "Its evidence shows it executed %{path}, which changed since, so it has to run again.",
        path: path
      )

  def reason_description("owned_without_evidence", path),
    do:
      dgettext(
        "dashboard_tests",
        "%{path} changed, no evidence includes it (a resource, a new file or one with only declarations), and its module can affect this test's module, so every test there runs.",
        path: path
      )

  def reason_description("undecided", _path),
    do: dgettext("dashboard_tests", "No rule decided it, so it runs: selection only skips what a rule proves unaffected.")

  def reason_description("unaffected", _path),
    do:
      dgettext(
        "dashboard_tests",
        "It passed in the baseline and none of the files it executed changed since, so running it again is not expected to add signal."
      )

  def reason_description("module_skipped", _path),
    do:
      dgettext(
        "dashboard_tests",
        "Selective testing found its module not changed since a passing run, so the module was skipped before coverage decided anything."
      )

  def reason_description(reason, _path), do: fallback_description(reason)

  @doc "Why an impact run fell back to default selective testing."
  def fallback_label("no_baseline"), do: dgettext("dashboard_tests", "No baseline")
  def fallback_label("baseline_too_old"), do: dgettext("dashboard_tests", "Baseline too far back")
  def fallback_label("no_baseline_evidence"), do: dgettext("dashboard_tests", "No baseline evidence")
  def fallback_label("history_unavailable"), do: dgettext("dashboard_tests", "History too shallow")
  def fallback_label("tracked_file_changed"), do: dgettext("dashboard_tests", "Tracked file changed")
  def fallback_label("dirty_checkout"), do: dgettext("dashboard_tests", "Uncommitted changes")
  def fallback_label("diff_too_large"), do: dgettext("dashboard_tests", "Diff too large")
  def fallback_label("diff_unavailable"), do: dgettext("dashboard_tests", "Diff unavailable")
  def fallback_label("commit_files_pending"), do: dgettext("dashboard_tests", "Commit files pending")
  def fallback_label("commit_files_unavailable"), do: dgettext("dashboard_tests", "Commit files not uploaded")
  def fallback_label("history_unknown"), do: dgettext("dashboard_tests", "Commit unknown")
  def fallback_label("run_policy_all_tests"), do: dgettext("dashboard_tests", "Full run")
  def fallback_label(reason), do: reason

  def fallback_description("no_baseline"),
    do:
      dgettext(
        "dashboard_tests",
        "No ancestor of this commit has a complete run of the requested scope on this platform."
      )

  def fallback_description("baseline_too_old"),
    do: dgettext("dashboard_tests", "The nearest baseline is more than 20 measured commits back.")

  def fallback_description("no_baseline_evidence"),
    do:
      dgettext(
        "dashboard_tests",
        "A complete run of the requested scope is recent enough to be the baseline, but none of its tests recorded per-test coverage, so Tuist can't tell what any of them depends on."
      )

  def fallback_description("history_unavailable"),
    do: dgettext("dashboard_tests", "The CLI couldn't fetch enough history to diff against the baseline in time.")

  def fallback_description("tracked_file_changed"),
    do:
      dgettext(
        "dashboard_tests",
        "A file that can affect any test without showing up in coverage changed, such as a dependency pin or build settings."
      )

  def fallback_description("dirty_checkout"),
    do:
      dgettext(
        "dashboard_tests",
        "The checkout had uncommitted changes, so the code under test isn't the commit's and coverage measured at the baseline can't narrow it."
      )

  def fallback_description("diff_too_large"),
    do: dgettext("dashboard_tests", "More than 5,000 files changed since the baseline.")

  def fallback_description("diff_unavailable"),
    do:
      dgettext(
        "dashboard_tests",
        "The changed files since the baseline couldn't be read: Tuist has neither the diff nor the files of both commits, usually because the baseline's files were never uploaded or have expired."
      )

  def fallback_description("commit_files_pending"),
    do:
      dgettext(
        "dashboard_tests",
        "Tuist was still storing the checked-out commit's files, so it couldn't diff them against the baseline."
      )

  def fallback_description("commit_files_unavailable"),
    do:
      dgettext(
        "dashboard_tests",
        "The checked-out commit's files couldn't be uploaded to Tuist, so it couldn't diff them against the baseline: the upload failed, or the repository's remote URL is unknown."
      )

  def fallback_description("history_unknown"),
    do:
      dgettext(
        "dashboard_tests",
        "Tuist's commit history has neither the checked-out commit nor its parents, so it couldn't look for a baseline."
      )

  def fallback_description("run_policy_all_tests"),
    do:
      dgettext(
        "dashboard_tests",
        "The project's branch rules ran every test on this branch, recording what each one executed when they needed fresh evidence."
      )

  def fallback_description(reason), do: reason

  @doc """
  What the run policy (`Tuist.TestImpactAnalysis.RunPolicy`) decided for a run,
  from the policy it kept: which tests ran and at what coverage level. `run`
  is the impact run: one the policy runs in full has skipped modules only when
  its client kept its module-hash skips, so not every test ran.
  """
  def policy_decision(%{"tests" => "all"}, %{reason: "run_policy_all_tests", skipped_modules: skipped})
      when skipped != %{}, do: dgettext("dashboard_tests", "Set to run every test, but skipped unchanged modules")

  def policy_decision(%{"tests" => "all", "coverage" => "test"}, _run),
    do: dgettext("dashboard_tests", "Ran every test and recorded what each one executed")

  def policy_decision(%{"tests" => "all"}, _run), do: dgettext("dashboard_tests", "Ran every test")
  def policy_decision(_policy, _run), do: dgettext("dashboard_tests", "Ran the tests the changes reach")

  @doc """
  The branch rules a run was decided by, as they were when it asked, each
  with its position, branches, mode and whether it's the one that matched.
  """
  def policy_rules(%{"rules" => rules} = policy) do
    rules
    |> Enum.with_index(1)
    |> Enum.map(fn {rule, position} ->
      %{
        position: position,
        branches: policy_branches_label(rule["branches"]),
        mode: TuistWeb.ProjectTestSelectionSettingsLive.mode_label(rule["mode"]),
        matched: position == policy["position"]
      }
    end)
  end

  def policy_rules(_policy), do: []

  defp policy_branches_label(["*"]), do: dgettext("dashboard_tests", "All other branches")
  defp policy_branches_label(branches), do: Enum.join(branches, ", ")

  @doc """
  Why the run policy decided what it did, with what its checks read. `run`
  is the impact run: when the policy selected but selection then fell back,
  it says so, since every test ran anyway.
  """
  def policy_reason(policy, %{outcome: "fallback", reason: reason}) when reason != "run_policy_all_tests",
    do:
      policy_reason(policy) <>
        " " <>
        dgettext("dashboard_tests", "Selection then fell back, so every test ran: %{reason}.",
          reason: fallback_label(reason)
        )

  def policy_reason(policy, _run), do: policy_reason(policy)

  defp policy_reason(%{"reason" => "rule", "mode" => "all"}),
    do: dgettext("dashboard_tests", "The branch rule always runs every test.")

  defp policy_reason(%{"reason" => "rule"}), do: dgettext("dashboard_tests", "The branch rule always selects tests.")

  defp policy_reason(%{"reason" => "no_baseline"}),
    do:
      dgettext(
        "dashboard_tests",
        "No earlier run of this scope could be the baseline, so there was no evidence to select from."
      )

  defp policy_reason(%{"reason" => "tracked_file_changed"}),
    do:
      dgettext(
        "dashboard_tests",
        "A tracked file changed since the baseline, and it can affect any test without showing up in coverage."
      )

  defp policy_reason(%{"reason" => "baseline_diverged"} = policy) do
    case changed_share(policy) do
      nil ->
        dgettext(
          "dashboard_tests",
          "More than 10% of the files the baseline measured changed, past which selection would pick most tests anyway."
        )

      share ->
        dgettext(
          "dashboard_tests",
          "%{share} of the files the baseline measured changed, more than the 10% past which selection would pick most tests anyway.",
          share: share
        )
    end
  end

  defp policy_reason(%{"reason" => "not_recorded_recently", "recorded_at" => "" <> at}),
    do:
      dgettext(
        "dashboard_tests",
        "No run recorded what each test executed in the last 24 hours. The last one did %{ago}.", ago: recorded_ago(at))

  defp policy_reason(%{"reason" => "not_recorded_recently"}),
    do: dgettext("dashboard_tests", "No run recorded what each test executed in the last 24 hours.")

  defp policy_reason(%{"reason" => "wide_reach", "reach_path" => "" <> path, "reach_tests" => tests} = policy)
       when is_integer(tests),
       do:
         dgettext(
           "dashboard_tests",
           "%{path} changed, and %{share} of the tests executed it. Past 25%, every run until the next recording would select them all.",
           path: path,
           share: share(tests, policy["evidence_tests"])
         )

  defp policy_reason(%{"reason" => "wide_reach"}),
    do:
      dgettext(
        "dashboard_tests",
        "A changed file was executed by more than 25% of the tests, so every run until the next recording would select them all."
      )

  defp policy_reason(%{"reason" => "evidence_recent", "mode" => mode} = policy) do
    lead =
      if mode == "all_record",
        do: dgettext("dashboard_tests", "It didn't record what each test executed because the evidence is fresh."),
        else: dgettext("dashboard_tests", "The evidence selection uses is fresh.")

    facts =
      case changed_share(policy) do
        nil ->
          dgettext("dashboard_tests", "A run recorded it %{ago}.", ago: recorded_ago(policy["recorded_at"]))

        share ->
          dgettext(
            "dashboard_tests",
            "A run recorded it %{ago}, and %{share} of the files the baseline measured changed.",
            ago: recorded_ago(policy["recorded_at"]),
            share: share
          )
      end

    lead <> " " <> facts
  end

  defp policy_reason(%{"reason" => reason}), do: reason

  defp changed_share(%{"changed_files" => changed, "measured_files" => measured})
       when is_integer(changed) and is_integer(measured) and measured > 0, do: share(changed, measured)

  defp changed_share(_policy), do: nil

  defp share(part, total) when is_integer(total) and total > 0,
    do:
      dgettext("dashboard_tests", "%{changed} of %{measured} (%{percent}%)",
        changed: part,
        measured: total,
        percent: Float.round(part / total * 100, 1)
      )

  defp share(part, _total), do: to_string(part)

  defp recorded_ago("" <> at) do
    case DateTime.from_iso8601(at) do
      {:ok, at, _offset} -> Tuist.Utilities.DateFormatter.from_now(at)
      _invalid -> at
    end
  end

  defp recorded_ago(_at), do: dgettext("dashboard_tests", "recently")

  @doc "The docs on a build system's tracked files, or the selective testing overview for one without a guide."
  def tracked_files_docs_url("xcode"), do: tracked_files_docs_url("generated-xcode-project", "#tracked-files")
  def tracked_files_docs_url("mix"), do: tracked_files_docs_url("elixir", "#tracked-files")
  def tracked_files_docs_url("gradle"), do: tracked_files_docs_url("gradle", "#tracked-files")
  def tracked_files_docs_url("cargo"), do: tracked_files_docs_url("rust", "#tracked-files")
  def tracked_files_docs_url(_build_system), do: "https://tuist.dev/en/docs/guides/features/selective-testing"

  defp tracked_files_docs_url(guide, anchor),
    do: "https://tuist.dev/en/docs/guides/features/selective-testing/#{guide}#{anchor}"

  @doc "The docs on a build system's coverage paths; nil for one without a guide."
  def coverage_paths_docs_url("xcode"), do: tracked_files_docs_url("generated-xcode-project", "#monorepos")
  def coverage_paths_docs_url("mix"), do: tracked_files_docs_url("elixir", "#monorepos")
  def coverage_paths_docs_url("cargo"), do: tracked_files_docs_url("rust", "#monorepos")
  def coverage_paths_docs_url("gradle"), do: tracked_files_docs_url("gradle", "#monorepos")
  def coverage_paths_docs_url(_build_system), do: nil

  @doc "Where a build system's projects configure their tracked files."
  def tracked_files_config("xcode"), do: "Tuist.swift"
  def tracked_files_config("mix"), do: "mix.exs"
  def tracked_files_config("gradle"), do: "settings.gradle.kts"
  def tracked_files_config("cargo"), do: "Cargo.toml"
  def tracked_files_config("bazel"), do: "tuist.toml"
  def tracked_files_config(_build_system), do: dgettext("dashboard_tests", "your project's Tuist configuration")

  # A changed file's status is the letter `git diff --raw` reports.
  def file_status_label("A"), do: dgettext("dashboard_tests", "Added")
  def file_status_label("D"), do: dgettext("dashboard_tests", "Deleted")
  def file_status_label(_status), do: dgettext("dashboard_tests", "Modified")

  def file_status("A"), do: "success"
  def file_status("D"), do: "error"
  def file_status(_status), do: "attention"

  @doc "Where a test sits: its target and suite."
  def test_location(%{module_name: module, suite_name: ""}), do: module
  def test_location(%{module_name: module, suite_name: suite}), do: "#{module} • #{suite}"
end
