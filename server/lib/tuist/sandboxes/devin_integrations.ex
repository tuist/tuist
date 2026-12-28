defmodule Tuist.Sandboxes.DevinIntegrations do
  @moduledoc """
  Account-owned Devin connections. Tuist serves the account's `tuist-linux`
  and `tuist-macos` Devin outposts: it polls their queues
  (`Tuist.Sandboxes.Workers.DevinPollWorker`), claims each session and runs
  Devin's own worker, `devin-remote serve`, in a sandbox of that platform
  (`Tuist.Sandboxes.Workers.DevinSessionWorker`), so every tool call of the
  session, file edits included, happens in the sandbox.
  """
  import Ecto.Query

  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Authorization
  alias Tuist.FeatureFlags
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Devin.Client
  alias Tuist.Sandboxes.DevinIntegration
  alias Tuist.Sandboxes.EgressPolicies
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.Workers.DevinSessionWorker
  alias Tuist.Sandboxes.Xcode

  @outposts [
    {"tuist-linux", "linux", "Tuist Linux sandboxes"},
    {"tuist-macos", "macos", "Tuist macOS sandboxes with Xcode, for building and testing Apple apps"}
  ]

  def get(account_id), do: Repo.get_by(DevinIntegration, account_id: account_id)
  def get_by_id(id), do: Repo.get(DevinIntegration, id)

  def list_enabled do
    from(i in DevinIntegration, where: i.enabled and not is_nil(i.api_token), preload: :account)
    |> Repo.all()
    |> Enum.filter(&FeatureFlags.devin_integration_enabled?(&1.account))
  end

  @doc """
  Checks the token with Devin, creates the outposts the account lacks, and
  saves the connection. `params` takes `api_token`, and optionally
  `xcode_version` and `max_sessions`.
  """
  def connect(account_id, user, params) do
    token = params |> Map.get("api_token", "") |> to_string() |> String.trim()

    with true <- Regex.match?(DevinIntegration.token_format(), token) || {:error, :invalid_token},
         :ok <- Xcode.served(blank_to_nil(params["xcode_version"])),
         :ok <- authorize(account_id, user),
         {:ok, outposts} <- ensure_outposts(token),
         :ok <- same_devin_account(get(account_id), outposts),
         {:ok, org_id} <- Client.org_id(token) do
      attrs =
        params
        |> Map.take(["xcode_version", "max_sessions"])
        |> Map.merge(%{
          "api_token" => token,
          "linux_outpost_id" => outposts["linux"],
          "macos_outpost_id" => outposts["macos"],
          "devin_org_id" => org_id
        })

      save = fn ->
        mutate(account_id, user, fn account ->
          existing = get(account.id)

          (existing || %DevinIntegration{account_id: account.id})
          |> DevinIntegration.changeset(attrs)
          |> stamp_connection(existing)
          |> Repo.insert_or_update()
        end)
      end

      # The user's sign-in may have been revoked during the calls to Devin.
      case Accounts.issue_account_access(user, save) do
        {:error, :credentials_revoked} -> {:error, :forbidden}
        result -> log_change(result, "connected", user)
      end
    end
  end

  @doc """
  Stops serving the outposts and forgets the token. Session workers see the
  integration disabled at their next check and delete their sandboxes.
  """
  def disconnect(account_id, user) do
    account_id
    |> mutate(user, fn account -> revoke(account.id) end)
    |> log_change("disconnected", user)
  end

  @doc """
  What `disconnect/2` does, inside the transaction of a caller that holds the
  account's row.
  """
  def revoke(account_id) do
    case get(account_id) do
      nil ->
        {:ok, nil}

      integration ->
        with {:ok, disconnected} <-
               integration
               |> Ecto.Changeset.change(
                 enabled: false,
                 api_token: nil,
                 token_fingerprint: nil,
                 linux_outpost_id: nil,
                 macos_outpost_id: nil,
                 devin_org_id: nil
               )
               |> Repo.update(),
             {:ok, _job} <- Oban.insert(DevinSessionWorker.new_cleanup(integration)) do
          {:ok, disconnected}
        end
    end
  end

  @doc "Sets the egress policy new Linux sandboxes get, nil for the account's default."
  def choose_egress_policy(account_id, user, policy_id) do
    mutate(account_id, user, fn account ->
      case get(account.id) do
        nil ->
          {:error, :not_found}

        integration ->
          integration
          |> Ecto.Changeset.cast(%{egress_policy_id: policy_id}, [:egress_policy_id])
          |> EgressPolicies.validate_choice()
          |> Repo.update()
      end
    end)
  end

  # The row records no actor, and a connection gives the account's Devin
  # sessions CI access, so who changed it is logged (never the token).
  defp log_change({:ok, %DevinIntegration{} = integration} = result, change, user) do
    Sandboxes.log_account_action(integration.account_id, "Devin integration #{integration.id} #{change}", user)
    result
  end

  defp log_change(result, _change, _user), do: result

  # A new connection, or one after a disconnect, starts now. Saving a
  # connected integration again keeps its stamp, so its sessions' grants stand.
  defp stamp_connection(changeset, %DevinIntegration{enabled: true}), do: changeset

  defp stamp_connection(changeset, _existing),
    do: Ecto.Changeset.put_change(changeset, :connected_at, DateTime.utc_now(:second))

  @doc """
  Whether an exchanged Devin grant (`devin_integration_id` and
  `devin_org_id` in its claims, issued at `issued_at`, its `iat`) still
  stands: its integration is connected to the account, to the Devin
  organization the grant was issued for, since before the grant was issued.
  Reconnecting keeps the row, so the organization and the connection's
  start are what tell a later connection apart. A row connected before the
  stamp existed has none.
  """
  def grant_stands?(id, account_id, org_id, issued_at) when is_integer(issued_at) do
    issued_at = DateTime.from_unix!(issued_at)

    Repo.exists?(
      from i in DevinIntegration,
        where:
          i.id == ^id and i.account_id == ^account_id and i.devin_org_id == ^org_id and i.enabled and
            not is_nil(i.api_token) and (is_nil(i.connected_at) or i.connected_at <= ^issued_at)
    )
  end

  def grant_stands?(_id, _account_id, _org_id, _issued_at), do: false

  @doc """
  The integration's sandboxes that still exist, running, paused or failed,
  for the cleanup after a disconnect.
  """
  def sandboxes(%DevinIntegration{id: id}),
    do: Repo.all(from(s in Sandbox, where: s.devin_integration_id == ^id and s.state != :deleted))

  # Sessions running under the old token belong to another Devin account's
  # queues: replacing it would strand their claims and sandboxes.
  defp same_devin_account(%DevinIntegration{enabled: true} = integration, outposts) do
    if {integration.linux_outpost_id, integration.macos_outpost_id} == {outposts["linux"], outposts["macos"]},
      do: :ok,
      else: {:error, :different_devin_account}
  end

  defp same_devin_account(_integration, _outposts), do: :ok

  defp blank_to_nil(value) when value in [nil, ""], do: nil
  defp blank_to_nil(value), do: value

  def record_poll(%DevinIntegration{} = integration, error) do
    Repo.update_all(from(i in DevinIntegration, where: i.id == ^integration.id),
      set: [last_polled_at: DateTime.utc_now(:second), last_error: error]
    )
  end

  @doc """
  Stores the Devin organization of an integration connected before Tuist
  kept it, so its sessions can sign in (`session_account/2`).
  """
  def ensure_org_id(%DevinIntegration{devin_org_id: nil, api_token: token} = integration) when is_binary(token) do
    with {:ok, org_id} <- Client.org_id(token) do
      integration |> DevinIntegration.changeset(%{"devin_org_id" => org_id}) |> Repo.update()
    end
  end

  def ensure_org_id(%DevinIntegration{} = integration), do: {:ok, integration}

  @doc """
  The account a Devin session signs in to with its identity token: the one
  whose enabled integration serves `org_id`, while Tuist runs the session
  (`devin_id`) on one of the integration's sandboxes. Sessions running on
  Devin's own machines, or on another account's, get nothing.
  """
  def session_account(org_id, devin_id) when is_binary(org_id) and is_binary(devin_id) do
    query =
      from i in DevinIntegration,
        join: s in Sandbox,
        on: s.devin_integration_id == i.id and s.devin_session_id == ^devin_id and s.state != :deleted,
        where: i.devin_org_id == ^org_id and i.enabled and not is_nil(i.api_token),
        limit: 1,
        preload: [:account],
        select: i

    case Repo.one(query) do
      %DevinIntegration{account: account} = integration ->
        if FeatureFlags.devin_integration_enabled?(account),
          do: {:ok, account, integration},
          else: {:error, :devin_session_not_served}

      nil ->
        {:error, :devin_session_not_served}
    end
  end

  def session_account(_org_id, _devin_id), do: {:error, :devin_session_not_served}

  def acceptor_id(%DevinIntegration{id: id}), do: "tuist-" <> id

  def platform(%DevinIntegration{macos_outpost_id: id}, id), do: :darwin
  def platform(%DevinIntegration{linux_outpost_id: id}, id), do: :linux

  def outposts(%DevinIntegration{} = integration), do: [integration.linux_outpost_id, integration.macos_outpost_id]

  def public_status(nil), do: nil

  def public_status(integration),
    do:
      Map.take(integration, [
        :id,
        :enabled,
        :linux_outpost_id,
        :macos_outpost_id,
        :xcode_version,
        :max_sessions,
        :egress_policy_id,
        :last_error,
        :last_polled_at,
        :updated_at
      ])

  # The outposts by platform, created when the token's organization lacks them.
  defp ensure_outposts(token) do
    with {:ok, existing} <- Client.outposts(token) do
      Enum.reduce_while(@outposts, {:ok, %{}}, fn {name, platform, description}, {:ok, acc} ->
        found = Enum.find(existing, &(get_in(&1, ["spec", "name"]) == name))

        result =
          if found, do: {:ok, found}, else: Client.create_outpost(token, name, platform, description)

        case result do
          {:ok, %{"metadata" => %{"outpost_id" => id}}} -> {:cont, {:ok, Map.put(acc, platform, id)}}
          {:ok, _} -> {:halt, {:error, :unexpected_response}}
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)
    end
  end

  defp authorize(account_id, user) do
    case Repo.get(Account, account_id) do
      nil ->
        {:error, :not_found}

      account ->
        cond do
          Authorization.authorize(:account_agent_integrations_update, user, account) != :ok -> {:error, :forbidden}
          not FeatureFlags.devin_integration_enabled?(account) -> {:error, :disabled}
          true -> :ok
        end
    end
  end

  # Reload authorization on every mutation, including events from already-open pages.
  defp mutate(account_id, user, fun) do
    Sandboxes.with_sandbox_lock(
      "devin-integration:#{account_id}",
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
