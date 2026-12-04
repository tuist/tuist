defmodule TuistOpsWeb.Plugs.AtlasIdentityPlug do
  @moduledoc """
  Requires Atlas' projected ServiceAccount token (`TuistOps.AtlasIdentity`)
  on `/api/v1/atlas/*`, which is publicly routed: Atlas runs in another
  cluster, so its token is the only authentication.
  """
  import Plug.Conn
  import Phoenix.Controller, only: [json: 2]

  alias TuistOps.AtlasIdentity

  def init(opts), do: opts

  def call(conn, _opts) do
    token =
      case get_req_header(conn, "authorization") do
        ["Bearer " <> token | _] -> token
        _ -> nil
      end

    case AtlasIdentity.verify(token) do
      :ok ->
        conn

      {:error, _reason} ->
        conn
        |> put_status(:unauthorized)
        |> json(%{error: "not authenticated as Atlas"})
        |> halt()
    end
  end
end
