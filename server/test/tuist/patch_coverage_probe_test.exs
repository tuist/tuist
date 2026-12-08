defmodule Tuist.PatchCoverageProbeTest do
  use ExUnit.Case, async: true

  alias Tuist.PatchCoverageProbe

  test "covered/1 doubles a positive integer and adds one" do
    assert PatchCoverageProbe.covered(3) == 7
  end
end
