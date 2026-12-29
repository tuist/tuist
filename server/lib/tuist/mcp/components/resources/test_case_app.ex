defmodule Tuist.MCP.Components.Resources.TestCaseApp do
  @moduledoc "The MCP Apps view for `get_test_case`."
  use Tuist.MCP.AppResource,
    name: "test_case",
    title: "Test case history",
    description: "Shows a test case's recent runs and flakiness, with a Quarantine button."
end
