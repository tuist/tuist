defmodule Tuist.Accounts.AmpWorkspaceConnections do
  @moduledoc false

  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AmpWorkspaceConnection
  alias Tuist.Accounts.Audit
  alias Tuist.Repo

  def list(%Account{id: account_id}) do
    Repo.all(from c in AmpWorkspaceConnection, where: c.account_id == ^account_id, order_by: c.id)
  end

  def create(%Account{id: account_id}, attrs, actor) do
    changeset = AmpWorkspaceConnection.changeset(%AmpWorkspaceConnection{account_id: account_id}, attrs)

    Repo.transact(fn ->
      with {:ok, connection} <- Repo.insert(changeset) do
        audit!(connection, "created", actor)
        {:ok, connection}
      end
    end)
  end

  def delete(%Account{id: account_id}, connection_id, actor) do
    query = from c in AmpWorkspaceConnection, where: c.id == ^connection_id and c.account_id == ^account_id, select: c

    Repo.transact(fn ->
      case Repo.delete_all(query) do
        {0, _} ->
          {:error, :not_found}

        {1, [connection]} ->
          audit!(connection, "deleted", actor)
          {:ok, connection}
      end
    end)
  end

  defp audit!(connection, action, actor) do
    Audit.record!(connection.account_id, action, "amp_workspace_connection", connection.id, actor, %{
      "workspace_id" => connection.workspace_id,
      "project_id" => connection.project_id
    })
  end

  @doc """
  The account a verified Amp orb exchanges into. A connection matches the
  orb's workspace and, when it names one, the orb's Amp project. Without an
  account handle, exactly one account must match. Returns the connection's
  ID too, which the orb's token names.
  """
  def account_for_workspace(workspace_id, project_id, account_handle) do
    query =
      from connection in AmpWorkspaceConnection,
        join: account in assoc(connection, :account),
        where: connection.workspace_id == ^workspace_id,
        select: {connection.id, account}

    query =
      if project_id,
        do: where(query, [c], is_nil(c.project_id) or c.project_id == ^project_id),
        else: where(query, [c], is_nil(c.project_id))

    query = if account_handle in [nil, ""], do: query, else: where(query, [_, account], account.name == ^account_handle)

    case Repo.all(query) do
      [] -> {:error, :amp_workspace_not_connected}
      [{connection_id, account}] -> {:ok, account, connection_id}
      rows -> {:error, :ambiguous_amp_workspace, rows |> Enum.map(&elem(&1, 1).name) |> Enum.sort()}
    end
  end
end
