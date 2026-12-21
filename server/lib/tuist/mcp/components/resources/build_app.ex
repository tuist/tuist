defmodule Tuist.MCP.Components.Resources.BuildApp do
  @moduledoc "The MCP Apps view for `get_xcode_build`."
  use Tuist.MCP.AppResource,
    name: "build",
    title: "Build summary",
    description: "Shows an Xcode build's duration, cache hits, errors and warnings."
end
