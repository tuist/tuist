defmodule Tuist.Sandboxes.SSH do
  @moduledoc """
  `ssh tuist.run`: the SSH gateway (`infra/sandbox-ssh`) carries the bytes,
  and this context decides who connects and where. The key the client offers
  names the member (`Tuist.Accounts.UserSSHKey`); every call looks it up
  again, so removing a key, deactivating its user or leaving an organization
  takes effect on the next connection. The rules are the API's: an account
  with sandboxes enabled that the member may write sandboxes in, a target
  they may reach inside (`Ports.authorize/2`), and the organization's
  current SSO and two-factor policy met by the session confirmed for this connection.

  Users without a personal account select `org+sandbox` or enter the
  lobby. For linked users, an account handle selects
  the newest running or paused sandbox there, a sandbox's name that sandbox,
  and an id prefix that sandbox. A target of hex digits and `-` is only ever
  an id prefix (no name takes that form), and ambiguous when an account
  handle matches it too.
  """
  alias Tuist.Accounts
  alias Tuist.Accounts.SSHConnection
  alias Tuist.Accounts.UserSSHKey
  alias Tuist.Accounts.UserToken
  alias Tuist.Authorization
  alias Tuist.FeatureFlags
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Ports
  alias Tuist.Sandboxes.Query
  alias Tuist.Sandboxes.Repositories
  alias Tuist.Sandboxes.Sandbox

  @reachable_states [:creating, :running, :resuming, :paused, :archived]
  @attach_states [:running, :resuming, :paused]
  @min_prefix 4

  @doc """
  The key, with its user and their account, whose public key `line`
  (`<type> <base64>`) is, when that user is active.
  """
  def authenticate(line) when is_binary(line) do
    with {:ok, key, _encoded, _comment} <- UserSSHKey.parse(line),
         %UserSSHKey{user: %{active: true, disabled_at: nil}} = ssh_key <- UserSSHKey.get_by_public_key(key) do
      {:ok, %{ssh_key | user: Repo.preload(ssh_key.user, :account)}}
    else
      _ -> {:error, :unauthorized}
    end
  end

  def authenticate(_line), do: {:error, :unauthorized}

  @doc "The accounts whose sandboxes the key's member reaches over SSH, personal first."
  def accounts(%UserSSHKey{} = key) do
    {allowed, _blocked} = access(key)
    allowed
  end

  defp access(key) do
    memberships = Accounts.get_user_organization_accounts(key.user)
    proofs = if Enum.any?(memberships, &protected?(&1.organization)), do: SSHConnection.proofs(key), else: []

    {allowed, blocked} =
      Enum.split_with(memberships, fn %{organization: org, account: account} ->
        permitted?(key, account) and (not protected?(org) or match?({:ok, _}, verify(proofs, org)))
      end)

    accounts = Enum.map(allowed, & &1.account)

    ordered =
      case key.user.account do
        %{organization_id: nil} = personal ->
          Enum.filter([personal], &permitted?(key, &1)) ++ Enum.sort_by(accounts, & &1.name)

        _ ->
          Enum.sort_by(accounts, &{&1.user_id != key.user_id, &1.name})
      end

    {ordered, Enum.map(blocked, & &1.account)}
  end

  defp protected?(org), do: not UserToken.satisfies_policy?(nil, org)

  defp verify(proofs, org) do
    Enum.find_value(proofs, {:error, :sign_in_required}, fn {id, connection_id, session} ->
      if id == org.id and UserToken.satisfies_policy?(session, org), do: {:ok, connection_id}
    end)
  end

  defp permitted?(key, account) do
    FeatureFlags.sandboxes_enabled?(account) and
      Authorization.authorize(:sandboxes_write, key.user, account) == :ok
  end

  @doc "The sandboxes the member can open a shell in, newest first, at most 50 per account."
  def list(%UserSSHKey{} = key) do
    key |> accounts() |> Enum.flat_map(&reachable(key, &1))
  end

  defp reachable(key, account) do
    account
    |> Sandboxes.list_sandboxes(limit: 50)
    |> Enum.filter(&(&1.state in @reachable_states and shell?(key, &1)))
    |> Enum.map(&%{&1 | account: account})
  end

  # A simulator's Mac or an emulator's host is reached only through its
  # simulators' tools, which bill it; `Ports.authorize/2` admits it for the
  # simulator's live view.
  defp shell?(key, sandbox), do: not sandbox.simulator_host and Ports.authorize(key.user, sandbox) == :ok

  @doc """
  Resolves the SSH user to `:lobby`, `{:ok, sandbox}`, `{:none, account}`
  (an account without a sandbox to attach to) or an error. `ssh tuist.run`
  sends the local username, indistinguishable from an explicit bare target.
  Without a personal account only `org+sandbox` selects a destination.
  """
  def resolve(_key, target) when target in [nil, "", "tuist"], do: :lobby

  def resolve(%UserSSHKey{} = key, target) when is_binary(target) do
    {accounts, blocked} = access(key)

    case String.split(target, "+", parts: 2) do
      # Older gateways strip the host suffix even from qualified guest names.
      [_, _] when is_nil(key.connection_token) ->
        {:error, :not_found}

      [handle, guest] ->
        with %{} = account <- find_account(key, accounts, blocked, handle) do
          if Sandbox.id_like?(guest),
            do: by_prefix(key, [account], nil, String.downcase(guest)),
            else: by_name(key, [account], guest) || {:error, :not_found}
        end

      [_target] when is_nil(key.user.account) ->
        :lobby

      [target] ->
        resolve_unqualified(key, accounts, blocked, target)
    end
  end

  defp resolve_unqualified(key, accounts, blocked, target) do
    handle = String.downcase(target)
    account = Enum.find(accounts ++ blocked, &(String.downcase(&1.name) == handle))

    cond do
      account in blocked ->
        if permitted?(key, account), do: {:error, {:sign_in_required, account}}, else: :lobby

      is_nil(account) ->
        result =
          if Sandbox.id_like?(target), do: by_prefix(key, accounts, nil, handle), else: by_name(key, accounts, target)

        unqualified_guest(result, handle, key, blocked)

      not Sandbox.id_like?(target) ->
        newest(key, account)

      String.length(handle) >= @min_prefix and Enum.any?(blocked, &permitted?(key, &1)) ->
        {:error, :workspace_required}

      true ->
        by_prefix(key, accounts, account, handle)
    end
  end

  # Only a full UUID is globally unique. Never probe hidden guests to
  # decide whether a name or prefix is ambiguous.
  defp unqualified_guest({:ok, %{id: id}} = result, handle, key, blocked) when id != handle do
    if Enum.any?(blocked, &permitted?(key, &1)), do: {:error, :workspace_required}, else: result
  end

  defp unqualified_guest(result, _, _, _), do: result || :lobby

  def login(key, name) do
    case target_account(key, name, nil) do
      %{} -> :ok
      error -> error
    end
  end

  # Names are unique per account, so a name two accounts use is ambiguous.
  defp by_name(key, accounts, name) do
    if Sandbox.name_valid?(name) do
      matches =
        Enum.flat_map(accounts, fn account ->
          account
          |> Sandboxes.list_sandboxes(name: name, limit: 1)
          |> Enum.filter(&(&1.state in @reachable_states and shell?(key, &1)))
          |> Enum.map(&%{&1 | account: account})
        end)

      case matches do
        [sandbox] -> {:ok, sandbox}
        [] -> nil
        _ -> {:error, :ambiguous}
      end
    end
  end

  defp newest(key, account) do
    attachable = key |> reachable(account) |> Enum.filter(&(&1.state in @attach_states))

    case Enum.find(attachable, &(&1.state == :running)) || List.first(attachable) do
      nil -> {:none, account}
      sandbox -> {:ok, sandbox}
    end
  end

  # A target that could be an id prefix never picks a sandbox by its name,
  # which another member chooses, and an account handle it also matches
  # makes it ambiguous: either could be a lure for the prefix of yours.
  defp by_prefix(key, accounts, account, prefix) do
    long? = String.length(prefix) >= @min_prefix

    matches =
      cond do
        not long? ->
          []

        Ecto.UUID.cast(prefix) == {:ok, prefix} ->
          by_uuid(key, accounts, prefix)

        true ->
          accounts |> Enum.flat_map(&reachable(key, &1)) |> Enum.filter(&String.starts_with?(&1.id, prefix))
      end

    case {matches, account} do
      {[], nil} -> if(long?, do: {:error, :not_found}, else: :lobby)
      {[], account} -> newest(key, account)
      {[sandbox], nil} -> {:ok, sandbox}
      _ -> {:error, :ambiguous}
    end
  end

  # Direct destinations aren't limited to the latest lobby page.
  defp by_uuid(key, accounts, uuid) do
    with {:ok, sandbox} <- Sandboxes.get_sandbox_in_accounts(accounts, uuid),
         true <- sandbox.state in @reachable_states and shell?(key, sandbox) do
      [%{sandbox | account: Enum.find(accounts, &(&1.id == sandbox.account_id))}]
    else
      _ -> []
    end
  end

  @doc """
  Creates a sandbox for the member in `account_name`, as `POST /api/.../sandboxes`
  would. Options are `:name` and `:repository` (`owner/name`, a sandbox booted
  from its prebuild for the platform).

  Unlike the API, a repository no project of the account connects is
  `{:error, :repository_not_connected}` rather than a sandbox without a checkout,
  and only members with a personal account can omit `account_name` to use
  the single matching account when every eligible organization is confirmed.
  """
  def create(key, account_name, platform, opts \\ [])

  def create(%UserSSHKey{} = key, account_name, platform, opts) when platform in ["linux", "macos"] do
    repository = opts[:repository]

    params =
      for {field, value} <- [name: opts[:name], repository: repository],
          is_binary(value),
          into: %{"platform" => if(platform == "macos", do: "darwin", else: "linux")},
          do: {to_string(field), value}

    with %{} = account <- target_account(key, account_name, repository),
         true <- opts[:expected_account] in [nil, to_string(account.id)] || {:error, :not_found},
         :ok <- connected(account, repository),
         {:ok, %{id: id}} <- Query.run(:create, account, params, key.user) do
      {:ok, %{Repo.get!(Sandbox, id) | account: account}}
    end
  end

  def create(_key, _account_name, _platform, _opts), do: {:error, :invalid_platform}

  defp target_account(%{user: %{account: nil}}, name, _repository) when name in [nil, ""], do: {:error, :account_required}

  defp target_account(key, account_name, repository) when account_name in [nil, ""] and is_binary(repository) do
    {accounts, blocked} = access(key)

    # Do not query a protected organization's integrations before sign-in,
    # or silently charge a different organization when its proof expires.
    # GitLab discovery needs a remote call that cannot distinguish a
    # disconnected repository from a temporarily unavailable project.
    normalized = Repositories.normalize(repository)

    if Enum.any?(blocked, &permitted?(key, &1)) or
         (length(accounts) > 1 and not is_nil(normalized) and not Repositories.github?(normalized)) do
      {:error, :account_required}
    else
      case accounts |> Stream.filter(&Repositories.connected(&1, repository)) |> Enum.take(2) do
        [account] -> account
        [] -> {:error, :repository_not_connected}
        _ -> {:error, :account_required}
      end
    end
  end

  defp target_account(key, account_name, _repository) do
    {accounts, blocked} = access(key)
    find_account(key, accounts, blocked, account_name)
  end

  defp find_account(key, accounts, blocked, account_name) do
    case Enum.find(blocked, &(&1.name == account_name)) do
      nil -> Enum.find(accounts, &(&1.name == account_name)) || {:error, :not_found}
      denied -> denied_account(key, denied)
    end
  end

  defp denied_account(key, account) do
    if permitted?(key, account), do: {:error, {:sign_in_required, account}}, else: {:error, :not_found}
  end

  defp connected(_account, nil), do: :ok

  defp connected(account, repository) do
    if Repositories.connected(account, repository), do: :ok, else: {:error, :repository_not_connected}
  end

  @doc """
  Opens a terminal in the sandbox `id`, resuming it: a relay to the guest's
  `sshd` on macOS (`kind: "ssh"`), a guest terminal on Linux (`kind: "pty"`).

  On macOS the gateway signs in to the guest with `session_key`, an Ed25519
  key it made for this session alone: it is authorized for the guest user
  through exec, and only for logins in the next few minutes.

  `audit` is what the gateway saw, for the log line: the `:target` the
  member typed, their `:client_ip`, and `:agent_forwarding` when they
  forward their SSH agent, which lends the guest their keys while connected.
  """
  def connect(%UserSSHKey{} = key, id, session_key \\ nil, audit \\ []) do
    with {:ok, sandbox, connection_id} <- authorized(key, id),
         {:ok, relay} <- open(sandbox, session_key) do
      UserSSHKey.touch(key)

      Sandboxes.log_guest_action(
        sandbox,
        "ssh with key #{key.fingerprint} as #{inspect(audit[:target])} from #{audit[:client_ip] || "unknown"}" <>
          connection_audit(connection_id) <>
          if(audit[:agent_forwarding], do: " forwarding its SSH agent", else: ""),
        key.user
      )

      {:ok,
       relay
       |> Map.take([:relay_host, :relay_port, :ticket, :user])
       |> Map.put(:kind, if(sandbox.platform == :darwin, do: "ssh", else: "pty"))
       |> Map.put(:sandbox, sandbox)}
    end
  end

  @doc """
  Admits one `ssh -L` connection to `port` on the loopback of the sandbox
  `target` names (as `resolve/2` reads it), resuming the sandbox first. A
  target that names none is `{:error, :not_found}`.
  """
  def forward(%UserSSHKey{} = key, target, port, audit \\ []) do
    with {:ok, %Sandbox{id: id}} <- forward_target(key, target),
         {:ok, sandbox, connection_id} <- authorized(key, id),
         {:ok, relay} <- Sandboxes.open_port(sandbox, port) do
      UserSSHKey.touch(key)

      Sandboxes.log_guest_action(
        sandbox,
        "ssh port #{port} forward with key #{key.fingerprint} as #{inspect(target)} from #{audit[:client_ip] || "unknown"}" <>
          connection_audit(connection_id),
        key.user
      )

      {:ok, relay |> Map.take([:relay_host, :relay_port, :ticket]) |> Map.put(:sandbox, sandbox)}
    end
  end

  defp connection_audit(nil), do: ""
  defp connection_audit(id), do: " via ssh connection #{id}"

  defp forward_target(key, target) do
    case resolve(key, target) do
      {:ok, sandbox} -> {:ok, sandbox}
      {:error, reason} -> {:error, reason}
      _lobby_or_none -> {:error, :not_found}
    end
  end

  @doc """
  Rechecks the member's access to an open session's sandbox and keeps it
  from the idle pause. The gateway calls it every few minutes and closes
  the session on an error.
  """
  def keepalive(%UserSSHKey{} = key, id) do
    with {:ok, sandbox, _connection_id} <- authorized(key, id) do
      Sandboxes.keep_active(sandbox)
      :ok
    end
  end

  defp authorized(key, id) do
    # Found by id, then again through the account so the API's filters apply:
    # remote-execution VMs and legacy threads' sandboxes are never reachable.
    with %Sandbox{} = found <- Sandboxes.get_sandbox_by_id(id) || {:error, :not_found},
         %{account: account} = Repo.preload(found, :account),
         {:ok, sandbox} <- Sandboxes.get_sandbox(account, found.id),
         sandbox = %{sandbox | account: account},
         true <- (sandbox.state in @reachable_states and permitted?(key, account)) || {:error, :not_found},
         true <- not sandbox.simulator_host || {:error, :simulator_host},
         :ok <- Ports.authorize(key.user, sandbox),
         {:ok, connection_id} <- check_session(key, account) do
      {:ok, sandbox, connection_id}
    end
  end

  defp check_session(_key, %{organization_id: nil}), do: {:ok, nil}

  defp check_session(key, %{organization_id: id}) do
    with {:ok, org} <- Accounts.get_organization_by_id(id, preload: []),
         %{} <- Accounts.get_user_role_in_organization(key.user, org) do
      if protected?(org), do: verify(SSHConnection.proofs(key), org), else: {:ok, nil}
    else
      _ -> {:error, :not_found}
    end
  end

  defp open(%Sandbox{platform: :darwin} = sandbox, "ssh-ed25519 " <> _ = session_key) do
    case UserSSHKey.parse(session_key) do
      {:ok, _key, ^session_key, nil} ->
        with {:ok, user} <- authorize_session_key(sandbox, session_key),
             {:ok, relay} <- Sandboxes.open_port(sandbox, 22),
             do: {:ok, Map.put(relay, :user, user)}

      _ ->
        {:error, :invalid_session_key}
    end
  end

  defp open(%Sandbox{platform: :darwin}, _session_key), do: {:error, :invalid_session_key}
  defp open(sandbox, _session_key), do: Sandboxes.open_pty(sandbox)

  # The key goes to the user exec runs as (`runner` on current images), or
  # `admin` when exec runs as root, and the script prints that user for the
  # gateway to sign in as. sshd checks the expiry only at sign-in, so an
  # open session outlives it. Each call drops the session keys that
  # expired, keeping concurrent ones.
  @authorize_script ~S"""
  set -e
  if [ "$(id -u)" = 0 ]; then user=admin; else user="$(id -un)"; fi
  home="$(eval echo "~$user")"
  dir="$home/.ssh"
  mkdir -p "$dir" && chmod 700 "$dir"
  file="$dir/authorized_keys"
  touch "$file" && chmod 600 "$file"
  awk -v now="$(date -u +%Y%m%d%H%M)" \
    '!/ tuist-ssh-session$/ || (match($0, /expiry-time="[0-9]+Z"/) && substr($0, RSTART + 13, 12) >= now)' \
    "$file" > "$file.tmp"
  printf 'expiry-time="%sZ" %s tuist-ssh-session\n' "$1" "$2" >> "$file.tmp"
  chmod 600 "$file.tmp" && mv "$file.tmp" "$file"
  # Exec may run as root; sshd refuses files the user does not own.
  if [ "$(id -u)" = 0 ]; then chown -R "$user":staff "$dir"; fi
  printf '%s\n' "$user"
  """

  defp authorize_session_key(sandbox, session_key) do
    expiry = DateTime.utc_now() |> DateTime.add(10, :minute) |> Calendar.strftime("%Y%m%d%H%M")

    case Sandboxes.exec(sandbox, ["/bin/sh", "-c", @authorize_script, "sh", expiry, session_key], timeout_ms: 60_000) do
      {:ok, %{exit_code: 0, stdout: stdout}} ->
        case stdout |> String.split("\n", trim: true) |> List.last() do
          user when is_binary(user) -> {:ok, user}
          nil -> {:error, :session_key_refused}
        end

      {:ok, _} ->
        {:error, :session_key_refused}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def serialize(%Sandbox{} = sandbox) do
    %{
      id: sandbox.id,
      name: sandbox.name,
      account: sandbox.account.name,
      repository: sandbox.repository,
      platform: if(sandbox.platform == :darwin, do: "macos", else: "linux"),
      state: to_string(sandbox.state),
      created_at: sandbox.inserted_at
    }
  end
end
