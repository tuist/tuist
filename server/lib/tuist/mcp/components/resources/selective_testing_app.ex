defmodule Tuist.MCP.Components.Resources.SelectiveTestingApp do
  @moduledoc "The MCP Apps view for `list_selective_testing_tests`."
  use Tuist.MCP.AppResource,
    name: "selective_testing",
    title: "Selective testing",
    description: "Shows which tests a run's coverage selection ran or skipped, and why."
end
