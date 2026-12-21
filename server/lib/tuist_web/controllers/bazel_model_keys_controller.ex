defmodule TuistWeb.BazelModelKeysController do
  @moduledoc """
  Connects the model access Zero to Bazel's agent runs on: Sign in with
  OpenRouter, or an API key pasted for a provider without a sign-in flow. The OpenRouter transaction (state
  and PKCE verifier) lives in the signed session cookie, so the callback
  works on any replica.
  """
  use TuistWeb, :controller

  alias Tuist.BazelMigrations
  alias Tuist.BazelMigrations.ModelKeys
  alias TuistWeb.Authentication

  @session_key "bazel_openrouter_transaction"
  @start_path "/zero-to-bazel/start"

  plug :require_enabled

  def openrouter(conn, _params) do
    transaction = ModelKeys.openrouter_transaction()

    conn
    |> put_session(@session_key, transaction)
    |> redirect(external: ModelKeys.openrouter_authorize_url(transaction, url(~p"/zero-to-bazel/openrouter/callback")))
  end

  def openrouter_callback(conn, %{"code" => code, "state" => state}) when is_binary(code) and is_binary(state) do
    transaction = get_session(conn, @session_key)
    conn = delete_session(conn, @session_key)

    with %{state: expected} when is_binary(expected) <- transaction,
         true <- Plug.Crypto.secure_compare(state, expected),
         {:ok, _} <- ModelKeys.complete_openrouter(Authentication.current_user(conn), code, transaction) do
      redirect(conn, to: @start_path)
    else
      _ -> failed(conn, dgettext("dashboard_account", "Tuist couldn't connect your OpenRouter account. Try again."))
    end
  end

  def openrouter_callback(conn, _params) do
    conn
    |> delete_session(@session_key)
    |> failed(dgettext("dashboard_account", "Tuist couldn't connect your OpenRouter account. Try again."))
  end

  def key(conn, %{"model_key" => %{"provider" => provider, "key" => key}}) when is_binary(provider) and is_binary(key) do
    case ModelKeys.put_key(Authentication.current_user(conn), provider, key) do
      {:ok, _} ->
        redirect(conn, to: @start_path)

      {:error, :unknown_provider} ->
        redirect(conn, to: @start_path)

      {:error, :invalid_key} ->
        name = ModelKeys.provider_name(provider)

        failed(
          conn,
          dgettext("dashboard_account", "%{provider} didn't accept that API key. Check it and try again.",
            provider: name
          ),
          provider
        )

      {:error, _} ->
        name = ModelKeys.provider_name(provider)

        failed(
          conn,
          dgettext("dashboard_account", "Tuist couldn't reach %{provider} to check the key. Try again.", provider: name),
          provider
        )
    end
  end

  def key(conn, _params), do: redirect(conn, to: @start_path)

  def disconnect(conn, _params) do
    :ok = ModelKeys.delete(Authentication.current_user(conn))
    redirect(conn, to: @start_path)
  end

  defp failed(conn, message, provider \\ nil) do
    path = if provider, do: @start_path <> "?" <> URI.encode_query(provider: provider), else: @start_path
    conn |> put_flash(:error, message) |> redirect(to: path)
  end

  defp require_enabled(conn, _opts) do
    if BazelMigrations.enabled?(Authentication.current_user(conn)) do
      conn
    else
      conn |> put_status(:not_found) |> text("Not found") |> halt()
    end
  end
end
