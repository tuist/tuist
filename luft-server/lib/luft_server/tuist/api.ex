defmodule LuftServer.Tuist.API do
  @moduledoc """
  Calls to the Tuist REST API on behalf of a signed-in person, with the access
  token Tuist issued to the Luft server for them (RFC 6750). The token does
  only what its scopes grant (`LuftServer.Tuist.OIDC`'s `@scope`).
  """

  alias LuftServer.Config

  @doc "The organizations the person belongs to (`GET /api/organizations`)."
  def list_organizations(access_token) do
    case Req.get(url("/api/organizations"), options(access_token)) do
      {:ok, %Req.Response{status: 200, body: %{"organizations" => organizations}}} ->
        {:ok, Enum.map(organizations, &organization/1)}

      response ->
        error(response)
    end
  end

  @doc "Creates an organization the person administers (`POST /api/organizations`)."
  def create_organization(access_token, name) do
    case Req.post(url("/api/organizations"), options(access_token, json: %{name: name})) do
      {:ok, %Req.Response{status: 200, body: %{} = organization}} ->
        {:ok, organization(organization)}

      {:ok, %Req.Response{status: 400, body: %{"message" => message}}} ->
        {:error, {:invalid, message}}

      response ->
        error(response)
    end
  end

  @doc """
  The person's GitHub connection on Tuist (`GET /api/me/github-connection`):
  `{:ok, %{connected: boolean, login: login | nil}}`. Tuist keeps it, beside
  the identities it checks repository access with; Luft stores none of it.
  """
  def github_connection(access_token) do
    access_token |> request(:get, "/api/me/github-connection") |> connection()
  end

  @doc """
  Starts connecting a GitHub account for the person. `params` carries the
  native app's `code_challenge` (S256), `redirect_uri` and `state`, so only
  the app that started it can finish it. Returns the URL for its browser.
  """
  def start_github_connection(access_token, params) do
    case request(access_token, :post, "/api/me/github-connection/attempts", json: params) do
      {:ok, %Req.Response{status: 200, body: %{"url" => url}}} when is_binary(url) -> {:ok, url}
      {:ok, %Req.Response{status: 400}} -> {:error, :invalid_request}
      {:ok, %Req.Response{status: 403}} -> {:error, :forbidden}
      response -> error(response)
    end
  end

  @doc "Saves the connection the browser's one-time `code` carries, with the app's verifier."
  def finish_github_connection(access_token, code, verifier) do
    access_token
    |> request(:post, "/api/me/github-connection", json: %{code: code, code_verifier: verifier})
    |> connection()
  end

  def disconnect_github_connection(access_token) do
    access_token |> request(:delete, "/api/me/github-connection") |> connection()
  end

  defp connection({:ok, %Req.Response{status: 200, body: %{"connected" => connected} = body}})
       when is_boolean(connected),
       do: {:ok, %{connected: connected, login: body["login"]}}

  defp connection({:ok, %Req.Response{status: 400}}), do: {:error, :invalid_code}
  defp connection({:ok, %Req.Response{status: 403}}), do: {:error, :forbidden}
  defp connection(response), do: error(response)

  defp request(access_token, method, path, options \\ []) do
    Req.request(
      Keyword.merge(options(access_token, options), method: method, url: url(path), retry: false)
    )
  end

  defp organization(organization),
    do: %{id: organization["id"], name: organization["name"], plan: organization["plan"]}

  defp error({:ok, %Req.Response{status: 401}}), do: {:error, :unauthorized}
  defp error(_response), do: {:error, :tuist_unavailable}

  defp url(path), do: Config.tuist_issuer() <> path

  defp options(access_token, options \\ []) do
    [auth: {:bearer, access_token}, receive_timeout: 10_000]
    |> Keyword.merge(Config.req_options())
    |> Keyword.merge(options)
  end
end
