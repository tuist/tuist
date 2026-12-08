defmodule Tuist.GitHistory.Workers.FileChangesBackfillWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: false

  alias Tuist.GitHistory
  alias Tuist.GitHistory.ClickHouseFileChanges
  alias Tuist.GitHistory.FileChanges
  alias Tuist.GitHistory.Repository
  alias Tuist.GitHistory.Workers.FileChangesBackfillWorker
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.CoverageFixtures

  test "moves a repository's file changes to PostgreSQL, where they read the same, and asks again for what wasn't written" do
    account = AccountsFixtures.user_fixture(preload: [:account]).account
    repo = CoverageFixtures.repository_id(account)
    Repo.update_all(from(r in Repository, where: r.id == ^repo), set: [file_changes_store: nil])

    CoverageFixtures.seed_history(
      account,
      [
        CoverageFixtures.commit("a", [], 0),
        CoverageFixtures.commit("b", ["a"], 1),
        CoverageFixtures.commit("c", ["b"], 2),
        CoverageFixtures.commit("f", ["b"], 3)
      ],
      branch_heads: [{"main", "c"}, {"feature", "f"}]
    )

    files = fn m -> Enum.map(m, fn {p, b} -> %{path: p, git_blob_id: b, mode: 0o100644} end) end
    GitHistory.record_listing(repo, "a", files.(%{"A.swift" => "a1", "B\ttab.swift" => "b1"}), files_count: 2)
    GitHistory.record_listing(repo, "b", files.(%{"A.swift" => "a2", "B\ttab.swift" => "b1"}), files_count: 2)
    GitHistory.record_listing(repo, "c", files.(%{"A.swift" => "a2"}), files_count: 1)

    GitHistory.record_listing(repo, "f", files.(%{"A.swift" => "a2", "B\ttab.swift" => "b9", "N.swift" => "n"}),
      files_count: 3
    )

    for sha <- ~w(a b c f), do: ClickHouseFileChanges.write(repo, sha)
    # Staged in ClickHouse, not written: the graph doesn't know it.
    GitHistory.record_listing(repo, "u", files.(%{"A.swift" => "a3"}), files_count: 1)
    before = for sha <- ~w(a b c f), into: %{}, do: {sha, GitHistory.commit_files(repo, sha)}
    diff_before = GitHistory.changed_files(repo, "c", "f")
    refute FileChanges.postgres?(repo)
    # One job per repository still in ClickHouse.
    assert :ok = perform_job(FileChangesBackfillWorker, %{})
    assert [%{args: %{"repository_id" => ^repo}} = job] = all_enqueued(worker: FileChangesBackfillWorker)
    assert :ok = perform_job(FileChangesBackfillWorker, job.args)

    assert FileChanges.postgres?(repo)
    assert GitHistory.missing_listings(repo, ["a", "u"]) == ["u"]
    after_ = for sha <- ~w(a b c f), into: %{}, do: {sha, GitHistory.commit_files(repo, sha)}
    assert before == after_
    assert GitHistory.changed_files(repo, "c", "f") == diff_before
    assert [%{path: "B\ttab.swift", from: nil, to: "b9"}, %{path: "N.swift"}] = diff_before
    assert FileChanges.backfill(repo) == :moved
  end
end
