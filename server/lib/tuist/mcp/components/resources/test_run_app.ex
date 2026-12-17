defmodule Tuist.MCP.Components.Resources.TestRunApp do
  @moduledoc "The MCP Apps view for `get_test_run`."
  use Tuist.MCP.AppResource,
    name: "test_run",
    title: "Test run summary",
    description: "Shows a test run's results and its failing tests."
end
