defmodule TuistWeb.BazelChatGPTController do
  @moduledoc """
  Connects the signed-in Tuist user's ChatGPT account for Zero to Bazel. The
  sign-in transaction (state, nonce, PKCE verifier) lives in the signed
  session cookie, so the callback works on any replica.
  """
  use TuistWeb, :controller

  alias Tuist.BazelMigrations
  alias Tuist.BazelMigrations.ChatGPT
  alias TuistWeb.Authentication

  @session_key "bazel_chatgpt_transaction"

  def connect(conn, params) do
    if ChatGPT.enabled?() and BazelMigrations.enabled?(Authentication.current_user(conn)) do
      transaction = ChatGPT.transaction()

      conn
      |> put_session(@session_key, Map.put(transaction, :return_to, return_to(params["return_to"])))
      |> redirect(external: ChatGPT.authorize_url(transaction, callback_url()))
    else
      conn |> put_status(:not_found) |> text("Not found")
    end
  end

  def callback(conn, %{"code" => code, "state" => state}) do
    transaction = get_session(conn, @session_key)
    conn = delete_session(conn, @session_key)

    with %{state: expected} = transaction when is_binary(expected) <- transaction,
         true <- Plug.Crypto.secure_compare(state, expected),
         {:ok, _} <- ChatGPT.complete(Authentication.current_user(conn), code, transaction, callback_url()) do
      redirect(conn, to: transaction.return_to)
    else
      _ -> failed(conn, transaction)
    end
  end

  def callback(conn, _params) do
    transaction = get_session(conn, @session_key)
    conn |> delete_session(@session_key) |> failed(transaction)
  end

  def disconnect(conn, params) do
    :ok = ChatGPT.disconnect(Authentication.current_user(conn))
    redirect(conn, to: return_to(params["return_to"]))
  end

  defp failed(conn, transaction) do
    conn
    |> put_flash(:error, dgettext("dashboard_account", "Tuist couldn't connect your ChatGPT account. Try again."))
    |> redirect(to: (transaction && transaction[:return_to]) || "/zero-to-bazel/start")
  end

  # Only local paths, never another origin.
  defp return_to("/" <> rest = path) do
    if String.starts_with?(rest, ["/", "\\"]), do: "/zero-to-bazel/start", else: path
  end

  defp return_to(_), do: "/zero-to-bazel/start"

  defp callback_url, do: url(~p"/zero-to-bazel/chatgpt/callback")
end
