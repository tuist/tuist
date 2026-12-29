defmodule Atlas.Browser do
  @moduledoc """
  Headless-browser rendering of public URLs via the BrowseChrome pool.

  This is the seam between Atlas tooling (e.g. the `browse_url` MCP tool)
  and the underlying browser implementation. Callers ask for a rendered
  view of a page and get back its post-JS title, text content, and final
  URL after redirects. The pool only starts when `CHROME_PATH` is set (see
  `config/runtime.exs`).

  Chrome reaches the network only through `Atlas.Browser.EgressProxy`, which
  connects to public addresses only. BrowseChrome passes fixed arguments to the
  executable it starts, so the pool runs a generated wrapper that adds the
  proxy flags to `CHROME_PATH`.
  """

  alias Atlas.Browser.EgressProxy
  alias BrowseChrome.BrowserPool

  @pool Atlas.BrowserPool
  @proxy EgressProxy

  @max_content_chars 20_000
  @navigation_timeout 30_000

  @doc """
  Renders `url` in a headless browser and returns its post-JS content.

  Returns `{:error, :browser_pool_not_started}` when the BrowseChrome pool
  isn't running in this environment (typically dev/test without
  `CHROME_PATH` set).
  """
  def render(url) when is_binary(url) do
    if pool_running?() do
      BrowseChrome.checkout(@pool, &render_in_browser(&1, url))
    else
      {:error, :browser_pool_not_started}
    end
  end

  defp render_in_browser(browser, url) do
    with {:ok, ws_url} <- BrowseChrome.Chrome.ws_url(browser) do
      BrowseChrome.CDP.with_session(ws_url, fn cdp ->
        case BrowseChrome.CDP.navigate(cdp, url) do
          :ok -> extract(cdp)
          {:error, reason} -> {:error, format_error(reason)}
        end
      end)
    end
  end

  defp extract(cdp) do
    expression = """
    JSON.stringify({
      title: document.title || null,
      url: window.location.href,
      content: document.documentElement && document.documentElement.innerText || ""
    })
    """

    params = %{expression: expression, returnByValue: true, timeout: @navigation_timeout}

    case BrowseChrome.CDP.command(cdp, "Runtime.evaluate", params) do
      {:ok, %{"result" => %{"value" => json}}} when is_binary(json) ->
        decode_extraction(json)

      {:ok, %{"exceptionDetails" => details}} ->
        {:error, format_error(details["text"] || "Runtime.evaluate raised")}

      {:ok, other} ->
        {:error, format_error("unexpected Runtime.evaluate response: #{inspect(other)}")}

      {:error, reason} ->
        {:error, format_error(reason)}
    end
  end

  defp decode_extraction(json) do
    case JSON.decode(json) do
      {:ok, %{"url" => final_url, "content" => content} = payload} when is_binary(final_url) ->
        {trimmed, truncated?} = truncate(content || "")

        {:ok,
         %{
           title: blank_to_nil(payload["title"]),
           url: final_url,
           content: trimmed,
           truncated: truncated?
         }}

      {:ok, other} ->
        {:error, format_error("unexpected extraction payload: #{inspect(other)}")}

      {:error, reason} ->
        {:error, format_error(reason)}
    end
  end

  defp truncate(content) when is_binary(content) do
    if String.length(content) > @max_content_chars do
      {String.slice(content, 0, @max_content_chars), true}
    else
      {content, false}
    end
  end

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(_other), do: nil

  defp pool_running?, do: Process.whereis(@pool) != nil

  @doc "Supervision children for the proxy and browser pool, empty unless `CHROME_PATH` is set."
  def children do
    case Application.get_env(:atlas, __MODULE__, []) do
      [_ | _] = opts -> [%{id: __MODULE__, type: :supervisor, start: {__MODULE__, :start_link, [opts]}}]
      [] -> []
    end
  end

  # The pool depends on the proxy's port, so it restarts with the proxy.
  @doc false
  def start_link(opts) do
    Supervisor.start_link(
      [EgressProxy.server_child_spec(name: @proxy), %{id: @pool, start: {__MODULE__, :start_pool, [opts]}}],
      strategy: :rest_for_one
    )
  end

  @doc false
  def start_pool(opts) do
    chrome = proxied_chrome!(Keyword.fetch!(opts, :chrome_path), EgressProxy.port(@proxy))
    BrowserPool.start_link(@pool, pool_size: Keyword.fetch!(opts, :pool_size), chrome_path: chrome)
  end

  # `<-loopback>` removes Chrome's implicit proxy bypass for localhost and
  # 127.0.0.1, so those go to the proxy (which refuses them) too. WebRTC is
  # limited to proxied TCP, and QUIC is off, because neither goes through an
  # HTTP proxy.
  @doc false
  def proxied_chrome!(chrome_path, proxy_port) do
    {:ok, dir} = Briefly.create(directory: true)
    path = Path.join(dir, "chrome")

    File.write!(path, """
    #!/bin/sh
    exec #{shell_quote(chrome_path)} \\
      --proxy-server=http://127.0.0.1:#{proxy_port} \\
      '--proxy-bypass-list=<-loopback>' \\
      --force-webrtc-ip-handling-policy=disable_non_proxied_udp \\
      --disable-quic \\
      "$@"
    """)

    File.chmod!(path, 0o700)
    path
  end

  defp shell_quote(value), do: "'" <> String.replace(value, "'", "'\\''") <> "'"

  defp format_error(reason) when is_binary(reason), do: reason
  defp format_error(reason), do: inspect(reason)
end
