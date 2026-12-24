defmodule LuftServer.Git do
  @moduledoc """
  Private Git storage for authorized behavior proposals and organization files.
  Callers must check the current scope and workspace grants before calling, and
  recheck before saving.
  Tuist owns organizations; this table maps each to its ops repository,
  not its separate project repositories.

  The first use creates the repository and records that in `provisioned_at`.
  From then on a repository Enroute does not know is lost, not new: calls answer
  `{:error, :repository_missing}` and never create an empty one in its place.
  """
  import Ecto.Query, only: [from: 2]

  alias LuftServer.Git.Enroute.Api.V1alpha1, as: API
  alias LuftServer.Git.Enroute.Common.V1alpha1, as: Common
  alias LuftServer.Git.OpsRepository
  alias LuftServer.Repo

  require Logger

  @limit 262_144

  @doc "The largest file a commit may write: a larger one could never be read back."
  def max_file_bytes, do: @limit

  @doc "Whether this server is connected to Git storage."
  def available?, do: is_binary(Application.get_env(:luft_server, :git_endpoint))

  @doc "Every file under `prefix` on main as `%{path => bytes}`; empty before the first commit."
  def files(organization_id, prefix) when is_integer(organization_id) do
    with_channel(organization_id, fn channel, opts ->
      with {:ok, repo} <- repository(channel, opts, organization_id),
           {:ok, %Common.ObjectId{} = head} <- tip(channel, opts, repo, "refs/heads/main"),
           {:ok, entries} <- tree(channel, opts, repo, head) do
        entries
        |> Enum.filter(&(&1.kind == :OBJECT_KIND_BLOB and String.starts_with?(&1.path, prefix)))
        |> read_all(channel, opts, repo)
      else
        {:ok, nil} -> {:ok, %{}}
        error -> error
      end
    end)
  end

  @doc """
  Commits one file change to main: bytes write the file, `:delete` removes it.
  Git reapplies it when another writer moves main, so other files are kept.
  """
  def commit(scope, message, path, change) when is_integer(scope.organization_id) do
    with_channel(scope.organization_id, fn channel, opts ->
      with {:ok, repo} <- repository(channel, opts, scope.organization_id),
           {:ok, _} <-
             API.CommitService.Stub.create_commit(
               channel,
               %API.CreateCommitRequest{
                 repo: repo,
                 branch: "refs/heads/main",
                 message: message,
                 author: identity(scope),
                 changes: [path_change(path, change)]
               },
               opts
             ) do
        :ok
      end
    end)
  end

  @doc """
  Runs `fun` with one connection to the organization's repository, for work that
  reads a branch and then commits against what it read.
  """
  def session(organization_id, fun) when is_integer(organization_id) do
    with_channel(organization_id, fn channel, opts ->
      with {:ok, repo} <- repository(channel, opts, organization_id),
           do: fun.(%{channel: channel, opts: opts, repo: repo})
    end)
  end

  @doc "A branch's commit and its files as `{commit, %{path => object}}`, or nil without the branch."
  def branch(git, name) do
    case tip(git.channel, git.opts, git.repo, name) do
      {:ok, nil} ->
        {:ok, nil}

      {:ok, head} ->
        with {:ok, entries} <- tree(git.channel, git.opts, git.repo, head) do
          files =
            for %{kind: :OBJECT_KIND_BLOB} = e <- entries, into: %{}, do: {e.path, e.object_id}

          {:ok, {head, files}}
        end

      error ->
        error
    end
  end

  def object(git, id), do: read(git.channel, git.opts, git.repo, id)

  @doc """
  Commits `changes`, a map of path to bytes or `:delete`, only if the branch is
  still at `head` (nil: does not exist yet). Another writer's commit in between
  answers `{:error, :revision_conflict}` and changes nothing.
  """
  def commit_on(git, scope, name, head, message, changes) do
    expected = if head, do: {:commit_id, head}, else: {:absent, %API.ExpectedOldCommit.Absent{}}

    request = %API.CreateCommitRequest{
      repo: git.repo,
      branch: name,
      expected_old_commit: %API.ExpectedOldCommit{expectation: expected},
      message: message,
      author: identity(scope),
      changes: Enum.map(changes, fn {path, change} -> path_change(path, change) end)
    }

    case API.CommitService.Stub.create_commit(git.channel, request, git.opts) do
      {:ok, _} -> :ok
      {:error, %GRPC.RPCError{status: 9}} -> {:error, :revision_conflict}
      error -> error
    end
  end

  @doc "Moves a branch to another name, so its history stays reachable."
  def rename(git, from, head, to) do
    updates = [
      %API.RefUpdate{refname: to, new_object_id: head},
      %API.RefUpdate{refname: from, old_object_id: head}
    ]

    case API.RefService.Stub.update_refs(
           git.channel,
           %API.UpdateRefsRequest{repo: git.repo, atomic: true, updates: updates},
           git.opts
         ) do
      {:ok, %{outcomes: outcomes}} ->
        if Enum.all?(outcomes, &is_nil(&1.rejection)),
          do: :ok,
          else: {:error, :revision_conflict}

      error ->
        error
    end
  end

  defp path_change(path, :delete),
    do: %API.PathChange{path: path, change: {:delete, %API.DeleteFile{}}}

  defp path_change(path, content),
    do: %API.PathChange{path: path, change: {:put, %API.PutFile{content: content}}}

  # Creating is idempotent on the key, so a crash before the update below, or
  # two replicas arriving together, end with one recorded repository.
  defp repository(channel, opts, organization_id) do
    with {:ok, %{id: key, provisioned_at: nil}} <- mapping(organization_id),
         repo = %Common.RepoKey{key: key},
         {:ok, _} <-
           API.RepositoryService.Stub.create_repository(
             channel,
             %API.CreateRepositoryRequest{repo: repo},
             opts
           ) do
      Repo.update_all(
        from(r in OpsRepository, where: r.id == ^key and is_nil(r.provisioned_at)),
        set: [provisioned_at: DateTime.utc_now(:second)]
      )

      {:ok, repo}
    else
      {:ok, %{id: key}} -> {:ok, %Common.RepoKey{key: key}}
      error -> error
    end
  end

  defp identity(scope) do
    %API.Identity{
      name: "Luft user #{scope.user_id}",
      email: "user-#{scope.user_id}@luft.invalid"
    }
  end

  def main(scope) do
    with_channel(scope.organization_id, fn channel, opts ->
      with {:ok, repo} <- repository(channel, opts, scope.organization_id),
           {:ok, id} <- tip(channel, opts, repo, "refs/heads/main"),
           do: {:ok, id && id.hex}
    end)
  end

  def merge(scope, snapshot, pin) do
    with_channel(scope.organization_id, fn channel, opts ->
      with {:ok, _} <- verify_on(channel, opts, scope, snapshot, pin),
           repo = %Common.RepoKey{key: pin["repository_key"]},
           {:ok, head} <- tip(channel, opts, repo, "refs/heads/main") do
        cond do
          head && head.hex == pin["commit_id"] ->
            {:ok, pin}

          (head && head.hex) == snapshot["base_commit_id"] ->
            advance_main(channel, opts, repo, head, pin)

          true ->
            merged_on(channel, opts, scope, snapshot, pin, head)
        end
      end
    end)
  end

  def merged(scope, snapshot, pin) do
    with_channel(scope.organization_id, fn channel, opts ->
      with {:ok, _} <- verify_on(channel, opts, scope, snapshot, pin),
           repo = %Common.RepoKey{key: pin["repository_key"]},
           {:ok, head} <- tip(channel, opts, repo, "refs/heads/main") do
        merged_on(channel, opts, scope, snapshot, pin, head)
      end
    end)
  end

  defp advance_main(channel, opts, repo, head, pin) do
    with :ok <- ancestor(channel, opts, repo, head, %Common.ObjectId{hex: pin["commit_id"]}),
         {:ok, %{outcomes: [%{refname: "refs/heads/main", rejection: nil}]}} <-
           API.RefService.Stub.update_refs(
             channel,
             %API.UpdateRefsRequest{
               repo: repo,
               atomic: true,
               updates: [
                 %API.RefUpdate{
                   refname: "refs/heads/main",
                   old_object_id: head,
                   new_object_id: %Common.ObjectId{hex: pin["commit_id"]}
                 }
               ]
             },
             opts
           ) do
      {:ok, pin}
    else
      {:error, %GRPC.RPCError{} = error} -> {:error, error}
      _ -> {:error, :revision_conflict}
    end
  end

  defp merged_on(_channel, _opts, _scope, _snapshot, _pin, nil), do: {:error, :revision_conflict}

  defp merged_on(channel, opts, scope, snapshot, pin, head) do
    repo = %Common.RepoKey{key: pin["repository_key"]}

    with :ok <- ancestor(channel, opts, repo, %Common.ObjectId{hex: pin["commit_id"]}, head),
         {:ok, _} <-
           verify_on(channel, opts, scope, snapshot, Map.put(pin, "commit_id", head.hex)) do
      {:ok, pin}
    end
  end

  defp ancestor(_channel, _opts, _repo, nil, _descendant), do: :ok

  defp ancestor(channel, opts, repo, ancestor, descendant) do
    case API.RefService.Stub.is_ancestor(
           channel,
           %API.IsAncestorRequest{
             repo: repo,
             ancestor_commit_id: ancestor,
             descendant_commit_id: descendant
           },
           opts
         ) do
      {:ok, %{is_ancestor: true}} -> :ok
      {:error, _} = error -> error
      _ -> {:error, :revision_conflict}
    end
  end

  defp path(scope), do: "accounts/#{scope.account_id}/release.json"

  def publish(scope, snapshot, parent, existing) when is_integer(scope.organization_id) do
    with_channel(scope.organization_id, fn channel, opts ->
      if existing do
        verify_on(channel, opts, scope, snapshot, existing)
      else
        with {:ok, repo} <- repository(channel, opts, scope.organization_id),
             {:ok, commit} <- publish_on(channel, opts, scope, repo, snapshot, parent) do
          verify_on(channel, opts, scope, snapshot, %{
            "repository_key" => repo.key,
            "commit_id" => commit.hex
          })
        end
      end
    end)
  end

  def verify(scope, snapshot, pin) do
    with_channel(scope.organization_id, &verify_on(&1, &2, scope, snapshot, pin))
  end

  defp mapping(organization) do
    case Repo.get_by(OpsRepository, organization_id: organization) do
      nil ->
        Repo.insert(%OpsRepository{organization_id: organization},
          on_conflict: {:replace, [:organization_id]},
          conflict_target: [:organization_id],
          returning: true
        )

      mapping ->
        {:ok, mapping}
    end
  end

  defp publish_on(channel, opts, scope, repo, snapshot, parent) do
    branch = "refs/heads/releases/#{scope.account_id}/#{snapshot["hash"]}"

    with {:ok, tip} <- tip(channel, opts, repo, branch),
         {:ok, tip} <- fork(channel, opts, repo, branch, tip, parent) do
      if tip && tip.hex != parent do
        {:ok, tip}
      else
        expected =
          if tip,
            do: %API.ExpectedOldCommit{expectation: {:commit_id, tip}},
            else: %API.ExpectedOldCommit{expectation: {:absent, %API.ExpectedOldCommit.Absent{}}}

        request = %API.CreateCommitRequest{
          repo: repo,
          branch: branch,
          expected_old_commit: expected,
          message: "Propose behavior release #{snapshot["hash"]}",
          author: identity(scope),
          changes: [
            %API.PathChange{
              path: path(scope),
              change: {:put, %API.PutFile{content: Jason.encode!(snapshot)}}
            }
          ]
        }

        case API.CommitService.Stub.create_commit(channel, request, opts) do
          {:ok, result} -> {:ok, result.commit_id}
          # A concurrent proposer may have won. Inspect, never append blindly.
          {:error, %GRPC.RPCError{status: 9}} -> tip(channel, opts, repo, branch)
          error -> error
        end
      end
    end
  end

  defp fork(channel, opts, repo, branch, nil, parent) when is_binary(parent) do
    with {:ok, _} <-
           API.RefService.Stub.update_refs(
             channel,
             %API.UpdateRefsRequest{
               repo: repo,
               atomic: true,
               updates: [
                 %API.RefUpdate{refname: branch, new_object_id: %Common.ObjectId{hex: parent}}
               ]
             },
             opts
           ),
         {:ok, tip} when not is_nil(tip) <- tip(channel, opts, repo, branch) do
      {:ok, tip}
    else
      _ -> {:error, :revision_conflict}
    end
  end

  defp fork(_channel, _opts, _repo, _branch, tip, _parent), do: {:ok, tip}

  defp tip(channel, opts, repo, branch) do
    with {:ok, result} <-
           API.RefService.Stub.list_refs(
             channel,
             %API.ListRefsRequest{repo: repo, prefixes: [branch]},
             opts
           ) do
      {:ok, Enum.find_value(result.refs, &if(&1.name == branch, do: &1.object_id))}
    end
  end

  defp verify_on(channel, opts, scope, snapshot, pin) do
    with %OpsRepository{id: key} <-
           Repo.get_by(OpsRepository, organization_id: scope.organization_id),
         true <- pin["repository_key"] == key,
         commit when is_binary(commit) <- pin["commit_id"],
         true <- Regex.match?(~r/\A[0-9a-f]{40}\z/, commit),
         repo = %Common.RepoKey{key: key},
         {:ok, entries} <- tree(channel, opts, repo, %Common.ObjectId{hex: commit}),
         path = path(scope),
         %{object_id: object} <-
           Enum.find(entries, &(&1.path == path and &1.kind == :OBJECT_KIND_BLOB)),
         {:ok, bytes} <- read(channel, opts, repo, object),
         {:ok, ^snapshot} <- Jason.decode(bytes) do
      {:ok, pin}
    else
      {:error, %GRPC.RPCError{}} = error -> error
      _ -> {:error, :revision_conflict}
    end
  end

  # A truncated listing is a prefix, not an answer.
  defp tree(channel, opts, repo, object) do
    with {:ok, batches} <-
           API.ObjectService.Stub.list_tree(
             channel,
             %API.ListTreeRequest{repo: repo, object_id: object},
             opts
           ) do
      Enum.reduce_while(batches, {:ok, []}, fn
        {:error, %GRPC.RPCError{}} = error, _ -> {:halt, error}
        {:ok, %{entries: entries, truncated: false}}, {:ok, all} -> {:cont, {:ok, all ++ entries}}
        _, _ -> {:halt, {:error, :revision_conflict}}
      end)
    end
  end

  defp read_all(entries, channel, opts, repo) do
    Enum.reduce_while(entries, {:ok, %{}}, fn entry, {:ok, files} ->
      case read(channel, opts, repo, entry.object_id) do
        {:ok, bytes} -> {:cont, {:ok, Map.put(files, entry.path, bytes)}}
        error -> {:halt, error}
      end
    end)
  end

  defp read(channel, opts, repo, object) do
    with {:ok, chunks} <-
           API.ObjectService.Stub.get_object(
             channel,
             %API.GetObjectRequest{repo: repo, object_id: object},
             opts
           ),
         do: content(chunks)
  end

  defp content(chunks) do
    Enum.reduce_while(chunks, {:ok, ""}, fn
      {:error, %GRPC.RPCError{}} = error, _ ->
        {:halt, error}

      {:ok, %{chunk: {:header, %{size: size, kind: :OBJECT_KIND_BLOB}}}}, {:ok, ""}
      when size <= @limit ->
        {:cont, {:ok, ""}}

      {:ok, %{chunk: {:header, %{kind: :OBJECT_KIND_BLOB}}}}, _ ->
        {:halt, {:error, :too_large}}

      {:ok, %{chunk: {:data, data}}}, {:ok, bytes}
      when byte_size(bytes) + byte_size(data) <= @limit ->
        {:cont, {:ok, bytes <> data}}

      _, _ ->
        {:halt, {:error, :revision_conflict}}
    end)
  end

  defp with_channel(organization_id, fun) do
    case Application.get_env(:luft_server, :git_endpoint) do
      endpoint when is_binary(endpoint) ->
        case GRPC.Stub.connect(endpoint, adapter_opts: [connect_timeout: 2_000, retry: 0]) do
          {:ok, channel} ->
            try do
              case fun.(channel, timeout: 2_000) do
                # Not found: the repository, or an object it should hold, is gone.
                {:error, %GRPC.RPCError{status: 5, message: detail}} ->
                  Logger.error(
                    "Git storage lost data of organization #{organization_id}: #{detail}"
                  )

                  {:error, :repository_missing}

                {:error, %GRPC.RPCError{}} ->
                  {:error, :unavailable}

                result ->
                  result
              end
            after
              GRPC.Stub.disconnect(channel)
            end

          _ ->
            {:error, :unavailable}
        end

      _ ->
        {:error, :unavailable}
    end
  rescue
    exception ->
      # The message can quote stored data, so log only what failed and where.
      Logger.error(
        "Git storage work failed with #{inspect(exception.__struct__)}\n" <>
          Exception.format_stacktrace(__STACKTRACE__)
      )

      {:error, :unavailable}
  catch
    :exit, _ -> {:error, :unavailable}
  end
end
