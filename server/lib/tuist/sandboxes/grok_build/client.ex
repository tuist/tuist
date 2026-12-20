defmodule Tuist.Sandboxes.GrokBuild.Client do
  @moduledoc """
  Grok Build's Cloud Agents API for self-hosted pools
  (https://docs.grok.com/build/agents-window/cloud-agent/api/endpoints#workers-and-pools),
  authenticated with a team service account API key that has the `agent`
  scope.
  """
  alias Tuist.Environment

  @max_pages 20

  @doc "Registers an any-repo team pool, or updates it when it exists."
  def register_pool(key, name, worker_ready_timeout_seconds) do
    with {:ok, _body} <-
           request(key, :post, "/v0/private-workers/pools", %{
             scope: "team",
             poolName: name,
             workerReadyTimeoutSeconds: worker_ready_timeout_seconds
           }),
         do: :ok
  end

  def pools(key) do
    case request(key, :get, "/v0/private-workers/pools?scope=team_pool") do
      {:ok, %{"pools" => pools}} when is_list(pools) -> {:ok, pools}
      {:ok, _body} -> {:error, :unexpected_response}
      error -> error
    end
  end

  @doc """
  The pool's queue: requests no worker claimed yet, and claimed-but-offline
  ones (`claimedWorkerId`) whose worker should come back for a follow-up.
  """
  def pending_requests(key, pool), do: pending_requests(key, pool, nil, [], 0)

  defp pending_requests(_key, _pool, _page_token, pages, @max_pages), do: {:ok, entries(pages)}

  defp pending_requests(key, pool, page_token, pages, page) do
    query = %{pool: pool, limit: 100}
    query = if page_token, do: Map.put(query, :pageToken, page_token), else: query

    case request(key, :get, "/v0/private-workers/pending-requests?" <> URI.encode_query(query)) do
      {:ok, %{"requests" => requests} = body} when is_list(requests) ->
        if body["nextPageToken"],
          do: pending_requests(key, pool, body["nextPageToken"], [requests | pages], page + 1),
          else: {:ok, entries([requests | pages])}

      {:ok, _body} ->
        {:error, :unexpected_response}

      error ->
        error
    end
  end

  defp entries(pages), do: pages |> Enum.reverse() |> Enum.concat() |> Enum.uniq_by(& &1["id"])

  @doc """
  Claims the request for `worker_id` and mints a session token that serves
  only this claim, so the service account key never reaches the sandbox.
  Answers `{:error, :conflict}` when another worker holds it.
  """
  def claim(key, agent_id, worker_id) do
    case request(key, :post, "/v0/private-workers/claim", %{id: agent_id, workerId: worker_id, sessionToken: true}) do
      {:ok, %{"token" => token}} when is_binary(token) -> {:ok, token}
      {:ok, _body} -> {:error, :unexpected_response}
      error -> error
    end
  end

  @doc "A fresh session token for a claim Tuist holds, to wake its paused sandbox."
  def session_token(key, agent_id, worker_id) do
    case request(key, :post, "/v0/private-workers/tokens", %{id: agent_id, workerId: worker_id}) do
      {:ok, %{"token" => token}} when is_binary(token) -> {:ok, token}
      {:ok, _body} -> {:error, :unexpected_response}
      error -> error
    end
  end

  @doc "Frees the claim. One that ended already has nothing to release."
  def release(key, agent_id) do
    case request(key, :post, "/v0/private-workers/claims/#{encode(agent_id)}/release") do
      {:ok, _body} -> :ok
      {:error, :not_found} -> :ok
      error -> error
    end
  end

  @doc """
  Ends the turn waiting on the claim with `message`, shown to the person who
  started the agent, and frees the claim. Grok Build refuses it (400) when no
  turn waits, where the claim is released instead.
  """
  def fail(key, agent_id, message) do
    case request(key, :post, "/v0/private-workers/claims/#{encode(agent_id)}/fail", %{
           message: String.slice(message, 0, 500)
         }) do
      {:ok, _body} -> :ok
      {:error, {:http, 400}} -> release(key, agent_id)
      error -> error
    end
  end

  @doc ~s(The agent's status: `"ACTIVE"`, `"IDLE"` or `"ARCHIVED"`.)
  def agent_status(key, agent_id) do
    case request(key, :get, "/v1/agents/" <> encode(agent_id)) do
      {:ok, %{"status" => status}} when is_binary(status) -> {:ok, status}
      {:ok, _body} -> {:error, :unexpected_response}
      error -> error
    end
  end

  defp request(key, method, path, body \\ nil) do
    options = [
      method: method,
      url: Environment.grok_build_api_url() <> path,
      auth: {:bearer, key},
      receive_timeout: 30_000,
      retry: false
    ]

    options = if body, do: Keyword.put(options, :json, body), else: options

    case Req.request(options) do
      {:ok, %Req.Response{status: status, body: body}} when status in 200..299 -> {:ok, body}
      {:ok, %Req.Response{status: status}} when status in [401, 403] -> {:error, :unauthorized}
      {:ok, %Req.Response{status: 404}} -> {:error, :not_found}
      {:ok, %Req.Response{status: 409}} -> {:error, :conflict}
      {:ok, %Req.Response{status: 429}} -> {:error, :rate_limited}
      {:ok, %Req.Response{status: status}} -> {:error, {:http, status}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp encode(value), do: URI.encode(value, &URI.char_unreserved?/1)
end
