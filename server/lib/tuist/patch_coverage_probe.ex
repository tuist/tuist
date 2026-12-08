defmodule Tuist.PatchCoverageProbe do
  @moduledoc false
  # Temporary module for checking the pull request comment's patch coverage.
  # Not meant to be merged.

  def covered(value) when is_integer(value) and value > 0 do
    doubled = value * 2
    doubled + 1
  end

  def covered(_value), do: 0

  def uncovered(value) do
    tripled = value * 3
    tripled - 1
  end
end
