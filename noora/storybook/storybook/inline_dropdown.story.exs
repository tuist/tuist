defmodule TuistWeb.Storybook.InlineDropdown do
  @moduledoc false
  use PhoenixStorybook.Story, :component

  alias Noora.Dropdown

  def function, do: &Dropdown.inline_dropdown/1

  def imports, do: [{Noora.Menu, [menu_item: 1]}, {Noora.Icon, [category: 1, chevron_right: 1]}]

  def variations do
    [
      %Variation{
        id: :default,
        attributes: %{
          label: "Inline Dropdown"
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
          label: "Inline Dropdown",
          disabled: true
        }
      },
      %Variation{
        id: :item_icons,
        attributes: %{
          label: "Inline dropdown with item icons"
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
        description: "Inline dropdown with icon",
        attributes: %{
          label: "Options"
        },
        slots: [
          """
          <:icon><.category /></:icon>
          <.menu_item value="1" label="Item 1"/>
          <.menu_item value="2" label="Item 2"/>
          <.menu_item value="3" label="Item 3"/>
          """
        ]
      },
      %Variation{
        id: :with_secondary_text,
        description: "Inline dropdown with secondary_text in items",
        attributes: %{
          label: "Options"
        },
        slots: [
          """
          <.menu_item value="1" label="Item 1" sublabel="Foo"/>
          <.menu_item value="2" label="Item 2" sublabel="Bar"/>
          <.menu_item value="3" label="Item 3" sublabel="Baz"/>
          """
        ]
      }
    ]
  end
end