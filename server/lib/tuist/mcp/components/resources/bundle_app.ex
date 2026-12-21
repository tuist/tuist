defmodule Tuist.MCP.Components.Resources.BundleApp do
  @moduledoc "The MCP Apps view for `get_bundle`."
  use Tuist.MCP.AppResource,
    name: "bundle",
    title: "Bundle size",
    description: "Shows an app bundle's sizes and a map of its largest artifacts."
end
