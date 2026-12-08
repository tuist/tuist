defmodule LuftServerWeb.GitHubConnectionController do
  @moduledoc """
  The person's GitHub connection, kept by Tuist (`LuftServer.Tuist.API`). The
  native app starts a connection with its own PKCE challenge and finishes it
  with the verifier, so the account connected is always this session's
  person, and a connect link opened by someone else cannot finish here.
  """
  use LuftServerWeb, :controller

  alias LuftServer.Sessions
  alias LuftServer.Tuist.API

  plug LuftServerWeb.Plugs.RequireLuftAccess

  def show(conn, _params), do: with_token(conn, &API.github_connection/1)

  def start(conn, %{"code_challenge" => challenge, "redirect_uri" => redirect_uri} = params)
      when is_binary(challenge) and is_binary(redirect_uri) do
    attempt = Map.take(params, ["code_challenge", "redirect_uri", "state"])

    with {:ok, token} <- Sessions.access_token(conn.assigns.session),
         {:ok, url} <- API.start_github_connection(token, attempt) do
      json(conn, %{url: url})
    else
      {:error, reason} -> error(conn, reason)
    end
  end

  def start(conn, _params), do: error(conn, :invalid_request)

  def create(conn, %{"code" => code, "code_verifier" => verifier})
      when is_binary(code) and is_binary(verifier),
      do: with_token(conn, &API.finish_github_connection(&1, code, verifier))

  def create(conn, _params), do: error(conn, :invalid_code)

  def delete(conn, _params), do: with_token(conn, &API.disconnect_github_connection/1)

  defp with_token(conn, fun) do
    with {:ok, token} <- Sessions.access_token(conn.assigns.session),
         {:ok, connection} <- fun.(token) do
      json(conn, connection)
    else
      {:error, reason} -> error(conn, reason)
    end
  end

  defp error(conn, :invalid_request),
    do: conn |> put_status(400) |> json(%{message: "Invalid connection request."})

  defp error(conn, :invalid_code),
    do:
      conn
      |> put_status(422)
      |> json(%{message: "This GitHub connection expired. Connect again."})

  defp error(conn, reason) when reason in [:unauthorized, :forbidden, :reauthenticate],
    do: conn |> put_status(401) |> json(%{message: "Sign in again."})

  defp error(conn, _reason),
    do: conn |> put_status(503) |> json(%{message: "Tuist could not be reached. Try again."})
end
