defmodule Tuist.Sandboxes.Gemini.Client do
  @moduledoc """
  Thin client for the Gemini Managed Agents self-hosted environment lease
  endpoint (`POST /v1beta/environments:leaseInteractions`). Authenticates
  with the environment key of the `self_hosted` environment being served.
  """

  alias Tuist.Environment

  require Logger

  @api_version "v1beta"
  @default_poll_backoff_ms 5_000
  @request_timeout_ms 15_000
  @secret_pattern ~r/("(?:lease_token|environment_key|api_key|gemini_api_key)"\s*(?::|=>)\s*)"(?:\\.|[^"\\\r\n])*"?/

  @doc """
  Creates a new Gemini Managed Agents `self_hosted` environment using a
  one-time `GEMINI_API_KEY` (never persisted by Tuist). Returns
  `{:ok, %{environment_id: id, environment_key: key}}` or `{:error, reason}`.
  """
  def create_environment(api_key) when is_binary(api_key) and api_key != "" do
    [base_url: Environment.gemini_api_url(), headers: [{"x-goog-api-key", api_key}], retry: false]
    |> Req.new()
    |> Req.post(
      url: "/#{@api_version}/environments",
      json: %{"mode" => "self_hosted"},
      receive_timeout: @request_timeout_ms
    )
    |> case do
      {:ok, %Req.Response{status: status, body: body}} when status in 200..299 ->
        parse_created_environment(body)

      {:ok, %Req.Response{} = response} ->
        error(response, nil, api_key)

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp parse_created_environment(%{"id" => id, "environment_key" => key})
       when is_binary(id) and id != "" and is_binary(key) and key != "" do
    {:ok, %{environment_id: strip_environment_prefix(id), environment_key: key}}
  end

  defp parse_created_environment(_body), do: {:error, :malformed_response}

  @doc """
  Claims queued interactions and optionally renews `active_leases` for the
  environment. Returns `{:ok, %{leases: [...], poll_backoff_ms: ms}}` or an
  error tuple.
  """
  def lease_interactions(environment_id, environment_key, worker_id, opts \\ []) do
    max_new = Keyword.get(opts, :max_new_interactions, 1)
    active_leases = Keyword.get(opts, :active_leases, [])

    body =
      maybe_put_active_leases(
        %{"worker_id" => worker_id, "environment_id" => environment_id, "max_new_interactions" => max_new},
        active_leases
      )

    environment_key
    |> request(environment_id)
    |> Req.post(
      url: "/#{@api_version}/environments:leaseInteractions",
      json: body,
      receive_timeout: @request_timeout_ms
    )
    |> case do
      {:ok, %Req.Response{status: status, body: resp_body}} when status in 200..299 ->
        {:ok, parse_lease_response(resp_body, environment_id)}

      {:ok, %Req.Response{} = response} ->
        error(response, environment_id)

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Renews a single leased interaction while its sandbox is booting or resuming.
  Sends `max_new_interactions: 0` so no additional interactions are claimed.
  Returns `{:ok, :renewed}`, `{:ok, :cancelled}` (when Gemini dropped or
  cancelled the lease), or `{:error, reason}` on transient transport errors.
  """
  def heartbeat(environment_id, environment_key, worker_id, interaction_id, lease_token) do
    opts = [
      max_new_interactions: 0,
      active_leases: [%{"interaction_id" => interaction_id, "lease_token" => lease_token}]
    ]

    case lease_interactions(environment_id, environment_key, worker_id, opts) do
      {:ok, %{leases: leases}} ->
        if Enum.any?(leases, &(&1["interaction_id"] == interaction_id)) do
          {:ok, :renewed}
        else
          {:ok, :cancelled}
        end

      {:error, :not_found} ->
        {:ok, :cancelled}

      {:error, {:http, status, _detail}} when status in [409, 412] ->
        {:ok, :cancelled}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp maybe_put_active_leases(body, []), do: body
  defp maybe_put_active_leases(body, active_leases), do: Map.put(body, "active_leases", active_leases)

  defp parse_lease_response(body, default_environment_id) when is_map(body) do
    leases =
      body
      |> Map.get("leases", [])
      |> List.wrap()
      |> Enum.filter(&(is_map(&1) and is_binary(&1["interaction_id"]) and &1["interaction_id"] != ""))
      |> Enum.map(fn lease ->
        case lease["environment_id"] do
          id when is_binary(id) and id != "" ->
            Map.put(lease, "environment_id", strip_environment_prefix(id))

          _ when is_binary(default_environment_id) and default_environment_id != "" ->
            Map.put(lease, "environment_id", strip_environment_prefix(default_environment_id))

          _ ->
            lease
        end
      end)

    %{
      leases: leases,
      poll_backoff_ms: parse_duration_ms(body["poll_backoff"], @default_poll_backoff_ms)
    }
  end

  defp parse_lease_response(_body, _default_environment_id) do
    %{leases: [], poll_backoff_ms: @default_poll_backoff_ms}
  end

  @doc false
  def parse_duration_ms(value, fallback \\ @default_poll_backoff_ms)

  def parse_duration_ms(value, fallback) when is_binary(value) do
    trimmed = String.trim(value)

    case Regex.run(~r/\A(\d+(?:\.\d+)?)(ms|s|m)\z/, trimmed) do
      [_, num_str, unit] ->
        {num, _} = Float.parse(num_str)

        ms =
          case unit do
            "ms" -> round(num)
            "s" -> round(num * 1000)
            "m" -> round(num * 60_000)
          end

        if ms > 0, do: ms, else: fallback

      _ ->
        fallback
    end
  end

  def parse_duration_ms(%{"seconds" => seconds} = obj, fallback) when is_number(seconds) do
    nanos = if is_number(obj["nanos"]), do: obj["nanos"], else: 0
    ms = round(seconds * 1000 + nanos / 1_000_000)
    if ms > 0, do: ms, else: fallback
  end

  def parse_duration_ms(value, _fallback) when is_number(value) and value > 0 do
    round(value * 1000)
  end

  def parse_duration_ms(_value, fallback), do: fallback

  defp error(response, environment_id, secret \\ nil)

  defp error(%Req.Response{status: 429} = response, environment_id, _secret) do
    Logger.warning("sandboxes: gemini lease endpoint rate limited",
      environment_id: environment_id,
      retry_after: retry_after(response)
    )

    {:error, :rate_limited}
  end

  defp error(%Req.Response{status: status}, _environment_id, _secret) when status in [401, 403],
    do: {:error, :unauthorized}

  defp error(%Req.Response{status: 404}, _environment_id, _secret), do: {:error, :not_found}

  defp error(%Req.Response{status: status, body: body}, _environment_id, secret) do
    {:error, {:http, status, body |> error_detail() |> redact(secret)}}
  end

  defp error_detail(%{"error" => %{"message" => message}}) when is_binary(message), do: message
  defp error_detail(body) when is_binary(body), do: String.slice(body, 0, 500)
  defp error_detail(body), do: inspect(body)

  defp redact(detail, secret) when is_binary(detail) do
    detail = Regex.replace(@secret_pattern, detail, ~S(\1"[REDACTED]"))

    if is_binary(secret) and secret != "" do
      String.replace(detail, secret, "[REDACTED]")
    else
      detail
    end
  end

  defp strip_environment_prefix(id) when is_binary(id), do: String.replace_prefix(id, "environments/", "")

  defp retry_after(%Req.Response{} = response) do
    case Req.Response.get_header(response, "retry-after") do
      [value | _] -> value
      [] -> nil
    end
  end

  defp request(environment_key, environment_id) do
    headers =
      [{"x-goog-environment-key", environment_key}] ++
        if(is_binary(environment_id) and environment_id != "",
          do: [{"x-goog-environment-id", environment_id}],
          else: []
        )

    Req.new(base_url: Environment.gemini_api_url(), headers: headers, retry: false)
  end
end
