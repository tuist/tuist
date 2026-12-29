defmodule Atlas.LLMs.PlugAdapter do
  @moduledoc """
  Req adapter that dispatches Atlas's in-process model requests to a plug
  without parsing their bodies first.

  Req's `plug:` option always runs `Plug.Parsers` with Plug's default limits
  before the plug, and since Plug 1.21 that rejects JSON bodies over 1MB, such
  as an Orbit turn with an image attachment. The transports (`LocalTransport`,
  `PersonalTransport`, the Orbit fences) read and bound raw bodies themselves.

  `http_options/1` builds Req options that carry the plug as data under
  `:finch_private`, which only the Finch adapter would read, so `ModelFence` and
  `Orbit.Subagents` can still find and wrap it through `plug/1` and
  `update_plug/2`. ReqLLM rejects option keys it does not know, so the plug
  cannot live outside Req's own options.
  """

  @behaviour Plug

  @key :atlas_plug

  @doc "Req options that route requests to `plug` with unparsed bodies."
  def http_options(plug), do: [adapter: __MODULE__, finch_private: [{@key, plug}]]

  @doc "The plug in `http_options`, or nil."
  def plug(http_options) do
    case http_options[:finch_private] do
      private when is_list(private) or is_map(private) -> private[@key]
      _ -> nil
    end
  end

  @doc "Replaces the plug in `http_options`; raises when there is none."
  def update_plug(http_options, fun) do
    Keyword.update!(http_options, :finch_private, fn private ->
      Keyword.update!(private, @key, fun)
    end)
  end

  @doc false
  def run(request) do
    content_type = Req.Request.get_header(request, "content-type")
    plug = request.options |> Map.get(:finch_private, []) |> Keyword.fetch!(@key)

    # An opaque type makes Req.Plug's parsers pass the body through unread;
    # `call/2` restores the real type before the plug sees the request.
    request
    |> Req.Request.put_header("content-type", "application/octet-stream")
    |> Map.update!(:options, &Map.put(&1, :plug, {__MODULE__, inner: plug, content_type: content_type}))
    |> Req.Plug.run()
  end

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, opts) do
    conn =
      case Keyword.fetch!(opts, :content_type) do
        [] -> Plug.Conn.delete_req_header(conn, "content-type")
        [value | _] -> Plug.Conn.put_req_header(conn, "content-type", value)
      end

    dispatch(conn, Keyword.fetch!(opts, :inner))
  end

  defp dispatch(conn, fun) when is_function(fun, 1), do: fun.(conn)
  defp dispatch(conn, fun) when is_function(fun, 2), do: fun.(conn, [])
  defp dispatch(conn, {module, opts}), do: module.call(conn, module.init(opts))
  defp dispatch(conn, module) when is_atom(module), do: module.call(conn, module.init([]))
end
