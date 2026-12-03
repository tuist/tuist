defmodule LuftServer.MCPServers do
  @moduledoc """
  Remote MCP servers that threads call tools on, and the OAuth sessions Luft
  holds for them. Authorization follows the MCP specification through
  `LuftServer.MCPServers.OAuth`.

  Every server has an owner: `owner(:user, sub)` for a person's own servers,
  offered in every thread they write in, or `owner(:account, id)` for servers
  an organization's admins connect for its members' threads. Callers decide
  who may act for an owner; this module only scopes rows by it.

  A person's own servers are offered in a thread other people take part in
  only once they share them with that thread (`share/4`); the caller checks
  the person can read the thread.

  Adding, authorizing, removing, sharing and unsharing a server is recorded in `LuftServer.Audit`
  with the acting person, in the same transaction as the change, so a removed
  server can still be traced to who added it and where it pointed.

  Public callers get metadata from `list/1`; only server-side code may call
  `credentials/2`, and its result must never be rendered or serialized.

  State changes serialize on the owner, but no lock or transaction is held
  while a third party is called. Completing a sign-in consumes its single-use
  state in a short locked step, exchanges the code unlocked, and saves the
  tokens in a second locked step only if the row still exists. A refresh
  claims a lease (`refreshing_until`) the same way, so concurrent readers
  share one refresh and a rotating refresh token is never spent twice, and
  saves its result only if the row still holds the refresh token it started
  from. A removal or reconnect in between therefore wins.
  """

  import Ecto.Query

  alias LuftServer.Audit
  alias LuftServer.MCPServers.OAuth
  alias LuftServer.MCPServers.Server
  alias LuftServer.MCPServers.ThreadShare
  alias LuftServer.Repo
  alias LuftServer.SignInLimit

  @max_servers 25
  @authorization_lifetime 600
  @authorization_limit 10
  @authorization_window 300
  @refresh_margin 60
  # Longer than a token exchange can take (5s to connect, 10s to receive).
  @refresh_lease 30
  @refresh_wait_ms 25_000
  @refresh_wait_step_ms 200

  def owner(:user, sub) when is_binary(sub) and sub != "", do: "user:" <> sub
  def owner(:account, id) when is_integer(id), do: "account:" <> Integer.to_string(id)

  @doc "The owner's MCP servers, oldest first. Never includes credentials."
  def list(owner) when is_binary(owner) do
    Repo.all(
      from s in Server,
        where: s.owner == ^owner,
        order_by: [asc: s.inserted_at, asc: s.id],
        select: %{
          id: s.id,
          name: s.name,
          url: s.url,
          auth_method: s.auth_method,
          connected: s.auth_method == "none" or not is_nil(s.access_token),
          updated_at: s.updated_at
        }
    )
  end

  @doc """
  Adds an MCP server by its HTTPS endpoint, discovering its name and auth
  method before persisting it. An explicit name overrides discovery. Public
  endpoints are immediately usable; OAuth endpoints still need sign-in.
  Adding a URL the owner already added returns the existing server unchanged.
  """
  def add(actor, owner, attrs) when is_binary(actor) and is_binary(owner) do
    url = string_attr(attrs, "url")
    name = string_attr(attrs, "name")

    with {:ok, uri} <- OAuth.https_uri(url) do
      url = URI.to_string(uri)

      case Repo.get_by(Server, owner: owner, url: url) do
        %Server{} = server ->
          {:ok, server}

        nil ->
          add_discovered(actor, owner, name, url)
      end
    end
  end

  defp add_discovered(actor, owner, name, url) do
    with true <- String.length(name) <= 64,
         {:ok, discovery} <- OAuth.discover_endpoint(url) do
      name = if name == "", do: discovery.name, else: name
      locked(owner, fn -> insert(actor, owner, name, url, discovery.auth_method) end)
    else
      false -> {:error, :invalid_name}
      error -> error
    end
  end

  defp insert(actor, owner, name, url, auth_method) do
    cond do
      server = Repo.get_by(Server, owner: owner, url: url) ->
        {:ok, server}

      Repo.aggregate(from(s in Server, where: s.owner == ^owner), :count) >= @max_servers ->
        {:error, :too_many_servers}

      true ->
        case %Server{owner: owner}
             |> Server.changeset(%{name: name, url: url, auth_method: auth_method})
             |> Repo.insert() do
          {:ok, server} ->
            record!(actor, "mcp_server.added", server)
            {:ok, server}

          {:error, _changeset} ->
            {:error, :invalid_name}
        end
    end
  end

  defp string_attr(attrs, key) do
    case Map.get(attrs, key) do
      value when is_binary(value) -> String.trim(value)
      _ -> ""
    end
  end

  @doc """
  Discovers the server's authorization server, registers Luft as a client
  when it has not yet, and returns the URL to send the person's browser to.
  At most ten sign-ins start per owner every 5 minutes, counted before any
  third party is called and apart from the servers, so removing and adding a
  server again doesn't reset it.
  """
  def start_authorization(actor, owner, server_id, redirect_uri) when is_binary(actor) do
    with %Server{} = server <- get(owner, server_id),
         true <- server.auth_method == "oauth",
         :ok <-
           SignInLimit.hit("mcp:" <> owner, @authorization_limit, @authorization_window),
         {:ok, discovery} <- OAuth.discover(server.url),
         {:ok, client} <- client(server, discovery, redirect_uri) do
      state = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
      code_verifier = OAuth.code_verifier()

      config = %{
        resource: discovery.resource,
        issuer: discovery.issuer,
        authorization_endpoint: discovery.authorization_endpoint,
        token_endpoint: discovery.token_endpoint,
        scope: discovery.scope,
        client_id: client.client_id,
        client_secret: client.client_secret
      }

      pending = %{code_verifier: code_verifier, redirect_uri: redirect_uri, state: state}
      locked(owner, fn -> save_authorization(actor, owner, server_id, config, pending) end)
    else
      nil -> {:error, :not_found}
      false -> {:error, :authorization_not_required}
      {:error, reason} -> {:error, reason}
    end
  end

  defp save_authorization(actor, owner, server_id, config, pending) do
    case get_locked(owner, server_id) do
      %Server{} = server ->
        attrs =
          config
          # Tokens never follow the row to another authorization server,
          # even one that hands out the same client ID.
          |> Map.merge(if(same_session?(server, config), do: %{}, else: cleared_tokens()))
          |> Map.merge(%{
            pending_authorization:
              Jason.encode!(Map.take(pending, [:code_verifier, :redirect_uri])),
            pending_state_hash: hash(pending.state),
            pending_expires_at: DateTime.add(now(), @authorization_lifetime, :second)
          })

        with {:ok, saved} <- save(server, attrs) do
          record!(actor, "mcp_server.authorization_started", saved, %{"issuer" => saved.issuer})

          {:ok,
           OAuth.authorization_url(
             saved,
             pending.state,
             pending.code_verifier,
             pending.redirect_uri
           )}
        end

      nil ->
        {:error, :not_found}
    end
  end

  # Reuse the registration while the server keeps its authorization server.
  defp client(%Server{client_id: client_id, issuer: issuer} = server, %{issuer: issuer}, _uri)
       when is_binary(client_id) do
    {:ok, %{client_id: client_id, client_secret: server.client_secret}}
  end

  defp client(_server, discovery, redirect_uri), do: OAuth.register(discovery, redirect_uri)

  @doc """
  Completes the sign-in the authorization server redirected back with. The
  state is single use and bound to the owners the caller may act for: a state
  belonging to anyone else, an expired one, or one already used returns
  `{:error, :not_found}`.
  """
  def complete_authorization(actor, owners, %{"state" => state} = params)
      when is_binary(actor) and is_list(owners) and is_binary(state) do
    with {:ok, server, pending} <- claim_authorization(owners, state) do
      case params do
        # RFC 9207: an authorization server that identifies itself must be the
        # one this sign-in started with.
        %{"iss" => iss} when iss != server.issuer ->
          {:error, :issuer_mismatch}

        %{"code" => code} when is_binary(code) and code != "" ->
          result =
            OAuth.exchange_code(server, code, pending["code_verifier"], pending["redirect_uri"])

          locked(server.owner, fn -> finish_authorization(actor, server, result) end)

        _denied ->
          {:error, :access_denied}
      end
    end
  end

  def complete_authorization(_actor, _owners, _params), do: {:error, :not_found}

  defp claim_authorization(owners, state) do
    case Repo.one(
           from s in Server,
             where: s.owner in ^owners and s.pending_state_hash == ^hash(state),
             select: s.owner
         ) do
      nil ->
        {:error, :not_found}

      owner ->
        locked(owner, fn -> consume_authorization(owner, state) end)
    end
  end

  defp consume_authorization(owner, state) do
    query =
      from s in Server,
        where: s.owner == ^owner and s.pending_state_hash == ^hash(state),
        lock: "FOR UPDATE"

    with %Server{} = server <- Repo.one(query),
         pending = Jason.decode!(server.pending_authorization),
         {:ok, saved} <- save(server, cleared_authorization()) do
      if DateTime.after?(server.pending_expires_at, now()),
        do: {:ok, saved, pending},
        else: {:error, :authorization_expired}
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  defp finish_authorization(actor, %Server{id: id, owner: owner} = started, result) do
    case get_locked(owner, id) do
      # Removed, or re-registered with another authorization server, meanwhile.
      %Server{} = server
      when server.client_id == started.client_id and server.issuer == started.issuer ->
        case result do
          {:ok, tokens} ->
            with {:ok, saved} <- save(server, Map.put(tokens, :refreshing_until, nil)) do
              record!(actor, "mcp_server.authorized", saved, %{"issuer" => saved.issuer})
              {:ok, saved}
            end

          {:error, _reason} ->
            {:error, :authorization_failed}
        end

      _ ->
        {:error, :not_found}
    end
  end

  @doc """
  Deletes the server and the session Luft stored for it. Upstream
  authorization is not revoked; people revoke it at the provider.
  """
  def remove(actor, owner, server_id) when is_binary(actor) do
    case Ecto.UUID.cast(server_id) do
      {:ok, id} ->
        locked(owner, fn ->
          query =
            from s in Server,
              where: s.owner == ^owner and s.id == ^id,
              select: struct(s, [:id, :owner, :name, :url])

          # Removing what is already gone changes nothing and records nothing.
          with {1, [server]} <- Repo.delete_all(query) do
            record!(actor, "mcp_server.removed", server)
          end

          :ok
        end)

      :error ->
        :ok
    end
  end

  @doc "The IDs of the owner's servers shared with the thread."
  def shared_with(owner, thread_id) when is_binary(owner) do
    MapSet.new(
      Repo.all(
        from t in ThreadShare,
          join: s in Server,
          on: s.id == t.server_id,
          where: s.owner == ^owner and t.thread_id == ^thread_id,
          select: t.server_id
      )
    )
  end

  @doc """
  Shares one of a person's own servers with a thread, so their runs in it may
  call it. Only `user:` owners share: an organization's servers are offered in
  all its threads already. Sharing again changes nothing and records nothing.
  """
  def share(actor, owner, server_id, thread_id) when is_binary(actor) do
    with "user:" <> _ <- owner,
         {:ok, thread_id} <- Ecto.UUID.cast(thread_id) do
      locked(owner, fn -> insert_share(actor, owner, server_id, thread_id) end)
    else
      _ -> {:error, :not_found}
    end
  end

  defp insert_share(actor, owner, server_id, thread_id) do
    case get(owner, server_id) do
      %Server{} = server ->
        share = %{thread_id: thread_id, server_id: server.id, user_sub: actor, inserted_at: now()}

        # Sharing again inserts nothing and records nothing.
        with {1, _} <- Repo.insert_all(ThreadShare, [share], on_conflict: :nothing) do
          record!(actor, "mcp_server.shared", server, %{"thread_id" => thread_id})
        end

        :ok

      nil ->
        {:error, :not_found}
    end
  end

  @doc "Stops offering the server in the thread. Unsharing what isn't shared records nothing."
  def unshare(actor, owner, server_id, thread_id) when is_binary(actor) do
    case Ecto.UUID.cast(thread_id) do
      {:ok, thread_id} ->
        locked(owner, fn -> delete_share(actor, owner, server_id, thread_id) end)

      :error ->
        :ok
    end
  end

  defp delete_share(actor, owner, server_id, thread_id) do
    query = from t in ThreadShare, where: t.thread_id == ^thread_id

    with %Server{} = server <- get(owner, server_id),
         {1, _} <- Repo.delete_all(where(query, [t], t.server_id == ^server.id)) do
      record!(actor, "mcp_server.unshared", server, %{"thread_id" => thread_id})
    end

    :ok
  end

  @doc """
  Server-side use only: returns the server's endpoint and a usable access
  token, refreshing an expiring one first. Concurrent callers share one
  refresh. Never render or serialize the result.
  """
  def credentials(owner, server_id) do
    credentials(owner, server_id, System.monotonic_time(:millisecond) + @refresh_wait_ms)
  end

  defp credentials(owner, server_id, deadline) do
    case locked(owner, fn -> claim_credentials(owner, server_id) end) do
      {:refresh, server} ->
        result = OAuth.refresh(server)
        locked(owner, fn -> finish_refresh(server, result) end)

      :wait ->
        if System.monotonic_time(:millisecond) < deadline do
          Process.sleep(@refresh_wait_step_ms)
          credentials(owner, server_id, deadline)
        else
          {:error, :refresh_failed}
        end

      result ->
        result
    end
  end

  defp claim_credentials(owner, server_id) do
    case get_locked(owner, server_id) do
      %Server{auth_method: "none"} = server ->
        {:ok, %{id: server.id, url: server.url, access_token: nil}}

      %Server{access_token: token} = server when is_binary(token) ->
        claim_refresh(server)

      %Server{} ->
        {:error, :not_connected}

      nil ->
        {:error, :not_found}
    end
  end

  defp claim_refresh(server) do
    cond do
      fresh?(server) ->
        {:ok, credentials_for(server)}

      is_nil(server.refresh_token) ->
        with {:ok, _} <- save(server, cleared_tokens()), do: {:error, :reauthorization_required}

      server.refreshing_until && DateTime.after?(server.refreshing_until, now()) ->
        :wait

      true ->
        with {:ok, saved} <-
               save(server, %{refreshing_until: DateTime.add(now(), @refresh_lease, :second)}) do
          {:refresh, saved}
        end
    end
  end

  defp finish_refresh(%Server{id: id, owner: owner} = started, result) do
    case get_locked(owner, id) do
      # Still the session this refresh started from, with the same authorization server.
      %Server{} = server
      when server.refresh_token == started.refresh_token and
             server.client_id == started.client_id and server.issuer == started.issuer and
             server.token_endpoint == started.token_endpoint ->
        save_refresh(server, result)

      # Reconnected with a new session while the authorization server answered.
      %Server{access_token: token} = server when is_binary(token) ->
        if fresh?(server), do: {:ok, credentials_for(server)}, else: {:error, :refresh_failed}

      %Server{} ->
        {:error, :not_connected}

      nil ->
        {:error, :not_found}
    end
  end

  defp save_refresh(server, {:ok, tokens}) do
    with {:ok, saved} <- save(server, Map.put(tokens, :refreshing_until, nil)) do
      {:ok, credentials_for(saved)}
    end
  end

  # The authorization server rejected the refresh token; someone has to sign in again.
  defp save_refresh(server, {:error, {:http_status, status}}) when status in [400, 401, 403] do
    with {:ok, _} <- save(server, cleared_tokens()), do: {:error, :reauthorization_required}
  end

  defp save_refresh(server, {:error, _reason}) do
    with {:ok, _} <- save(server, %{refreshing_until: nil}), do: {:error, :refresh_failed}
  end

  defp same_session?(server, other) do
    server.client_id == other.client_id and server.issuer == other.issuer and
      server.token_endpoint == other.token_endpoint
  end

  defp credentials_for(server),
    do: %{id: server.id, url: server.url, access_token: server.access_token}

  defp fresh?(%Server{expires_at: nil}), do: true

  defp fresh?(%Server{expires_at: expires_at}),
    do: DateTime.after?(expires_at, DateTime.add(now(), @refresh_margin, :second))

  defp cleared_tokens,
    do: %{access_token: nil, refresh_token: nil, expires_at: nil, refreshing_until: nil}

  defp cleared_authorization,
    do: %{pending_authorization: nil, pending_state_hash: nil, pending_expires_at: nil}

  # The server's name, URL and host, never a credential.
  defp record!(actor, action, server, details \\ %{}) do
    Audit.record!(
      actor,
      action,
      server.owner,
      server.id,
      Map.merge(
        %{"name" => server.name, "url" => server.url, "host" => URI.parse(server.url).host},
        details
      )
    )
  end

  defp hash(state), do: :crypto.hash(:sha256, state)

  defp now, do: DateTime.utc_now(:second)

  defp get(owner, server_id) do
    case Ecto.UUID.cast(server_id) do
      {:ok, id} -> Repo.get_by(Server, owner: owner, id: id)
      :error -> nil
    end
  end

  defp get_locked(owner, server_id) do
    case Ecto.UUID.cast(server_id) do
      {:ok, id} ->
        Repo.one(from s in Server, where: s.owner == ^owner and s.id == ^id, lock: "FOR UPDATE")

      :error ->
        nil
    end
  end

  defp save(server, attrs) do
    case server |> Server.changeset(attrs) |> Repo.update() do
      {:ok, saved} -> {:ok, saved}
      {:error, _changeset} -> {:error, :storage_unavailable}
    end
  end

  # Short transactions only: none of them calls a third party. The advisory
  # lock serializes changes per owner, including adds to an empty list.
  defp locked(owner, fun) do
    fn ->
      Repo.query!("SET LOCAL lock_timeout = '5s'", [], log: false)

      Repo.query!(
        "SELECT pg_advisory_xact_lock(hashtextextended($1, 0))",
        ["mcp-servers:" <> owner],
        log: false
      )

      fun.()
    end
    |> Repo.transaction(timeout: 15_000)
    |> case do
      {:ok, result} -> result
      {:error, _reason} -> {:error, :storage_unavailable}
    end
  rescue
    _error in [DBConnection.ConnectionError, Postgrex.Error] -> {:error, :storage_unavailable}
  end
end
