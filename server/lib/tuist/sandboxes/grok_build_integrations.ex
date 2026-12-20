defmodule Tuist.Sandboxes.GrokBuildIntegrations do
  @moduledoc """
  Account-owned Grok Build connections. Tuist registers the `tuist-linux` and
  `tuist-macos` any-repo pools in the connected Grok Build team, watches their
  queues (`Tuist.Sandboxes.Workers.GrokBuildPollWorker`), claims each agent and
  runs Grok Build's own pool worker, `cursor-agent worker`, in a sandbox of
  that platform (`Tuist.Sandboxes.Workers.GrokBuildSessionWorker`), so every
  tool call of the agent, file edits included, happens in the sandbox.
  """
  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Authorization
  alias Tuist.FeatureFlags
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.GrokBuild.Client
  alias Tuist.Sandboxes.GrokBuildIntegration
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.Workers.GrokBuildPollWorker
  alias Tuist.Sandboxes.Workers.GrokBuildSessionWorker
  alias Tuist.Sandboxes.Xcode

  @pools [{"tuist-linux", :linux}, {"tuist-macos", :darwin}]

  # How long Grok Build waits for a paused sandbox's worker to come back for
  # a follow-up before it gives the agent to another worker. A Mac resumes
  # and reconnects well within it.
  @worker_ready_timeout_seconds 600

  def pools, do: @pools
  def pool_names, do: Enum.map(@pools, &elem(&1, 0))
  def platform(pool), do: @pools |> List.keyfind(pool, 0) |> elem(1)

  def get(account_id), do: Repo.get_by(GrokBuildIntegration, account_id: account_id)
  def get_by_id(id), do: Repo.get(GrokBuildIntegration, id)

  def list_enabled do
    from(i in GrokBuildIntegration, where: i.enabled and not is_nil(i.api_key), preload: :account)
    |> Repo.all()
    |> Enum.filter(&FeatureFlags.grok_build_integration_enabled?(&1.account))
  end

  @doc """
  Checks the key with Grok Build, registers the pools, and saves the
  connection. `params` takes `api_key`, and optionally `xcode_version` and
  `max_sessions`.
  """
  def connect(account_id, user, params) do
    key = params |> Map.get("api_key", "") |> to_string() |> String.trim()

    with true <- Regex.match?(GrokBuildIntegration.key_format(), key) || {:error, :invalid_key},
         :ok <- Xcode.served(blank_to_nil(params["xcode_version"])),
         :ok <- authorize(account_id, user),
         # Refuse a key Tuist won't save before writing to its team. A team
         # with no pools yet shows its ID only once Tuist registers them.
         {:ok, known_team_id} <- known_team_id(key),
         :ok <- check_team(account_id, known_team_id, key),
         :ok <- register_pools(key),
         {:ok, team_id} <- team_id(key),
         :ok <- check_team(account_id, team_id, key) do
      attrs =
        params
        |> Map.take(["xcode_version", "max_sessions"])
        |> Map.merge(%{"api_key" => key, "grok_team_id" => team_id})

      mutate(account_id, user, fn account ->
        (get(account.id) || %GrokBuildIntegration{account_id: account.id})
        |> GrokBuildIntegration.changeset(attrs)
        |> Repo.insert_or_update()
      end)
    end
  end

  @doc """
  Stops serving the pools and forgets the key. Session workers see the
  integration disabled at their next check, and a cleanup job deletes every
  sandbox it left and frees the claims of its agents, so their waiting turns
  end instead of waiting for a worker. The pools stay registered in Grok
  Build, empty.
  """
  def disconnect(account_id, user) do
    mutate(account_id, user, fn account ->
      case get(account.id) do
        nil ->
          {:ok, nil}

        %GrokBuildIntegration{api_key: key} = integration ->
          with {:ok, disconnected} <-
                 integration
                 |> Ecto.Changeset.change(enabled: false, api_key: nil, key_fingerprint: nil, grok_team_id: nil)
                 |> Repo.update(),
               {:ok, _job} <- insert_cleanup(integration, key) do
            {:ok, disconnected}
          end
      end
    end)
  end

  # The agents Tuist holds claims for: those with a sandbox, and those whose
  # start is still waiting for one.
  defp insert_cleanup(integration, key) do
    agent_ids =
      integration
      |> sandboxes()
      |> MapSet.new(& &1.grok_build_agent_id)
      |> MapSet.union(GrokBuildPollWorker.busy_agents(integration))
      |> MapSet.to_list()

    integration |> GrokBuildSessionWorker.new_cleanup(key, agent_ids) |> Oban.insert()
  end

  @doc "The integration's sandboxes that still exist, running, paused or failed."
  def sandboxes(%GrokBuildIntegration{id: id}),
    do: Repo.all(from(s in Sandbox, where: s.grok_build_integration_id == ^id and s.state != :deleted))

  def record_poll(%GrokBuildIntegration{} = integration, error) do
    Repo.update_all(from(i in GrokBuildIntegration, where: i.id == ^integration.id),
      set: [last_polled_at: DateTime.utc_now(:second), last_error: error]
    )
  end

  def public_status(nil), do: nil

  def public_status(integration),
    do: Map.take(integration, [:id, :enabled, :xcode_version, :max_sessions, :last_error, :last_polled_at, :updated_at])

  defp register_pools(key) do
    Enum.reduce_while(pool_names(), :ok, fn name, :ok ->
      case Client.register_pool(key, name, @worker_ready_timeout_seconds) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  # The team owning the pools Tuist just registered, which is the key's team.
  defp team_id(key) do
    with {:ok, pools} <- Client.pools(key) do
      case Enum.find(pools, &(&1["poolName"] == "tuist-linux" and &1["scope"] == "team")) do
        %{"ownerId" => owner} when is_integer(owner) or is_binary(owner) -> {:ok, to_string(owner)}
        _ -> {:error, :unexpected_response}
      end
    end
  end

  # The key's team from any team pool it already has, or nil.
  defp known_team_id(key) do
    with {:ok, pools} <- Client.pools(key) do
      case Enum.find(pools, &(&1["scope"] == "team" and (is_integer(&1["ownerId"]) or is_binary(&1["ownerId"])))) do
        %{"ownerId" => owner} -> {:ok, to_string(owner)}
        nil -> {:ok, nil}
      end
    end
  end

  defp check_team(_account_id, nil, _key), do: :ok

  defp check_team(account_id, team_id, key) do
    with :ok <- same_team(get(account_id), team_id), do: unclaimed(account_id, team_id, key)
  end

  # Agents running under the old key belong to another team's pools:
  # replacing it would strand their claims and sandboxes.
  defp same_team(%GrokBuildIntegration{enabled: true, grok_team_id: current}, team_id) when current != team_id,
    do: {:error, :different_grok_team}

  defp same_team(_integration, _team_id), do: :ok

  # The team or key already serves another Tuist account: the same error the
  # unique indexes give on save.
  defp unclaimed(account_id, team_id, key) do
    fingerprint = GrokBuildIntegration.fingerprint(key)

    other =
      Repo.one(
        from(i in GrokBuildIntegration,
          where: i.account_id != ^account_id and (i.grok_team_id == ^team_id or i.key_fingerprint == ^fingerprint),
          limit: 1
        )
      )

    case other do
      nil -> :ok
      %GrokBuildIntegration{grok_team_id: ^team_id} -> taken(:grok_team_id)
      _ -> taken(:key_fingerprint)
    end
  end

  defp taken(field),
    do:
      {:error,
       %GrokBuildIntegration{} |> Ecto.Changeset.change() |> Ecto.Changeset.add_error(field, "has already been taken")}

  defp blank_to_nil(value) when value in [nil, ""], do: nil
  defp blank_to_nil(value), do: value

  defp authorize(account_id, user) do
    case Repo.get(Account, account_id) do
      nil ->
        {:error, :not_found}

      account ->
        cond do
          Authorization.authorize(:account_agent_integrations_update, user, account) != :ok -> {:error, :forbidden}
          not FeatureFlags.grok_build_integration_enabled?(account) -> {:error, :disabled}
          true -> :ok
        end
    end
  end

  # Reload authorization on every mutation, including events from already-open pages.
  defp mutate(account_id, user, fun) do
    Sandboxes.with_sandbox_lock(
      "grok-build-integration:#{account_id}",
      fn ->
        Repo.transaction(fn ->
          account = Repo.one!(from a in Account, where: a.id == ^account_id, lock: "FOR UPDATE")

          with :ok <- Authorization.authorize(:account_agent_integrations_update, user, account),
               {:ok, result} <- fun.(account) do
            result
          else
            {:error, reason} -> Repo.rollback(reason)
          end
        end)
      end,
      wait: false
    )
  end
end
