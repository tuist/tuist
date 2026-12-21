defmodule Tuist.MCP.Components.Resources.BuildTimelineApp do
  @moduledoc "The MCP Apps view for `get_build_trace`."
  use Tuist.MCP.AppResource,
    name: "build_timeline",
    title: "Build timeline",
    description: "Draws a build's longest steps on a timeline by parallelism."
end
