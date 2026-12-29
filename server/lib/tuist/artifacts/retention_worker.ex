defmodule Tuist.Artifacts.RetentionWorker do
  @moduledoc false
  use Oban.Worker,
    queue: :storage_retention,
    max_attempts: 3,
    unique: [keys: [:account_id], period: :infinity, states: :incomplete]

  import Ecto.Query, only: [from: 2]
  import Tuist.Storage.Workers.ArtifactRetentionWorker

  alias Tuist.Accounts.Account
  alias Tuist.Artifacts
  alias Tuist.Artifacts.Package
  alias Tuist.Artifacts.Publication
  alias Tuist.Projects.Project
  alias Tuist.Repo
  alias Tuist.Storage
  alias Tuist.Storage.RetentionPolicy

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"account_id" => account_id} = args} = job) do
    with {:enabled, days} <- effective_retention_days(args, :app_previews),
         %Account{} = account <- Repo.get(Account, account_id),
         {:ok, %{body: body}} <-
           Storage.list_objects("#{account.id}/", account, max_keys: 500, continuation_token: args["continuation_token"]),
         {:ok, next} <- Storage.next_page(body, args["continuation_token"]),
         :ok <- sweep(account, body.contents, days) do
      if next, do: reschedule_with_args(job, Map.put(args, "continuation_token", next)), else: :ok
    else
      :disabled -> :ok
      nil -> :ok
      error -> error
    end
  end

  defp sweep(account, objects, days) do
    objects
    |> Enum.group_by(&Package.publication_key(&1.key, account.id))
    |> Enum.reduce_while(:ok, fn
      {nil, _}, :ok ->
        {:cont, :ok}

      {{project_id, key}, objects}, :ok ->
        with {:ok, keys} <- mark_expired(account, project_id, key, objects, days),
             :ok <- Storage.delete_objects(keys, account) do
          {:cont, :ok}
        else
          error -> {:halt, error}
        end
    end)
  end

  defp mark_expired(account, project_id, key, objects, days) do
    Repo.transaction(fn ->
      Artifacts.lock(project_id, key)
      cutoff = RetentionPolicy.cutoff(:preview_app_build, :air, days)

      # Hold ownership stable until the tombstone commits. A previous owner's
      # bucket can still contain objects after a project transfer.
      owner = Repo.one(from p in Project, where: p.id == ^project_id, select: p.account_id, lock: "FOR SHARE")
      publication = if owner == account.id, do: Repo.get_by(Publication, project_id: project_id, key: key)

      case publication do
        %Publication{} ->
          if publication.expired or DateTime.before?(publication.inserted_at, cutoff) do
            Artifacts.expire(publication)
            Enum.map(objects, & &1.key)
          else
            []
          end

        nil ->
          keys = for object <- objects, RetentionPolicy.written_before?(object, cutoff), do: object.key

          # Fence abandoned uploads before a remote delete can race publication.
          if owner == account.id and keys != [] do
            Repo.insert!(%Publication{project_id: project_id, key: key, intent: %{}, contents: %{}, expired: true})
          end

          keys
      end
    end)
  end
end
