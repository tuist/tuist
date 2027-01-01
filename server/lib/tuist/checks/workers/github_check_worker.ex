defmodule Tuist.Checks.Workers.GitHubCheckWorker do
  @moduledoc """
  Reports a check run as one GitHub check on the commit it tests, which a
  repository can require whatever its triggers are called. The first
  execution creates the check and stores its ID; later ones update it.

  A commit can be both pushed and proposed, also to several branches, whose
  triggers can differ. GitHub takes the newest check of a name, so each has a
  name of its own: one branch's result can't pass for another's.

  Each change of a run enqueues one, without an Oban `unique` option, which
  could drop the last. They take turns and read the run once it is theirs, so
  the last one always reports the final state.
  """
  use Oban.Worker, queue: :checks, max_attempts: 10

  import Ecto.Query

  alias Ecto.Changeset
  alias Tuist.Checks
  alias Tuist.Checks.Job
  alias Tuist.Checks.Run
  alias Tuist.Environment
  alias Tuist.GitHub.Client
  alias Tuist.Repo
  alias Tuist.VCS

  # The turn is a transaction's lock, so it outlasts a token request and a
  # check request with all their retries. A check whose ID isn't stored would
  # be created again, and the first never completed.
  @turn_timeout_ms 180_000

  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: attempt}), do: Checks.retry_delay(attempt)

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"run_id" => run_id}}) do
    {:ok, result} =
      Repo.transaction(fn -> if turn?(run_id), do: report(run_id), else: {:snooze, 2} end, timeout: @turn_timeout_ms)

    result
  end

  # Not a lock on the run's row, which would hold up the run while GitHub answers.
  defp turn?(run_id) do
    Repo.one(
      from(f in fragment("SELECT pg_try_advisory_xact_lock(hashtextextended(?, 0)) AS turn", ^"github_check:#{run_id}"),
        select: f.turn
      )
    )
  end

  defp report(run_id) do
    with %Run{} = run <- Repo.get(Run, run_id),
         {:ok, installation} <- VCS.get_github_app_installation_for_account(run.account_id),
         %{} <- VCS.github_app_credentials(installation),
         false <- replaced?(run) do
      run |> Repo.preload([:jobs, :account]) |> publish(installation)
    else
      _ -> :ok
    end
  end

  # GitHub shows the newest check of a name, so one first created now would hide
  # that of the run which cancelled this one.
  defp replaced?(%Run{status: "cancelled", github_check_run_id: nil} = run) do
    Repo.exists?(
      from(r in Run,
        where: r.account_id == ^run.account_id and r.repository == ^run.repository and r.id > ^run.id,
        where: r.revision == ^run.revision and r.event == ^run.event and r.ref == ^run.ref
      )
    )
  end

  defp replaced?(_run), do: false

  def check_name(%Run{event: "vcs.change_proposed", ref: "refs/heads/" <> branch}), do: "tuist/workflows/#{branch}"
  def check_name(%Run{event: "vcs.ref_changed", ref: ref}), do: "tuist/workflows (push to #{short(ref)})"
  def check_name(%Run{event: event, ref: ref}), do: "tuist/workflows (#{event} on #{short(ref)})"

  # A branch and a tag can have the same name.
  defp short("refs/heads/" <> branch), do: branch
  defp short("refs/" <> rest), do: rest

  defp publish(run, installation) do
    params =
      Map.merge(state(run.status), %{
        repository_full_handle: run.repository,
        installation: installation,
        output: %{title: title(run), summary: summary(run)}
      })

    result =
      if run.github_check_run_id do
        params |> Map.put(:check_run_id, run.github_check_run_id) |> Client.update_check_run()
      else
        params
        |> Map.merge(%{
          name: check_name(run),
          head_sha: run.revision,
          details_url: Environment.app_url(path: "/#{run.account.name}/workflows/run/#{run.id}"),
          external_id: run.id
        })
        |> Client.create_check_run()
      end

    case result do
      {:ok, %{"id" => id}} when is_nil(run.github_check_run_id) ->
        run |> Changeset.change(github_check_run_id: id) |> Repo.update!()
        :ok

      {:ok, _response} ->
        :ok

      # The commit, the repository or the permission is gone; a retry can't help.
      {:error, "Unexpected status code: " <> <<status::binary-size(3)>> <> _ = message}
      when status in ["403", "404"] ->
        {:cancel, message}

      {:error, _reason} = error ->
        error
    end
  end

  defp state(status) when status in ["planning", "running"], do: %{status: "in_progress"}
  defp state("passed"), do: %{status: "completed", conclusion: "success"}
  defp state("failed"), do: %{status: "completed", conclusion: "failure"}
  defp state(status), do: %{status: "completed", conclusion: status}

  defp title(%Run{status: "planning"}), do: "Finding what to run"
  defp title(%Run{status: "skipped"}), do: "No trigger starts on this event"
  defp title(%Run{jobs: []} = run), do: String.capitalize(run.status)

  defp title(run) do
    finished = Enum.count(run.jobs, &Job.finished?/1)
    failed = Enum.count(run.jobs, &(&1.status == "failed"))

    cond do
      run.status == "running" -> "#{finished} of #{length(run.jobs)} targets finished"
      failed > 0 -> "#{failed} of #{length(run.jobs)} targets failed"
      true -> "#{String.capitalize(run.status)}: #{length(run.jobs)} targets"
    end
  end

  defp summary(%Run{jobs: []} = run), do: run.error || title(run)

  # Trigger and target names come from the repository.
  defp summary(run) do
    rows = Enum.map(run.jobs, &"| #{cell(&1.trigger)} | #{cell(Job.name(&1))} | #{&1.status} |")
    Enum.join(["| Trigger | Target | Status |", "| --- | --- | --- |" | rows], "\n")
  end

  defp cell(text), do: "`" <> String.replace(text, ~r/[`|\r\n]/, " ") <> "`"
end
