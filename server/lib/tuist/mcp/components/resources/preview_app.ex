defmodule Tuist.MCP.Components.Resources.PreviewApp do
  @moduledoc """
  The MCP Apps view for `get_preview` and `get_latest_preview`: an install
  card with a QR code that opens the preview on a phone.
  """
  use Tuist.MCP.AppResource,
    name: "preview",
    title: "Preview install card",
    description: "Shows a preview with a QR code that opens it on a phone."
end
