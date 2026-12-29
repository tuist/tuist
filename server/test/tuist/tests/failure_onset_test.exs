defmodule Tuist.Tests.FailureOnsetTest do
  use ExUnit.Case, async: true

  alias Tuist.Tests.FailureOnset

  defp run(id, status, sha, minute) do
    %{id: id, status: status, git_commit_sha: sha, ran_at: NaiveDateTime.add(~N[2026-12-01 12:00:00], minute, :minute)}
  end

  describe "resolve/1" do
    test "is nil when the latest run passed, regardless of input order" do
      assert FailureOnset.resolve([run("p2", "success", "c2", 20), run("f1", "failure", "c1", 10)]) == nil
      assert FailureOnset.resolve([run("f1", "failure", "c1", 10), run("p2", "success", "c2", 20)]) == nil
    end

    test "is nil without compared runs" do
      assert FailureOnset.resolve([run("s1", "skipped", "c1", 10)]) == nil
    end

    test "the last pass is the nearest one before the failing stretch, not an older one" do
      result =
        FailureOnset.resolve([
          run("f0", "failure", "c0", 0),
          run("f3", "failure", "c3", 30),
          run("p1", "success", "c1", 10),
          run("f2", "failure", "c2", 20)
        ])

      assert %{outcome: :started, compared_runs: 4, latest: %{id: "f3"}} = result
      assert result.last_pass.id == "p1"
      assert result.first_failure.id == "f2"
    end

    test "skipped runs are neither passes nor failures" do
      result =
        FailureOnset.resolve([
          run("f2", "failure", "c2", 20),
          run("s1", "skipped", "c1", 10),
          run("p0", "success", "c0", 0)
        ])

      assert %{outcome: :started, compared_runs: 2, last_pass: %{id: "p0"}} = result
    end

    test "failing in every compared run has no earlier pass and reports the oldest failure" do
      result =
        FailureOnset.resolve([
          run("f2", "failure", "c2", 20),
          run("f1", "failure", "c1", 10),
          run("f0", "failure", "c0", 0)
        ])

      assert %{outcome: :no_earlier_pass, last_pass: nil, compared_runs: 3, first_failure: %{id: "f0"}} = result
    end

    test "a commit that passed and then failed in the stretch is inconsistent and names that commit" do
      result =
        FailureOnset.resolve([
          run("p0", "success", "c0", 0),
          run("p2", "success", "c2", 10),
          run("f2", "failure", "c2", 20),
          run("f3", "failure", "c3", 30)
        ])

      # The pass it shows is on the flaky commit, not the earlier pass on c0.
      assert %{outcome: :inconsistent, flaky_commit: "c2", last_pass: %{id: "p2"}, first_failure: %{id: "f2"}} = result
    end

    test "a pass on a commit that did not fail in the stretch is not inconsistent" do
      result =
        FailureOnset.resolve([
          run("p1", "success", "c1", 5),
          run("f1", "failure", "c1", 10),
          run("p2", "success", "c2", 20),
          run("f3", "failure", "c3", 30)
        ])

      assert %{outcome: :started, last_pass: %{id: "p2"}, first_failure: %{id: "f3"}} = result
    end
  end
end
