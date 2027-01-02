defmodule TuistWeb.GitHubConnectController do
  @moduledoc """
  The browser half of connecting a GitHub account to a Tuist user
  (`Tuist.Accounts.UserGitHubConnection`). The app starts the attempt with the
  user's token, and this browser must also be signed in to Tuist as that same
  user, at every step. Otherwise someone could start an attempt and send its
  link to a colleague: the colleague's GitHub account would end up connected
  to the sender, whose app holds the PKCE verifier. A browser signed in as
  someone else is refused, and a signed-out one signs in first.

  GitHub's authorization is bound to this browser by a random state in its
  session. The person then confirms which GitHub account connects to which
  Tuist account before the browser returns to the app with a short-lived code
  only the app's PKCE verifier redeems.
  """
  use TuistWeb, :controller

  alias Tuist.Accounts.UserGitHubConnection
  alias Tuist.Environment
  alias Tuist.GitHub.InstallationAuthorization
  alias Tuist.Repo
  alias TuistWeb.Authentication

  @session_key :github_connection
  @max_age_seconds 600

  def start(conn, %{"attempt" => token}) do
    with {:ok, attempt} <- UserGitHubConnection.verify_attempt(token),
         :ok <- signed_in_as(conn, attempt),
         client_id when is_binary(client_id) and client_id != "" <- Environment.github_app_client_id() do
      state = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

      query =
        URI.encode_query(%{
          client_id: client_id,
          redirect_uri: callback_url(),
          state: state,
          # Whoever is signed in to GitHub in this browser may not be the
          # person connecting, so GitHub always asks which account to use.
          prompt: "select_account"
        })

      conn
      |> put_session(@session_key, %{"attempt" => token, "state" => state, "issued_at" => now()})
      |> redirect(external: "https://github.com/login/oauth/authorize?" <> query)
    else
      :sign_in -> sign_in(conn)
      {:other_user, attempt} -> other_user(conn, attempt)
      _ -> expired(conn)
    end
  end

  def start(conn, _params), do: expired(conn)

  def callback(conn, %{"code" => code, "state" => state}) when is_binary(code) and is_binary(state) do
    with %{"attempt" => token, "state" => expected, "issued_at" => issued_at} <- get_session(conn, @session_key),
         true <- Plug.Crypto.secure_compare(state, expected) and fresh?(issued_at),
         {:ok, attempt} <- UserGitHubConnection.verify_attempt(token),
         :ok <- signed_in_as(conn, attempt),
         {:ok, github} <- InstallationAuthorization.identify(code, callback_url()) do
      user = Repo.preload(attempt.user, :account)

      conn
      |> put_session(@session_key, %{
        "attempt" => token,
        "github_id" => github.id,
        "github_login" => github.login,
        "issued_at" => issued_at
      })
      |> put_resp_header("cache-control", "no-store")
      |> render_page(:show, github_login: github.login, handle: Tuist.Accounts.member_reference(user), email: user.email)
    else
      {:other_user, attempt} -> other_user(conn, attempt)
      _ -> expired(conn)
    end
  end

  # Declining on GitHub returns `error`: tell the app so it stops waiting.
  def callback(conn, %{"error" => _, "state" => state}) when is_binary(state) do
    with %{"attempt" => token, "state" => expected} <- get_session(conn, @session_key),
         true <- Plug.Crypto.secure_compare(state, expected),
         {:ok, attempt} <- UserGitHubConnection.verify_attempt(token) do
      conn |> delete_session(@session_key) |> return_cancelled(attempt)
    else
      _ -> expired(conn)
    end
  end

  def callback(conn, _params), do: expired(conn)

  def confirm(conn, _params) do
    case pending(conn) do
      {:ok, attempt, github} ->
        conn
        |> delete_session(@session_key)
        |> redirect(external: UserGitHubConnection.issue_code(attempt, github))

      _ ->
        expired(conn)
    end
  end

  def cancel(conn, _params) do
    case pending(conn) do
      {:ok, attempt, _github} -> conn |> delete_session(@session_key) |> return_cancelled(attempt)
      _ -> expired(conn)
    end
  end

  defp return_cancelled(conn, attempt) do
    query = URI.encode_query(Enum.reject([error: "access_denied", state: attempt.state], &is_nil(elem(&1, 1))))
    redirect(conn, external: attempt.redirect_uri <> "?" <> query)
  end

  defp pending(conn) do
    with %{"attempt" => token, "github_id" => id, "github_login" => login, "issued_at" => issued_at} <-
           get_session(conn, @session_key),
         true <- fresh?(issued_at),
         {:ok, attempt} <- UserGitHubConnection.verify_attempt(token),
         :ok <- signed_in_as(conn, attempt) do
      {:ok, attempt, %{id: id, login: login}}
    else
      _ -> :error
    end
  end

  defp signed_in_as(conn, attempt) do
    case conn.assigns[:current_user] do
      nil -> :sign_in
      %{id: id} when id == attempt.user_id -> :ok
      _ -> {:other_user, attempt}
    end
  end

  # Signs in first, then comes back here with the same attempt.
  defp sign_in(conn) do
    conn = Authentication.put_return_to(conn, :user_return_to, current_path(conn))
    redirect(conn, to: Authentication.login_path(~p"/users/log_in", get_session(conn, :user_return_to)))
  end

  defp other_user(conn, attempt) do
    user = Repo.preload(attempt.user, :account)

    conn
    |> delete_session(@session_key)
    |> put_status(:forbidden)
    |> render_page(:status,
      title: dgettext("dashboard_auth", "Signed in to another account"),
      subtitle:
        dgettext(
          "dashboard_auth",
          "This GitHub connection was started for the Tuist account %{handle}. Sign out, then sign in as %{handle} with email, Google or a passkey to connect GitHub.",
          handle: Tuist.Accounts.member_reference(user)
        )
    )
  end

  defp fresh?(issued_at), do: is_integer(issued_at) and (now() - issued_at) in -60..@max_age_seconds

  defp now, do: System.system_time(:second)

  defp callback_url, do: Environment.app_url() <> "/integrations/github/connect/callback"

  defp expired(conn) do
    conn
    |> delete_session(@session_key)
    |> put_status(:gone)
    |> render_page(:status,
      title: dgettext("dashboard_auth", "Connection expired"),
      subtitle: dgettext("dashboard_auth", "Start connecting GitHub from Luft again.")
    )
  end

  defp render_page(conn, template, assigns) do
    conn
    |> put_view(TuistWeb.GitHubConnectHTML)
    |> render(template, Keyword.put(assigns, :head_title, dgettext("dashboard_auth", "Connect GitHub · Tuist")))
  end
end
