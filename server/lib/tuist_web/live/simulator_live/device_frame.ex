defmodule TuistWeb.SimulatorLive.DeviceFrame do
  @moduledoc """
  The simulator page's CSS for a `Tuist.Sandboxes.DeviceFrame`, which
  `assets/app/css/pages/simulator.css` scales with the page.
  """

  defdelegate for_simulator(simulator), to: Tuist.Sandboxes.DeviceFrame

  @doc """
  The frame's CSS custom properties, which the page sets on the device.
  """
  def style(frame) do
    {width, height} = frame.screen

    vars =
      [
        {"--simulator-aspect", "#{width} / #{height}"},
        {"--simulator-hw", number(height / width)},
        {"--bezel-x", number(frame.bezel_x)},
        {"--bezel-y", number(frame.bezel_y)},
        {"--screen-radius", number(frame.radius)},
        {"--body-radius", number(frame[:body_radius] || frame.radius + frame.bezel_x)}
      ] ++ cutout_vars(frame[:cutout], width / height)

    Enum.map_join(vars, " ", fn {name, value} -> "#{name}: #{value};" end)
  end

  def button_style(%{start: start, length: length}),
    do: "--side-button-start: #{start}%; --side-button-length: #{length}%;"

  defp cutout_vars(nil, _aspect), do: []

  defp cutout_vars(cutout, aspect) do
    [
      {"--cutout-width", number(cutout.width_of_screen_width * aspect)},
      {"--cutout-height", number(cutout.height)},
      {"--cutout-top", number(cutout.top)}
    ]
  end

  defp number(value), do: :erlang.float_to_binary(value / 1, decimals: 4)
end
