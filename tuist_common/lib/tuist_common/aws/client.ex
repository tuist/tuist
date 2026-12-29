defmodule TuistCommon.AWS.Client do
  @moduledoc """
  Custom HTTP client for ExAws using Req.

  This shouldn't be necessary, but there's a bug in the client
  provided by ExAws that causes the request to blow up.

  Options can be set for `m:Req` with the following config:

      config :ex_aws, :req_opts,
        receive_timeout: 30_000

  The default config handles setting the above.
  """

  @behaviour ExAws.Request.HttpClient

  @impl true
  def request(method, url, body \\ "", headers \\ [], http_opts \\ []) do
    req_opts = Application.get_env(:ex_aws, :req_opts, [])

    http_opts_list = if is_map(http_opts), do: Map.to_list(http_opts), else: http_opts

    finch_name = Application.get_env(:tuist_common, :finch_name)

    opts =
      [
        method: method,
        url: url,
        body: body,
        headers: headers,
        decode_body: false,
        finch: finch_name
      ]
      |> Keyword.merge(req_opts)
      |> Keyword.merge(http_opts_list)
      |> no_redirect_when_asked()
      |> Keyword.delete(:follow_redirect)

    opts =
      if Keyword.get(opts, :finch) do
        opts
        |> Keyword.delete(:connect_options)
        |> Keyword.delete(:inet6)
        |> named_finch_options()
      else
        opts
      end

    opts
    |> Req.request()
    |> case do
      {:ok, %{status: status, headers: headers, body: body}} ->
        {:ok, %{status_code: status, headers: headers, body: body}}

      {:error, reason} ->
        {:error, %{reason: reason}}
    end
  rescue
    # Finch raises instead of returning an error when no pooled connection
    # frees up within `pool_timeout`.
    error in RuntimeError ->
      if String.starts_with?(error.message, "Finch was unable to provide a connection") do
        {:error, %{reason: :pool_timeout}}
      else
        reraise error, __STACKTRACE__
      end
  end

  # Req 0.7 deprecates a bare pool name in `:finch` and a top-level
  # `:pool_timeout`, and warns with a stack trace on every request; it takes
  # `finch: [name: ..., pool_timeout: ...]` instead. Req 0.6, which the server
  # still uses, only accepts the bare name. A named pool ignores
  # `:pool_max_idle_time` under both versions (its Finch config owns that),
  # and Req 0.7 rejects it next to `:name`, so it is dropped.
  defp named_finch_options(opts) do
    if req_supports_finch_options?() do
      {pool_timeout, opts} = Keyword.pop(opts, :pool_timeout)
      finch = Keyword.fetch!(opts, :finch)

      finch_options =
        if is_nil(pool_timeout),
          do: [name: finch],
          else: [name: finch, pool_timeout: pool_timeout]

      opts
      |> Keyword.delete(:pool_max_idle_time)
      |> Keyword.put(:finch, finch_options)
    else
      opts
    end
  end

  defp req_supports_finch_options? do
    case Application.spec(:req, :vsn) do
      nil -> false
      vsn -> vsn |> to_string() |> Version.match?(">= 0.7.0")
    end
  end

  # ExAws passes `follow_redirect: false` (hackney's name) where a redirect
  # must not be followed, such as the IMDSv2 token request (GHSA-mww9-g5mj-j664).
  # Req follows redirects unless told otherwise.
  defp no_redirect_when_asked(opts) do
    if Keyword.get(opts, :follow_redirect) == false,
      do: Keyword.put(opts, :redirect, false),
      else: opts
  end
end
