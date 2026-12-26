defmodule TuistWeb.Authentication do
  @moduledoc ~s"""
  A module that provides functions for authenticating requests.
  """
  use TuistWeb, :verified_routes
  use Gettext, backend: TuistWeb.Gettext

  import Phoenix.Controller
  import Plug.Conn

  alias Boruta.Oauth.Token
  alias Phoenix.LiveView
  alias Phoenix.LiveView.Socket
  alias Tuist.Accounts
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.Organization
  alias Tuist.Accounts.User
  alias Tuist.Accounts.UserMFA
  alias Tuist.Accounts.UserPasskey
  alias Tuist.Accounts.UserToken
  alias Tuist.Analytics
  alias Tuist.Authorization
  alias Tuist.Projects
  alias Tuist.Projects.Project
  alias Tuist.Push
  alias TuistWeb.BrowserSession
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.Errors.UnauthorizedError

  @current_user_key :current_user
  @current_project_key :current_project
  @remember_me_cookie "_tuist_web_user_remember_me"
  @reconnect_recovery_ms 5_000
  @max_return_to_bytes 2048
  # The origin serves plain HTTP behind Cloudflare, so Plug would not add
  # Secure on its own; follow the session cookie's setting instead.
  @remember_me_options [
    sign: true,
    max_age: UserToken.session_absolute_seconds(),
    same_site: "Lax",
    secure: Application.compile_env(:tuist, :session_cookie_secure, false)
  ]

  def authenticated?(%Plug.Conn{} = conn), do: authenticated?(conn.assigns)

  def authenticated?(assigns) when is_map(assigns),
    do: current_user(assigns) != nil or current_project(assigns) != nil or assigns[:current_subject] != nil

  def current_user(%Plug.Conn{} = conn) do
    current_user(conn.assigns)
  end

  def current_user(%Socket{} = socket) do
    current_user(socket.assigns)
  end

  def current_user(assigns) when is_map(assigns) do
    assigns[@current_user_key]
  end

  def current_project(%Plug.Conn{} = conn), do: current_project(conn.assigns)

  def current_project(assigns) when is_map(assigns), do: assigns[@current_project_key]

  def authenticated_subject(conn) do
    user = current_user(conn)
    project = current_project(conn)
    authenticated_account = conn.assigns[:current_subject]

    cond do
      user -> user
      project -> project
      authenticated_account -> authenticated_account
      true -> nil
    end
  end

  @doc """
  Returns the account that owns the authenticated subject, or `nil`.

  Callers that require an account (for ownership, storage, or analytics
  association) must handle `nil` explicitly and reject the request rather than
  dereferencing the result or storing a `nil` account.
  """
  def authenticated_subject_account(conn) do
    case authenticated_subject(conn) do
      %User{account: account} -> account
      %Project{account: account} -> account
      %AuthenticatedAccount{account: account} -> account
      nil -> nil
    end
  end

  @doc """
  Returns the user an ingested record should be attributed to, or `nil`.

  Falls back to the user that authorized an account token. OAuth-issued account
  tokens carry their issuer in `issued_by`, and authorization already leans on it
  to scope an `all_projects: true` token to that user's organizations, so the
  identity is both available and the right one to record. Without this fallback
  every run uploaded by a CLI holding such a token is stored with no user and
  surfaces as "Unknown" in the dashboard.

  `issued_by` and not `created_by_account_id`: the two answer different questions
  and only the first one attributes a run. `issued_by` is set from the token's
  `user_id` claim, which is present only when the credential is that person's
  own — it carries their identity, so it is the best available answer to "who
  ran this". `created_by_account_id` records who once provisioned a shared
  secret. The runs that secret uploads are not theirs, and attributing them
  would put one person's name on every CI run in the account.

  The clauses below are enumerated rather than closed with a catch-all: a
  subject shape nobody taught this function about should raise, not resolve to
  "attribute to nobody", which is the failure this function exists to fix.
  """
  def attributed_user(conn) do
    case authenticated_subject(conn) do
      %User{} = user -> user
      %AuthenticatedAccount{issued_by: %User{} = user} -> user
      %AuthenticatedAccount{} -> nil
      %Project{} -> nil
      nil -> nil
    end
  end

  @doc """
  The ID of the account to credit for an upload, or `nil` when no person made it.

  An account that is a person's own is also their name in the dashboard, so an
  upload counts as theirs only when the credential is (`attributed_user/1`), not
  when CI used a token of the account or of one of its projects.
  """
  def credited_account_id(conn) do
    %{id: id, user_id: owner_id} = authenticated_subject_account(conn)

    case attributed_user(conn) do
      _user when is_nil(owner_id) -> id
      %User{id: ^owner_id} -> id
      _ -> nil
    end
  end

  @doc """
  Returns the signed-in user for a user session or a signed-in first-party app (the
  Tuist app or Luft), or `nil`.

  The apps' OAuth access tokens authenticate as the user's account with the user as
  issuer. Other OAuth clients have the same token shape, so the grant's client is
  checked (`Tuist.Push.first_party_session?/2`). The configured Luft server is
  also admitted, but only with an active `luft:app` grant. This does not turn
  it into a first-party client or grant project/account API permissions.
  Account and project tokens return `nil`.
  """
  def app_user(conn) do
    case authenticated_subject(conn) do
      %User{} = user ->
        user

      %AuthenticatedAccount{issued_by: %User{} = user} ->
        with ["Bearer " <> bearer] <- get_req_header(conn, "authorization"),
             true <- Push.first_party_session?(bearer, user) or Push.luft_app_session?(bearer, user) do
          user
        else
          _ -> nil
        end

      _ ->
        nil
    end
  end

  @doc "Returns the issuer of a full, active OAuth access grant, or `nil`."
  def oauth_user(conn) do
    with %AuthenticatedAccount{issued_by: %User{} = user, all_projects: true} <- authenticated_subject(conn),
         bearer when is_binary(bearer) <- get_authorization_token_from_conn(conn),
         %Token{sub: sub} = grant <- Boruta.AccessTokensAdapter.get_by(value: bearer),
         true <- sub == to_string(user.id),
         :ok <- Token.ensure_valid(grant) do
      user
    else
      _ -> nil
    end
  end

  def put_current_user(%Plug.Conn{} = conn, user) do
    assign(conn, @current_user_key, user)
  end

  def put_current_user(%Socket{} = socket, user) do
    Phoenix.Component.assign(socket, @current_user_key, user)
  end

  def put_current_user(assigns, user) when is_map(assigns) do
    Map.put(assigns, @current_user_key, user)
  end

  def put_current_project(%Plug.Conn{} = conn, project) do
    assign(
      conn,
      @current_project_key,
      project
    )
  end

  def put_current_project(%Socket{} = socket, project) do
    Phoenix.Component.assign(
      socket,
      @current_project_key,
      project
    )
  end

  def put_current_project(assigns, project) when is_map(assigns) do
    Map.put(
      assigns,
      @current_project_key,
      project
    )
  end

  def account_token(conn) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> token] -> Accounts.account_token(token)
      _ -> {:error, :not_found}
    end
  end

  def get_authorization_token_from_conn(conn) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> token] -> token
      _ -> nil
    end
  end

  @doc """
  Logs the user in.

  It renews the session ID and clears the whole session
  to avoid fixation attacks. See the renew_session
  function to customize this behaviour.

  It also sets a `:live_socket_id` key in the session,
  so LiveView sessions are identified and automatically
  disconnected on log out. The line can be safely removed
  if you are not using LiveView.
  """
  def log_in_user(conn, user, params \\ %{}) do
    # An enrolled factor means a challenge unless this browser already passed
    # one for the same user, such as a passkey session that an organization's
    # SSO sends through its provider. Verified sessions are only issued by
    # UserMFA under the user lock and bound by log_in_user_session/3.
    {current_token, conn} = ensure_user_token(conn)

    with true <- UserMFA.challenge_required?(user, params),
         %UserToken{} = session <- UserMFA.continue_verified_session(user, current_token, params) do
      log_in_user_session(conn, session, params)
    else
      false -> complete_user_login(conn, user, Accounts.generate_user_session_token(user, params), params)
      nil -> challenge_mfa(conn, user, params)
    end
  end

  defp challenge_mfa(conn, user, params) do
    challenge = UserMFA.create_challenge(user, params)

    conn
    |> configure_session(renew: true)
    |> BrowserSession.clear_authentication()
    |> delete_remember_me_cookie()
    |> put_session(:pending_mfa, challenge)
    |> put_session(:pending_mfa_remember, params["remember_me"] == "true")
    |> maybe_put_post_invitation_context(params[:post_invitation_return_to], user.id, params[:post_invitation_token])
    |> redirect(to: ~p"/users/mfa")
    |> halt()
  end

  # MFA issues the credential atomically with proof consumption. Binding its
  # existing token to the cookie must not mint a replacement after revocation.
  def log_in_user_session(conn, %UserToken{context: "session"} = session, params) do
    complete_user_login(conn, session.user, session.token, params)
  end

  defp complete_user_login(conn, user, token, params) do
    user_return_to = local_return_to(get_session(conn, :user_return_to))
    auth_method = Map.get(params, :auth_method, :password)

    {post_invitation_return_to, post_invitation_token} =
      case Map.fetch(params, :post_invitation_return_to) do
        {:ok, return_to} ->
          {return_to, Map.get(params, :post_invitation_token)}

        :error ->
          if get_session(conn, :post_invitation_user_id) == user.id do
            {
              get_session(conn, :post_invitation_return_to),
              get_session(conn, :post_invitation_token)
            }
          else
            {nil, nil}
          end
      end

    Analytics.user_authenticate(user)
    Accounts.touch_last_sign_in(user)

    conn
    |> renew_session()
    |> BrowserSession.put_authentication(token, auth_method, params["remember_me"] == "true")
    |> maybe_put_post_invitation_context(
      post_invitation_return_to,
      user.id,
      post_invitation_token
    )
    |> maybe_write_remember_me_cookie(token, params)
    |> redirect(to: user_return_to || signed_in_path(user))
    |> halt()
  end

  defp maybe_put_post_invitation_context(conn, return_to, user_id, invitation_token)
       when is_binary(return_to) and is_integer(user_id) and is_binary(invitation_token) do
    conn
    |> put_session(:post_invitation_return_to, return_to)
    |> put_session(:post_invitation_user_id, user_id)
    |> put_session(:post_invitation_token, invitation_token)
  end

  defp maybe_put_post_invitation_context(conn, _return_to, _user_id, _invitation_token), do: conn

  defp maybe_write_remember_me_cookie(conn, token, %{"remember_me" => "true"}) do
    put_resp_cookie(conn, @remember_me_cookie, token, @remember_me_options)
  end

  defp maybe_write_remember_me_cookie(conn, _token, _params) do
    delete_remember_me_cookie(conn)
  end

  @doc """
  Binds this browser to a replacement session token, such as one issued when
  an MFA factor changes.

  The browser stays signed in across restarts only if its previous login did.
  The remember-me cookie is the record of that choice: it outlives the
  browser-session `_tuist_key` cookie, which mobile Safari often discards.
  """
  def replace_session_token(conn, token, auth_method) do
    remember? = conn |> fetch_cookies() |> Map.fetch!(:req_cookies) |> Map.has_key?(@remember_me_cookie)
    conn = BrowserSession.put_authentication(conn, token, auth_method, remember?)

    if remember?,
      do: put_resp_cookie(conn, @remember_me_cookie, token, @remember_me_options),
      else: delete_remember_me_cookie(conn)
  end

  @doc """
  Clears the remember-me cookie with the attributes it was written with.
  """
  def delete_remember_me_cookie(conn) do
    delete_resp_cookie(conn, @remember_me_cookie, @remember_me_options)
  end

  # This function renews the session ID and erases the whole
  # session to avoid fixation attacks. If there is any data
  # in the session you may want to preserve after log in/log out,
  # you must explicitly fetch the session data before clearing
  # and then immediately set it after clearing, for example:
  #
  #     defp renew_session(conn) do
  #       preferred_locale = get_session(conn, :preferred_locale)
  #
  #       conn
  #       |> configure_session(renew: true)
  #       |> clear_session()
  #       |> put_session(:preferred_locale, preferred_locale)
  #     end
  #
  defp renew_session(conn) do
    conn
    |> configure_session(renew: true)
    |> clear_session()
  end

  @doc """
  Logs the user out.

  It clears all session data for safety. See renew_session.
  """
  def log_out_user(conn, opts \\ []) do
    conn = BrowserSession.fetch(conn)
    user_token = get_session(conn, :user_token)
    user_token && Accounts.delete_user_session_token(user_token)
    if challenge = get_session(conn, :pending_mfa), do: UserMFA.delete_challenge(challenge)

    if live_socket_id = get_session(conn, :live_socket_id) do
      TuistWeb.Endpoint.broadcast(live_socket_id, "disconnect", %{})
    end

    return_to = local_return_to(Keyword.get(opts, :return_to)) || ~p"/"

    conn
    |> renew_session()
    |> BrowserSession.clear_authentication()
    |> delete_remember_me_cookie()
    |> redirect(to: return_to)
    |> halt()
  end

  # Use the same browser-aware validation as Phoenix's redirect functions,
  # including backslashes and control characters, before storing or consuming
  # navigation state. A return destination is never authentication proof.
  def local_return_to(path) when is_binary(path) do
    if Phoenix.URL.classify_local_path(path) == :ok and not Regex.match?(~r/[\x00-\x1f\x7f]/, path), do: path
  end

  def local_return_to(_path), do: nil

  @doc """
  Returns `path` when it can be remembered in the session as the page to
  return to: a local path (see `local_return_to/1`) of at most 2048 bytes.

  The session lives in a cookie capped at 4096 bytes and these paths come
  from the request, so storing an oversized one (scanners send huge query
  strings) made the response raise `Plug.Conn.CookieOverflowError`. Such a
  path is not remembered; the visitor lands on the default page instead.
  """
  def session_return_to(path) when is_binary(path) and byte_size(path) <= @max_return_to_bytes, do: local_return_to(path)

  def session_return_to(_path), do: nil

  @doc """
  Remembers `path` under `key` when `session_return_to/1` accepts it, and
  otherwise clears `key` so an earlier destination is not used instead.
  """
  def put_return_to(conn, key, path) do
    case session_return_to(path) do
      nil -> delete_session(conn, key)
      path -> put_session(conn, key, path)
    end
  end

  # Keep navigation state in the tab, not just in the shared session cookie.
  def login_path(path, return_to) do
    case session_return_to(return_to) do
      nil ->
        path

      return_to ->
        path <> if(String.contains?(path, "?"), do: "&", else: "?") <> URI.encode_query(%{return_to: return_to})
    end
  end

  def restore_login_return_to(conn, params) do
    case Map.fetch(params, "return_to") do
      {:ok, return_to} -> put_return_to(conn, :user_return_to, return_to)
      :error -> conn
    end
  end

  @doc """
  Authenticates the user by looking into the session
  and remember me token.
  """
  def fetch_current_user(conn, _opts) do
    {user_token, conn} = ensure_user_token(conn)
    session = user_token && Accounts.get_user_session(user_token, preload: [:account], touch: true)
    # A session resumed from the remember-me cookie is still the account being
    # used, so it has to count as activity. Otherwise a user who never logs in
    # again because they never log out looks dormant.
    user = session && Accounts.touch_last_sign_in(session.user)

    conn =
      if user_token && is_nil(session) do
        conn
        |> delete_session(:user_token)
        |> delete_session(:live_socket_id)
        |> delete_session(:auth_method)
      else
        conn
      end

    conn |> assign(:current_user, user) |> assign(:current_user_session, session)
  end

  defp ensure_user_token(conn) do
    conn = BrowserSession.fetch(conn)
    {get_session(conn, :user_token), conn}
  end

  @doc """
  Handles mounting and authenticating the current_user in LiveViews.

  ## `on_mount` arguments

    * `:mount_current_user` - Assigns current_user
      to socket assigns based on user_token, or nil if
      there's no user_token or no matching user.

    * `:ensure_authenticated` - Authenticates the user from the session,
      and assigns the current_user to socket assigns based
      on user_token.
      Redirects to login page if there's no logged user.

    * `:redirect_if_user_is_authenticated` - Authenticates the user from the session.
      Redirects to signed_in_path if there's a logged user.

  ## Examples

  Use the `on_mount` lifecycle macro in LiveViews to mount or authenticate
  the current_user:

      defmodule TuistWeb.PageLive do
        use TuistWeb, :live_view

        on_mount {TuistWeb.Authentication, :mount_current_user}
        ...
      end

  Or use the `live_session` of your router to invoke the on_mount callback:

      live_session :authenticated, on_mount: [{TuistWeb.Authentication, :ensure_authenticated}] do
        live "/profile", ProfileLive, :index
      end
  """
  def on_mount(:mount_current_user, params, session, socket) do
    {:cont, socket |> assign_browser_session_path(params) |> mount_current_user(session)}
  end

  def on_mount(:ensure_authenticated, params, session, socket) do
    socket = socket |> assign_browser_session_path(params) |> mount_current_user(session)

    if socket.assigns.current_user do
      {:cont, socket}
    else
      socket =
        socket
        |> LiveView.put_flash(:error, "You must log in to access this page.")
        |> LiveView.redirect(to: socket.assigns[:browser_session_path] || ~p"/users/log_in")

      {:halt, socket}
    end
  end

  def on_mount(:redirect_if_user_is_authenticated, params, session, socket) do
    socket = mount_current_user(socket, session)
    user = socket.assigns.current_user

    if is_nil(user) do
      {:cont, socket}
    else
      {:halt, LiveView.redirect(socket, to: session_return_to(params["return_to"]) || signed_in_path(user))}
    end
  end

  # Library dashboards such as Oban Web run their actions from their own
  # component events, which skip both the root event hook and the component
  # wrapper, and then message the root view. Revalidate before every such
  # message. This reads the session without renewing activity, so periodic
  # dashboard refreshes cannot keep an idle session alive.
  def on_mount(:revalidate_browser_session_on_info, _params, session, socket) do
    token = session["user_token"]

    if is_binary(token) and LiveView.connected?(socket) do
      {:cont,
       LiveView.attach_hook(socket, :browser_session_messages, :handle_info, fn _message, socket ->
         check_live_session(socket, token, [])
       end)}
    else
      {:cont, socket}
    end
  end

  def on_mount(:require_sso_authentication, params, _session, socket) do
    socket |> Phoenix.Component.assign(:sso_route_params, params) |> enforce_live_sso()
  end

  # See require_member_sso_authentication/2.
  def on_mount(:require_member_sso_authentication, params, session, socket) do
    on_mount(:require_sso_authentication, params, session, Phoenix.Component.assign(socket, :sso_members_only?, true))
  end

  # See require_authenticated_user_for_previews/2. A live navigation inside the
  # preview live_session runs only the on_mount hooks, not that plug, so a
  # signed-out socket opened on a public preview must be checked here too.
  def on_mount(:require_authenticated_user_for_previews, %{"id" => preview_id} = params, _session, socket) do
    if authenticated?(socket.assigns) or preview_open_to_anonymous_visitors?(params) do
      {:cont, socket}
    else
      path = ~p"/#{params["account_handle"]}/#{params["project_handle"]}/previews/#{preview_id}"
      {:halt, LiveView.redirect(socket, to: login_path(~p"/users/log_in", path))}
    end
  end

  defp assign_browser_session_path(socket, params) do
    # The client supplies navigation state, never identity or authorization.
    # Match it to this view/action and its actual route scope before using it.
    path =
      if socket.router && LiveView.connected?(socket) && is_map(params) do
        with path when is_binary(path) <- local_return_to(LiveView.get_connect_params(socket)["tuist_return_to"]),
             uri = URI.parse(path),
             segments = for(segment <- String.split(uri.path, "/", trim: true), do: URI.decode(segment)),
             %{phoenix_live_view: {view, action, _, _}, path_params: path_params} <-
               Phoenix.Router.route_info(socket.router, "GET", segments, socket.host_uri.host),
             true <- view == socket.view and action == socket.assigns.live_action,
             true <- Map.take(params, Map.keys(path_params)) == path_params do
          path
        else
          _ -> nil
        end
      end

    Phoenix.Component.assign(socket, :browser_session_path, path)
  rescue
    ArgumentError -> Phoenix.Component.assign(socket, :browser_session_path, nil)
  end

  def mount_current_user(socket, session) do
    token = session["user_token"]
    user_session = token && Accounts.get_user_session(token, preload: [:account])

    socket =
      socket
      |> Phoenix.Component.assign(:current_user, user_session && user_session.user)
      |> Phoenix.Component.assign(:current_user_session, user_session)

    remember_live_authentication(socket, token)

    if user_session && socket.router && LiveView.connected?(socket) do
      schedule_session_check(user_session)

      socket
      |> Phoenix.Component.assign(:browser_session_automatic_until, reconnect_recovery_deadline(socket))
      |> attach_browser_session_hooks(token)
    else
      socket
    end
  end

  # An automatic reconnect remounts the view, calls handle_params and replays
  # phx-change forms (form recovery, which can push_patch) with no user action.
  # Requests before this deadline revalidate without renewing activity.
  defp reconnect_recovery_deadline(socket) do
    connect_params = LiveView.get_connect_params(socket) || %{}

    if (connect_params["_mounts"] || 0) > 0 do
      System.monotonic_time(:millisecond) + @reconnect_recovery_ms
    end
  end

  defp attach_browser_session_hooks(socket, token) do
    socket
    |> LiveView.attach_hook(:browser_session, :handle_event, fn _, _, socket ->
      check_live_session(socket, token, touch: not automatic_request?(socket.assigns))
    end)
    |> LiveView.attach_hook(:browser_session, :handle_params, fn params, url, socket ->
      socket
      |> Phoenix.Component.assign(
        sso_route_params: params,
        browser_session_path: local_return_to(request_path(url))
      )
      |> check_live_session(token, touch: not automatic_request?(socket.assigns))
    end)
    |> LiveView.attach_hook(:browser_session, :handle_info, fn
      :check_browser_session, socket ->
        case check_live_session(socket, token, []) do
          {:cont, socket} ->
            schedule_session_check(socket.assigns.current_user_session)
            {:halt, socket}

          halted ->
            halted
        end

      _, socket ->
        {:cont, socket}
    end)
  end

  defp automatic_request?(assigns) do
    until = assigns[:browser_session_automatic_until]
    is_integer(until) and System.monotonic_time(:millisecond) < until
  end

  defp request_path(url) do
    %URI{path: path, query: query} = URI.parse(url)
    if query, do: "#{path}?#{query}", else: path
  end

  defp schedule_session_check(session) do
    remaining = DateTime.diff(UserToken.session_expires_at(session), Tuist.Time.utc_now(), :millisecond)
    Process.send_after(self(), :check_browser_session, max(1, min(remaining, 60_000)))
  end

  defp check_live_session(socket, token, opts) do
    case Accounts.get_user_session(token, opts) do
      nil ->
        # Pages that also serve signed-out visitors reload instead, so the HTTP
        # pipeline clears the dead credential and renders them anonymously (or
        # sends protected ones to login).
        {:halt, LiveView.redirect(socket, to: socket.assigns[:browser_session_path] || ~p"/users/log_in")}

      session ->
        socket |> Phoenix.Component.assign(:current_user_session, session) |> enforce_live_sso()
    end
  end

  defp enforce_live_sso(socket) do
    remember_live_authentication(
      socket,
      socket.assigns[:current_user_session] && socket.assigns.current_user_session.token
    )

    account_handle = get_in(socket.assigns, [:sso_route_params, "account_handle"])

    case account_requirement(socket, account_handle, socket.assigns[:current_user_session]) do
      nil ->
        {:cont, socket}

      _requirement ->
        # A socket cannot update the session cookie. Go through HTTP first,
        # so the plug's redirect records this page, not an old return URL.
        # Old clients without a valid path use this organization's entry page.
        return_to = socket.assigns[:browser_session_path] || ~p"/#{account_handle}/projects"
        {:halt, LiveView.redirect(socket, to: return_to)}
    end
  end

  # Components run in the root LiveView process but do not inherit its assigns
  # or event hooks. Keep only connection context here, never an authorization
  # decision: every event re-reads the session and current SSO configuration.
  # This context dies with the socket; it is not a shared authentication cache.
  defp remember_live_authentication(socket, token) do
    if socket.router && LiveView.connected?(socket) && not Map.has_key?(socket.assigns, :myself) do
      assigns =
        Map.take(socket.assigns, [
          :current_user,
          :current_user_session,
          :sso_route_params,
          :sso_members_only?,
          :browser_session_path,
          :browser_session_automatic_until
        ])

      Process.put({__MODULE__, :live_authentication}, {token, assigns})
    end
  end

  @doc false
  def check_live_component_session(socket) do
    case Process.get({__MODULE__, :live_authentication}) do
      {token, assigns} when is_binary(token) ->
        guarded_socket = %{socket | assigns: Map.merge(socket.assigns, assigns)}

        case check_live_session(guarded_socket, token, touch: not automatic_request?(assigns)) do
          {:cont, _} -> {:cont, socket}
          {:halt, _} = halted -> halted
        end

      _ ->
        # Anonymous/public and non-browser components retain their own domain
        # authorization. An expired/revoked browser still has a token above.
        {:cont, socket}
    end
  end

  @doc """
  Used for routes that require the user to not be authenticated.
  """
  def redirect_if_user_is_authenticated(conn, _opts) do
    user = current_user(conn)

    if is_nil(user) do
      conn
    else
      conn
      |> redirect(to: session_return_to(conn.params["return_to"]) || signed_in_path(user))
      |> halt()
    end
  end

  @doc """
  Used for routes that require the user to be authenticated.

  If you want to enforce the user email is confirmed before
  they use the application at all, here would be a good place.
  """
  def require_authenticated_user(conn, _opts) do
    if TuistWeb.Authentication.authenticated?(conn) do
      conn
    else
      conn = maybe_store_return_to(conn)

      conn
      |> redirect(to: login_path(~p"/users/log_in", get_session(conn, :user_return_to)))
      |> halt()
    end
  end

  def require_sso_authentication(%{params: %{"account_handle" => account_handle}} = conn, _opts) do
    case account_requirement(conn, account_handle, conn.assigns[:current_user_session]) do
      nil ->
        conn

      {:sso, organization} ->
        redirect_to_sso_sign_in(conn, organization)

      {:mfa, organization} ->
        redirect_to_mfa_enrollment(conn, organization)
    end
  end

  def require_sso_authentication(conn, _opts), do: conn

  # Preview links are shared outside the organization (pull requests, chats),
  # and public previews serve everyone the same page. Only members get
  # member-level access there (private previews, deletion), so only members
  # must satisfy the organization's SSO; other visitors keep the public view.
  def require_member_sso_authentication(conn, opts) do
    conn |> assign(:sso_members_only?, true) |> require_sso_authentication(opts)
  end

  # Personal settings have no account in the URL. Deleting a person can still
  # destroy a workspace, so enforce the same requirements as its Settings page.
  def authorize_personal_deletion(%{assigns: assigns}, account) do
    cond do
      Accounts.organization_deleted?(account) ->
        :ok

      Authorization.authorize(:account_update, assigns.current_user, account) != :ok ->
        {:error, :sign_in_required}

      is_nil(account.organization_id) ->
        :ok

      true ->
        with {:ok, organization} <- Accounts.get_organization_by_id(account.organization_id),
             false <- sso_required?(assigns, organization, assigns.current_user_session),
             false <- mfa_required?(assigns, organization, assigns.current_user_session) do
          :ok
        else
          _ -> {:error, :sign_in_required}
        end
    end
  end

  @doc "Whether the session meets the account's SSO and two-factor requirements."
  def account_requirement_met?(%{assigns: assigns} = socket, account) do
    is_nil(account_requirement(socket, account.name, assigns[:current_user_session]))
  end

  # What the session still needs before it can use the account in the path:
  # `{:sso, organization}` to sign in through the organization's provider, or
  # `{:mfa, organization}` to pass a second factor. `nil` when nothing.
  defp account_requirement(_subject, nil, _session), do: nil

  defp account_requirement(subject, account_handle, session) do
    cond do
      TuistWeb.OperatorGrant.active_grant?(subject, account_handle) ->
        # An operator holding a valid grant for this account bypasses the
        # customer's SSO enforcement: they authenticated out-of-band at
        # ops.tuist.dev and the access is reason-logged and time-boxed.
        # This is the path that makes SSO-enforced orgs reachable.
        nil

      anonymous_public_account?(subject, account_handle) ->
        # A signed-out visitor to a public account is only ever served that
        # account's public data, so there is no identity to enforce a
        # provider on. Without this they would be bounced to the provider
        # and the public dashboards would be unreachable. Signed-in users
        # still fall through: they can see member-level data, so the
        # organization's enforcement still applies to them.
        nil

      true ->
        with account when not is_nil(account) <- Accounts.get_account_by_handle(account_handle),
             organization_id when not is_nil(organization_id) <- account.organization_id,
             {:ok, organization} <- Accounts.get_organization_by_id(organization_id) do
          cond do
            sso_required?(subject.assigns, organization, session) -> {:sso, organization}
            mfa_required?(subject.assigns, organization, session) -> {:mfa, organization}
            true -> nil
          end
        else
          _ -> nil
        end
    end
  end

  defp sso_required?(assigns, organization, session) do
    organization.sso_enforced and not is_nil(organization.sso_provider) and
      sso_applies_to?(assigns, organization) and not UserToken.satisfies_sso?(session, organization)
  end

  # Only members are held to the requirement: everyone else sees no more than
  # the organization's public data, as a signed-out visitor would.
  defp mfa_required?(assigns, organization, session) do
    with true <- Organization.mfa_required?(organization),
         false <- UserToken.satisfies_mfa?(session, organization),
         %User{} = user <- assigns[:current_user] do
      Accounts.belongs_to_organization?(user, organization)
    else
      _ -> false
    end
  end

  defp sso_applies_to?(%{sso_members_only?: true} = assigns, organization) do
    case assigns[:current_user] do
      %User{} = user -> Accounts.belongs_to_organization?(user, organization)
      _ -> false
    end
  end

  defp sso_applies_to?(_assigns, _organization), do: true

  @doc """
  The dashboard's per-account SSO check for JSON endpoints that act on the
  account in the path, such as WebMCP: refuses the request instead of
  redirecting to the provider.
  """
  def require_sso_authentication_for_account_api(%{params: %{"account_handle" => account_handle}} = conn, _opts) do
    case account_requirement(conn, account_handle, conn.assigns[:current_user_session]) do
      nil ->
        conn

      {:sso, _organization} ->
        conn
        |> put_status(:forbidden)
        |> json(%{message: "Sign in with this organization's single sign-on provider to use its Tuist tools."})
        |> halt()

      {:mfa, _organization} ->
        conn
        |> put_status(:forbidden)
        |> json(%{message: "This organization requires two-factor authentication. Set it up and sign in again."})
        |> halt()
    end
  end

  @doc """
  Guards pages that issue credentials acting for the user in every account
  they can reach, such as OAuth authorizations and CLI device codes, so the
  credential cannot be used to sidestep an organization's SSO enforcement or
  its two-factor requirement.
  """
  def require_sso_authentication_for_credentials(conn, _opts) do
    case current_user(conn) do
      nil ->
        conn

      user ->
        session = conn.assigns[:current_user_session]

        case Accounts.sso_requirement(user, session) do
          :ok ->
            case Accounts.mfa_requirement(user, session) do
              :ok -> conn
              {:mfa_required, organization} -> redirect_to_mfa_enrollment(conn, organization)
            end

          {:sign_in_with, organization} ->
            redirect_to_sso_sign_in(conn, organization)

          {:error, :conflicting_requirements} ->
            raise UnauthorizedError,
                  dgettext(
                    "dashboard_auth",
                    "Your organizations each require their own single sign-on, so this session can't sign in to the Tuist CLI, app, or MCP clients. Ask an organization admin for help."
                  )
        end
    end
  end

  # Enrolling a factor replaces the session with one that passed it. A member
  # who already has a passkey confirms it's them with it instead, on a page
  # that returns to the one they asked for.
  defp redirect_to_mfa_enrollment(conn, %Organization{} = organization) do
    handle =
      case Accounts.get_account_from_organization(organization) do
        %{name: name} -> name
        nil -> nil
      end

    if TuistWeb.UserPasskeyController.enabled?() and UserPasskey.list(current_user(conn)) != [] do
      conn
      |> put_flash(
        :info,
        dgettext("dashboard_auth", "%{organization} requires two-factor authentication. Use your passkey to continue.",
          organization: handle
        )
      )
      |> redirect(to: reauthentication_path(current_path(conn), mfa: true))
      |> halt()
    else
      redirect_to_authenticator_enrollment(conn, handle)
    end
  end

  @doc """
  The page where a signed-in user confirms it's them before a sensitive
  change, returning to `return_to` afterwards. With `mfa: true` it only offers
  a second factor, for an organization that requires one.
  """
  def reauthentication_path(return_to, opts \\ []) do
    query =
      Enum.reject(
        [return_to: session_return_to(return_to), mfa: if(opts[:mfa], do: "true")],
        fn {_key, value} -> is_nil(value) end
      )

    ~p"/users/reauthenticate?#{query}"
  end

  defp redirect_to_authenticator_enrollment(conn, handle) do
    conn
    |> put_return_to(:user_return_to, current_path(conn))
    |> put_flash(
      :error,
      dgettext(
        "dashboard_auth",
        "%{organization} requires two-factor authentication. Set up an authenticator app to continue.",
        organization: handle
      )
    )
    |> redirect(to: ~p"/users/settings/mfa")
    |> halt()
  end

  defp redirect_to_sso_sign_in(conn, organization) do
    conn
    |> put_return_to(:user_return_to, current_path(conn))
    |> redirect(to: login_path(sso_provider_path(organization), current_path(conn)))
    |> halt()
  end

  defp anonymous_public_account?(subject, account_handle) do
    if authenticated?(subject.assigns) do
      false
    else
      case Accounts.get_account_by_handle(account_handle) do
        nil -> false
        account -> Authorization.authorize(:account_dashboard_read, nil, account) == :ok
      end
    end
  end

  defp sso_provider_path(%{sso_provider: :google}), do: ~p"/users/auth/google"

  defp sso_provider_path(%{id: organization_id, sso_provider: :okta}),
    do: ~p"/users/auth/okta?organization_id=#{organization_id}"

  defp sso_provider_path(%{id: organization_id, sso_provider: :oauth2}),
    do: ~p"/users/auth/oauth2?organization_id=#{organization_id}"

  def require_authenticated_user_for_private_projects(
        %{path_params: %{"account_handle" => account_handle, "project_handle" => project_handle}} = conn,
        opts
      ) do
    # An unknown project is a 404 for everyone, signed in or not, so the
    # public not-found page renders instead of a login redirect; a private
    # one still sends anonymous visitors to log in.
    case Projects.get_project_by_account_and_project_handles(account_handle, project_handle) do
      nil ->
        raise NotFoundError, dgettext("dashboard", "The project you are looking for doesn't exist or has been moved.")

      project ->
        if Authorization.authorize(:dashboard_read, nil, project) == :ok,
          do: conn,
          else: require_authenticated_user(conn, opts)
    end
  end

  def require_authenticated_user_for_private_accounts(%{path_params: %{"account_handle" => account_handle}} = conn, opts) do
    # Same as for projects: an unknown handle (e.g. tuist.dev/r) is a 404
    # rather than a login redirect.
    case Accounts.get_account_by_handle(account_handle) do
      nil ->
        raise NotFoundError, dgettext("dashboard", "The account you are looking for doesn't exist or has been moved.")

      account ->
        if Authorization.authorize(:account_dashboard_read, nil, account) == :ok,
          do: conn,
          else: require_authenticated_user(conn, opts)
    end
  end

  def require_authenticated_user_for_previews(%{path_params: %{"id" => _} = path_params} = conn, opts) do
    if preview_open_to_anonymous_visitors?(path_params), do: conn, else: require_authenticated_user(conn, opts)
  end

  # Only a preview of the project the URL names counts, so a public preview
  # can't vouch for a URL under another project.
  defp preview_open_to_anonymous_visitors?(%{
         "account_handle" => account_handle,
         "project_handle" => project_handle,
         "id" => preview_id
       }) do
    with %Project{} = project <- Projects.get_project_by_account_and_project_handles(account_handle, project_handle),
         {:ok, preview} <- Tuist.AppBuilds.preview_by_id(preview_id, project_id: project.id) do
      (preview.visibility || project.default_previews_visibility) == :public or
        Tuist.AppBuilds.authorize_preview_read(nil, preview, project) == :ok
    else
      _ -> false
    end
  end

  defp maybe_store_return_to(%{method: "GET"} = conn), do: put_return_to(conn, :user_return_to, current_path(conn))

  defp maybe_store_return_to(conn), do: conn

  def signed_in_path(user) do
    case signed_in_project(user) do
      nil -> home_path(user)
      project -> "/#{project.handle}"
    end
  end

  @doc "The projects of the account the user lands on, or organization creation when they have none."
  def home_path(user) do
    case Accounts.home_account(user) do
      nil -> "/organizations/new"
      account -> "/#{account.name}/projects"
    end
  end

  @doc """
  The billing page of the account `signed_in_path/1` lands the user in, so a
  user who works in an organization upgrades that organization rather than
  their personal account.
  """
  def signed_in_billing_path(user) do
    account =
      case signed_in_project(user) do
        nil -> Accounts.home_account(user)
        project -> project.account
      end

    if account, do: "/#{account.name}/billing", else: "/organizations/new"
  end

  defp signed_in_project(user) do
    if is_nil(user.last_visited_project_id) do
      user |> Projects.get_all_project_accounts() |> List.first()
    else
      Projects.get_project_account_by_project_id(user.last_visited_project_id)
    end
  end
end
