defmodule Atlas.TuistServer do
  @moduledoc """
  Client for the Tuist server's internal Atlas API.

  Atlas runs in its own Kubernetes cluster and authenticates to the Tuist server
  with a projected ServiceAccount token (audience `tuist-server`), which the
  Tuist server verifies offline via pinned JWKS (`InternalAtlasAuthPlug`). This
  module wraps the read-only database endpoints under `/api/internal/atlas/db`
  — the Tuist side runs every query through its `/ops/db` read-only engine
  (SELECT/WITH/EXPLAIN/SHOW grammar gate + `BEGIN READ ONLY` + statement
  timeout), so this client never touches the database directly.

  Feature flag inspection and mutation use `/api/internal/atlas/flags`, a
  separate allowlisted, revision-checked and audited Tuist domain API. Writes
  never retry automatically; callers must retain the same change ID when
  reconciling an ambiguous transport outcome. Account lookup, runner
  concurrency limits and plan changes under `/api/internal/atlas/accounts`
  follow the same revision, change ID and no-retry rules.

  Each call reads the token fresh from disk because the kubelet rotates the
  projected token file in place.
  """

  require Logger

  @default_receive_timeout 30_000

  @doc """
  Whether the internal Tuist server API is reachable from this environment
  (base URL configured and a token available). False in dev/test, where the
  projected token file is absent.
  """
  def configured?(opts \\ []) do
    client = client(opts)
    present?(client.base_url) and token_available?(client)
  end

  @doc """
  The projected ServiceAccount token Atlas authenticates to the Tuist server
  with, read fresh from disk.
  """
  def workload_identity_token(opts \\ []) do
    opts |> client() |> fetch_token()
  end

  @doc false
  def runner_execution_join do
    """
    LEFT JOIN LATERAL (
      SELECT s.job_started_at, s.job_ended_at
      FROM runner_sessions s
      WHERE s.runner_name = j.runner_name AND s.account_id = j.account_id
        AND s.executed_workflow_job_id = j.workflow_job_id
        AND s.job_ended_at >= s.job_started_at
      ORDER BY s.job_ended_at, s.id
      LIMIT 1
    ) execution ON true
    """
  end

  @doc """
  Run a read-only SQL query. `:limit` caps returned rows (Tuist clamps it).
  Returns `{:ok, %{"columns" => ..., "rows" => ..., "num_rows" => ..., "truncated" => ...}}`
  where `rows` are objects keyed by column name.
  """
  def query(sql, opts \\ []) when is_binary(sql) do
    body =
      case Keyword.get(opts, :limit) do
        limit when is_integer(limit) and limit > 0 -> %{"query" => sql, "limit" => limit}
        _ -> %{"query" => sql}
      end

    request(:post, "/api/internal/atlas/db/query", [json: body], opts)
  end

  @doc "List app-owned tables with size + estimated-row stats."
  def list_tables(opts \\ []) do
    request(:get, "/api/internal/atlas/db/tables", [], opts)
  end

  @doc "Describe a single table's columns. `schema` defaults to `\"public\"`."
  def describe_table(table, schema \\ "public", opts \\ []) when is_binary(table) do
    path = "/api/internal/atlas/db/tables/#{encode_segment(schema)}/#{encode_segment(table)}"
    request(:get, path, [], opts)
  end

  @doc """
  Run a bounded read-only ClickHouse query. Only `SELECT`/`WITH` statements are
  allowed; the Tuist side clamps `:limit` and enforces scan/admin/memory/time limits.

  `:params` is a map of named ClickHouse parameters (e.g.
  `%{"project_ids" => [1, 2]}` for a `{project_ids:Array(Int64)}` placeholder).

  Returns `{:ok, %{"columns" => ..., "rows" => ..., "num_rows" => ..., "truncated" => ...}}`
  where `rows` are objects keyed by column name.
  """
  def clickhouse_query(sql, opts \\ []) when is_binary(sql) do
    body =
      %{"query" => sql}
      |> maybe_put("limit", clickhouse_limit(opts))
      |> maybe_put("params", clickhouse_params(opts))

    request(:post, "/api/internal/atlas/clickhouse/query", [json: body], opts)
  end

  @doc "List tables in the Tuist ClickHouse application database with size + row stats."
  def clickhouse_list_tables(opts \\ []) do
    request(:get, "/api/internal/atlas/clickhouse/tables", [], opts)
  end

  @doc "Describe a single ClickHouse table's columns within `database`."
  def clickhouse_describe_table(table, database, opts \\ []) when is_binary(table) and is_binary(database) do
    path = "/api/internal/atlas/clickhouse/tables/#{encode_segment(database)}/#{encode_segment(table)}"
    request(:get, path, [], opts)
  end

  @doc "List persisted feature flag rules, not environment-wrapper evaluations."
  def list_feature_flags(opts \\ []) do
    request(:get, "/api/internal/atlas/flags", [], opts)
  end

  @doc "Inspect a feature flag's persisted rules and revision."
  def get_feature_flag(name, opts \\ []) when is_binary(name) do
    request(:get, "/api/internal/atlas/flags/#{encode_segment(name)}", [], opts)
  end

  @doc "Evaluate applicable flags for exactly one Tuist account or project using persisted rules and server defaults."
  def evaluate_feature_flags(params, opts \\ []) when is_map(params) do
    request(:get, "/api/internal/atlas/flags/evaluate", [params: params], opts)
  end

  @doc "Update a flag with an expected revision, idempotent change ID and trusted actor metadata."
  def update_feature_flag(name, attrs, opts \\ []) when is_binary(name) and is_map(attrs) do
    request(:put, "/api/internal/atlas/flags/#{encode_segment(name)}", [json: attrs, retry: false], opts)
  end

  @doc "Resolve an organization or user handle to its Tuist account."
  def lookup_account(handle, opts \\ []) when is_binary(handle) do
    request(:get, "/api/internal/atlas/accounts/lookup", [params: %{"handle" => handle}], opts)
  end

  @doc "Read an account's runner concurrency limits, current usage, defaults and revision."
  def get_runner_concurrency_limits(account_id, opts \\ []) when is_integer(account_id) do
    request(:get, "/api/internal/atlas/accounts/#{account_id}/runner-concurrency-limits", [], opts)
  end

  @doc "Set one platform's runner concurrency limits with an expected revision, idempotent change ID and trusted actor metadata."
  def update_runner_concurrency_limits(account_id, attrs, opts \\ []) when is_integer(account_id) and is_map(attrs) do
    path = "/api/internal/atlas/accounts/#{account_id}/runner-concurrency-limits"
    request(:put, path, [json: attrs, retry: false], opts)
  end

  @doc "Read an account's effective plan, live and recent subscriptions and plan revision."
  def get_account_plan(account_id, opts \\ []) when is_integer(account_id) do
    request(:get, "/api/internal/atlas/accounts/#{account_id}/plan", [], opts)
  end

  @doc "Change an account's plan in Stripe with an expected revision, idempotent change ID and trusted actor metadata."
  def update_account_plan(account_id, attrs, opts \\ []) when is_integer(account_id) and is_map(attrs) do
    request(:put, "/api/internal/atlas/accounts/#{account_id}/plan", [json: attrs, retry: false], opts)
  end

  @doc "Read an account's runner trial, prepaid grants, activation and billing revision."
  def get_runner_billing(account_id, opts \\ []) when is_integer(account_id) do
    request(:get, "/api/internal/atlas/accounts/#{account_id}/runner-billing", [], opts)
  end

  @doc "Read a Kura fleet rollout (the active one, else the latest, when `id` is nil) with its waves, unconverged servers and recent events."
  def get_kura_rollout(id, opts \\ []) when is_nil(id) or is_binary(id) do
    params = if id, do: [params: [id: id]], else: []
    request(:get, "/api/internal/atlas/kura/rollout", params, opts)
  end

  @doc "Read a runner image rollout (the platform's active one, else its latest, when `id` is nil) with its lines, waves and recent events."
  def get_runner_image_rollout(id, platform, opts \\ [])
      when (is_nil(id) or is_binary(id)) and platform in ["macos", "linux"] do
    params = if id, do: [id: id, platform: platform], else: [platform: platform]
    request(:get, "/api/internal/atlas/runners/image-rollout", [params: params], opts)
  end

  @doc "Resume a paused Kura fleet rollout, provided it is still the pause the caller read (`expected_paused_at`)."
  def resume_kura_rollout(id, attrs, opts \\ []) when is_binary(id) and is_map(attrs) do
    request(:post, "/api/internal/atlas/kura/rollout/#{encode_segment(id)}/resume", [json: attrs, retry: false], opts)
  end

  @doc "Roll a runner image line back to an image it ran before and hold it there; a held line is refused (409)."
  def rollback_runner_image_line(line, attrs, opts \\ []) when is_binary(line) and is_map(attrs) do
    path = "/api/internal/atlas/runners/image-lines/#{encode_segment(line)}/rollback"
    request(:post, path, [json: attrs, retry: false], opts)
  end

  @doc "Lift a runner image line's hold, so the next release moves it; a line that is not held is refused (409)."
  def lift_runner_image_line_hold(line, attrs, opts \\ []) when is_binary(line) and is_map(attrs) do
    request(
      :post,
      "/api/internal/atlas/runners/image-lines/#{encode_segment(line)}/lift",
      [json: attrs, retry: false],
      opts
    )
  end

  @doc "Activate a paid runner credit grant once; reconcile partial effects with the same change ID and payload."
  def activate_runner_prepaid_pool(account_id, attrs, opts \\ []) when is_integer(account_id) and is_map(attrs) do
    request(:put, "/api/internal/atlas/accounts/#{account_id}/runner-billing", [json: attrs, retry: false], opts)
  end

  @doc "Top up an account's live prepaid runner pool once; reconcile partial effects with the same change ID and payload."
  def top_up_runner_prepaid_pool(account_id, attrs, opts \\ []) when is_integer(account_id) and is_map(attrs) do
    request(
      :put,
      "/api/internal/atlas/accounts/#{account_id}/runner-billing/top-ups",
      [json: attrs, retry: false],
      opts
    )
  end

  @doc "Start or cancel an account's runner trial with the runner billing revision, idempotent change ID and trusted actor metadata."
  def update_runner_trial(account_id, attrs, opts \\ []) when is_integer(account_id) and is_map(attrs) do
    request(:put, "/api/internal/atlas/accounts/#{account_id}/runner-trial", [json: attrs, retry: false], opts)
  end

  defp clickhouse_limit(opts) do
    case Keyword.get(opts, :limit) do
      limit when is_integer(limit) and limit > 0 -> limit
      _ -> nil
    end
  end

  defp clickhouse_params(opts) do
    case Keyword.get(opts, :params) do
      params when is_map(params) and map_size(params) > 0 -> params
      _ -> nil
    end
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  # Percent-encode a single path segment. Plain `URI.encode/1` leaves `/` and `.`
  # intact, so a schema/table value like `public/../admin` could redirect the
  # request to a different internal endpoint while still carrying the SA token.
  # Encoding everything outside the RFC 3986 unreserved set keeps the value a
  # single, inert path segment.
  defp encode_segment(value), do: URI.encode(value, &URI.char_unreserved?/1)

  defp request(method, path, req_opts, client_opts) do
    client = client(client_opts)

    with {:ok, token} <- fetch_token(client) do
      req =
        Req.new(
          [
            method: method,
            url: client.base_url <> path,
            auth: {:bearer, token},
            receive_timeout: client.receive_timeout,
            headers: [{"accept", "application/json"}]
          ] ++ req_opts
        )

      case client.request.(req) do
        {:ok, %Req.Response{status: status, body: body}} when status in 200..299 ->
          {:ok, body}

        {:ok, %Req.Response{status: status, body: %{"error" => error}}} when is_binary(error) ->
          Logger.warning("Tuist internal API #{method} #{path} failed: status=#{status}")
          {:error, to_string(error)}

        {:ok, %Req.Response{status: status}} ->
          Logger.warning("Tuist internal API #{method} #{path} failed: status=#{status}")
          {:error, "Tuist server returned status #{status}."}

        {:error, _reason} ->
          Logger.warning("Tuist internal API #{method} #{path} transport error")
          {:error, "Could not reach the Tuist server."}
      end
    end
  end

  defp fetch_token(client) do
    cond do
      present?(client.token) ->
        {:ok, client.token}

      present?(client.token_path) ->
        read_token_file(client.token_path)

      true ->
        {:error, "The Tuist server internal API is not configured for this environment."}
    end
  end

  defp read_token_file(path) do
    case File.read(path) do
      {:ok, contents} ->
        case String.trim(contents) do
          "" -> {:error, "Tuist server token file is empty."}
          token -> {:ok, token}
        end

      {:error, reason} ->
        {:error, "Could not read Tuist server token: #{:file.format_error(reason)}"}
    end
  end

  defp token_available?(client) do
    present?(client.token) or (present?(client.token_path) and File.exists?(client.token_path))
  end

  defp client(opts) do
    config = config()

    %{
      base_url: base_url(configured_option(opts, config, :base_url)),
      token: configured_option(opts, config, :token),
      token_path: configured_option(opts, config, :token_path),
      receive_timeout: receive_timeout(configured_option(opts, config, :receive_timeout)),
      request: Keyword.get(opts, :request, &Req.request/1)
    }
  end

  defp configured_option(opts, config, key) do
    if Keyword.has_key?(opts, key), do: Keyword.get(opts, key), else: Keyword.get(config, key)
  end

  defp base_url(value) when is_binary(value) and value != "", do: String.trim_trailing(value, "/")
  defp base_url(_value), do: nil

  defp receive_timeout(timeout) when is_integer(timeout) and timeout > 0, do: timeout
  defp receive_timeout(_timeout), do: @default_receive_timeout

  defp present?(value), do: is_binary(value) and value != ""

  defp config, do: Application.get_env(:atlas, :tuist_server, [])
end
