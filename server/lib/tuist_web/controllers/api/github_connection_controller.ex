defmodule TuistWeb.API.GitHubConnectionController do
  @moduledoc """
  The user's GitHub connection (`Tuist.Accounts.UserGitHubConnection`), for the
  configured Luft server acting for the user. Only its scoped app grant with
  `account:repositories:write` reaches these, the scope Luft's repository
  work already holds, so existing sessions need no new sign-in.
  """
  use TuistWeb, :controller

  alias Boruta.Oauth.Token
  alias Tuist.Accounts
  alias Tuist.Accounts.User
  alias Tuist.Accounts.UserGitHubConnection
  alias Tuist.Environment
  alias Tuist.Push
  alias TuistWeb.Authentication

  @scope "account:repositories:write"

  def show(conn, _params) do
    with_user(conn, fn conn, user -> json(conn, connection(UserGitHubConnection.get(user))) end)
  end

  def start(conn, _params) do
    with_user(conn, fn conn, user ->
      case UserGitHubConnection.start_attempt(user, conn.body_params) do
        {:ok, attempt} ->
          json(conn, %{
            url: Environment.app_url() <> "/integrations/github/connect?" <> URI.encode_query(attempt: attempt)
          })

        {:error, :invalid_request} ->
          failure(conn, 400, "invalid_request")
      end
    end)
  end

  def create(conn, _params) do
    with_user(conn, fn conn, user ->
      case UserGitHubConnection.redeem(user, conn.body_params["code"], conn.body_params["code_verifier"]) do
        {:ok, connection} -> json(conn, connection(connection))
        {:error, :credentials_revoked} -> failure(conn, 403, "forbidden")
        {:error, _} -> failure(conn, 400, "invalid_code")
      end
    end)
  end

  def delete(conn, _params) do
    with_user(conn, fn conn, user ->
      :ok = UserGitHubConnection.disconnect(user)
      json(conn, connection(nil))
    end)
  end

  defp with_user(conn, fun) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    with ["Bearer " <> bearer] <- get_req_header(conn, "authorization"),
         %User{} = issuer <- Authentication.oauth_user(conn),
         true <- Push.luft_app_session?(bearer, issuer),
         %Token{} = grant <- Boruta.AccessTokensAdapter.get_by(value: bearer),
         :ok <- Token.ensure_valid(grant),
         true <- @scope in String.split(grant.scope || ""),
         %User{active: true, disabled_at: nil} <- Accounts.get_user_by_id(issuer.id) do
      # The user loaded with the credential, not the fresh read: saving a
      # connection checks its password digest, so a first mailbox proof that
      # commits meanwhile ends the request instead of racing it.
      fun.(conn, issuer)
    else
      _ -> failure(conn, 403, "forbidden")
    end
  end

  defp connection(%UserGitHubConnection{github_login: login}), do: %{connected: true, login: login}
  defp connection(nil), do: %{connected: false, login: nil}

  defp failure(conn, status, code), do: conn |> put_status(status) |> json(%{code: code})
end
