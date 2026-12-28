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
  the CI preset when they may write the account's cache (only the preset
  scopes their role covers, and for an account token, only those it holds
  itself and only its projects), read
  access when they may only read it, and no token otherwise. It never carries
  `account:sandboxes:write`.

  A macOS repository snapshot's build (`Tuist.Sandboxes.ClaudeCodeSnapshots`)
  starts its command as `:snapshot_build` in its builder, which is no member
  sandbox: while the build runs, the command gets the CI preset on the
  account's cache, so the script's `tuist generate` writes the same project
  as a signed-in session's and Xcode reuses what the build compiled, and the
  compilation cache's publications reach the remote cache before the build
  saves its disks: a Mac booted from the snapshot can only fetch an object
  its store lacks from there. An Orb prebuild's build (Linux) gets the same
  grant. Both builds remove the session the CLI stored before their disks
  are saved. The account token itself names the build's command, and
  `Tuist.Guardian` refuses it once that command has ended, so a copy left on
  the disks is worth nothing to who boots them.

  A Mac created for a repository (`Sandbox.repository`) starts the command
  that signs its compilation cache proxy in (`Devices.boot_in_background/2`)
  as `{:repository_mac, created_by}`. Whoever may create a sandbox can also
  run commands in it and read that credential, so it gets what its creator's
  own command would: the CI preset only when they may write the account's
  cache, and only on their projects. Otherwise an account token limited to
  sandboxes could take the whole account's cache, previews and reports. A Mac
  the `create_sandbox` MCP tool creates for a user (`{:mcp_user, user}`) gets
  what that user's own command would, since their `mcp` credential holds no
  cache access itself. Each issuance is logged with the creator, the only
  record of whose access the Mac's proxy holds. Only the server starts
  commands as it.

  Every command in a plain sandbox shares one guest user and home, so the
  sandbox's `guest_grant` (`creator_grant/2`) caps every command's
  credential, and only callers covering it reach inside (`guest_access?/2`):
  otherwise a token limited to sandboxes would read the session another
  member's command stored, or plant code their next command runs.
  """

  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AccountToken
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.Authorization
  alias Tuist.Authorization.TokenGrants
  alias Tuist.Environment
  alias Tuist.Guardian.SecretFetcher
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.DiskSnapshot
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.SandboxCommand

  @prefix "tuist-sandbox-"
  @salt "sandbox command identity"
  @read_scopes ["account:cache:read", "project:cache:read"]
  @no_grant %{"scopes" => []}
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

      # A snapshot builder serves no members, so nothing caps its grant.
      guest = if Sandboxes.member_sandbox?(sandbox), do: guest_grant(sandbox, subject)
      grant = subject |> grant(account) |> within(guest)
      log_repository_mac_grant(subject, sandbox, grant)

      case grant do
        nil -> env
        grant -> Map.put(env, "TUIST_OIDC_TOKEN", sign(command, grant))
      end
    else
      %{}
    end
  end

  @doc """
  The grant a member sandbox's guest may ever hold, which `Query.run(:create)`
  stores as `guest_grant` when `created_by` creates it: what its creator's own
  command would get (`{:repository_mac, created_by}` for a repository's Mac).
  Commands share one guest user, a home directory and `bash -l`, so a
  credential one caller's command stores, or code one caller plants, reaches
  every later caller. Every command's credential is therefore capped at it,
  and only callers whose own access covers it reach inside (`guest_access?/3`).
  """
  def creator_grant(created_by, %Account{} = account),
    do: Map.put_new(grant(created_by, account) || @no_grant, "all_projects", false)

  @doc """
  Whether `subject` may run code in, or read or hand files to, the guest of
  member sandbox `sandbox`: account administrators always, as for
  integration sandboxes; anyone else only when their own cache access covers
  the sandbox's `guest_grant`, so they can take nothing from it they don't
  hold. That covers the device tools as well: a simulator opens any file of
  its Mac's by URL. A user through MCP (`{:mcp_user, user}`) is judged by the
  user's own access, as on the API. A sandbox created before the grant was stored takes the first
  caller's.

  A cloud simulator's Mac or an emulator's host lets every member in: the
  account shares it, it runs only the simulator tools' fixed scripts, and no
  command there gets a credential, so its guest holds nothing to cover. A
  grant fixed by its first caller would otherwise lock narrower credentials
  out of their own simulators.
  """
  def guest_access?({:mcp_user, user}, sandbox), do: guest_access?(user, sandbox)
  def guest_access?(_subject, %Sandbox{simulator_host: true}), do: true

  def guest_access?(subject, %Sandbox{} = sandbox) do
    %Sandbox{account: account} = sandbox = Repo.preload(sandbox, :account)

    Authorization.authorize(:account_sandbox_guests_access, subject, account) == :ok or
      covers?(creator_grant(subject, account), guest_grant(sandbox, subject))
  end

  # Set once, atomically: the first caller of a sandbox created before
  # `guest_grant` existed fixes it.
  defp guest_grant(%Sandbox{guest_grant: %{} = grant}, _subject), do: grant

  defp guest_grant(%Sandbox{} = sandbox, subject) do
    %Sandbox{account: account} = sandbox = Repo.preload(sandbox, :account)
    first = creator_grant(subject, account)

    Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox.id and is_nil(s.guest_grant)), set: [guest_grant: first])
    Repo.one!(from(s in Sandbox, where: s.id == ^sandbox.id, select: s.guest_grant)) || first
  end

  # Whether a holder of `held` can do everything `wanted` allows. A write
  # scope also allows its read.
  defp covers?(held, wanted) do
    held_scopes = scopes(held)

    Enum.all?(scopes(wanted), &(&1 in held_scopes)) and
      (scopes(wanted) == [] or projects_cover?(held, wanted))
  end

  defp projects_cover?(%{"all_projects" => true}, _wanted), do: true
  defp projects_cover?(_held, %{"all_projects" => true}), do: false

  defp projects_cover?(held, wanted),
    do: Enum.all?(Map.get(wanted, "project_ids", []), &(&1 in Map.get(held, "project_ids", [])))

  defp scopes(grant) do
    expanded = grant |> Map.get("scopes", []) |> AccountToken.expand_scopes()

    Enum.uniq(
      expanded ++
        for(scope <- expanded, String.ends_with?(scope, ":write"), do: String.replace_suffix(scope, ":write", ":read"))
    )
  end

  # A command's grant, capped at its sandbox's guest grant.
  defp within(nil, _guest), do: nil
  defp within(grant, nil), do: grant

  defp within(grant, guest) do
    cond do
      covers?(guest, grant) ->
        grant

      covers?(grant, guest) ->
        if scopes(guest) == [], do: nil, else: Map.take(guest, ["all_projects", "project_ids", "scopes"])

      true ->
        shared_grant(grant, guest)
    end
  end

  defp shared_grant(grant, guest) do
    guest_scopes = scopes(guest)
    shared = grant |> Map.get("scopes") |> AccountToken.expand_scopes() |> Enum.filter(&(&1 in guest_scopes))

    if shared == [], do: nil, else: Map.put(shared_projects(grant, guest), "scopes", shared)
  end

  defp shared_projects(%{"all_projects" => true}, %{"all_projects" => true}), do: %{"all_projects" => true}
  defp shared_projects(%{"all_projects" => true}, guest), do: %{"project_ids" => Map.get(guest, "project_ids", [])}
  defp shared_projects(grant, %{"all_projects" => true}), do: %{"project_ids" => Map.get(grant, "project_ids", [])}

  defp shared_projects(grant, guest),
    do: %{"project_ids" => Enum.filter(grant["project_ids"] || [], &(&1 in (guest["project_ids"] || [])))}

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
        {:mcp_user, user} -> {" through MCP", user}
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

  # An `mcp` credential holds no cache access itself; the user behind it does.
  defp grant({:repository_mac, {:mcp_user, user}}, account), do: grant(user, account)
  defp grant({:repository_mac, created_by}, account), do: grant(created_by, account)

  defp grant(subject, %Account{} = account) do
    cond do
      Authorization.authorize(:account_cache_create, subject, account) == :ok ->
        Map.put(projects(subject), "scopes", write_scopes(subject, account))

      Authorization.authorize(:account_cache_read, subject, account) == :ok ->
        Map.put(projects(subject), "scopes", @read_scopes)

      true ->
        nil
    end
  end

  # The account token this becomes has no user behind it, so nothing checks a
  # role when it is used: it gets only the scopes the user's role covers now.
  defp write_scopes(%AuthenticatedAccount{scopes: scopes, issued_by: issuer}, account) do
    held = AccountToken.expand_scopes(scopes)
    scopes = Enum.filter(AccountToken.expand_scopes([AccountToken.ci_scope()]), &(&1 in held))

    case issuer do
      %User{} -> TokenGrants.grantable_scopes(issuer, account, scopes)
      nil -> scopes
    end
  end

  defp write_scopes(%User{} = user, account) do
    ci = [AccountToken.ci_scope()]

    case TokenGrants.grantable_scopes(user, account, ci) do
      [] -> TokenGrants.grantable_scopes(user, account, AccountToken.expand_scopes(ci))
      ^ci -> ci
    end
  end

  defp write_scopes(_subject, _account), do: []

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
    case verify(token) do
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

  # Commands that were running when the key changed keep their credential.
  defp verify(token) do
    with {:error, :invalid} = error <- verify(token, Environment.secret_key_tokens()) do
      previous = Environment.secret_key_tokens_previous()

      if previous && SecretFetcher.previous_key_signs_access?(Tuist.Guardian),
        do: verify(token, previous),
        else: error
    end
  end

  defp verify(token, key), do: Plug.Crypto.verify(key, @salt, token, max_age: @max_age_seconds)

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
        join: a in assoc(s, :account),
        where:
          s.id == ^sandbox_id and s.account_id == ^account_id and c.id == ^command_id and c.account_id == ^account_id and
            c.status == :running,
        # Revoking the account's credentials ends those of commands already running.
        where: is_nil(a.credentials_revoked_at) or c.inserted_at > a.credentials_revoked_at,
        preload: [:account]

    with %Sandbox{account: account} = sandbox <- Repo.one(query),
         true <- Tuist.FeatureFlags.sandboxes_enabled?(account) do
      cond do
        Sandboxes.member_sandbox?(sandbox) -> {:ok, account, grant}
        snapshot_builder?(sandbox) -> {:ok, account, Map.put(grant, "snapshot_build_command_id", command_id)}
        true -> {:error, :sandbox_command_not_running}
      end
    else
      _ -> {:error, :sandbox_command_not_running}
    end
  end

  @doc """
  Whether the snapshot build an account token was issued to still runs its
  command, by the token's `snapshot_build_command_id` claim.
  """
  def snapshot_build_running?(command_id),
    do: Repo.exists?(from(c in SandboxCommand, where: c.id == ^command_id and c.status == :running))
end
