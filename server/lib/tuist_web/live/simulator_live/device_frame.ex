defmodule TuistWeb.SimulatorLive.DeviceFrame do
  @moduledoc """
  The frame the simulator page draws around a device's stream, shaped like
  the device it represents: bezels, the screen's corner radius, the camera
  cutout (Dynamic Island, notch or punch hole), a home button, and the side
  buttons where that device has them.

  Lengths are fractions of the screen's height in its native orientation,
  taken from each family's published screen and body dimensions, so the CSS
  (`assets/app/css/pages/simulator.css`) scales them with the page. A side
  button's `start` and `length` are percentages of the frame along its side.
  `screen` is the screen's pixel size, the aspect the page shows until the
  first frame arrives with the real one.
  """

  def for_simulator(%{platform: :android, device_type: type}), do: android(type || "")
  def for_simulator(%{device_type: type}), do: apple(type || "")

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

  # The left side's ring or Action button and volume buttons, as on every
  # iPhone since the X.
  @iphone_left [
    %{side: "left", start: 17, length: 4},
    %{side: "left", start: 25, length: 7},
    %{side: "left", start: 34, length: 7}
  ]
  @iphone_power %{side: "right", start: 27, length: 11}
  @camera_control %{side: "right", start: 57, length: 9}

  defp apple("iPad" <> _) do
    # 11-inch iPad Pro: a uniform bezel, the top button near the top right
    # corner and the volume buttons high on the right.
    %{
      kind: "ipad",
      screen: {1668, 2420},
      bezel_x: 0.028,
      bezel_y: 0.028,
      radius: 0.016,
      buttons: [
        %{side: "top", start: 78, length: 7},
        %{side: "right", start: 10, length: 6},
        %{side: "right", start: 17, length: 6}
      ]
    }
  end

  defp apple(type) do
    generation =
      case Regex.run(~r/iPhone (\d+)/, type) do
        [_, number] -> String.to_integer(number)
        nil -> nil
      end

    pro_or_air? = String.contains?(type, ["Pro", "Air"])

    cond do
      String.contains?(type, "SE") -> iphone_with_home_button()
      Regex.match?(~r/iPhone \d+e\b/, type) -> iphone_with_notch()
      notch?(generation, pro_or_air?) -> iphone_with_notch()
      true -> iphone_with_island(current_island?(generation, pro_or_air?), is_nil(generation) or generation >= 16)
    end
  end

  # iPhone 13 and earlier, and iPhone 14 and 14 Plus, have a notch.
  defp notch?(nil, _pro_or_air?), do: false
  defp notch?(generation, pro_or_air?), do: generation <= 13 or (generation == 14 and not pro_or_air?)

  # iPhone 16 Pro and later and iPhone 17 and later have the thinner bezels
  # and rounder screen of the current design; the iPhone Air does too.
  defp current_island?(nil, _pro_or_air?), do: true
  defp current_island?(generation, pro_or_air?), do: generation >= 17 or (generation == 16 and pro_or_air?)

  defp iphone_with_island(current?, camera_control?) do
    {screen, bezel, radius, points} =
      if current?, do: {{1206, 2622}, 0.017, 0.071, {402, 874}}, else: {{1179, 2556}, 0.019, 0.064, {393, 852}}

    {width_points, height_points} = points

    %{
      kind: "iphone",
      screen: screen,
      bezel_x: bezel,
      bezel_y: bezel,
      radius: radius,
      cutout: %{
        kind: "island",
        width_of_screen_width: 126 / width_points,
        height: 37 / height_points,
        top: 11 / height_points
      },
      buttons: @iphone_left ++ [@iphone_power] ++ if(camera_control?, do: [@camera_control], else: [])
    }
  end

  defp iphone_with_notch do
    %{
      kind: "iphone",
      screen: {1170, 2532},
      bezel_x: 0.026,
      bezel_y: 0.026,
      radius: 0.056,
      cutout: %{kind: "notch", width_of_screen_width: 162 / 390, height: 32 / 844, top: 0.0},
      buttons: @iphone_left ++ [@iphone_power]
    }
  end

  # iPhone SE: square screen corners, tall top and bottom bezels and a home
  # button.
  defp iphone_with_home_button do
    %{
      kind: "iphone",
      screen: {750, 1334},
      bezel_x: 0.042,
      bezel_y: 0.165,
      radius: 0.0,
      body_radius: 0.087,
      home_button: true,
      buttons: [
        %{side: "left", start: 16, length: 3},
        %{side: "left", start: 25, length: 6},
        %{side: "left", start: 33, length: 6},
        %{side: "right", start: 23, length: 7}
      ]
    }
  end

  # Android hardware profiles are avdmanager's IDs, such as `pixel_7`.
  defp android(type) do
    cond do
      Regex.match?(~r/tablet|nexus_(7|9|10)\b/i, type) ->
        # Pixel Tablet: landscape first, wide bezels, power on the top edge
        # and volume on the right.
        %{
          kind: "android-tablet",
          screen: {2560, 1600},
          bezel_x: 0.07,
          bezel_y: 0.07,
          radius: 0.035,
          buttons: [%{side: "top", start: 8, length: 6}, %{side: "right", start: 12, length: 14}]
        }

      String.contains?(type, "fold") ->
        # A foldable's inner screen, nearly square.
        %{
          kind: "pixel",
          screen: {2208, 1840},
          bezel_x: 0.035,
          bezel_y: 0.035,
          radius: 0.03,
          buttons: [%{side: "right", start: 30, length: 9}, %{side: "right", start: 42, length: 13}]
        }

      Regex.match?(~r/pixel_(8|9|1\d)/, type) ->
        pixel_phone(0.022, 0.026, 0.062)

      true ->
        # Pixel 7 and the generic phone profiles: power above the volume
        # rocker, both on the right, and a centered punch-hole camera.
        pixel_phone(0.026, 0.034, 0.05)
    end
  end

  defp pixel_phone(bezel_x, bezel_y, radius) do
    %{
      kind: "pixel",
      screen: {1080, 2400},
      bezel_x: bezel_x,
      bezel_y: bezel_y,
      radius: radius,
      cutout: %{kind: "hole", width_of_screen_width: 0.021 * 2400 / 1080, height: 0.021, top: 0.018},
      buttons: [%{side: "right", start: 25, length: 7}, %{side: "right", start: 35, length: 14}]
    }
  end
end
