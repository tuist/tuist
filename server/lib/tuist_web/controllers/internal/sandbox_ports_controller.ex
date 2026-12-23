defmodule TuistWeb.Internal.SandboxPortsController do
  use TuistWeb, :controller

  alias Tuist.Environment
  alias Tuist.Kubernetes.Client
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Ports
  alias TuistWeb.RateLimit

  plug :rate_limit
  plug :authenticate_gateway

  def create(conn, %{"id" => id, "operation" => "redeem"} = params) do
    case Ports.redeem(id, params["code"], params["nonce"]) do
      {:ok, token} -> json(conn, %{token: token})
      _ -> send_resp(conn, :unauthorized, "")
    end
  end

  def create(conn, %{"id" => id, "operation" => op} = params) when op in ["connect", "validate"] do
    with {:ok, port} <- admit(id, params),
         :ok <- allow_origin(port, params),
         # A link never resumes a paused/expired sandbox or spends compute
         # merely because someone visits it, unless the persistent
         # sandbox's exposure opted in with `wake`. Resume explicitly
         # through the API otherwise.
         wake? = port.wake and port.sandbox.persistent,
         :ok <- if(wake?, do: :ok, else: available(port.sandbox)) do
      if op == "connect" do
        # A wake restores an archived sandbox, which takes 15 to 45 s; the
        # gateway waits for it (`connectTimeout` in infra/sandbox-ports).
        case Sandboxes.open_port(port.sandbox, port.port, resume: wake?) do
          {:ok, relay} -> json(conn, relay |> Map.take([:relay_host, :relay_port, :ticket]) |> confirm_origin(port))
          _ -> send_resp(conn, :service_unavailable, "")
        end
      else
        json(conn, confirm_origin(%{}, port))
      end
    else
      {:unavailable, body} -> conn |> put_status(:conflict) |> json(body)
      _ -> send_resp(conn, :unauthorized, "")
    end
  end

  def create(conn, _params), do: send_resp(conn, :bad_request, "")

  # A browser grant (`token`), the exposure's access token (`access_token`),
  # or neither for a public exposure.
  defp admit(id, %{"token" => token}) when is_binary(token), do: Ports.validate(id, token)
  defp admit(id, params), do: Ports.validate_access(id, params["access_token"])

  # The gateway marks a request from another origin, which it sends without
  # credentials. Only a public exposure that opted in with `cross_origin`
  # takes it, checked before a connect can wake the sandbox.
  defp allow_origin(port, %{"cross_origin" => "true"}),
    do: if(port.cross_origin and port.visibility == "public", do: :ok, else: :cross_origin_refused)

  defp allow_origin(_port, _params), do: :ok

  # The gateway serves another origin only on this confirmation, so a server
  # that predates `cross_origin` never lets one through. It comes with every
  # admission to an opted-in exposure, because desktop apps such as T3 Code
  # strip `Origin` from their requests while their window still enforces CORS.
  defp confirm_origin(body, port) do
    if port.cross_origin and port.visibility == "public",
      do: Map.put(body, :cross_origin, true),
      else: body
  end

  # Only a viewer the token admits gets the reason, so the gateway can tell
  # them why the application is gone and how to bring it back.
  defp available(sandbox) do
    cond do
      expired?(sandbox) -> unavailable(sandbox, "expired")
      sandbox.state != :running -> unavailable(sandbox, to_string(sandbox.state))
      true -> :ok
    end
  end

  defp unavailable(sandbox, reason),
    do: {:unavailable, %{reason: reason, sandbox_id: sandbox.id, expires_at: sandbox.expires_at}}

  defp expired?(%{expires_at: nil}), do: false
  defp expired?(%{expires_at: expires}), do: DateTime.compare(expires, Tuist.Time.utc_now()) != :gt

  defp rate_limit(conn, _opts) do
    peer = conn.remote_ip |> :inet.ntoa() |> to_string()

    case RateLimit.hit("sandbox_ports:ip:#{peer}", limit: 6000, window: to_timeout(minute: 1)) do
      {:allow, _} -> conn
      {:deny, _} -> conn |> send_resp(:too_many_requests, "") |> halt()
    end
  end

  defp authenticate_gateway(conn, _opts) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    with expected when is_binary(expected) and expected != "" <- Environment.sandbox_ports_service_account_username(),
         ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         {:ok, %{username: ^expected}} <- Client.create_bound_token_review(token, "tuist-sandbox-ports", timeout: 5000) do
      conn
    else
      _ -> conn |> send_resp(:unauthorized, "") |> halt()
    end
  end
end
