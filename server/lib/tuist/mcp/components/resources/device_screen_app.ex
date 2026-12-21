defmodule Tuist.MCP.Components.Resources.DeviceScreenApp do
  @moduledoc "The MCP Apps view for `get_sandbox_screenshot`."
  use Tuist.MCP.AppResource,
    name: "device_screen",
    title: "Device screen",
    description: "Shows a sandbox device's screenshot in a device frame."
end
