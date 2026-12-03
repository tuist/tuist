defmodule Tuist.Sandboxes.CommandCredentials do
  @moduledoc """
  The Tuist environment of a command someone starts in a member sandbox
  (`Sandboxes.member_sandbox?/1`) through the API: `Sandboxes.tuist_env/2`
  and, as `TUIST_OIDC_TOKEN`, a sandbox identity token that Tuist clients in
  the guest exchange (`TuistWeb.API.OIDCController`) for a short-lived
  account token, as CI does. CLIs from 4.215.0 exchange it with
  `tuist auth login`, and from 4.218.0 on their own, renewing it as it
  expires.

  The identity token is minted for each command, so a paused or long-lived
  sandbox never holds a stale one, and only exchanges while its command runs,
  at most until the command's deadline. It is signed with the token-signing
  secret under a salt of its own, is not a JWT any API accepts, and never
  enters `sandbox_commands`, logs or responses.

  Its grant never exceeds the cache access of whoever started the command:
  the CI preset when they may write the account's cache (for an account
  token, only the preset scopes it holds itself, and only its projects), read
  access when they may only read it, and no token otherwise. It never carries
  `account:sandboxes:write`.

  A macOS repository snapshot's build (`Tuist.Sandboxes.ClaudeCodeSnapshots`)
  starts its command as `:snapshot_build` in its builder, which is no member
  sandbox: while the build runs, the command gets the CI preset on the
  account's cache, so the script's `tuist generate` writes the same project
  as a signed-in session's and Xcode reuses what the build compiled, and the
  compilation cache's publications reach the remote cache before the build
  saves its disks: a Mac booted from the snapshot can only fetch an object
  its store lacks from there. The build removes the session the CLI stored
  before its disks are saved.

  A Mac created for a repository (`Sandbox.repository`) starts the command
  that signs its compilation cache proxy in (`Devices.boot_in_background/2`)
  as `{:repository_mac, created_by}`. Whoever may create a sandbox can also
  run commands in it and read that credential, so through the API it gets
  what its creator's own command would: the CI preset only when they may
  write the account's cache, and only on their projects. Otherwise an
  account token limited to sandboxes could take the whole account's cache,
  previews and reports. A Mac the `create_sandbox` MCP tool creates for a
  user (`{:mcp_user, subject}`, an `mcp` credential they granted or claimed,
  which holds no cache access itself) gets the CI preset its snapshot was
  built with, so every session's first build reaches the cache. Each
  issuance is logged with the creator, the only record of whose access the
  Mac's proxy holds. Only the server starts commands as it.
  """

  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AccountToken
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Authorization
  alias Tuist.Environment
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.DiskSnapshot
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.SandboxCommand

  @prefix "tuist-sandbox-"
  @salt "sandbox command identity"
  @read_scopes ["account:cache:read", "project:cache:read"]
  # Commands run for at most six hours; the token's own expiry is the command's deadline.
  @max_age_seconds 7 * 3600

  @doc """
  The environment `subject`'s command gets in `sandbox`: none outside member
  sandboxes, else the Tuist environment and, when `subject` may use the
  account's cache, `TUIST_OIDC_TOKEN`.
  """
  def env(subject, %Sandbox{} = sandbox, %SandboxCommand{} = command) do
    if credentialed?(subject, sandbox) do
      %Sandbox{account: account} = sandbox = Repo.preload(sandbox, :account)
      env = Sandboxes.tuist_env(account, sandbox)

      grant = grant(subject, account)
      log_repository_mac_grant(subject, sandbox, grant)

      case grant do
        nil -> env
        grant -> Map.put(env, "TUIST_OIDC_TOKEN", sign(command, grant))
      end
    else
      %{}
    end
  end

  defp credentialed?(:snapshot_build, sandbox), do: snapshot_builder?(sandbox)

  defp credentialed?({:repository_mac, _created_by}, %Sandbox{platform: :darwin, repository: repository} = sandbox),
    do: is_binary(repository) and Sandboxes.member_sandbox?(sandbox)

  defp credentialed?({:repository_mac, _created_by}, _sandbox), do: false
  defp credentialed?(_subject, sandbox), do: Sandboxes.member_sandbox?(sandbox)

  defp log_repository_mac_grant({:repository_mac, created_by}, sandbox, grant) do
    issued =
      case grant do
        nil -> "no cache credential"
        %{"scopes" => scopes} = grant -> "cache credential #{Enum.join(scopes, ",")} on #{grant_projects(grant)}"
      end

    {via, subject} =
      case created_by do
        {:mcp_user, subject} -> {" through MCP", subject}
        subject -> {"", subject}
      end

    Sandboxes.log_guest_action(sandbox, "repository Mac boot #{issued} for its creator#{via}", subject)
  end

  defp log_repository_mac_grant(_subject, _sandbox, _grant), do: :ok

  defp grant_projects(%{"all_projects" => true}), do: "all projects"
  defp grant_projects(%{"project_ids" => project_ids}), do: "projects #{Enum.join(project_ids, ",")}"

  # A builder has its build's id (`DiskSnapshots.start_build/3`).
  defp snapshot_builder?(%Sandbox{id: id, agent_environment_id: agent_environment_id}),
    do:
      is_integer(agent_environment_id) and
        Repo.exists?(
          from(d in DiskSnapshot,
            where: d.id == ^id and d.agent_environment_id == ^agent_environment_id and d.state == :building
          )
        )

  defp grant(:snapshot_build, _account), do: %{"all_projects" => true, "scopes" => [AccountToken.ci_scope()]}

  defp grant({:repository_mac, {:mcp_user, _subject}}, account), do: grant(:snapshot_build, account)
  defp grant({:repository_mac, created_by}, account), do: grant(created_by, account)

  defp grant(subject, %Account{} = account) do
    cond do
      Authorization.authorize(:account_cache_create, subject, account) == :ok ->
        Map.put(projects(subject), "scopes", write_scopes(subject))

      Authorization.authorize(:account_cache_read, subject, account) == :ok ->
        Map.put(projects(subject), "scopes", @read_scopes)

      true ->
        nil
    end
  end

  defp write_scopes(%AuthenticatedAccount{scopes: scopes}) do
    held = AccountToken.expand_scopes(scopes)
    Enum.filter(AccountToken.expand_scopes([AccountToken.ci_scope()]), &(&1 in held))
  end

  defp write_scopes(_user), do: [AccountToken.ci_scope()]

  defp projects(%AuthenticatedAccount{all_projects: false, project_ids: project_ids}),
    do: %{"project_ids" => project_ids || []}

  defp projects(_subject), do: %{"all_projects" => true}

  defp sign(command, grant) do
    data = %{
      "command_id" => command.id,
      "sandbox_id" => command.sandbox_id,
      "account_id" => command.account_id,
      "exp" => DateTime.to_unix(command.deadline_at),
      "grant" => grant
    }

    @prefix <> Plug.Crypto.sign(Environment.secret_key_tokens(), @salt, data, max_age: @max_age_seconds)
  end

  @doc "Whether `token` claims to be a sandbox identity token, before it is verified."
  def token?(@prefix <> _token), do: true
  def token?(_token), do: false

  @doc """
  Verifies a sandbox identity token's signature and expiry, returning its
  claims for `account_grant/1` and its expiry as `expires_at`.
  """
  def claims(@prefix <> token) when byte_size(token) <= 16_384 do
    case Plug.Crypto.verify(Environment.secret_key_tokens(), @salt, token, max_age: @max_age_seconds) do
      {:ok, %{"exp" => exp} = claims} ->
        if exp > System.system_time(:second),
          do: {:ok, %{sandbox_command: claims, expires_at: exp}},
          else: {:error, :token_expired}

      {:error, :expired} ->
        {:error, :token_expired}

      {:error, _reason} ->
        {:error, :invalid_token}
    end
  end

  def claims(_token), do: {:error, :invalid_token}

  @doc """
  The account and grant a verified token's command exchanges for, while the
  command still runs in a member sandbox of an account with sandboxes.
  """
  def account_grant(%{
        "command_id" => command_id,
        "sandbox_id" => sandbox_id,
        "account_id" => account_id,
        "grant" => grant
      }) do
    query =
      from s in Sandbox,
        join: c in SandboxCommand,
        on: c.sandbox_id == s.id,
        where:
          s.id == ^sandbox_id and s.account_id == ^account_id and c.id == ^command_id and c.account_id == ^account_id and
            c.status == :running,
        preload: [:account]

    with %Sandbox{account: account} = sandbox <- Repo.one(query),
         true <-
           (Sandboxes.member_sandbox?(sandbox) or snapshot_builder?(sandbox)) and
             Tuist.FeatureFlags.sandboxes_enabled?(account) do
      {:ok, account, grant}
    else
      _ -> {:error, :sandbox_command_not_running}
    end
  end
end
