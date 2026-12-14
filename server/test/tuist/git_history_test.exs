defmodule Tuist.GitHistoryTest do
  use TuistTestSupport.Cases.DataCase, async: true

  alias Tuist.GitHistory
  alias Tuist.Leases
  alias Tuist.Projects
  alias Tuist.Repo
  alias Tuist.Tests.CoverageCommit
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.CoverageFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  setup do
    account = AccountsFixtures.user_fixture(preload: [:account]).account
    project = ProjectsFixtures.project_fixture(account_id: account.id)
    %{account: account, project: project, repository: GitHistory.repository_id(account.id, "git@github.com:acme/app.git")}
  end

  defp generations(repository) do
    from(c in GitHistory.Commit, where: c.repository_id == ^repository, select: {c.sha, c.generation})
    |> Repo.all()
    |> Map.new()
  end

  # A linear history a → b → c → d (d newest) with a side branch e off b,
  # and a merge commit m of e into d.
  defp commit(sha, parents, minutes) do
    %{sha: sha, parents: parents, committed_at: DateTime.add(~U[2026-09-01 00:00:00Z], minutes * 60, :second)}
  end

  defp seed(repository) do
    GitHistory.record_commits(repository, "sha1", [
      commit("a", [], 0),
      commit("b", ["a"], 1),
      commit("c", ["b"], 2),
      commit("d", ["c"], 3),
      commit("e", ["b"], 4),
      commit("m", ["d", "e"], 5)
    ])
  end

  describe "repositories" do
    test "key remotes by host, owner and name whatever their spelling" do
      for url <- [
            "git@github.com:Acme/App.git",
            "ssh://git@github.com/acme/app.git",
            "https://x-access-token:secret@github.com/acme/app",
            "https://github.com/acme/app/"
          ] do
        assert GitHistory.repository_key(url) == "github.com/acme/app", url
      end

      assert GitHistory.repository_key("") == nil
      assert GitHistory.repository_key("/Users/me/app") == nil
      assert GitHistory.repository_key(nil) == nil
    end

    test "are created once per account and remote", %{account: account, repository: repository} do
      assert GitHistory.repository_id(account.id, "https://github.com/acme/app.git") == repository
      assert GitHistory.repository_id(account.id, "https://github.com/acme/other") != repository
      assert GitHistory.repository_id(account.id, "not a remote") == nil

      other = AccountsFixtures.user_fixture(preload: [:account]).account
      assert GitHistory.repository_id(other.id, "git@github.com:acme/app.git") != repository
    end
  end

  describe "record_commits/3 and missing_shas/2" do
    test "stores commits once, with generation numbers from their parents", %{repository: repository} do
      seed(repository)

      assert GitHistory.missing_shas(repository, ["b", "d", "zzz"]) == ["zzz"]
      assert GitHistory.known?(repository, "c")

      # Repeating an upload changes nothing.
      assert GitHistory.record_commits(repository, "sha1", [commit("d", ["c"], 3)]) == :ok
      assert GitHistory.missing_shas(repository, ["d"]) == []

      assert generations(repository) == %{"a" => 1, "b" => 2, "c" => 3, "d" => 4, "e" => 3, "m" => 5}
    end

    test "numbers parents before their children whatever order and dates they come in", %{repository: repository} do
      # A rebase gives every rewritten commit the same committer date, and
      # `git log` lists the child first.
      GitHistory.record_commits(repository, "sha1", [commit("c", ["b"], 0), commit("b", ["a"], 0), commit("a", [], 0)])

      assert generations(repository) == %{"a" => 1, "b" => 2, "c" => 3}
    end

    test "raises the generations of stored descendants when an ancestor arrives later", %{repository: repository} do
      GitHistory.record_commits(repository, "sha1", [commit("x", ["w"], 2), commit("y", ["x"], 3), commit("z", ["y"], 4)])
      assert generations(repository) == %{"x" => 1, "y" => 2, "z" => 3}

      GitHistory.record_commits(repository, "sha1", [commit("v", [], 0), commit("w", ["v"], 1)])

      assert generations(repository) == %{"v" => 1, "w" => 2, "x" => 3, "y" => 4, "z" => 5}
      assert GitHistory.nearest_ancestor(repository, "z", ["w"]) == {"w", 3}
    end

    test "raises stored descendants through merges, above their longest parent path", %{repository: repository} do
      # A shallow clone's main: m1 merges a one-commit branch s1 off m0, m2
      # merges s2 off m1, and m0's parent arrives later when the clone deepens.
      GitHistory.record_commits(repository, "sha1", [
        commit("m0", ["a2"], 2),
        commit("s1", ["m0"], 3),
        commit("m1", ["m0", "s1"], 4),
        commit("s2", ["m1"], 5),
        commit("m2", ["m1", "s2"], 6)
      ])

      GitHistory.record_commits(repository, "sha1", [commit("a1", [], 0), commit("a2", ["a1"], 1)])

      assert generations(repository) == %{
               "a1" => 1,
               "a2" => 2,
               "m0" => 3,
               "s1" => 4,
               "m1" => 5,
               "s2" => 6,
               "m2" => 7
             }
    end

    test "keeps every generation one above its highest stored parent whatever order the commits arrive in", %{
      account: account
    } do
      for seed <- 1..25 do
        :rand.seed(:exsss, {seed, seed * 7, seed * 13})
        repository = GitHistory.repository_id(account.id, "git@github.com:acme/random-#{seed}.git")

        # A random history: mostly linear, with roots, merges and parents
        # further back. Uploaded in random batches, some commits more than once.
        graph =
          Enum.reduce(1..(4 + :rand.uniform(40)), %{"c0" => []}, fn i, graph ->
            parents =
              case :rand.uniform(10) do
                1 -> []
                k when k <= 4 -> Enum.uniq(["c#{i - 1}", "c#{:rand.uniform(i) - 1}"])
                5 -> ["c#{:rand.uniform(i) - 1}"]
                _ -> ["c#{i - 1}"]
              end

            Map.put(graph, "c#{i}", parents)
          end)

        shas = Map.keys(graph)

        (shas ++ Enum.take_random(shas, div(length(shas), 3)))
        |> Enum.shuffle()
        |> Enum.chunk_every(1 + :rand.uniform(8))
        |> Enum.reduce(MapSet.new(), fn batch, stored ->
          GitHistory.record_commits(repository, "sha1", Enum.map(batch, &commit(&1, graph[&1], :rand.uniform(100))))
          stored = MapSet.union(stored, MapSet.new(batch))

          # The longest path down to a root of what is stored so far.
          expected =
            Enum.reduce(Enum.sort_by(stored, &String.to_integer(String.trim_leading(&1, "c"))), %{}, fn sha, expected ->
              Map.put(expected, sha, 1 + (graph[sha] |> Enum.map(&Map.get(expected, &1, 0)) |> Enum.max(fn -> 0 end)))
            end)

          assert generations(repository) == expected, "seed #{seed}, after uploading #{inspect(batch)}"
          stored
        end)
      end
    end

    test "a parent outside the window still gets an edge and counts as generation 0", %{repository: repository} do
      GitHistory.record_commits(repository, "sha1", [commit("x", ["outside"], 0)])

      assert [{"x", 0}] = GitHistory.ancestors(repository, "x")
      assert GitHistory.missing_shas(repository, ["outside"]) == ["outside"]
    end
  end

  describe "ancestry" do
    test "walks parents with the shortest depth per commit", %{repository: repository} do
      seed(repository)
      assert GitHistory.ancestors(repository, "d") == [{"d", 0}, {"c", 1}, {"b", 2}, {"a", 3}]
      assert GitHistory.ancestors(repository, "d", max_depth: 1) == [{"d", 0}, {"c", 1}]
    end

    test "reaches a commit along several paths once, at its shortest depth", %{repository: repository} do
      GitHistory.record_commits(repository, "sha1", [
        commit("root", [], 0),
        commit("base", ["root"], 1),
        commit("long3", ["base"], 2),
        commit("long2", ["long3"], 3),
        commit("long1", ["long2"], 4),
        commit("short", ["base"], 5),
        commit("top", ["long1", "short"], 6)
      ])

      assert GitHistory.ancestors(repository, "top") == [
               {"top", 0},
               {"long1", 1},
               {"short", 1},
               {"base", 2},
               {"long2", 2},
               {"long3", 3},
               {"root", 3}
             ]

      assert GitHistory.ancestors(repository, "top", max_depth: 2) ==
               [{"top", 0}, {"long1", 1}, {"short", 1}, {"base", 2}, {"long2", 2}]
    end

    test "reaches every commit within the depth however many merges widen it", %{repository: repository} do
      grandparents = for i <- 1..6, j <- 1..2, do: commit("q#{i}#{j}", ["root"], 1)
      parents = for i <- 1..6, do: commit("p#{i}", ["q#{i}1", "q#{i}2"], 2)

      GitHistory.record_commits(
        repository,
        "sha1",
        [commit("root", [], 0)] ++ grandparents ++ parents ++ [commit("top", Enum.map(parents, & &1.sha), 3)]
      )

      within = GitHistory.ancestors(repository, "top", max_depth: 2)

      assert length(within) == 19
      assert Enum.frequencies_by(within, &elem(&1, 1)) == %{0 => 1, 1 => 6, 2 => 12}
      assert {"root", 3} in GitHistory.ancestors(repository, "top")
    end

    test "records each commit's first parent", %{repository: repository} do
      seed(repository)

      assert CoverageFixtures.first_parent(repository, "m") == "d"
      assert CoverageFixtures.first_parent(repository, "a") == nil
      assert CoverageFixtures.first_parent(repository, "unknown") == nil
    end

    test "finds the nearest candidate ancestor, the commit itself included", %{repository: repository} do
      seed(repository)
      assert GitHistory.nearest_ancestor(repository, "d", ["a", "b"]) == {"b", 2}
      assert GitHistory.nearest_ancestor(repository, "d", ["d"]) == {"d", 0}
      assert GitHistory.nearest_ancestor(repository, "d", ["e"]) == nil
      assert GitHistory.nearest_ancestor(repository, "d", []) == nil
      assert GitHistory.nearest_ancestor(repository, "e", ["a"])
      assert GitHistory.nearest_ancestor(repository, "e", ["c"]) == nil
    end

    test "never takes a candidate from another repository", %{account: account, repository: repository} do
      other = GitHistory.repository_id(account.id, "https://github.com/acme/other")
      seed(repository)
      GitHistory.record_commits(other, "sha1", [commit("d", [], 0)])

      assert GitHistory.nearest_ancestor(other, "d", ["c"]) == nil
    end

    test "computes a merge base from the graph", %{repository: repository} do
      seed(repository)
      assert GitHistory.merge_base(repository, "d", "e") == "b"
      assert GitHistory.merge_base(repository, "d", "c") == "c"
      assert GitHistory.merge_base(repository, "d", "unknown") == nil
    end
  end

  describe "branch heads" do
    test "keep the newest sha per branch and list the branch's commits from it", %{repository: repository} do
      seed(repository)
      GitHistory.record_branch_head(repository, "main", "c", "main")
      GitHistory.record_branch_head(repository, "main", "m", "main")
      GitHistory.record_branch_head(repository, "", "d", "main")

      assert CoverageFixtures.branch_head(repository, "main") == "m"
      assert CoverageFixtures.branch_head(repository, "") == nil
      main = GitHistory.ref(repository, "main")
      assert Enum.map(GitHistory.ref_commits(main.id), &elem(&1, 0)) == ["m", "d", "c", "b", "a"]
      assert GitHistory.ref(repository, "feature") == nil
    end

    test "move a branch to a pull request merge checkout's second parent, and only then", %{repository: repository} do
      seed(repository)

      GitHistory.record_commits(repository, "sha1", [
        commit("p", ["d"], 10),
        commit("x", ["d", "p"], 11),
        commit("q", ["p"], 12),
        commit("y", ["q", "d"], 13),
        commit("z", ["d", "q"], 14)
      ])

      # A pull request's run names its base branch's head too: x is the merge
      # checkout of p into main's tip d.
      GitHistory.record_branch_heads(repository, [%{branch: "feature", sha: "x"}, %{branch: "main", sha: "d"}], "main")
      assert CoverageFixtures.branch_head(repository, "feature") == "p"
      assert GitHistory.position(repository, "x") == nil

      # The branch's own merge of main has its previous commit first.
      GitHistory.record_branch_heads(repository, [%{branch: "feature", sha: "y"}, %{branch: "main", sha: "d"}], "main")
      assert CoverageFixtures.branch_head(repository, "feature") == "y"

      # A push names one branch, as a merge queue's does, whose commits are
      # merges onto the default branch too.
      GitHistory.record_branch_heads(repository, [%{branch: "queue", sha: "z"}], "main")
      assert CoverageFixtures.branch_head(repository, "queue") == "z"
    end

    test "stay put when an older commit's job is re-run", %{repository: repository} do
      seed(repository)
      GitHistory.record_branch_head(repository, "main", "d", "main")
      GitHistory.record_branch_head(repository, "main", "c", "main")

      assert CoverageFixtures.branch_head(repository, "main") == "d"
      assert {_ref_id, 4} = GitHistory.position(repository, "d")
    end
  end

  describe "refs" do
    # Each ref's own commits, oldest first, with their positions.
    defp owned(repository, name) do
      case GitHistory.ref(repository, name) do
        nil -> []
        ref -> ref.id |> GitHistory.ref_commits() |> Enum.reverse() |> Enum.map(&{elem(&1, 0), elem(&1, 1)})
      end
    end

    test "number the default branch's first-parent history and append to it", %{repository: repository} do
      seed(repository)
      GitHistory.advance_ref(repository, "main", nil, "d")
      assert owned(repository, "main") == [{"a", 1}, {"b", 2}, {"c", 3}, {"d", 4}]

      # The merge commit joins; the merged commit stays off the default branch.
      GitHistory.advance_ref(repository, "main", nil, "m")
      assert owned(repository, "main") == [{"a", 1}, {"b", 2}, {"c", 3}, {"d", 4}, {"m", 5}]
      assert GitHistory.position(repository, "e") == nil
    end

    test "fork a pull request from the default branch, and rebase it", %{repository: repository} do
      seed(repository)

      GitHistory.record_commits(repository, "sha1", [
        commit("p1", ["b"], 10),
        commit("p2", ["p1"], 11),
        commit("r1", ["d"], 12),
        commit("r2", ["r1"], 13)
      ])

      GitHistory.advance_ref(repository, "main", nil, "d")
      GitHistory.advance_ref(repository, "pull/1", "main", "p2")

      pull = GitHistory.ref(repository, "pull/1")
      assert pull.fork_position == 2
      assert owned(repository, "pull/1") == [{"p1", 3}, {"p2", 4}]

      # Rebased onto d: the old commits are released and it forks higher up.
      GitHistory.advance_ref(repository, "pull/1", "main", "r2")
      assert GitHistory.ref(repository, "pull/1").fork_position == 4
      assert owned(repository, "pull/1") == [{"r1", 5}, {"r2", 6}]
      assert GitHistory.position(repository, "p1") == nil
    end

    test "release what a force-push rewrote, and never move back on a late report", %{repository: repository} do
      seed(repository)
      GitHistory.advance_ref(repository, "main", nil, "d")

      GitHistory.advance_ref(repository, "main", nil, "c", only_forward: true)
      assert CoverageFixtures.branch_head(repository, "main") == "d"

      GitHistory.advance_ref(repository, "main", nil, "c")
      assert owned(repository, "main") == [{"a", 1}, {"b", 2}, {"c", 3}]
      assert GitHistory.position(repository, "d") == nil
    end

    test "fork a branch again when a force-push of the default branch rewrote where it forked", %{
      repository: repository
    } do
      seed(repository)
      GitHistory.record_commits(repository, "sha1", [commit("f1", ["d"], 10), commit("x", ["c"], 11)])

      GitHistory.record_commits(repository, "sha1", [commit("g1", ["d"], 12)])

      GitHistory.advance_ref(repository, "main", nil, "d")
      GitHistory.advance_ref(repository, "feature", "main", "f1")
      GitHistory.advance_ref(repository, "other", "main", "g1")
      assert GitHistory.ref(repository, "feature").fork_position == 4
      assert GitHistory.ref(repository, "other").fork_position == 4

      # main's d is rewritten as x, which takes position 4: both branches'
      # history is still a, b, c, d, so they fork at c. The first created
      # holds d, and the other forks where it does, numbering only its own.
      GitHistory.advance_ref(repository, "main", nil, "x")
      assert owned(repository, "main") == [{"a", 1}, {"b", 2}, {"c", 3}, {"x", 4}]
      assert GitHistory.ref(repository, "feature").fork_position == 3
      assert owned(repository, "feature") == [{"d", 4}, {"f1", 5}]
      assert GitHistory.ref(repository, "other").fork_position == 3
      assert owned(repository, "other") == [{"g1", 4}]
    end

    test "make a branch the root once it becomes the default branch, and move the others under it", %{
      repository: repository
    } do
      seed(repository)

      # The project said main while CI ran on develop: main never gets a
      # head, and the first branch reported owns the shared history.
      GitHistory.record_branch_head(repository, "feature", "e", "main")
      GitHistory.record_branch_head(repository, "develop", "d", "main")
      assert owned(repository, "feature") == [{"a", 1}, {"b", 2}, {"e", 3}]

      # The default branch is now develop: it becomes the root and takes over
      # its history, even though the head it reports is the one it holds.
      GitHistory.record_branch_head(repository, "develop", "d", "develop")
      assert GitHistory.ref(repository, "develop").parent_ref_id == nil
      assert owned(repository, "develop") == [{"a", 1}, {"b", 2}, {"c", 3}, {"d", 4}]

      develop = GitHistory.ref(repository, "develop").id
      GitHistory.record_branch_head(repository, "feature", "e", "develop")
      assert %{parent_ref_id: ^develop, fork_position: 2} = GitHistory.ref(repository, "feature")
      assert owned(repository, "feature") == [{"e", 3}]
    end

    test "hand a renamed default branch's history and pull requests to the new one", %{repository: repository} do
      seed(repository)
      GitHistory.record_commits(repository, "sha1", [commit("p1", ["b"], 10), commit("t1", ["d"], 11)])

      GitHistory.record_branch_head(repository, "main", "d", "main")
      GitHistory.record_branch_head(repository, "pull/1", "p1", "main")
      assert GitHistory.ref(repository, "pull/1").fork_position == 2

      # The default branch is renamed to trunk, at the same commit.
      GitHistory.record_branch_head(repository, "trunk", "d", "trunk")
      trunk = GitHistory.ref(repository, "trunk").id

      assert owned(repository, "trunk") == [{"a", 1}, {"b", 2}, {"c", 3}, {"d", 4}]
      assert %{parent_ref_id: ^trunk} = GitHistory.ref(repository, "main")
      assert owned(repository, "main") == []
      assert %{parent_ref_id: ^trunk, fork_position: 2} = GitHistory.ref(repository, "pull/1")
      assert owned(repository, "pull/1") == [{"p1", 3}]

      # A project still naming main the default branch does not take the root
      # back: trunk's history is not part of main's.
      GitHistory.record_branch_head(repository, "main", "d", "main")
      GitHistory.record_branch_head(repository, "trunk", "t1", "trunk")
      GitHistory.record_branch_head(repository, "main", "d", "main")
      assert %{parent_ref_id: ^trunk} = GitHistory.ref(repository, "main")
      assert owned(repository, "trunk") == [{"a", 1}, {"b", 2}, {"c", 3}, {"d", 4}, {"t1", 5}]

      # Nor does it move trunk under main, which forks from trunk.
      GitHistory.record_branch_head(repository, "trunk", "t1", "main")
      assert GitHistory.ref(repository, "trunk").parent_ref_id == nil
    end

    test "leave a ref's parent as it is on a late report", %{repository: repository} do
      seed(repository)

      GitHistory.advance_ref(repository, "develop", "main", "d", observed_at: ~U[2026-09-01 11:00:00Z])
      main = GitHistory.ref(repository, "main").id

      GitHistory.advance_ref(repository, "develop", nil, "d", root: true, observed_at: ~U[2026-09-01 10:00:00Z])
      assert %{parent_ref_id: ^main} = GitHistory.ref(repository, "develop")
    end

    test "never move a branch back on a late report of a commit the default branch took over", %{
      repository: repository
    } do
      seed(repository)

      GitHistory.record_commits(repository, "sha1", [
        commit("f1", ["d"], 10),
        commit("f2", ["f1"], 11),
        commit("f3", ["f2"], 12),
        commit("f4", ["f3"], 13)
      ])

      GitHistory.advance_ref(repository, "main", nil, "d")
      GitHistory.advance_ref(repository, "develop", "main", "f4")
      GitHistory.advance_ref(repository, "main", nil, "f2")
      assert owned(repository, "develop") == [{"f3", 7}, {"f4", 8}]

      # f1's run reported develop, and a refold advances develop to it again.
      GitHistory.advance_ref(repository, "develop", "main", "f1", only_forward: true)

      assert owned(repository, "develop") == [{"f3", 7}, {"f4", 8}]
      assert CoverageFixtures.branch_head(repository, "develop") == "f4"
      assert GitHistory.ref(repository, "develop").fork_position == 6
    end

    test "never move back on a late report of a commit a force-push rewrote", %{repository: repository} do
      seed(repository)
      GitHistory.record_commits(repository, "sha1", [commit("x1", ["d"], 10), commit("y1", ["d"], 11)])
      before = ~U[2026-09-01 10:00:00.000000Z]
      later = ~U[2026-09-01 11:00:00.000000Z]

      GitHistory.advance_ref(repository, "main", nil, "d")
      GitHistory.advance_ref(repository, "feature", "main", "x1", only_forward: true, observed_at: before)
      GitHistory.advance_ref(repository, "feature", "main", "y1", only_forward: true, observed_at: later)
      assert owned(repository, "feature") == [{"y1", 5}]

      # x1 is no ancestor of y1, so only when it was seen can tell the report is late.
      GitHistory.advance_ref(repository, "feature", "main", "x1", only_forward: true, observed_at: before)
      assert CoverageFixtures.branch_head(repository, "feature") == "y1"
      assert owned(repository, "feature") == [{"y1", 5}]
      assert GitHistory.ref(repository, "feature").head_observed_at == later

      # A newer observation moves it, as a force-push back to x1 would.
      GitHistory.advance_ref(repository, "feature", "main", "x1",
        only_forward: true,
        observed_at: ~U[2026-09-01 12:00:00Z]
      )

      assert owned(repository, "feature") == [{"x1", 5}]
    end

    test "take a branch head the client saw no later than now", %{repository: repository} do
      seed(repository)
      GitHistory.record_branch_head(repository, "main", "c", "main", DateTime.add(DateTime.utc_now(), 3600))

      assert DateTime.compare(GitHistory.ref(repository, "main").head_observed_at, DateTime.utc_now()) != :gt

      GitHistory.record_branch_head(repository, "main", "d", "main")
      assert CoverageFixtures.branch_head(repository, "main") == "d"
    end

    test "rebuild from the parent edges and the heads to what advancing incrementally left", %{
      project: project,
      repository: repository
    } do
      seed(repository)

      GitHistory.record_commits(repository, "sha1", [
        commit("p1", ["b"], 10),
        commit("p2", ["p1"], 11),
        commit("r1", ["d"], 12),
        commit("r2", ["r1"], 13),
        commit("f1", ["d"], 14),
        commit("f2", ["f1"], 15),
        commit("x1", ["f2"], 16),
        commit("y1", ["f2"], 17),
        commit("g1", ["f2"], 18)
      ])

      measure(project, repository, ["c", "d", "p1", "r2", "f2", "y1", "g1"])

      # A fork, a rebase, a fast-forward of the default branch, a force-push,
      # and a branch off the fast-forwarded commits.
      GitHistory.advance_ref(repository, "main", nil, "d")
      GitHistory.advance_ref(repository, "pull/1", "main", "p2")
      GitHistory.advance_ref(repository, "pull/1", "main", "r2")
      GitHistory.advance_ref(repository, "develop", "main", "x1")
      GitHistory.advance_ref(repository, "main", nil, "f2")
      GitHistory.advance_ref(repository, "develop", "main", "y1")
      GitHistory.advance_ref(repository, "pull/2", "main", "g1")

      snapshot = fn ->
        places =
          Repo.all(
            from(c in GitHistory.Commit,
              left_join: r in GitHistory.Ref,
              on: r.id == c.ref_id,
              where: c.repository_id == ^repository,
              order_by: c.sha,
              select: {c.sha, r.name, c.position}
            )
          )

        forks =
          Repo.all(
            from(r in GitHistory.Ref,
              where: r.repository_id == ^repository,
              order_by: r.name,
              select: {r.name, r.fork_position}
            )
          )

        {places, forks, coverage_places(project)}
      end

      incremental = snapshot.()

      # Scramble the index and the coverage copies, then rebuild.
      Repo.update_all(from(c in GitHistory.Commit, where: c.repository_id == ^repository),
        set: [ref_id: nil, position: nil]
      )

      Repo.update_all(from(r in GitHistory.Ref, where: r.repository_id == ^repository), set: [fork_position: 99])
      Repo.update_all(from(c in CoverageCommit, where: c.repository_id == ^repository), set: [ref_id: nil, position: 7])

      assert %{refs: 4, commits: 10} = GitHistory.rebuild_refs(repository)
      assert snapshot.() == incremental
    end

    test "keep the default branch's commits when a branch that merged it in is fast-forwarded onto it", %{
      project: project,
      repository: repository
    } do
      seed(repository)

      # A branch off b merges main in twice, at c and then at d, and is then
      # pushed onto main: its own commits are main's first parents now, and
      # c and d sit behind the merges' second parents.
      GitHistory.record_commits(repository, "sha1", [
        commit("s1", ["b"], 10),
        commit("x1", ["s1", "c"], 11),
        commit("s2", ["x1"], 12),
        commit("x2", ["s2", "d"], 13),
        commit("s3", ["x2"], 14)
      ])

      measure(project, repository, ["c", "d", "s3"])

      GitHistory.advance_ref(repository, "main", nil, "d")
      GitHistory.advance_ref(repository, "feature", "main", "s2")
      GitHistory.advance_ref(repository, "main", nil, "s3")

      # main follows the merge that brought d in, rather than releasing c and d.
      assert owned(repository, "main") == [{"a", 1}, {"b", 2}, {"c", 3}, {"d", 4}, {"x2", 5}, {"s3", 6}]
      main = GitHistory.ref(repository, "main").id
      assert coverage_places(project) == [{"c", main, 3}, {"d", main, 4}, {"s3", main, 6}]

      # A rebuild follows the same merge again, rather than s3's first parents.
      placed = fn -> Enum.map(~w(main feature), &{&1, owned(repository, &1)}) end
      incremental = placed.()
      GitHistory.rebuild_refs(repository)
      assert placed.() == incremental
      assert coverage_places(project) == [{"c", main, 3}, {"d", main, 4}, {"s3", main, 6}]

      # A force-push whose new head merges in only c still releases d.
      GitHistory.record_commits(repository, "sha1", [commit("y", ["b"], 20), commit("z", ["y", "c"], 21)])
      GitHistory.advance_ref(repository, "main", nil, "z")
      assert owned(repository, "main") == [{"a", 1}, {"b", 2}, {"c", 3}, {"z", 4}]
      assert GitHistory.position(repository, "d") == nil
    end

    test "take a fast-forwarded pull request's commits onto the default branch", %{repository: repository} do
      seed(repository)
      GitHistory.record_commits(repository, "sha1", [commit("p1", ["d"], 10), commit("p2", ["p1"], 11)])

      GitHistory.advance_ref(repository, "main", nil, "d")
      GitHistory.advance_ref(repository, "pull/1", "main", "p2")
      assert owned(repository, "pull/1") == [{"p1", 5}, {"p2", 6}]

      GitHistory.advance_ref(repository, "main", nil, "p2")
      assert owned(repository, "main") == [{"a", 1}, {"b", 2}, {"c", 3}, {"d", 4}, {"p1", 5}, {"p2", 6}]

      # The pull request forks again, above what it lost, and owns nothing.
      assert owned(repository, "pull/1") == []
      assert GitHistory.ref(repository, "pull/1").fork_position == 6
    end

    test "carry every move onto the coverage of the commits it touched, and only those", %{
      project: project,
      repository: repository
    } do
      seed(repository)
      GitHistory.record_commits(repository, "sha1", [commit("p1", ["d"], 10), commit("p2", ["p1"], 11)])
      measure(project, repository, ["c", "d", "p1", "p2"])

      GitHistory.advance_ref(repository, "main", nil, "d")
      GitHistory.advance_ref(repository, "pull/1", "main", "p2")
      main = GitHistory.ref(repository, "main").id
      pull = GitHistory.ref(repository, "pull/1").id

      assert coverage_places(project) == [{"c", main, 3}, {"d", main, 4}, {"p1", pull, 5}, {"p2", pull, 6}]

      # A copy no advance touches is left as it is.
      measure(project, repository, ["e"])
      Repo.update_all(from(c in CoverageCommit, where: c.git_commit_sha == "e"), set: [ref_id: main, position: 42])

      GitHistory.advance_ref(repository, "main", nil, "p2")

      assert coverage_places(project) == [
               {"c", main, 3},
               {"d", main, 4},
               {"e", main, 42},
               {"p1", main, 5},
               {"p2", main, 6}
             ]

      # main is rewound below where pull/1 forked, so pull/1 forks again at c
      # and holds its commits back.
      GitHistory.advance_ref(repository, "main", nil, "c")

      assert coverage_places(project) == [
               {"c", main, 3},
               {"d", pull, 4},
               {"e", main, 42},
               {"p1", pull, 5},
               {"p2", pull, 6}
             ]
    end

    test "let a pull request seen before its base branch hand its commits over later", %{repository: repository} do
      seed(repository)
      GitHistory.record_commits(repository, "sha1", [commit("p1", ["d"], 10)])

      GitHistory.advance_ref(repository, "pull/1", "main", "p1")
      assert owned(repository, "pull/1") == [{"a", 1}, {"b", 2}, {"c", 3}, {"d", 4}, {"p1", 5}]

      GitHistory.advance_ref(repository, "main", nil, "d")
      assert owned(repository, "main") == [{"a", 1}, {"b", 2}, {"c", 3}, {"d", 4}]
      assert owned(repository, "pull/1") == [{"p1", 5}]
    end

    test "detach a commit no ref owns, unowned to commit coverage, until a ref takes it over", %{
      project: project,
      repository: repository
    } do
      seed(repository)
      GitHistory.advance_ref(repository, "main", nil, "d")
      main = GitHistory.ref(repository, "main").id
      measure(project, repository, ["e"])
      detach = fn sha -> GitHistory.with_refs_lock(repository, fn -> GitHistory.detach(repository, sha) end) end

      assert detach.("e")
      refute detach.("e")
      refute detach.("d")

      assert %{detached: true, parent_ref_id: ^main, fork_position: 2, head_sha: "e"} =
               GitHistory.ref(repository, "detached:e")

      GitHistory.sync_coverage_places(repository, ["e"])
      assert coverage_places(project) == [{"e", nil, nil}]
      assert GitHistory.position(repository, "e") == nil

      GitHistory.advance_ref(repository, "feature", "main", "e")
      feature = GitHistory.ref(repository, "feature").id
      assert owned(repository, "feature") == [{"e", 3}]
      assert GitHistory.ref(repository, "detached:e") == nil
      assert coverage_places(project) == [{"e", feature, 3}]
    end

    test "ignore a branch head named as a detached ref is", %{repository: repository} do
      seed(repository)
      GitHistory.record_commits(repository, "sha1", [commit("x", ["e"], 10)])
      GitHistory.advance_ref(repository, "main", nil, "d")
      GitHistory.advance_ref(repository, "feature", "main", "e")
      feature = GitHistory.ref(repository, "feature").id
      assert GitHistory.with_refs_lock(repository, fn -> GitHistory.detach(repository, "x") end)

      GitHistory.advance_ref(repository, "detached:x", "main", "d")
      assert %{parent_ref_id: ^feature, fork_position: 3, head_sha: "x"} = GitHistory.ref(repository, "detached:x")

      GitHistory.advance_ref(repository, "detached:d", "main", "d")
      assert GitHistory.ref(repository, "detached:d") == nil
    end

    test "the ref lock is a lease: busy without waiting, fenced at commit, joined when nested", %{
      repository: repository
    } do
      seed(repository)
      key = "git_refs:#{repository}"

      # Another holder: `wait: false` answers at once and runs nothing.
      {:ok, other} = Leases.acquire(key)
      assert GitHistory.with_refs_lock(repository, fn -> flunk("ran while busy") end, wait: false) == :busy
      :ok = Leases.release(key, other)

      # A holder whose lease was taken over while it worked rolls back.
      assert_raise RuntimeError, ~r/lost before its work committed/, fn ->
        GitHistory.with_refs_lock(repository, fn ->
          GitHistory.advance_ref(repository, "main", nil, "d")
          Repo.update_all(from(l in "leases", where: l.key == ^key), set: [holder: Ecto.UUID.bingenerate()])
        end)
      end

      assert GitHistory.ref(repository, "main") == nil
      Repo.delete_all(from(l in "leases", where: l.key == ^key))

      # Nested in the same process it joins the holder's transaction, which
      # releases the lease once it committed; inside any other transaction
      # it refuses.
      assert GitHistory.with_refs_lock(repository, fn -> GitHistory.advance_ref(repository, "main", nil, "d") end) == :ok
      assert owned(repository, "main") == [{"a", 1}, {"b", 2}, {"c", 3}, {"d", 4}]
      assert {:ok, _} = Leases.acquire(key)

      assert_raise ArgumentError, fn ->
        Repo.transaction(fn -> GitHistory.sync_coverage_places(repository + 1, []) end)
      end
    end

    test "leave a commit whose first parents reach no ref undetached", %{repository: repository} do
      seed(repository)
      refute GitHistory.with_refs_lock(repository, fn -> GitHistory.detach(repository, "e") end)
      assert GitHistory.ref(repository, "detached:e") == nil
    end
  end

  describe "shallow clones" do
    defp measure(project, repository, shas) do
      for sha <- shas do
        Repo.insert!(%CoverageCommit{
          project_id: project.id,
          git_commit_sha: sha,
          repository_id: repository,
          committed_at: ~U[2026-09-01 00:00:00.000000Z],
          ran_at: ~U[2026-09-01 00:00:00.000000Z]
        })
      end
    end

    defp coverage_places(project) do
      Repo.all(
        from(c in CoverageCommit,
          where: c.project_id == ^project.id,
          order_by: c.git_commit_sha,
          select: {c.git_commit_sha, c.ref_id, c.position}
        )
      )
    end

    test "keep what the default branch owns when its head arrives without its parents", %{
      project: project,
      repository: repository
    } do
      seed(repository)
      measure(project, repository, ["c", "d"])
      GitHistory.advance_ref(repository, "main", nil, "d")
      main = GitHistory.ref(repository, "main")
      assert coverage_places(project) == [{"c", main.id, 3}, {"d", main.id, 4}]

      # A depth-1 checkout lists its head as a root.
      GitHistory.record_commits(repository, "sha1", [commit("h", [], 10)])
      GitHistory.record_branch_head(repository, "main", "h", "main")

      assert owned(repository, "main") == [{"a", 1}, {"b", 2}, {"c", 3}, {"d", 4}, {"h", 5}]
      assert coverage_places(project) == [{"c", main.id, 3}, {"d", main.id, 4}]
    end

    test "ask again for a commit stored without its parents, and repair its edge", %{repository: repository} do
      seed(repository)
      GitHistory.record_commits(repository, "sha1", [commit("h", [], 10)])
      assert GitHistory.missing_shas(repository, ["h", "d"]) == ["h"]

      # A deeper checkout later sends the commits in between and the head again.
      GitHistory.record_commits(repository, "sha1", [commit("g", ["d"], 9), commit("h", ["g"], 10)])

      assert GitHistory.missing_shas(repository, ["h", "d"]) == []
      assert GitHistory.nearest_ancestor(repository, "h", ["c"]) == {"c", 3}
      assert %{"g" => 5, "h" => 6} = generations(repository)
    end
  end

  describe "commit listings" do
    test "Once tracks graph rules and Go build inputs rather than Xcode defaults", %{
      project: project,
      repository: repository
    } do
      {:ok, project} = Projects.update_project(project, %{build_system: :once})

      paths = [
        "struo.toml",
        "rules/custom.star",
        "packages/calc/go.mod",
        "packages/calc/go.sum",
        "go.work",
        "go.work.sum",
        "mise.toml",
        "packages/calc/add.go",
        "Project.swift"
      ]

      seed(repository)
      GitHistory.record_listing(repository, "c", Enum.map(paths, &%{path: &1, git_blob_id: "blob"}))
      CoverageFixtures.write_file_changes(repository, "c")

      assert project |> GitHistory.tracked_files(repository, "c") |> Enum.map(& &1.path) ==
               paths |> Enum.take(7) |> Enum.sort()
    end

    test "store a commit's files once, in parts, and answer what is tracked", %{
      project: project,
      repository: repository
    } do
      seed(repository)
      assert GitHistory.missing_listings(repository, ["c", "d"]) == ["c", "d"]

      GitHistory.record_listing(
        repository,
        "c",
        [
          %{path: "Package.resolved", git_blob_id: "resolved1", mode: 33_188},
          %{path: "Sources/A.swift", git_blob_id: "a1"}
        ],
        complete: false
      )

      refute GitHistory.listing_complete?(repository, "c")
      assert GitHistory.missing_listings(repository, ["c"]) == ["c"]

      GitHistory.record_listing(repository, "c", [%{path: "Tests/Fixtures/x.json", git_blob_id: "x1"}])

      # Stored, so not asked for again, and read once its file changes are
      # written.
      assert GitHistory.missing_listings(repository, ["c", "d"]) == ["d"]
      assert %{files_count: 3, truncated: false} = CoverageFixtures.listing(repository, "c")
      CoverageFixtures.write_file_changes(repository, "c")
      assert GitHistory.listing_complete?(repository, "c")

      assert Enum.map(GitHistory.commit_files(repository, "c"), & &1.path) ==
               ["Package.resolved", "Sources/A.swift", "Tests/Fixtures/x.json"]

      assert GitHistory.blobs_at(repository, "c", ["Sources/A.swift", "Missing.swift"]) == %{"Sources/A.swift" => "a1"}

      assert repository |> GitHistory.files_in("c", ["Tests", "Sources", "."]) |> Enum.map(& &1.path) |> Enum.sort() ==
               ["Package.resolved", "Sources/A.swift"]

      assert GitHistory.files_in(repository, "c", ["Tests/Fixtures"]) == [
               %{path: "Tests/Fixtures/x.json", git_blob_id: "x1"}
             ]

      # The default globs track dependency pins, not fixtures.
      assert GitHistory.tracked_files(project, repository, "c") == [
               %{path: "Package.resolved", git_blob_id: "resolved1"}
             ]

      # Repeating the upload changes nothing.
      GitHistory.record_listing(repository, "c", [%{path: "Sources/A.swift", git_blob_id: "a2"}], files_count: 1)
      assert %{files_count: 3} = CoverageFixtures.listing(repository, "c")
      assert GitHistory.blobs_at(repository, "c", ["Sources/A.swift"]) == %{"Sources/A.swift" => "a1"}

      # A listing cut at the file limit is stored, but a path missing from it
      # may be in the commit, so it gives no tree.
      GitHistory.record_listing(repository, "d", [%{path: "Sources/A.swift", git_blob_id: "a1"}], truncated: true)
      CoverageFixtures.write_file_changes(repository, "d")
      assert GitHistory.missing_listings(repository, ["d"]) == []
      assert %{files_count: 1, truncated: true} = CoverageFixtures.listing(repository, "d")
      refute GitHistory.listing_complete?(repository, "d")
    end
  end

  describe "expired commit listings" do
    defp age_listing(repository, sha, days) do
      Repo.update_all(
        from(l in GitHistory.CommitListing, where: l.repository_id == ^repository and l.sha == ^sha),
        set: [inserted_at: DateTime.add(DateTime.utc_now(), -days * 86_400, :second)]
      )
    end

    test "count as missing once the files outlived their retention, and are stored again", %{repository: repository} do
      GitHistory.record_listing(repository, "c", [%{path: "Sources/A.swift", git_blob_id: "a1"}], files_count: 1)
      assert GitHistory.missing_listings(repository, ["c"]) == []

      # The files are kept two days: the graph doesn't know the commit, so
      # its file changes were never written from them.
      age_listing(repository, "c", 2)
      refute GitHistory.listing_complete?(repository, "c")
      assert GitHistory.missing_listings(repository, ["c"]) == ["c"]

      GitHistory.record_listing(
        repository,
        "c",
        [%{path: "Sources/A.swift", git_blob_id: "a2"}, %{path: "Sources/B.swift", git_blob_id: "b1"}],
        files_count: 2
      )

      assert GitHistory.missing_listings(repository, ["c"]) == []
      assert %{files_count: 2} = CoverageFixtures.listing(repository, "c")
    end

    test "a commit whose file changes are written outlives its listing's files", %{repository: repository} do
      GitHistory.record_commits(repository, "sha1", [commit("c", [], 0)])
      GitHistory.record_branch_head(repository, "main", "c", "main")
      GitHistory.record_listing(repository, "c", [%{path: "Sources/A.swift", git_blob_id: "a1"}], files_count: 1)
      assert GitHistory.FileChanges.write(repository, "c") == :written

      age_listing(repository, "c", 30)

      assert GitHistory.listing_complete?(repository, "c")
      assert GitHistory.missing_listings(repository, ["c"]) == []
      assert GitHistory.blobs_at(repository, "c", ["Sources/A.swift"]) == %{"Sources/A.swift" => "a1"}

      # An upload repeated all the same leaves the listing as it is.
      GitHistory.record_listing(repository, "c", [%{path: "Sources/A.swift", git_blob_id: "a1"}], truncated: true)
      assert %{truncated: false} = CoverageFixtures.listing(repository, "c")
      assert GitHistory.listing_complete?(repository, "c")
    end

    test "a truncated listing is asked for again only after the file retention", %{repository: repository} do
      GitHistory.record_listing(repository, "c", [%{path: "Sources/A.swift", git_blob_id: "a1"}], truncated: true)

      now = DateTime.truncate(DateTime.utc_now(), :second)
      Mimic.stub(DateTime, :utc_now, fn -> now end)
      age_listing(repository, "c", 30)
      assert GitHistory.missing_listings(repository, ["c"]) == []

      Mimic.stub(DateTime, :utc_now, fn -> DateTime.add(now, 1, :second) end)
      assert GitHistory.missing_listings(repository, ["c"]) == ["c"]
    end
  end

  describe "settings/1 and prune/2" do
    test "layers project overrides over the defaults", %{project: project} do
      assert %{
               window_days: 365,
               window_commits: 5_000,
               upload_batch_size: 500,
               tracked_file_globs: ["**/Package.resolved" | _],
               commit_file_limit: 200_000
             } = GitHistory.settings(project)

      {:ok, project} = Projects.update_project(project, %{git_history_window_days: 30})

      assert %{window_days: 30, window_commits: 5_000} = GitHistory.settings(project)
    end

    test "drops commits older than the window and their parent edges", %{repository: repository} do
      old = DateTime.add(DateTime.utc_now(), -3 * 86_400, :second)

      GitHistory.record_commits(repository, "sha1", [
        %{sha: "old", parents: [], committed_at: old},
        %{sha: "new", parents: ["old"], committed_at: DateTime.utc_now()}
      ])

      assert {:ok, 1} = GitHistory.prune(repository, 1)
      assert GitHistory.missing_shas(repository, ["old", "new"]) == ["old"]
      # The edge from the kept commit to the dropped one marks the window's end.
      assert GitHistory.ancestors(repository, "new") == [{"new", 0}]
    end
  end
end
