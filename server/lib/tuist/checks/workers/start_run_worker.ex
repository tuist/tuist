defmodule Tuist.Checks.Workers.StartRunWorker do
  @moduledoc """
  Starts the check run of a GitHub `push` or `pull_request` webhook for the
  account the delivering installation belongs to, when the commit its triggers
  are read from has a root `struo.star`. The file is looked up first, so other
  repositories' events never use a runner.

  Most events change no pull request or branch with checks, so it has no Oban
  `unique` option, whose check costs a query per insert. A redelivery finds
  the first delivery's run by its idempotency key.
  """
  use Oban.Worker, queue: :checks, max_attempts: 10

  import Ecto.Query

  alias Tuist.Checks
  alias Tuist.Repo
  alias Tuist.Sandboxes.Repositories
  alias Tuist.VCS.GitHubAppInstallation

  @no_commit String.duplicate("0", 40)

  @doc """
  The part of a webhook's payload a run needs, or nil when it can't start
  one: a deleted ref, a pull request action that changes neither its commit
  nor its base branch, or a pull request from a fork, whose code anyone can
  write.
  """
  def args_from_webhook("push", %{
        "ref" => "refs/" <> _ = ref,
        "before" => before,
        "after" => revision,
        "repository" => %{"full_name" => repository, "default_branch" => default_branch} = found
      })
      when revision != @no_commit do
    %{
      "repository" => repository,
      "github_repository_id" => found["id"],
      "event" => "vcs.ref_changed",
      "ref" => ref,
      "revision" => revision,
      "base" => if(before != @no_commit, do: before),
      "definition_revision" => revision,
      "trusted" => ref == "refs/heads/#{default_branch}",
      "idempotency_key" => "push:#{before}:#{revision}:#{hash(ref)}"
    }
  end

  # Another base branch has other triggers, so the old result says nothing.
  def args_from_webhook("pull_request", %{"action" => "edited", "changes" => %{"base" => _}} = params),
    do: args_from_webhook("pull_request", %{params | "action" => "synchronize"})

  def args_from_webhook("pull_request", %{
        "action" => action,
        "number" => number,
        "pull_request" => %{
          "head" => %{"sha" => revision, "repo" => %{"id" => repository_id}},
          "base" => %{"sha" => base, "ref" => branch, "repo" => %{"id" => repository_id}},
          "updated_at" => updated_at
        },
        "repository" => %{"full_name" => repository}
      })
      when action in ["opened", "synchronize", "reopened"] do
    %{
      "repository" => repository,
      "github_repository_id" => repository_id,
      "event" => "vcs.change_proposed",
      "ref" => "refs/heads/#{branch}",
      "revision" => revision,
      "base" => base,
      "definition_revision" => base,
      "pull_request_number" => number,
      # A redelivery has the same time. A force-push back to an earlier commit
      # doesn't, and needs a run of its own: the first one was cancelled.
      "idempotency_key" => "pull_request:#{number}:#{base}:#{revision}:#{updated_at}"
    }
  end

  def args_from_webhook(_event, _params), do: nil

  @doc """
  Whether a delivery with these `args` reaches an account with checks. The
  webhook asks before it enqueues one, since GitHub reports every push of every
  repository Tuist's App is installed on.
  """
  def wanted?(args), do: accounts(args) != []

  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: attempt}), do: Checks.retry_delay(attempt)

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    args
    |> accounts()
    |> Enum.map(&start_declared(&1, args))
    |> Enum.find(:ok, &match?({:error, _reason}, &1))
  end

  defp accounts(%{"installation_id" => installation_id} = args) do
    installation_id
    |> installations(args["account_id"])
    |> Enum.map(& &1.account)
    |> Enum.filter(&Checks.available?/1)
  end

  # `account_id` is there when an installation's own secret signed the
  # delivery (GitHub Enterprise Server), whose body can name any installation.
  # Tuist's App signed the others, so they never belong to such an installation.
  defp installations(installation_id, account_id) do
    query = from(i in GitHubAppInstallation, where: i.installation_id == ^to_string(installation_id), preload: :account)

    Repo.all(
      if account_id,
        do: where(query, [i], i.account_id == ^account_id),
        else: where(query, [i], is_nil(i.webhook_secret))
    )
  end

  defp start_declared(account, args) do
    # A newer run cancels a pull request's older ones, and runs are ordered by
    # ID. Taken before the pull request is read, so that an event found to be
    # current can't be ordered after one that is still to come.
    id = UUIDv7.generate()

    with {:ok, content} when is_binary(content) <-
           Repositories.read_file(account.id, args["repository"], "struo.star", args["definition_revision"]),
         {:ok, true} <- Checks.current_pull_request?(account, args) do
      start(account, id, args)
    else
      {:ok, _nothing_to_run} -> :ok
      {:error, _reason} = error -> error
    end
  end

  defp start(account, id, args) do
    result =
      Checks.start_run(account, %{
        id: id,
        repository: args["repository"],
        github_repository_id: args["github_repository_id"],
        event: args["event"],
        ref: args["ref"],
        revision: args["revision"],
        base: args["base"],
        definition_revision: args["definition_revision"],
        pull_request_number: args["pull_request_number"],
        trusted: args["trusted"] == true,
        idempotency_key: args["idempotency_key"]
      })

    case result do
      {:ok, _run} ->
        :ok

      # The account lost access, another repository took over the name, or git
      # allows a ref a run doesn't.
      {:error, reason} when reason in [:checks_unavailable, :unknown_repository] or is_struct(reason, Ecto.Changeset) ->
        :ok

      {:error, _reason} = error ->
        error
    end
  end

  # Refs can be longer than the key.
  defp hash(ref), do: :sha256 |> :crypto.hash(ref) |> Base.encode16(case: :lower) |> binary_part(0, 16)
end
