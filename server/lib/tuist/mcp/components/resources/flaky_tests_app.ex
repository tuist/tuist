defmodule Tuist.MCP.Components.Resources.FlakyTestsApp do
  @moduledoc "The MCP Apps view for `get_flaky_tests`."
  use Tuist.MCP.AppResource,
    name: "flaky_tests",
    title: "Flaky tests",
    description: "Shows a project's flaky tests with their trends, with a Quarantine button per test."
end
