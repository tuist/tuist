defmodule Tuist.MCP.Components.Resources.ModuleCacheApp do
  @moduledoc "The MCP Apps view for `get_module_cache_analytics`."
  use Tuist.MCP.AppResource,
    name: "module_cache",
    title: "Module cache analytics",
    description: "Shows a project's module cache hit rate over time and the modules that miss most."
end
