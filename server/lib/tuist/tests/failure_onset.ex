defmodule Tuist.Tests.FailureOnset do
  @moduledoc """
  Works out when a test case started failing on the default branch, from its
  latest runs there with the same scheme and destination as its latest failure.

  The result is `nil` when the test case is not failing there, or one of three
  outcomes:

    * `:started`: the failures follow a pass, so the change that broke the test
      lies between the last passing run and the first failing run after it.
    * `:no_earlier_pass`: every compared run failed, so it may have started
      before the oldest one.
    * `:inconsistent`: a commit in the failing stretch also passed, so the test
      looks flaky rather than broken by a change.

  Runs are ordered by when they ran, not by commit order, and only the latest
  ones are compared, so `compared_runs` says how many the walk went through.
  """

  @compared_statuses ["success", "failure"]

  @doc """
  Resolves the onset from `runs`, in any order. Returns `nil` unless the latest
  run failed.
  """
  def resolve(runs) do
    runs =
      runs
      |> Enum.filter(&(&1.status in @compared_statuses))
      |> Enum.uniq_by(& &1.id)
      |> Enum.sort_by(& &1.ran_at, {:desc, NaiveDateTime})

    case runs do
      [%{status: "failure"} = latest | _] -> resolve(latest, runs)
      _ -> nil
    end
  end

  defp resolve(latest, runs) do
    {streak, rest} = Enum.split_while(runs, &(&1.status == "failure"))

    passed_commits =
      for %{status: "success", git_commit_sha: sha} <- rest, sha not in [nil, ""], into: MapSet.new(), do: sha

    flaky_commit = streak |> Enum.map(& &1.git_commit_sha) |> Enum.find(&MapSet.member?(passed_commits, &1))

    {outcome, last_pass, first_failure} =
      cond do
        # The flaky commit's own pass and failure stand for the outcome, so both
        # name one commit.
        flaky_commit ->
          on_commit = Enum.filter(runs, &(&1.git_commit_sha == flaky_commit))

          {:inconsistent, Enum.find(on_commit, &(&1.status == "success")),
           on_commit |> Enum.filter(&(&1.status == "failure")) |> List.last()}

        rest != [] ->
          {:started, hd(rest), List.last(streak)}

        true ->
          {:no_earlier_pass, nil, List.last(streak)}
      end

    %{
      outcome: outcome,
      latest: latest,
      last_pass: last_pass,
      first_failure: first_failure,
      flaky_commit: flaky_commit,
      compared_runs: length(runs)
    }
  end
end
