defmodule TuistWeb.Storybook.Dropdown do
  @moduledoc false
  use PhoenixStorybook.Story, :component

  alias Noora.Dropdown

  def function, do: &Dropdown.dropdown/1

  def imports, do: [{Noora.Menu, [menu_item: 1]}, {Noora.Icon, [category: 1, chevron_right: 1]}]

  def variations do
    [
      %Variation{
        id: :default,
        attributes: %{
          label: "Dropdown"
        },
        slots: [
          """
          <.menu_item value="1" label="Item 1" />
          <.menu_item value="2" label="Item 2"><:extra><.chevron_right /></:extra></.menu_item>
          <.menu_item value="3" label="Item 3" sublabel="Foo" />
          <.menu_item value="4" label="Item 4"><:icon><.category /></:icon></.menu_item>
          <.menu_item value="5" label="Item 5" />
          """
        ]
      },
      %Variation{
        id: :disabled,
        attributes: %{
          label: "Dropdown",
          disabled: true
        }
      },
      %Variation{
        id: :item_icons,
        attributes: %{
          label: "Dropdown with item icons"
        },
        slots: [
          """
          <.menu_item value="1" label="Item 1">
          <:icon><.category /></:icon>
          </.menu_item>
          <.menu_item value="2" label="Item 2">
          <:icon><.category /></:icon>
          </.menu_item>
          <.menu_item value="3" label="Item 3" sublabel="Foo">
          <:icon><.category /></:icon>
          </.menu_item>
          <.menu_item value="4" label="Item 4">
          <:icon><.category /></:icon>
          </.menu_item>
          <.menu_item value="5" label="Item 5">
          <:icon><.category /></:icon>
          </.menu_item>
          """
        ]
      },
      %Variation{
        id: :with_icon,
        description: "Dropdown with icon",
        attributes: %{
          label: "Dropdown"
        },
        slots: [
          """
          <:icon><.category /></:icon>
          <.menu_item value="1" label="Item 1"/>
          """
        ]
      },
      %Variation{
        id: :with_secondary_text,
        description: "Dropdown with secondary_text",
        attributes: %{
          label: "Date",
          secondary_text: "Order by"
        },
        slots: [
          """
          <.menu_item value="1" label="Item 1" sublabel="Foo"/>
          """
        ]
      },
      %Variation{
        id: :with_icon_and_secondary_text,
        description: "Dropdown with icon and secondary_text",
        attributes: %{
          label: "Date",
          secondary_text: "Order by"
        },
        slots: [
          """
          <:icon><.category /></:icon>
          <.menu_item value="1" label="Item 1" sublabel="Foo"/>
          """
        ]
      },
      %Variation{
        id: :with_hint,
        description: "Dropdown with hint",
        attributes: %{
          label: "Dropdown",
          hint: "This is a hint"
        },
        slots: [
          """
          <.menu_item value="1" label="Item 1"/>
          """
        ]
      },
      %Variation{
        id: :many_options,
        description: "Dropdown with many options to force scrolling",
        attributes: %{
          label: "Many Options"
        },
        slots: [
          """
          <.menu_item value="1" label="Option 1" />
          <.menu_item value="2" label="Option 2" />
          <.menu_item value="3" label="Option 3" />
          <.menu_item value="4" label="Option 4" />
          <.menu_item value="5" label="Option 5" />
          <.menu_item value="6" label="Option 6" />
          <.menu_item value="7" label="Option 7" />
          <.menu_item value="8" label="Option 8" />
          <.menu_item value="9" label="Option 9" />
          <.menu_item value="10" label="Option 10" />
          <.menu_item value="11" label="Option 11" />
          <.menu_item value="12" label="Option 12" />
          <.menu_item value="13" label="Option 13" />
          <.menu_item value="14" label="Option 14" />
          <.menu_item value="15" label="Option 15" />
          <.menu_item value="16" label="Option 16" />
          <.menu_item value="17" label="Option 17" />
          <.menu_item value="18" label="Option 18" />
          <.menu_item value="19" label="Option 19" />
          <.menu_item value="20" label="Option 20" />
          """
        ]
      },
      %Variation{
        id: :with_custom_label,
        description: "Dropdown items with custom label content using inner_block",
        attributes: %{
          label: "Custom Labels"
        },
        slots: [
          """
          <.menu_item value="1" label="Regular Label" />
          <.menu_item value="2">
            <strong>Bold Custom Label</strong>
          </.menu_item>
          <.menu_item value="3">
            <span style="color: #6366f1;">Colored Custom Label</span>
          </.menu_item>
          <.menu_item value="4">
            <.category /> Item with Icon in Label
          </.menu_item>
          """
        ]
      },
      %Variation{
        id: :with_checkboxes,
        description: "Dropdown with checkbox items for multi-select",
        attributes: %{
          label: "Select days"
        },
        slots: [
          """
          <.menu_item value="monday" label="Monday" checked={true} />
          <.menu_item value="tuesday" label="Tuesday" checked={true} />
          <.menu_item value="wednesday" label="Wednesday" checked={false} />
          <.menu_item value="thursday" label="Thursday" checked={false} />
          <.menu_item value="friday" label="Friday" checked={true} />
          <.menu_item value="saturday" label="Saturday" checked={false} />
          <.menu_item value="sunday" label="Sunday" checked={false} />
          """
        ]
      }
    ]
  end
end
