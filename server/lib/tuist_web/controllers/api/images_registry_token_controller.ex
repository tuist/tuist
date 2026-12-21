defmodule TuistWeb.API.ImagesRegistryTokenController do
  @moduledoc """
  Token endpoint (`REGISTRY_AUTH_TOKEN_REALM`) of the private account image
  registry. Runner nodes call it with the fleet pull password, and source
  builds with the push token Tuist gave them (user `token`); see
  `Tuist.Images.Registry`.
  """
  use TuistWeb, :controller

  alias Tuist.Images.Registry

  def show(conn, _params) do
    {user, password} =
      case Plug.BasicAuth.parse_basic_auth(conn) do
        {user, password} -> {user, password}
        :error -> {nil, nil}
      end

    # `scope` may repeat, and each value may hold several space-separated scopes.
    scopes =
      conn.query_string
      |> URI.query_decoder()
      |> Enum.flat_map(fn
        {"scope", value} -> String.split(value, " ", trim: true)
        _ -> []
      end)

    case Registry.exchange(user, password, scopes) do
      {:ok, token, ttl} ->
        json(conn, %{
          token: token,
          access_token: token,
          expires_in: ttl,
          issued_at: DateTime.to_iso8601(DateTime.utc_now(:second))
        })

      :error ->
        conn
        |> put_resp_header("www-authenticate", ~s(Basic realm="tuist"))
        |> put_status(:unauthorized)
        |> json(%{errors: [%{code: "UNAUTHORIZED", message: "authentication required"}]})
    end
  end
end
