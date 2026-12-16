defmodule TuistWeb.API.RunnerInteractiveVNCController do
  use TuistWeb, :controller

  import Plug.Conn

  alias Tuist.Accounts
  alias Tuist.Accounts.User
  alias Tuist.Authorization
  alias Tuist.Runners.InteractiveSessions
  alias TuistWeb.Authentication
  alias TuistWeb.RunnerInteractiveVNCController
  alias TuistWeb.RunnerVNCWebSock

  # The host opens the relay a few seconds after the session is created, so a client connecting before that gets
  # 425 Too Early and connects again, rather than a 404 it could not tell apart from a closed session.
  def connect(conn, _params) do
    current_user = Authentication.current_user(conn)

    with {:ok, token} <- RunnerInteractiveVNCController.vnc_token(conn),
         %User{} <- current_user,
         {:ok, session} <- InteractiveSessions.validate_token(token, current_user),
         {:ok, account} <- Accounts.get_account_by_id(session.account_id),
         :ok <- Authorization.authorize(:runners_interactive_access, current_user, account),
         {:ok, session} <- sync_relay(session) do
      case {RunnerInteractiveVNCController.validate_vnc_session(session), session} do
        {:ok, _session} ->
          conn
          |> WebSockAdapter.upgrade(RunnerVNCWebSock, %{session: %{session | token: token}},
            timeout: to_timeout(minute: 65)
          )
          |> halt()

        {{:error, :not_ready}, %{kind: :vnc, state: :requested, closed_at: nil}} ->
          conn |> send_resp(:too_early, "") |> halt()

        _ ->
          not_found(conn)
      end
    else
      _ -> not_found(conn)
    end
  end

  defp sync_relay(%{kind: :vnc, state: :requested} = session), do: InteractiveSessions.sync_vnc_relay_state(session)
  defp sync_relay(session), do: {:ok, session}

  defp not_found(conn) do
    conn |> send_resp(:not_found, "") |> halt()
  end
end
