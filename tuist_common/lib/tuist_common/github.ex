defmodule TuistCommon.GitHub do
  @moduledoc """
  GitHub API client for common operations shared between cache and server.

  Every function accepts `:anonymous_fallback`. When `true`, a 403 that is not
  a rate limit is repeated once without the token, for callers that only read
  public repositories. Organizations with an IP allow list refuse tokens from
  outside the list even for their public repositories, but serve anonymous
  requests.
  """

  require Logger

  @api_base "https://api.github.com"
  @per_page 100
  @user_agent "tuist"
  @rate_limit_event [:tuist_common, :github, :rate_limit]

  @doc """
  Telemetry event emitted with the rate-limit budget GitHub reports on API
  responses. Measurements are `:limit`, `:used`, and `:reset` when GitHub
  sends it, with the `:resource` metadata naming the budget the request was
  accounted against.
  """
  @spec rate_limit_event_name() :: [atom()]
  def rate_limit_event_name, do: @rate_limit_event

  @doc """
  Lists all tags for a repository.

  ## Options
    * `:finch` - The Finch instance to use for requests (required)
    * `:with_commit` - Return `{tag, sha}` when GitHub supplies a commit.
  """
  @spec list_tags(String.t(), String.t() | nil, keyword()) ::
          {:ok, [String.t() | {String.t(), String.t()}]} | {:error, term()}
  def list_tags(repository_full_handle, token, opts \\ []) do
    url = "#{@api_base}/repos/#{repository_full_handle}/tags?per_page=#{@per_page}"
    {with_commit, opts} = Keyword.pop(opts, :with_commit, false)

    with {:ok, tags} <-
           paginated_get(url, token, opts, fn body ->
             Enum.map(body, fn
               %{"name" => tag, "commit" => %{"sha" => sha}}
               when with_commit and is_binary(tag) and is_binary(sha) ->
                 {tag, sha}

               item ->
                 item["name"]
             end)
           end) do
      {:ok, Enum.reject(tags, &is_nil/1)}
    end
  end

  @doc """
  Gets repository content at a path using a single request.

  Returns `{:ok, {:file, decoded_content}}` for files and
  `{:ok, {:directory, entries}}` for directories, distinguishing
  by the shape of the GitHub API response.

  ## Options
    * `:finch` - The Finch instance to use for requests (required)
  """
  @spec get_repository_content(String.t(), String.t() | nil, String.t(), String.t(), keyword()) ::
          {:ok, {:file, binary()}} | {:ok, {:directory, list()}} | {:error, term()}
  def get_repository_content(repository_full_handle, token, path, ref, opts \\ []) do
    url = "#{@api_base}/repos/#{repository_full_handle}/contents/#{path}"

    :get
    |> request(url, token, Keyword.put(opts, :params, %{ref: ref}))
    |> case do
      {:ok, %{status: 200, body: %{"content" => content, "encoding" => "base64"}}} ->
        content
        |> String.replace("\n", "")
        |> Base.decode64()
        |> case do
          {:ok, decoded} -> {:ok, {:file, decoded}}
          :error -> {:error, :invalid_content}
        end

      {:ok, %{status: 200, body: body}} when is_list(body) ->
        {:ok, {:directory, body}}

      {:ok, %{status: 404}} ->
        {:error, :not_found}

      {:ok, response} ->
        http_error(response)

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Lists the contents of a repository directory.

  ## Options
    * `:finch` - The Finch instance to use for requests (required)
  """
  @spec list_repository_contents(String.t(), String.t() | nil, String.t(), keyword()) ::
          {:ok, list()} | {:error, term()}
  def list_repository_contents(repository_full_handle, token, ref, opts \\ []) do
    url = "#{@api_base}/repos/#{repository_full_handle}/contents"

    :get
    |> request(url, token, Keyword.put(opts, :params, %{ref: ref}))
    |> case do
      {:ok, %{status: 200, body: body}} when is_list(body) -> {:ok, body}
      {:ok, %{status: 404}} -> {:error, :not_found}
      {:ok, response} -> http_error(response)
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Gets the content of a file from a repository.

  ## Options
    * `:finch` - The Finch instance to use for requests (required)
  """
  @spec get_file_content(String.t(), String.t() | nil, String.t(), String.t(), keyword()) ::
          {:ok, binary()} | {:error, term()}
  def get_file_content(repository_full_handle, token, path, ref, opts \\ []) do
    url = "#{@api_base}/repos/#{repository_full_handle}/contents/#{path}"

    :get
    |> request(url, token, Keyword.put(opts, :params, %{ref: ref}))
    |> case do
      {:ok, %{status: 200, body: %{"content" => content, "encoding" => "base64"}}} ->
        content
        |> String.replace("\n", "")
        |> Base.decode64()
        |> case do
          {:ok, decoded} -> {:ok, decoded}
          :error -> {:error, :invalid_content}
        end

      {:ok, %{status: 404}} ->
        {:error, :not_found}

      {:ok, response} ->
        http_error(response)

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Downloads a zipball of a repository at a specific tag.

  ## Options
    * `:finch` - The Finch instance to use for requests (required)
  """
  @spec download_zipball(String.t(), String.t() | nil, String.t(), String.t(), keyword()) ::
          :ok | {:error, term()}
  def download_zipball(repository_full_handle, token, tag, destination_path, opts \\ []) do
    url = "#{@api_base}/repos/#{repository_full_handle}/zipball/refs/tags/#{tag}"

    request_opts =
      opts
      |> Keyword.put(:decode_body, false)
      |> Keyword.put(:into, File.stream!(destination_path, [:write]))

    :get
    |> request(url, token, request_opts)
    |> case do
      {:ok, %{status: 200}} -> :ok
      {:ok, response} -> http_error(response)
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Fetches the packages.json file from the Swift Package Index.

  ## Options
    * `:finch` - The Finch instance to use for requests (required)
  """
  @spec fetch_packages_json(String.t() | nil, keyword()) :: {:ok, binary()} | {:error, term()}
  def fetch_packages_json(token, opts \\ []) do
    get_file_content("SwiftPackageIndex/PackageList", token, "packages.json", "main", opts)
  end

  defp paginated_get(url, token, opts, mapper) do
    case request(:get, url, token, opts) do
      {:ok, %{status: 200, body: body, headers: headers}} ->
        next_url = next_link(headers)

        results = mapper.(body)

        case next_url do
          nil ->
            {:ok, results}

          _ ->
            with {:ok, next_results} <- paginated_get(next_url, token, opts, mapper) do
              {:ok, results ++ next_results}
            end
        end

      {:ok, %{status: status} = response} when status in [403, 429] ->
        http_error(response)

      {:ok, %{status: status}} ->
        {:error, {:http_error, status}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp next_link(headers) do
    Enum.find_value(headers, fn
      {"link", [link_header | _]} -> parse_link_header(link_header)
      {"link", link_header} when is_binary(link_header) -> parse_link_header(link_header)
      _ -> nil
    end)
  end

  defp parse_link_header(link_header) do
    case Regex.run(~r/<([^>]+)>;\s*rel="next"/, link_header) do
      [_, next_url] -> next_url
      _ -> nil
    end
  end

  defp http_error(%{status: 429} = response) do
    {:error, {:rate_limited, 429, retry_after_seconds(Map.get(response, :headers))}}
  end

  defp http_error(%{status: 403, headers: headers}) do
    if rate_limited?(headers) do
      {:error, {:rate_limited, 403, retry_after_seconds(headers)}}
    else
      {:error, {:http_error, 403}}
    end
  end

  defp http_error(%{status: status}), do: {:error, {:http_error, status}}

  defp rate_limited?(headers) do
    Enum.any?(headers, fn
      {"retry-after", _value} -> true
      {"x-ratelimit-remaining", value} when value in ["0", ["0"]] -> true
      _header -> false
    end)
  end

  @doc """
  Seconds a caller should wait before retrying a throttled request, read from
  the headers GitHub sends with it.

  `retry-after` is a relative delay and `x-ratelimit-reset` a Unix timestamp,
  so the two are normalized to the same relative form here rather than at each
  call site. Returns `nil` when GitHub sent neither, which is the caller's
  signal to fall back to its own backoff instead of retrying immediately.
  """
  @spec retry_after_seconds(term()) :: non_neg_integer() | nil
  def retry_after_seconds(headers) do
    case header_integer(headers, "retry-after") do
      seconds when is_integer(seconds) ->
        max(seconds, 0)

      nil ->
        case header_integer(headers, "x-ratelimit-reset") do
          reset when is_integer(reset) -> max(reset - DateTime.to_unix(DateTime.utc_now()), 0)
          nil -> nil
        end
    end
  end

  # An organization with an IP allow list refuses authenticated requests from
  # outside the list with a 403, even to its public repositories, while the
  # same request sent anonymously succeeds. Callers that only read public
  # repositories opt in with `anonymous_fallback: true` to repeat such a 403
  # once without the token.
  #
  # The anonymous answer is kept only when it is not itself a refusal. An
  # anonymous 401, 403, or 429 is most likely the 60-requests-an-hour anonymous
  # quota, and reporting it would make callers back off on a budget unrelated
  # to the token's; the original 403 is returned instead. An anonymous 404 is
  # kept because, for a public repository, it is the real answer to a lookup
  # such as `.gitmodules`.
  #
  # The fallback response is not reported to rate-limit telemetry: it carries
  # the anonymous budget, which would overwrite the token's budget in the
  # `RateLimit` gauges.
  defp request(method, url, token, opts) do
    result = method |> do_request(url, token, opts) |> tap(&emit_rate_limit_telemetry/1)

    with true <- Keyword.get(opts, :anonymous_fallback, false),
         [_auth] <- auth_header(token),
         {:ok, %{status: 403, headers: headers} = response} <- result,
         false <- rate_limited?(headers),
         message = refusal_message(response),
         # A secondary rate limit can arrive without the headers `rate_limited?`
         # reads. Retrying it anonymously would hide the throttling.
         false <- String.contains?(String.downcase(message), "secondary rate limit") do
      anonymous = do_request(method, url, nil, opts)

      Logger.warning(
        "GitHub refused the token for #{url} with HTTP 403 (#{message}); anonymous retry #{anonymous_outcome(anonymous)}"
      )

      case anonymous do
        {:ok, %{status: status}} when status not in [401, 403, 429] -> anonymous
        _refused_or_failed -> result
      end
    else
      _not_retried -> result
    end
  end

  defp refusal_message(%{body: %{"message" => message}}) when is_binary(message), do: message

  # Zipball downloads skip body decoding, so the refusal arrives as raw JSON.
  defp refusal_message(%{body: body}) when is_binary(body) do
    case JSON.decode(body) do
      {:ok, %{"message" => message}} when is_binary(message) -> message
      _ -> "no message"
    end
  end

  defp refusal_message(_response), do: "no message"

  defp anonymous_outcome({:ok, %{status: status}}), do: "returned HTTP #{status}"
  defp anonymous_outcome({:error, reason}), do: "failed: #{inspect(reason)}"

  defp do_request(method, url, token, opts) do
    headers =
      [{"user-agent", @user_agent}, {"accept", "application/vnd.github+json"}] ++
        auth_header(token)

    finch = Keyword.get(opts, :finch)
    retry = Keyword.get(opts, :retry, false)
    params = Keyword.get(opts, :params)
    decode_body = Keyword.get(opts, :decode_body, true)
    into = Keyword.get(opts, :into)

    req_opts =
      [method: method, url: url, headers: headers, retry: retry]
      |> maybe_add_opt(:finch, finch)
      |> maybe_add_opt(:params, params)
      |> maybe_add_opt(:decode_body, decode_body)
      |> maybe_add_opt(:into, into)

    Req.request(req_opts)
  end

  # GitHub reports the budget on every API response, including the 403 that
  # denies the request. Reading it here covers every call site and every
  # resource bucket, which `/rate_limit` polling does not: a 403 can be raised
  # against a bucket other than the one a poller looks at.
  defp emit_rate_limit_telemetry({:ok, response}) when is_map(response) do
    headers = Map.get(response, :headers)

    with limit when is_integer(limit) <- header_integer(headers, "x-ratelimit-limit"),
         used when is_integer(used) <- header_integer(headers, "x-ratelimit-used") do
      measurements = %{limit: limit, used: used}

      measurements =
        case header_integer(headers, "x-ratelimit-reset") do
          reset when is_integer(reset) -> Map.put(measurements, :reset, reset)
          nil -> measurements
        end

      :telemetry.execute(@rate_limit_event, measurements, %{
        resource: header_value(headers, "x-ratelimit-resource") || "unknown"
      })
    end

    :ok
  end

  defp emit_rate_limit_telemetry(_result), do: :ok

  defp header_integer(headers, name) do
    case header_value(headers, name) do
      nil ->
        nil

      value ->
        case Integer.parse(value) do
          {integer, _rest} -> integer
          :error -> nil
        end
    end
  end

  defp header_value(headers, name) when is_map(headers) do
    headers |> Map.get(name) |> first_header_value()
  end

  defp header_value(headers, name) when is_list(headers) do
    Enum.find_value(headers, fn
      {^name, value} -> first_header_value(value)
      _header -> nil
    end)
  end

  defp header_value(_headers, _name), do: nil

  defp first_header_value([value | _rest]), do: first_header_value(value)
  defp first_header_value(value) when is_binary(value), do: value
  defp first_header_value(_value), do: nil

  defp maybe_add_opt(opts, _key, nil), do: opts
  defp maybe_add_opt(opts, :decode_body, true), do: opts
  defp maybe_add_opt(opts, key, value), do: Keyword.put(opts, key, value)

  defp auth_header(nil), do: []
  defp auth_header(""), do: []
  defp auth_header(token), do: [{"authorization", "Bearer #{token}"}]
end
