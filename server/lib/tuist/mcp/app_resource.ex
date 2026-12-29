defmodule Tuist.MCP.AppResource do
  @moduledoc """
  An MCP Apps view: a card that hosts supporting MCP Apps render inline with
  the result of every tool whose `ui_resource_uri` points at it.

  A card's source is `assets/mcp_apps/<name>.ts`; the `mcp_apps` esbuild
  profile bundles it into `priv/mcp_apps`, and `read/1` inlines that bundle
  into one HTML document, since hosts block every outside origin the
  resource doesn't declare.

      use Tuist.MCP.AppResource,
        name: "test_run",
        title: "Test run summary",
        description: "Shows a test run's results and its failing tests."
  """

  alias Tuist.Environment

  defmacro __using__(opts) do
    name = Keyword.fetch!(opts, :name)
    title = Keyword.fetch!(opts, :title)
    description = Keyword.fetch!(opts, :description)

    quote do
      @behaviour EMCP.Resource

      @impl EMCP.Resource
      def uri, do: "ui://tuist/#{unquote(String.replace(name, "_", "-"))}.html"

      @impl EMCP.Resource
      def name, do: unquote(title)

      @impl EMCP.Resource
      def description, do: unquote(description)

      @impl EMCP.Resource
      def mime_type, do: "text/html;profile=mcp-app"

      def meta, do: Tuist.MCP.AppResource.meta()

      @impl EMCP.Resource
      def read(_conn), do: Tuist.MCP.AppResource.html(unquote(name), unquote(title))
    end
  end

  @doc """
  MCP Apps metadata for a card. Cards load images, such as app icons, from
  the server, which hosts block unless the resource declares its origin.
  """
  def meta do
    %URI{scheme: scheme, host: host, port: port} = URI.parse(Environment.app_url(path: "/"))
    origin = URI.to_string(%URI{scheme: scheme, host: host, port: port})

    %{"ui" => %{"csp" => %{"resourceDomains" => [origin]}}}
  end

  def html(name, title) do
    """
    <!DOCTYPE html>
    <html lang="en">
    <head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <meta name="color-scheme" content="light dark">
    <title>Tuist #{String.downcase(title)}</title>
    <style>#{bundle(name <> ".css")}</style>
    </head>
    <body>
    <main id="tuist-#{String.replace(name, "_", "-")}" class="tuist-app" data-state="loading"></main>
    <script type="module">#{bundle(name <> ".js")}</script>
    </body>
    </html>
    """
  end

  defp bundle(file), do: File.read!(Application.app_dir(:tuist, ["priv", "mcp_apps", file]))
end
