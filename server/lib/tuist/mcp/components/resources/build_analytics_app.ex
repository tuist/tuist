defmodule Tuist.MCP.Components.Resources.BuildAnalyticsApp do
  @moduledoc "The MCP Apps view for `get_build_analytics`."
  use Tuist.MCP.AppResource,
    name: "build_analytics",
    title: "Build time chart",
    description: "Charts a project's build time percentiles over time."
end
