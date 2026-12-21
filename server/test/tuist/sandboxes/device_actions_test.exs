defmodule Tuist.Sandboxes.DeviceActionsTest do
  use ExUnit.Case, async: true

  alias Tuist.Sandboxes.DeviceActions

  test "each affordance's input names the one element it acts on" do
    tree = [
      element("Application", "Settings", nil, 0, 0, 402, 874, [
        # Two rows share an identifier, so they are told apart by label.
        element("Cell", "Wi-Fi", "row", 0, 100),
        element("Cell", "Bluetooth", "row", 0, 150),
        # A remote view's copy of the same element is one element.
        element("Cell", "Bluetooth", "row", 0, 150),
        # Two controls share a label and have no identifier: only a point is unique.
        element("Button", "Edit", nil, 0, 200),
        element("Button", "Edit", nil, 300, 200),
        # A switch inside a cell is an affordance of its own.
        element("Cell", "Airplane Mode", "airplane", 0, 250, 402, 44, [
          element("Switch", "Airplane Mode", "airplane-switch", 340, 255, 50, 30)
        ]),
        element("SearchField", "Search", nil, 0, 50),
        # Below the screen.
        element("Button", "Hidden", "hidden", 0, 2000)
      ])
    ]

    inputs = Enum.map(DeviceActions.screen(tree).affordances, & &1.input)

    assert inputs == [
             %{"input" => "tap", "label" => "Wi-Fi"},
             %{"input" => "tap", "label" => "Bluetooth"},
             %{"input" => "tap", "x" => 100.0, "y" => 222.0},
             %{"input" => "tap", "x" => 351.0, "y" => 222.0},
             %{"input" => "tap", "id" => "airplane"},
             %{"input" => "tap", "id" => "airplane-switch"},
             %{"input" => "fill", "label" => "Search"}
           ]
  end

  test "what a sheet or the keyboard covers is not on the screen, and the keyboard's keys are not affordances" do
    tree = [
      element("Application", "Settings", nil, 0, 0, 402, 874, [
        # The screen under the sheet: one row the sheet's card covers, one above it.
        element("Group", nil, nil, 0, 0, 402, 874, [
          element("Button", "General", "general", 0, 400),
          element("Button", "Wi-Fi", "wifi", 0, 10, 402, 40)
        ]),
        # The sheet spans the screen; its card starts at 62. Its rows sit apart,
        # with only groups between them, as a sheet's background is.
        element("Group", nil, nil, 0, 0, 402, 874, [
          element("Group", nil, nil, 0, 62, 402, 812, [
            element("Button", "Back", "back", 20, 82, 36, 36),
            element("TextField", nil, "email", 56, 450, 290, 32),
            # The keyboard covers the sheet's Continue.
            element("Button", "Continue", "continue", 36, 712, 330, 52),
            element("StaticText", "Hidden by the keyboard", nil, 36, 780, 330, 20)
          ])
        ]),
        element("Group", nil, nil, 0, 0, 402, 874, [
          element("Group", nil, nil, 0, 546, 402, 328, [
            element("Group", nil, "UIKeyboardLayoutStar Preview", 0, 590, 402, 226, [
              element("Button", "q", nil, 5, 597, 39, 54),
              element("Button", "delete", "delete", 348, 705, 52, 54)
            ]),
            element("Button", "Dictate", "dictation", 325, 805, 68, 69)
          ])
        ])
      ])
    ]

    screen = DeviceActions.screen(tree)

    assert Enum.map(screen.affordances, & &1.input) == [
             %{"input" => "tap", "id" => "wifi"},
             %{"input" => "tap", "id" => "back"},
             %{"input" => "fill", "id" => "email"},
             %{"input" => "tap", "id" => "dictation"}
           ]

    assert screen.keyboard
    refute "Hidden by the keyboard" in screen.text
  end

  test "an app's own layers cover nothing, text that only shows is no field, and a tall element is tapped where it shows" do
    # Safari's start page in landscape, as AXe reads it: the window's content
    # lists the toolbar, then a full-screen start page whose tab bar sits
    # hidden at the top, over the toolbar's spot.
    tree = [
      element("Application", "Safari", nil, 0, 0, 874, 402, [
        element("Group", nil, nil, 0, 0, 874, 402, [
          element("Group", nil, nil, 0, 0, 874, 402, [
            element("Group", nil, nil, 0, 0, 874, 402, [
              element("Group", nil, "Toolbar", 0, 0, 874, 64, [
                element("Button", "Back", "back", 72, 10, 44, 44),
                element("TextField", "Address", "address", 257, 10, 360, 44)
              ]),
              element("Group", nil, nil, 0, 0, 874, 402, [
                element("TabGroup", nil, nil, 78, 0, 718, 44, [
                  element("RadioButton", "Start Page", "start-page", 78, 0, 179, 44)
                ]),
                # A privacy text with a link, taller than the screen.
                element("TextArea", nil, nil, 150, 190, 574, 6143, [
                  element("StaticText", nil, nil, 150, 190, 574, 6143, [
                    element("Link", "Learn More…", "learn-more", 150, 6353, 131, 26)
                  ])
                ])
              ])
            ])
          ])
        ])
      ])
    ]

    assert Enum.map(DeviceActions.screen(tree).affordances, & &1.input) == [
             %{"input" => "tap", "id" => "back"},
             %{"input" => "fill", "id" => "address"},
             %{"input" => "tap", "id" => "start-page"},
             %{"input" => "tap", "x" => 437.0, "y" => 296.0}
           ]
  end

  defp element(type, label, id, x, y, width \\ 200, height \\ 44, children \\ []) do
    %{
      "type" => type,
      "AXLabel" => label,
      "AXUniqueId" => id,
      "enabled" => true,
      "frame" => %{"x" => x, "y" => y, "width" => width, "height" => height},
      "children" => children
    }
  end
end
