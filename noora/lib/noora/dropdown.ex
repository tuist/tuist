defmodule Noora.Dropdown do
  @moduledoc """
  Renders a customizable dropdown component with a trigger, menu, and item options, supporting icons, labels, and event handling.

  ## Example

  ```elixir
  <.dropdown id="menu" label="Options">
    <.menu_item value="edit" label="Edit" navigate="/edit" />
    <.menu_item value="delete" label="Delete" on_click="delete" />
  </.dropdown>
  ```

  `dropdown/1` and `inline_dropdown/1` are built on `Noora.Menu`: their list
  is the menu's panel, their items are `Noora.Menu.menu_item/1` and
  `Noora.Menu.menu_separator/1`, and they open, close, and turn their chevron
  with the menu's animations. Checkbox items toggle in place and keep the
  menu open.
  """
  use Phoenix.Component

  import Noora.Button
  import Noora.Icon
  import Noora.Utils

  attr(:id, :string, required: true, doc: "Unique identifier for the dropdown component")
  attr(:label, :string, default: nil, doc: "Main text displayed in the dropdown trigger")

  attr(:size, :string,
    values: ~w(medium large),
    default: "large",
    doc: "The size of the dropdown trigger"
  )

  attr(:secondary_text, :string,
    default: nil,
    doc: "Secondary text displayed to the left of the main label"
  )

  attr(:icon_only, :boolean, default: false, doc: "Whether the dropdown trigger is icon-only")

  attr(:hint, :string, default: nil, doc: "Hint text for the dropdown")

  attr(:disabled, :boolean, default: nil, doc: "Whether the dropdown is disabled")

  attr(:on_open_change, :string, default: nil, doc: "Event handler for when the dropdown opens")

  attr(:on_highlight_change, :string,
    default: nil,
    doc: "Event handler for when the highlighted option changes"
  )

  attr(:on_select, :string, default: nil, doc: "Event handler for when an option is selected")

  attr(:on_escape_key_down, :string,
    default: nil,
    doc: "Event handler for when the escape key is pressed"
  )

  attr(:on_pointer_down_outside, :string,
    default: nil,
    doc: "Event handler for when the pointer is pressed outside the dropdown"
  )

  attr(:on_focus_outside, :string,
    default: nil,
    doc: "Function called when the focus is moved outside the component"
  )

  attr(:on_interact_outside, :string,
    default: nil,
    doc: "Function called when an interaction happens outside the component"
  )

  attr(:close_on_select, :boolean,
    default: true,
    doc: "Whether to close the dropdown when an item is selected"
  )

  attr(:rest, :global, doc: "Additional HTML attributes")

  slot(:icon, doc: "Icon to be rendered in the dropdown trigger")
  slot(:search, doc: "Search input to be rendered at the top of the dropdown menu (outside scroll area)")
  slot(:inner_block, doc: "Content to be rendered inside the dropdown menu")

  def dropdown(assigns) do
    ~H"""
    <.portal id={@id <> "-content-portal"} target={"#" <> @id <> "-content-target"}>
      {render_slot(@inner_block)}
    </.portal>
    <.portal :if={!@icon_only} id={@id <> "-label-portal"} target={"#" <> @id <> "-label-target"}>
      {@label}
    </.portal>
    <.portal
      :if={!@icon_only and has_slot_content?(@icon, assigns)}
      id={@id <> "-icon-portal"}
      target={"#" <> @id <> "-icon-target"}
    >
      {render_slot(@icon)}
    </.portal>
    <div
      id={@id}
      class="noora-dropdown noora-menu"
      phx-hook="NooraDropdown"
      phx-update="ignore"
      data-size={@size}
      data-disabled={@disabled}
      data-loop-focus
      data-typeahead
      data-close-on-select={to_string(@close_on_select)}
      data-on-open-change={@on_open_change}
      data-on-highlight-change={@on_highlight_change}
      data-on-select={@on_select}
      data-on-escape-key-down={@on_escape_key_down}
      data-on-pointer-down-outside={@on_pointer_down_outside}
      data-on-focus-outside={@on_focus_outside}
      data-on-interact-outside={@on_interact_outside}
      {@rest}
    >
      <button :if={!@icon_only} data-part="trigger" disabled={@disabled} type="button">
        <div data-part="label-wrapper">
          <div :if={has_slot_content?(@icon, assigns)} data-part="icon">
            <span id={@id <> "-icon-target"}></span>
          </div>
          <span :if={@secondary_text} data-part="secondary-text">
            {@secondary_text}
          </span>
          <span data-part="label"><span id={@id <> "-label-target"}></span></span>
        </div>
        <div data-part="indicator">
          <div>
            <.icon
              id={@id <> "-indicator"}
              name="chevron_down"
              active_name="chevron_up"
              transition="crossfade_rotate"
              active_state="open"
            />
          </div>
        </div>
      </button>
      <.button
        :if={@icon_only}
        data-part="trigger"
        variant="secondary"
        size="large"
        icon_only
        disabled={@disabled}
        type="button"
        aria-label={@label}
      >
        {render_slot(@icon)}
      </.button>
      <div data-part="positioner">
        <div class="noora-dropdown-content noora-menu-panel" data-part="content">
          <div :if={has_slot_content?(@search, assigns)} data-part="search">
            {render_slot(@search)}
          </div>
          <div id={@id <> "-content-target"} data-part="items"></div>
        </div>
      </div>
      <span :if={@hint} data-part="hint">
        <.info_circle />
        <span>{@hint}</span>
      </span>
    </div>
    """
  end

  attr(:id, :string, required: true, doc: "Unique identifier for the dropdown component")
  attr(:label, :string, default: nil, doc: "Main text displayed in the dropdown trigger")
  attr(:size, :string, values: ~w(small large), default: "small", doc: "The size of the inline dropdown trigger")

  attr(:disabled, :boolean, default: nil, doc: "Whether the dropdown is disabled")

  attr(:on_open_change, :string, default: nil, doc: "Event handler for when the dropdown opens")

  attr(:on_highlight_change, :string,
    default: nil,
    doc: "Event handler for when the highlighted option changes"
  )

  attr(:on_select, :string, default: nil, doc: "Event handler for when an option is selected")

  attr(:on_escape_key_down, :string,
    default: nil,
    doc: "Event handler for when the escape key is pressed"
  )

  attr(:on_pointer_down_outside, :string,
    default: nil,
    doc: "Event handler for when the pointer is pressed outside the dropdown"
  )

  attr(:on_focus_outside, :string,
    default: nil,
    doc: "Function called when the focus is moved outside the component"
  )

  attr(:on_interact_outside, :string,
    default: nil,
    doc: "Function called when an interaction happens outside the component"
  )

  slot(:icon, doc: "Icon to be rendered in the dropdown trigger")
  slot(:inner_block, doc: "Content to be rendered inside the dropdown menu")

  attr(:rest, :global, doc: "Additional HTML attributes")

  def inline_dropdown(assigns) do
    ~H"""
    <div
      id={@id}
      class="noora-inline-dropdown noora-menu"
      phx-hook="NooraDropdown"
      data-size={@size}
      data-disabled={@disabled}
      data-loop-focus
      data-close-on-select
      data-typeahead
      data-on-open-change={@on_open_change}
      data-on-highlight-change={@on_highlight_change}
      data-on-select={@on_select}
      data-on-escape-key-down={@on_escape_key_down}
      data-on-pointer-down-outside={@on_pointer_down_outside}
      data-on-focus-outside={@on_focus_outside}
      data-on-interact-outside={@on_interact_outside}
      {@rest}
    >
      <button data-part="trigger" disabled={@disabled}>
        <div :if={has_slot_content?(@icon, assigns)} data-part="icon">
          {render_slot(@icon)}
        </div>
        <span data-part="label">{@label}</span>
        <div data-part="indicator">
          <div>
            <.icon
              id={@id <> "-indicator"}
              name="chevron_down"
              active_name="chevron_up"
              transition="crossfade_rotate"
              active_state="open"
            />
          </div>
        </div>
      </button>
      <div data-part="positioner">
        <div class="noora-dropdown-content noora-menu-panel" data-part="content">
          <div data-part="items">{render_slot(@inner_block)}</div>
        </div>
      </div>
    </div>
    """
  end
end
