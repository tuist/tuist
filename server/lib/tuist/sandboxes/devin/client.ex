defmodule Tuist.Sandboxes.Devin.Client do
  @moduledoc """
  Devin's Outposts fleet API (https://docs.devin.ai/cloud/outposts/reference),
  authenticated with an account's service-user token.
  """
  alias Tuist.Environment

  @max_pages 50

  def outposts(token) do
    case request(token, :get, "") do
      {:ok, %{"items" => items}} when is_list(items) -> {:ok, items}
      {:ok, items} when is_list(items) -> {:ok, items}
      {:ok, _body} -> {:ok, []}
      error -> error
    end
  end

  def create_outpost(token, name, platform, description) do
    request(token, :post, "", %{name: name, platform: platform, description: description})
  end

  @doc """
  Every queue entry matching `query`, following the list's cursor, in the
  order Devin queued them. Delivery is at-least-once: an entry at a page
  boundary can come twice, and only its first copy is kept.
  """
  def devins(token, query), do: devins(token, query, nil, [], 0)

  defp devins(_token, _query, _cursor, pages, @max_pages), do: {:ok, entries(pages)}

  defp devins(token, query, cursor, pages, page) do
    params = if cursor, do: Map.put(query, :cursor, cursor), else: query

    case request(token, :get, "/devins?" <> URI.encode_query(params)) do
      {:ok, %{"items" => items} = body} when is_list(items) ->
        if body["has_next_page"] && body["cursor"],
          do: devins(token, query, body["cursor"], [items | pages], page + 1),
          else: {:ok, entries([items | pages])}

      {:ok, _body} ->
        {:ok, entries(pages)}

      error ->
        error
    end
  end

  defp entries(pages), do: pages |> Enum.reverse() |> Enum.concat() |> Enum.uniq_by(&session_id/1)

  @doc "The session's queue entry, or `{:ok, nil}` once Devin removed it."
  def devin(token, session_id) do
    case request(token, :get, "/devins/" <> encode(session_id)) do
      {:error, :not_found} -> {:ok, nil}
      result -> result
    end
  end

  @doc "Claims the session, or answers `{:error, :conflict}` when another worker claimed it first."
  def claim(token, session_id, acceptor_id) do
    request(token, :post, "/devins/#{encode(session_id)}/claim", %{acceptor_id: acceptor_id})
  end

  def release(token, session_id, acceptor_id) do
    case request(token, :post, "/devins/#{encode(session_id)}/release", %{acceptor_id: acceptor_id}) do
      # A session that ended or was claimed again has nothing of ours to release.
      {:error, reason} when reason in [:not_found, :conflict] -> :ok
      {:ok, _} -> :ok
      error -> error
    end
  end

  @doc "Shows a banner in the session. Devin allows one every 30 seconds."
  def operator_message(token, session_id, message) do
    request(token, :post, "/devins/#{encode(session_id)}/operator-message", %{
      message: String.slice(message, 0, 2000)
    })
  end

  def session_id(%{"metadata" => %{"session_id" => id}}), do: id

  @doc """
  How the session stands according to the session itself, for a session no
  longer in the queue: Devin drops a sleeping session from the queue too, so
  a missing entry does not mean it ended. Answers `"terminated"` for a session
  that exited or no longer exists, else Devin's status (`"suspended"`,
  `"running"`, ...). The queue's session ID is the session's with `devin-` in
  front.
  """
  def session_status(token, session_id) do
    id = String.replace_prefix(session_id, "devin-", "")

    with {:ok, org_id} <- org_id(token),
         {:ok, %{"status" => status}} <-
           request(token, :get, "/v3/organizations/#{encode(org_id)}/sessions/#{encode(id)}", nil, "") do
      {:ok, if(status == "exit", do: "terminated", else: status)}
    else
      {:error, :not_found} -> {:ok, "terminated"}
      {:ok, _body} -> {:error, :unexpected_response}
      error -> error
    end
  end

  @doc "The ID of the Devin organization the token's service user belongs to."
  def org_id(token) do
    case request(token, :get, "/v3/self", nil, "") do
      {:ok, %{"org_id" => "org-" <> _ = org_id}} -> {:ok, org_id}
      {:ok, _body} -> {:error, :unexpected_response}
      error -> error
    end
  end

  defp request(token, method, path, body \\ nil, prefix \\ "/opbeta/outposts") do
    options = [
      method: method,
      url: Environment.devin_api_url() <> prefix <> path,
      auth: {:bearer, token},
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
