defmodule Atlas.MCP do
  @moduledoc """
  Context for configured upstream MCP servers and per-user OAuth sessions.
  """

  import Ecto.Query

  alias Atlas.Audit
  alias Atlas.MCP.OAuth
  alias Atlas.MCP.OAuthSession
  alias Atlas.MCP.Proxy
  alias Atlas.MCP.Proxy.Server
  alias Atlas.MCP.ServerConfiguration
  alias Atlas.MCP.ToolApproval
  alias Atlas.Repo
  alias Atlas.Users
  alias Atlas.Users.User

  def list_servers(%User{} = user) do
    Proxy.configured_servers()
    |> Enum.filter(&Proxy.user_allowed?(&1, user))
    |> Enum.map(fn %Server{} = server ->
      session = oauth_session_for(user, server)

      %{
        server: server,
        session: session,
        status: session_status(server, session)
      }
    end)
  end

  def get_server(name), do: Proxy.fetch_server(name)

  def list_server_configurations do
    ServerConfiguration |> order_by(asc: :name) |> Repo.all()
  end

  def get_server_configuration_by_name(name) when is_binary(name) do
    Repo.get_by(ServerConfiguration, name: name)
  end

  def get_server_configuration(id), do: Repo.get(ServerConfiguration, id)

  def change_server_configuration(%ServerConfiguration{} = server, attrs \\ %{}) do
    ServerConfiguration.changeset(server, attrs)
  end

  def create_server_configuration(attrs) do
    %ServerConfiguration{}
    |> ServerConfiguration.changeset(attrs)
    |> reject_deployment_name()
    |> Repo.insert()
    |> audit_server_change("mcp_server.created")
  end

  def update_server_configuration(id, attrs) do
    case Repo.get(ServerConfiguration, id) do
      nil ->
        {:error, :not_found}

      server ->
        changeset = server |> ServerConfiguration.changeset(attrs) |> reject_deployment_name()
        updated = Ecto.Changeset.apply_changes(changeset)

        changed? =
          Enum.any?(
            [:name, :url, :auth_type, :bearer_token, :authorization_url, :token_url, :registration_url, :scopes],
            fn field ->
              Map.get(server, field) != Map.get(updated, field)
            end
          )

        multi = Ecto.Multi.new() |> Ecto.Multi.update(:server, changeset)

        multi =
          if changed? do
            Ecto.Multi.delete_all(multi, :sessions, from(s in OAuthSession, where: s.server_name == ^server.name))
          else
            multi
          end

        case Repo.transaction(multi) do
          {:ok, %{server: updated}} -> audit_server_change({:ok, updated}, "mcp_server.updated")
          {:error, :server, reason, _} -> {:error, reason}
        end
    end
  end

  defp reject_deployment_name(changeset) do
    if Enum.any?(
         Proxy.configured_servers(Application.get_env(:atlas, :mcp_proxy, [])),
         &(&1.name == Ecto.Changeset.get_field(changeset, :name))
       ) do
      Ecto.Changeset.add_error(changeset, :name, "is reserved by deployment configuration")
    else
      changeset
    end
  end

  def delete_server_configuration(id) do
    case Repo.get(ServerConfiguration, id) do
      nil ->
        {:error, :not_found}

      server ->
        Ecto.Multi.new()
        |> Ecto.Multi.delete_all(:sessions, from(s in OAuthSession, where: s.server_name == ^server.name))
        |> Ecto.Multi.delete(:server, server)
        |> Repo.transaction()
        |> case do
          {:ok, %{server: deleted}} -> audit_server_change({:ok, deleted}, "mcp_server.deleted")
          {:error, _, reason, _} -> {:error, reason}
        end
    end
  end

  defp audit_server_change({:ok, server} = result, action) do
    Audit.record(action, %{
      target_type: "mcp_server_configuration",
      target_id: server.id,
      target_label: server.name,
      metadata: %{"server_name" => server.name, "auth_type" => server.auth_type, "path" => "/admin/mcps"}
    })

    result
  end

  defp audit_server_change(result, _action), do: result

  def get_oauth_session(%User{id: user_id}, server_name) when is_binary(server_name) do
    Repo.get_by(OAuthSession, user_id: user_id, server_name: server_name)
  end

  def access_token_for(%User{} = user, %Server{auth_type: :oauth2} = server) do
    case oauth_session_for(user, server) do
      nil ->
        {:error, :authorization_required}

      %OAuthSession{} = session ->
        if OAuthSession.valid?(session) do
          {:ok, session.access_token}
        else
          refresh_access_token(session, server)
        end
    end
  end

  def access_token_for(_user, _server), do: {:error, :unsupported_auth_type}

  def refresh_expiring_oauth_sessions(opts \\ []) do
    Audit.with_context(%{interface: "worker"}, fn ->
      do_refresh_expiring_oauth_sessions(opts)
    end)
  end

  defp do_refresh_expiring_oauth_sessions(opts) do
    threshold_seconds = Keyword.get(opts, :threshold_seconds, 600)
    cutoff = DateTime.utc_now() |> DateTime.add(threshold_seconds, :second) |> DateTime.truncate(:second)

    servers =
      Proxy.configured_servers()
      |> Enum.filter(&(&1.auth_type == :oauth2))
      |> Map.new(&{&1.name, &1})

    sessions =
      OAuthSession
      |> where([s], s.status == "authorized")
      |> where([s], not is_nil(s.refresh_token))
      |> where([s], s.server_name in ^Map.keys(servers))
      |> where([s], is_nil(s.expires_at) or s.expires_at <= ^cutoff)
      |> Repo.all()

    summary =
      sessions
      |> Enum.map(fn session ->
        refresh_expiring_oauth_session(session.id, Map.fetch!(servers, session.server_name), cutoff)
      end)
      |> Enum.reduce(%{refreshed: 0, skipped: 0, failed: 0}, fn
        {:ok, :refreshed}, acc -> Map.update!(acc, :refreshed, &(&1 + 1))
        {:ok, :skipped}, acc -> Map.update!(acc, :skipped, &(&1 + 1))
        {:ok, :fresh}, acc -> Map.update!(acc, :skipped, &(&1 + 1))
        {:error, _reason}, acc -> Map.update!(acc, :failed, &(&1 + 1))
      end)

    {:ok, summary}
  end

  def client_for(%OAuthSession{client_id: client_id, client_secret: client_secret}, %Server{} = server) do
    %{
      client_id: client_id || server.client_id,
      client_secret: client_secret || server.client_secret
    }
  end

  def upsert_oauth_session(%User{} = user, %Server{} = server, token_attrs) do
    attrs =
      token_attrs
      |> Map.merge(%{
        status: "authorized",
        last_error: nil
      })
      |> Map.put_new(:token_type, "Bearer")
      |> Map.put_new(:scopes, [])

    existing = get_oauth_session(user, server.name)

    result =
      case existing do
        nil ->
          %OAuthSession{user_id: user.id, server_name: server.name}
          |> OAuthSession.changeset(attrs)
          |> Repo.insert()

        %OAuthSession{} = session ->
          session
          |> OAuthSession.changeset(attrs)
          |> Repo.update()
      end

    case result do
      {:ok, session} = success ->
        Audit.record(
          if(existing, do: "mcp_oauth_session.reauthorized", else: "mcp_oauth_session.authorized"),
          %{
            target_type: "mcp_oauth_session",
            target_id: session.id,
            target_label: server.name,
            metadata: %{
              "path" => "/admin/mcps",
              "server_name" => server.name,
              "status" => session.status,
              "expires_at" => session.expires_at,
              "scopes" => session.scopes
            }
          },
          actor: user,
          interface: "dashboard"
        )

        success

      error ->
        error
    end
  end

  @doc """
  Ends the user's session with an upstream: revokes its access token there when
  the upstream has a revocation endpoint, then deletes Atlas's copy whatever
  the revocation returned, so the stored credential is gone either way.
  """
  def end_oauth_session(%User{} = user, server_name) when is_binary(server_name) do
    with {:ok, %Server{} = server} <- get_server(server_name),
         %OAuthSession{} = session <- get_oauth_session(user, server_name) do
      {:ok, delete_revoked_session(server, session)}
    else
      nil -> {:ok, false}
      {:error, _reason} = error -> error
    end
  end

  @doc """
  One-off cleanup for upstreams with `discard_refresh_token`: sessions stored
  before the option kept a refresh token. Revokes each such session's tokens at
  the upstream and deletes it. Returns how many sessions ended and how many of
  those the upstream confirmed revoking.
  """
  def end_discarded_refresh_sessions do
    names =
      for %Server{auth_type: :oauth2, discard_refresh_token: true} = s <- Proxy.configured_servers(), do: {s.name, s}

    servers = Map.new(names)

    OAuthSession
    |> where([s], s.server_name in ^Map.keys(servers) and not is_nil(s.refresh_token))
    |> Repo.all()
    |> Enum.reduce(%{ended: 0, revoked: 0}, fn session, acc ->
      revoked? = delete_revoked_session(Map.fetch!(servers, session.server_name), session)
      %{ended: acc.ended + 1, revoked: acc.revoked + if(revoked?, do: 1, else: 0)}
    end)
  end

  # Deletes Atlas's copy whatever the upstream answered, so the stored
  # credential is gone either way.
  defp delete_revoked_session(%Server{} = server, %OAuthSession{} = session) do
    revoked? = revoke_session_tokens(server, session)
    Repo.delete!(session)

    Audit.record("mcp_oauth_session.ended", %{
      target_type: "mcp_oauth_session",
      target_id: session.id,
      target_label: session.server_name,
      metadata: %{"path" => "/admin/mcps", "server_name" => session.server_name, "revoked" => revoked?}
    })

    revoked?
  end

  # True when the upstream confirmed revoking every token the session holds.
  defp revoke_session_tokens(%Server{} = server, %OAuthSession{} = session) do
    client = client_for(session, server)

    results =
      for {token, hint} <- [{session.access_token, "access_token"}, {session.refresh_token, "refresh_token"}],
          is_binary(token) and token != "",
          do: OAuth.revoke_token(server, token, client, hint)

    results != [] and Enum.all?(results, &(&1 == :ok))
  end

  def mark_oauth_session_needs_authorization(%OAuthSession{} = session, error, attrs \\ %{}) do
    result =
      session
      |> OAuthSession.changeset(
        Map.merge(%{status: "needs_authorization", last_error: inspect(error), access_token: nil}, attrs)
      )
      |> Repo.update()

    case result do
      {:ok, updated} = success ->
        Audit.record(
          "mcp_oauth_session.authorization_required",
          %{
            target_type: "mcp_oauth_session",
            target_id: updated.id,
            target_label: updated.server_name,
            metadata: %{
              "path" => "/admin/mcps",
              "server_name" => updated.server_name,
              "status" => updated.status
            }
          }
        )

        success

      result ->
        result
    end
  end

  defp oauth_session_for(%User{} = user, %Server{auth_type: :oauth2, shared_oauth: true} = server) do
    # Shared OAuth is a server-wide credential for authenticated Atlas MCP users.
    # Only enable it for upstream systems where the configured session is allowed
    # to represent the Atlas workspace rather than an individual user.
    shared_oauth_session(server) || get_oauth_session(user, server.name)
  end

  defp oauth_session_for(%User{} = user, %Server{} = server), do: get_oauth_session(user, server.name)

  defp shared_oauth_session(%Server{shared_oauth_user_email: email} = server) when is_binary(email) and email != "" do
    case Users.get_user_by_email(email) do
      %User{} = user -> get_oauth_session(user, server.name)
      nil -> nil
    end
  end

  defp shared_oauth_session(%Server{} = server) do
    OAuthSession
    |> where([s], s.server_name == ^server.name)
    |> order_by([s], desc: s.status == "authorized", desc: s.updated_at)
    |> limit(1)
    |> Repo.one()
  end

  defp refresh_access_token(%OAuthSession{} = session, %Server{} = server) do
    result =
      Repo.transaction(fn ->
        session =
          Repo.one(
            from s in OAuthSession,
              where: s.id == ^session.id,
              lock: "FOR UPDATE"
          )

        cond do
          is_nil(session) ->
            {:error, :authorization_required}

          OAuthSession.valid?(session) ->
            {:ok, session.access_token}

          not OAuthSession.refreshable?(session) ->
            mark_oauth_session_needs_authorization(session, :missing_refresh_token)
            {:error, :authorization_required}

          true ->
            refresh_locked_session(server, session)
        end
      end)

    case result do
      {:ok, {:ok, access_token}} -> {:ok, access_token}
      {:ok, {:error, reason}} -> {:error, reason}
      {:error, reason} -> {:error, reason}
    end
  end

  defp refresh_expiring_oauth_session(session_id, %Server{} = server, cutoff) do
    result =
      Repo.transaction(fn ->
        session_id
        |> locked_oauth_session()
        |> refresh_locked_session_if_expiring(server, cutoff)
      end)

    case result do
      {:ok, outcome} -> outcome
      {:error, reason} -> {:error, reason}
    end
  end

  defp locked_oauth_session(session_id) do
    Repo.one(
      from s in OAuthSession,
        where: s.id == ^session_id,
        lock: "FOR UPDATE SKIP LOCKED"
    )
  end

  defp refresh_locked_session_if_expiring(nil, _server, _cutoff), do: {:ok, :skipped}

  defp refresh_locked_session_if_expiring(%OAuthSession{status: status}, _server, _cutoff) when status != "authorized",
    do: {:ok, :skipped}

  defp refresh_locked_session_if_expiring(%OAuthSession{} = session, %Server{} = server, cutoff) do
    if oauth_session_expiring?(session, cutoff) do
      case refresh_locked_session(server, session) do
        {:ok, _access_token} -> {:ok, :refreshed}
        {:error, _reason} = error -> error
      end
    else
      {:ok, :fresh}
    end
  end

  defp oauth_session_expiring?(%OAuthSession{expires_at: nil}, _cutoff), do: true

  defp oauth_session_expiring?(%OAuthSession{expires_at: expires_at}, cutoff) do
    DateTime.compare(expires_at, cutoff) in [:lt, :eq]
  end

  # A session stored before `discard_refresh_token` still holds a refresh
  # token. Never use it: revoke both tokens and require a new connection.
  defp refresh_locked_session(%Server{discard_refresh_token: true} = server, %OAuthSession{} = session) do
    revoke_session_tokens(server, session)
    mark_oauth_session_needs_authorization(session, :refresh_token_discarded, %{refresh_token: nil})
    {:error, :authorization_required}
  end

  defp refresh_locked_session(%Server{} = server, %OAuthSession{} = session) do
    client = client_for(session, server)

    case OAuth.refresh_token(server, session.refresh_token, client) do
      {:ok, attrs} ->
        attrs =
          if attrs.refresh_token in [nil, ""] do
            Map.put(attrs, :refresh_token, session.refresh_token)
          else
            attrs
          end

        {:ok, session} =
          session
          |> OAuthSession.changeset(Map.merge(attrs, %{status: "authorized", last_error: nil}))
          |> Repo.update()

        audit_oauth_session_refresh(session)

        {:ok, session.access_token}

      {:error, reason} ->
        if transient_refresh_error?(reason) do
          {:error, :refresh_unavailable}
        else
          mark_oauth_session_needs_authorization(session, reason)
          {:error, {:refresh_failed, reason}}
        end
    end
  end

  # A timeout, rate limit or upstream outage is not evidence of revocation.
  # Preserve the refresh credential for the next request/worker run, but do not
  # return an expired access token while refresh is unavailable.
  defp transient_refresh_error?({:http, status, _body}), do: status == 429 or status in 500..599
  defp transient_refresh_error?(%Req.TransportError{}), do: true
  defp transient_refresh_error?(_reason), do: false

  defp audit_oauth_session_refresh(%OAuthSession{} = session) do
    Audit.record(
      "mcp_oauth_session.refreshed",
      %{
        target_type: "mcp_oauth_session",
        target_id: session.id,
        target_label: session.server_name,
        metadata: %{
          "path" => "/admin/mcps",
          "server_name" => session.server_name,
          "status" => session.status,
          "expires_at" => session.expires_at
        }
      }
    )
  end

  # A pending request stays approvable for a day, so a person who returns to
  # a thread hours later can still approve it. Approving restarts the clock at
  # an hour, so an approved call is spent soon or not at all.
  @tool_approval_pending_ttl_seconds 24 * 3600
  @tool_approval_approved_ttl_seconds 3600

  @doc """
  Spends the caller's approval for this exact call, or files a request for one.

  Returns `{:ok, approval}` when an approved, unspent and unexpired approval
  matches the user, tool and arguments; the approval is consumed in the same statement, so
  two concurrent calls cannot share it. Otherwise returns
  `{:approval_required, approval}` with the pending request a person decides in
  the Atlas web UI, reusing an open request for the same call.

  `opts[:context]` is a function returning what the person needs to decide,
  such as a Slack conversation's name; it runs only when a new request is
  filed, and its result is shown with the request but is not part of the
  digest, so it never changes what the approval covers.
  """
  def authorize_tool_call(%User{} = user, server_name, tool_name, arguments, opts \\ [])
      when is_binary(server_name) and is_binary(tool_name) and is_map(arguments) do
    digest = arguments_digest(arguments)
    now = DateTime.truncate(DateTime.utc_now(), :second)
    matching = open_tool_approvals(user, server_name, tool_name, digest, now)

    with :approval_required <- consume_tool_approval(matching, now) do
      case Repo.one(from(a in matching, where: a.status == "pending", order_by: [desc: a.inserted_at], limit: 1)) do
        %ToolApproval{} = approval -> {:approval_required, approval}
        nil -> request_tool_approval(user, server_name, tool_name, arguments, digest, now, opts[:context])
      end
    end
  end

  defp open_tool_approvals(%User{id: user_id}, server_name, tool_name, digest, now) do
    from(a in ToolApproval,
      where: a.user_id == ^user_id and a.server_name == ^server_name and a.tool_name == ^tool_name,
      where: a.arguments_digest == ^digest and a.expires_at > ^now and is_nil(a.consumed_at)
    )
  end

  defp consume_tool_approval(matching, now) do
    approved_id = from(a in matching, where: a.status == "approved", select: a.id, limit: 1)
    spend = from(a in matching, where: a.status == "approved" and a.id in subquery(approved_id), select: a)

    case Repo.update_all(spend, set: [consumed_at: now, updated_at: now]) do
      {1, [approval]} ->
        audit_tool_approval("mcp_tool_approval.consumed", approval)
        {:ok, approval}

      {0, _} ->
        :approval_required
    end
  end

  defp request_tool_approval(user, server_name, tool_name, arguments, digest, now, context) do
    {:ok, approval} =
      %ToolApproval{}
      |> ToolApproval.changeset(%{
        user_id: user.id,
        server_name: server_name,
        tool_name: tool_name,
        arguments: arguments,
        arguments_digest: digest,
        context: if(context, do: context.(), else: %{}),
        expires_at: DateTime.add(now, @tool_approval_pending_ttl_seconds, :second)
      })
      |> Repo.insert()

    audit_tool_approval("mcp_tool_approval.requested", approval)
    {:approval_required, approval}
  end

  @doc """
  The caller's unexpired, unspent requests with `status`. `server_names` or
  `except_server_names` keep each request on the one page that can show what
  it approves.
  """
  def list_tool_approvals(%User{id: user_id}, status, opts \\ []) do
    now = DateTime.utc_now()

    from(a in ToolApproval,
      where: a.user_id == ^user_id and a.status == ^status and a.expires_at > ^now and is_nil(a.consumed_at),
      order_by: [desc: a.inserted_at]
    )
    |> filter_servers(opts)
    |> Repo.all()
  end

  def list_pending_tool_approvals(%User{} = user, opts \\ []), do: list_tool_approvals(user, "pending", opts)

  @doc "One of the person's own requests in any state, or `nil`, including for another person's request."
  def get_tool_approval(%User{id: user_id}, id, opts \\ []) do
    case Ecto.UUID.cast(id) do
      {:ok, id} ->
        from(a in ToolApproval, where: a.id == ^id and a.user_id == ^user_id)
        |> filter_servers(opts)
        |> Repo.one()

      :error ->
        nil
    end
  end

  defp filter_servers(query, opts) do
    query = if names = opts[:server_names], do: from(a in query, where: a.server_name in ^names), else: query

    if names = opts[:except_server_names],
      do: from(a in query, where: a.server_name not in ^names),
      else: query
  end

  @doc """
  Records a person's decision on one of their own pending requests.

  Only the person whose upstream session the call would use may decide it, and
  this is reachable only from the browser session: no MCP tool decides an
  approval, so the agent that asked cannot also answer. An `arguments` option
  approves those arguments instead of the requested ones, for an owner who
  edited the call before approving it.
  """
  def decide_tool_approval(%User{id: user_id}, id, decision, opts \\ []) when decision in ["approved", "rejected"] do
    now = DateTime.truncate(DateTime.utc_now(), :second)

    query =
      from(a in ToolApproval,
        where: a.id == ^id and a.user_id == ^user_id and a.status == "pending" and a.expires_at > ^now,
        select: a
      )
      |> filter_servers(opts)

    # An owner who edited the call approves the edited arguments, not the request's.
    changes =
      case {decision, opts[:arguments]} do
        {"approved", %{} = arguments} -> [arguments: arguments, arguments_digest: arguments_digest(arguments)]
        _ -> []
      end

    changes =
      if decision == "approved",
        do: [expires_at: DateTime.add(now, @tool_approval_approved_ttl_seconds, :second)] ++ changes,
        else: changes

    case Repo.update_all(query, set: [status: decision, decided_at: now, updated_at: now] ++ changes) do
      {1, [approval]} ->
        audit_tool_approval("mcp_tool_approval.#{decision}", approval)
        {:ok, approval}

      {0, _} ->
        {:error, :not_found}
    end
  end

  defp audit_tool_approval(action, %ToolApproval{} = approval) do
    Audit.record(action, %{
      target_type: "mcp_tool_approval",
      target_id: approval.id,
      target_label: "#{approval.server_name}/#{approval.tool_name}",
      metadata:
        %{
          "path" => "/approvals/#{approval.id}",
          "server_name" => approval.server_name,
          "tool_name" => approval.tool_name,
          "arguments" => audit_approval_arguments(approval),
          "status" => approval.status
        }
        |> Map.merge(audit_approval_context(approval))
    })
  end

  # Where a Slack post was going (name, kind, external) is evidence; file
  # previews are content and stay on the row.
  defp audit_approval_context(%ToolApproval{server_name: "slack", tool_name: "post-message", context: context}),
    do: %{"context" => Map.take(context || %{}, ["channel"])}

  defp audit_approval_context(_approval), do: %{}

  # A Slack post's text is shown to its approver from the row, but the audit
  # trail keeps only where it goes and which files it carries.
  defp audit_approval_arguments(%ToolApproval{server_name: "slack", tool_name: "post-message", arguments: arguments}),
    do: Map.delete(arguments, "text")

  # Atlas's own mail likewise keeps where it went, not what it said.
  defp audit_approval_arguments(%ToolApproval{server_name: "atlas", arguments: arguments}) do
    arguments
    |> Map.drop(["body", "body_markdown", "recipient_emails"])
    |> Map.update("attachments", nil, fn files -> Enum.map(files, &Map.delete(&1, "text_preview")) end)
    |> then(fn audited ->
      case arguments["recipient_emails"] do
        emails when is_list(emails) -> Map.put(audited, "recipient_count", length(emails))
        _ -> audited
      end
    end)
    |> Map.reject(fn {_key, value} -> is_nil(value) end)
  end

  defp audit_approval_arguments(%ToolApproval{arguments: arguments}), do: arguments

  # Map key order is not part of a call's meaning, so the digest is taken over
  # JSON with every object's keys sorted.
  defp arguments_digest(arguments) do
    :sha256 |> :crypto.hash(canonical_json(arguments)) |> Base.encode16(case: :lower)
  end

  defp canonical_json(map) when is_map(map) do
    entries =
      map
      |> Enum.map(fn {key, value} -> {to_string(key), value} end)
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.map_join(",", fn {key, value} -> JSON.encode!(key) <> ":" <> canonical_json(value) end)

    "{" <> entries <> "}"
  end

  defp canonical_json(list) when is_list(list), do: "[" <> Enum.map_join(list, ",", &canonical_json/1) <> "]"
  defp canonical_json(value), do: JSON.encode!(value)

  defp session_status(%Server{auth_type: :bearer_token}, _session), do: :shared_credentials
  # Atlas authenticates with its own projected ServiceAccount token, so there
  # is no per-user connection either.
  defp session_status(%Server{auth_type: :service_account_token}, _session), do: :shared_credentials
  defp session_status(%Server{auth_type: :none}, _session), do: :connected
  defp session_status(%Server{auth_type: :oauth2}, nil), do: :not_connected

  defp session_status(%Server{auth_type: :oauth2}, %OAuthSession{status: "needs_authorization"}),
    do: :needs_authorization

  defp session_status(%Server{auth_type: :oauth2}, %OAuthSession{} = session),
    do: if(OAuthSession.valid?(session), do: :connected, else: :expired)
end
