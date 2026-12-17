defmodule Tuist.MCP.Components.Resources.PreviewApp do
  @moduledoc """
  The MCP Apps view for `get_preview` and `get_latest_preview`: an install card
  with a QR code that hosts supporting MCP Apps render with the tool's result.

  The card's source lives in `assets/mcp_apps`; the `mcp_apps` esbuild profile
  bundles it into `priv/mcp_apps`, and `read/1` inlines that bundle into one
  HTML document, since hosts block every outside origin.
  """
  @behaviour EMCP.Resource

  alias Tuist.Environment

  @impl EMCP.Resource
  def uri, do: "ui://tuist/preview.html"

  @impl EMCP.Resource
  def name, do: "Preview install card"

  @impl EMCP.Resource
  def description, do: "Shows a preview with a QR code that opens it on a phone."

  @impl EMCP.Resource
  def mime_type, do: "text/html;profile=mcp-app"

  @doc """
  MCP Apps metadata for the resource's contents. The card loads the app icon
  from the server's `icon.png` route, which hosts block unless the resource
  declares the server's origin.
  """
  def meta do
    %URI{scheme: scheme, host: host, port: port} = URI.parse(Environment.app_url(path: "/"))
    origin = URI.to_string(%URI{scheme: scheme, host: host, port: port})

    %{"ui" => %{"csp" => %{"resourceDomains" => [origin]}}}
  end

  @impl EMCP.Resource
  def read(_conn) do
    """
    <!DOCTYPE html>
    <html lang="en">
    <head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <meta name="color-scheme" content="light dark">
    <title>Tuist preview</title>
    <style>#{bundle("preview.css")}</style>
    </head>
    <body>
    <main id="tuist-preview" data-state="loading"></main>
    <script type="module">#{bundle("preview.js")}</script>
    </body>
    </html>
    """
  end

  defp bundle(file), do: File.read!(Application.app_dir(:tuist, ["priv", "mcp_apps", file]))
end
