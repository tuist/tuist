defmodule TuistEx.Analytics.HTTP do
  @moduledoc false

  alias TuistEx.Analytics.Actor
  alias TuistEx.Analytics.Config
  alias TuistEx.Analytics.DependencyInventory
  alias TuistEx.Analytics.Report
  alias TuistEx.Auth
  alias TuistEx.HTTP

  @version Mix.Project.config()[:version]

  # Sends a fully-shaped test-run payload to
  # `POST /api/projects/:account/:project/tests`.
  #
  # Returns `:ok` on 2xx and `{:error, reason}` otherwise. Callers should not
  # let a submission failure change the exit code of `mix test`; analytics
  # ingest never determines a build's outcome.
  def submit_test_run(payload, options \\ []), do: post_analytics(payload, "/tests", options)

  # Sends a compile-run payload to
  # `POST /api/projects/:account/:project/mix/builds`. Older schema/context
  # validators reject up_to_date observations; retry once without those only.
  def submit_mix_build(payload, options \\ []) do
    case post_analytics(payload, "/mix/builds", options) do
      {:error, {:http, 400, %{"message" => message}}} = error when is_binary(message) ->
        legacy = without_current_hits(payload)

        if legacy != payload and
             (message == "The dependency cache data is invalid." or
                "Invalid value for enum" in String.split(message, "\n")) do
          Report.debug(
            "tuist analytics: retrying compile report without up-to-date cache observations"
          )

          post_analytics(legacy, "/mix/builds", options)
        else
          error
        end

      result ->
        result
    end
  end

  defp without_current_hits(payload) when is_map(payload) do
    Enum.reduce([:dependency_cache, "dependency_cache"], payload, fn key, payload ->
      case Map.get(payload, key) do
        events when is_list(events) ->
          Map.put(payload, key, Enum.reject(events, &current_hit?/1))

        _ ->
          payload
      end
    end)
  end

  defp without_current_hits(payload), do: payload

  defp current_hit?(event) when is_map(event) do
    Map.get(event, :reason, Map.get(event, "reason")) == "up_to_date" and
      Map.get(event, :outcome, Map.get(event, "outcome")) == "local_hit"
  end

  defp current_hit?(_event), do: false

  @doc """
  Calls a project endpoint, `/api/projects/:account/:project` followed by
  `suffix`, and returns `{:ok, decoded_body}` on 2xx. A `:timeout` option
  (milliseconds) replaces the request's default.
  """
  def project_request(method, suffix, body, options) do
    report? = method == :post and suffix in ["/tests", "/mix/builds"]

    with {:ok, config} <- Config.resolve(options),
         {:ok, token} <- if(report?, do: Auth.reporting_token(options), else: Auth.token(options)) do
      body = if report? and is_nil(token), do: report_body(body, suffix), else: body

      project_url =
        config.url <>
          "/api/projects/" <>
          config.project_handle.account <> "/" <> config.project_handle.project

      url = project_url <> suffix

      report_headers =
        if report?,
          do: [{"x-tuist-ex-version", @version} | Actor.headers(options)],
          else: []

      headers =
        if(token, do: [{"authorization", "Bearer " <> token}], else: []) ++
          report_headers ++ runner_headers(suffix, options)

      response =
        case Keyword.take(options, [:timeout, :deflate]) do
          [] -> HTTP.request(method, url, body, headers)
          timeouts -> HTTP.request(method, url, body, headers, timeouts)
        end

      case response do
        {:ok, status, decoded} when status in 200..299 ->
          if method == :post and suffix == "/mix/builds" and is_binary(token) and token != "" do
            DependencyInventory.publish(project_url, token, body)
          end

          {:ok, decoded}

        {:ok, status, decoded} ->
          {:error, {:http, status, decoded}}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  defp runner_headers(suffix, options) do
    environment = Keyword.get(options, :environment, &System.get_env/1)
    grant = environment.("TUIST_CACHE_SIGNING_GRANT")

    if (suffix == "/tests/shards" or String.starts_with?(suffix, "/tests/shards/")) and
         is_binary(grant) and
         byte_size(grant) in 1..8192 and Regex.match?(~r/\A[A-Za-z0-9_.-]+\z/, grant) do
      [{"x-tuist-runner-grant", grant}]
    else
      []
    end
  end

  defp report_body(body, suffix) when is_map(body) do
    keys = ~w(generation_id build_run_id gradle_build_id shard_plan_id shard_index coverage
              xcode_coverage xcode_coverage_storage_key git_history stress_new_tests
              git_remote_url_origin coverage_evidence enumerated_tests changed_files base_branch
              merge_base_sha is_pull_request pull_request_number git_object_format history_source
              history_fallback_reason git_dirty only_test_identifiers skip_test_identifiers
              test_impact_run_id coverage_enabled)a
    # Earlier network-publishing servers reject test runtime metadata they do not store.
    # Keep unsigned tests on their common contract, without changing build or signed metadata.
    keys =
      if suffix == "/tests",
        do: keys ++ ~w(contract_version elixir_version otp_version mix_env custom_metadata)a,
        else: keys

    Map.drop(body, keys ++ Enum.map(keys, &Atom.to_string/1))
  end

  defp report_body(body, _suffix), do: body

  # A busy server holds a large report for up to 10 seconds before it answers
  # 503 with `Retry-After: 5`. `:httpc` honors that header by itself inside the
  # request's timeout: once since OTP 28.4, and every time before, so there this
  # loop may never see the 503. The default 15 seconds end before the second
  # answer. Callers cut a submission off after a minute, whichever attempt runs.
  @report_timeout 30_000
  @report_retry_delays [2_000, 5_000]

  defp post_analytics(payload, suffix, options) do
    options = Keyword.put_new(options, :timeout, @report_timeout)
    request = fn -> project_request(:post, suffix, payload, options) end

    with {:ok, _body} <- retry_unavailable(request, @report_retry_delays, options), do: :ok
  end

  @doc """
  Runs `request` again after each of `delays` (milliseconds) while the server
  answers 503, which asks for the same request again. Other failures are
  returned as they are: after a timeout or a 500 the server may have stored the
  request, and sending it again could store it twice.
  """
  def retry_unavailable(request, delays, options) do
    case {request.(), delays} do
      {{:error, {:http, 503, _body}}, [delay | delays]} ->
        Keyword.get(options, :sleep, &Process.sleep/1).(delay)
        retry_unavailable(request, delays, options)

      {result, _delays} ->
        result
    end
  end
end
