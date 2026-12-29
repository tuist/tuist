defmodule Tuist.AppleTest do
  use ExUnit.Case, async: true

  alias Tuist.Apple

  describe "devices/0" do
    test "names Macs by the model identifier Apple reports for them" do
      devices = Apple.devices()

      assert devices["Mac17,9"] == "MacBook Pro (14-inch, M5 Pro or M5 Max)"
      assert devices["Mac17,6"] == "MacBook Pro (16-inch, M5 Pro or M5 Max)"
      assert devices["Mac16,8"] == "MacBook Pro (14-inch, 2024)"
      assert devices["Mac16,9"] == "Mac Studio (2025)"
    end
  end
end
