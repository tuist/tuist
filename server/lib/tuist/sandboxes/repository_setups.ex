defmodule Tuist.Sandboxes.RepositorySetups do
  @moduledoc """
  Repository setups: one github.com repository, connected to one of the
  account's projects, and the setup script that prepares the Macs created for
  it through the sandbox API (`create_sandbox` with `repository`, the Tuist
  Mac plugin, `tuist sandbox create --repository`), whatever agent asks for
  them. The Mac boots from the repository's ready snapshot for its Xcode: the
  default branch cloned to `$HOME/work/<name>`, the script run there, the
  build products in place.

  A setup is stored as an agent environment of kind `:repository_setup`, so
  the snapshot builds, their history and the refresh of
  `Tuist.Sandboxes.ClaudeCodeSnapshots` serve it as they serve a Linux Claude
  Code environment's `macos_setup_script`, which it replaces for its
  repository. Nothing that runs Claude Code or Managed Agents reads it.

  The script runs with the account's CI cache access while it builds, so
  only account administrators set or delete one.
  """
  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.AgentEnvironment
  alias Tuist.Sandboxes.ClaudeCodeSnapshots
  alias Tuist.Sandboxes.DiskSnapshot
  alias Tuist.Sandboxes.DiskSnapshots

  @repository ~r"\A[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9._-]{1,100}\z"

  def list(%Account{id: account_id}) do
    Repo.all(
      from(e in AgentEnvironment,
        where: e.account_id == ^account_id and e.kind == :repository_setup,
        order_by: [asc: e.repository]
      )
    )
  end

  def get(%Account{id: account_id}, repository) when is_binary(repository) do
    case Repo.one(
           from(e in AgentEnvironment,
             where: e.account_id == ^account_id and e.kind == :repository_setup,
             where: fragment("lower(?)", e.repository) == ^String.downcase(repository)
           )
         ) do
      nil -> {:error, :not_found}
      setup -> {:ok, setup}
    end
  end

  @doc """
  Creates or replaces the setup of `repository`, stored under its connected
  name, and starts building its snapshot for the default Xcode so the next
  Mac boots ready (Macs of another Xcode have theirs built when they ask).
  A changed script makes the snapshots of the old one unused: the next Mac
  of each Xcode boots bare and has its own built.

  `{:error, :repository_not_connected}` when no project of the account is
  connected to the github.com repository.
  """
  def put(%Account{} = account, repository, script) do
    with :ok <- validate_repository(repository),
         connected when is_binary(connected) <- ClaudeCodeSnapshots.connected_repository(account, repository) do
      setup =
        case get(account, connected) do
          {:ok, setup} -> setup
          {:error, :not_found} -> %AgentEnvironment{account_id: account.id}
        end

      with {:ok, setup} <-
             setup
             |> AgentEnvironment.repository_setup_changeset(%{
               account_id: account.id,
               repository: connected,
               macos_setup_script: script
             })
             |> Repo.insert_or_update() do
        _ = ClaudeCodeSnapshots.start_snapshot_build(account, connected, :darwin)
        {:ok, setup}
      end
    else
      {:error, _reason} = error -> error
      nil -> {:error, :repository_not_connected}
    end
  end

  @doc """
  Deletes the setup, its builders and its snapshots. Macs created for the
  repository afterwards boot bare, unless a Linux Claude Code environment's
  macOS setup script prepares them.
  """
  def delete(%AgentEnvironment{kind: :repository_setup, id: id} = setup) do
    from(s in DiskSnapshot, where: s.agent_environment_id == ^id)
    |> Repo.all()
    |> Enum.each(&DiskSnapshots.delete/1)

    Sandboxes.delete_agent_environment(setup)
  end

  def serialize(%AgentEnvironment{} = setup) do
    %{
      repository: setup.repository,
      setup_script: setup.macos_setup_script,
      platform: "darwin",
      inserted_at: setup.inserted_at,
      updated_at: setup.updated_at
    }
  end

  defp validate_repository(repository) when is_binary(repository) do
    if Regex.match?(@repository, repository), do: :ok, else: {:error, :invalid_parameters}
  end

  defp validate_repository(_repository), do: {:error, :invalid_parameters}
end
