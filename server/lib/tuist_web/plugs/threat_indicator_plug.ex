defmodule TuistWeb.Plugs.ThreatIndicatorPlug do
  @moduledoc """
  Logs requests matching the configured `Tuist.ThreatIndicators` rules.
  It runs before static handling in the endpoint, so assets, 404s and routes
  without the observability pipeline are covered too. It only logs; edge
  challenges are configured separately.
  """

  alias Tuist.ThreatIndicators

  def init(opts), do: opts

  def call(conn, _opts) do
    user_agent = conn |> Plug.Conn.get_req_header("user-agent") |> List.first()
    address = conn |> TuistWeb.RemoteIp.get() |> ThreatIndicators.client_address()

    case ThreatIndicators.request_indicators(user_agent, conn.request_path, address) do
      [] ->
        conn

      indicators ->
        ThreatIndicators.observed(indicators,
          client_address: address,
          method: conn.method,
          request_path: conn.request_path
        )

        conn
    end
  end
end
