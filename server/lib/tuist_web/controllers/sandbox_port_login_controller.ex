defmodule TuistWeb.SandboxPortLoginController do
  use TuistWeb, :controller

  alias Tuist.Sandboxes.Ports
  alias TuistWeb.Authentication
  alias TuistWeb.RateLimit

  plug :rate_limit

  defp rate_limit(conn, _opts) do
    user = Authentication.current_user(conn)

    case RateLimit.hit("sandbox_ports:login:#{user.id}", limit: 30, window: to_timeout(minute: 1)) do
      {:allow, _} -> conn
      {:deny, _} -> conn |> send_resp(:too_many_requests, "Too many sandbox sign-ins. Try again in a minute.") |> halt()
    end
  end

  def authorize(conn, %{"id" => id, "challenge" => challenge}) do
    with {:ok, port} <- Ports.get(id),
         :ok <- Ports.authorize(Authentication.current_user(conn), port.sandbox) do
      # Apply the same SSO/MFA step-up as the account dashboard, then bind the
      # grant to that browser session, not merely to its user's ID.
      conn =
        Authentication.require_sso_authentication(
          %{conn | params: Map.put(conn.params, "account_handle", port.sandbox.account.name)},
          []
        )

      if conn.halted do
        conn
      else
        case Ports.issue_code(port, conn.assigns.current_user_session, challenge) do
          {:ok, code} ->
            conn
            |> put_resp_header("cache-control", "no-store")
            |> put_resp_header("referrer-policy", "no-referrer")
            |> redirect(external: Ports.url(port) <> "_tuist/auth?code=" <> URI.encode_www_form(code))

          _ ->
            send_resp(conn, :forbidden, "Sandbox access denied.")
        end
      end
    else
      _ -> send_resp(conn, :not_found, "Sandbox port not found.")
    end
  end

  def authorize(conn, _params), do: send_resp(conn, :bad_request, "Missing browser challenge.")
end
