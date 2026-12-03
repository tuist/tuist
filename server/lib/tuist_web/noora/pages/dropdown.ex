defmodule TuistWeb.Noora.Pages.Dropdown do
  @moduledoc false
  use TuistWeb.Noora.Page,
    title: "Dropdown",
    description:
      "Opens a menu of options or actions from a trigger button. The inline dropdown uses a borderless text trigger, and the button dropdown pairs a main action with a menu of alternatives.",
    components: [
      {Noora.Dropdown, :dropdown},
      {Noora.Dropdown, :inline_dropdown},
      {Noora.ButtonDropdown, :button_dropdown},
      {Noora.Menu, :menu_item},
      {Noora.Menu, :menu_separator}
    ],
    guidelines: [
      "Keep `label` to the current value and use `secondary_text` for a prefix that names what the dropdown controls, such as `Sort by:` or `Environment:`.",
      "Use `patch` or `navigate` on items when the choice belongs in the URL, such as a sort order or a filter. Use `on_click` or `phx-click` for actions.",
      "Every dropdown lists `Noora.Menu` items: `<.menu_item>` and `<.menu_separator />`, so its list looks and behaves like every other menu.",
      "Mark the current choice with `selected`, which shows a check at the end of the item.",
      "Separate groups of items with `<.menu_separator />`, for example to set destructive actions apart.",
      "For long lists, add a `:search` slot with an input that has `data-part=\"search-input\"`. The menu filters items by label and shows No results when nothing matches.",
      "Items with `checked` render a checkbox. Choosing one toggles it in place and keeps the menu open, and the LiveView's next render of `checked` wins.",
      "Use an inline dropdown where a bordered trigger would be too heavy, such as a language switcher in a footer or a Manage menu in a card header. Its menu always closes when an item is selected.",
      "In a button dropdown, make the main button the most common action and keep the menu to variations of it, such as Copy page and View as Markdown. Extra attributes such as `phx-click` go to the main button, and `disabled` disables both parts.",
      "Set `align=\"end\"` on a button dropdown at the right edge of its container, so the menu lines up with the button's right side."
    ]

  example "Default", description: "A label, an optional `secondary_text` prefix, and the items to choose from." do
    ~H"""
    <.dropdown id="dropdown-default" label="CI" secondary_text="Environment:">
      <.menu_item value="any" label="Any" />
      <.menu_item value="ci" label="CI" selected />
      <.menu_item value="local" label="Local" />
    </.dropdown>
    """
  end

  example "Sizes", description: "Large is the default. Use medium in dense toolbars." do
    ~H"""
    <.dropdown id="dropdown-size-large" label="Ran at" secondary_text="Sort by:">
      <.menu_item value="ran-at" label="Ran at" />
      <.menu_item value="duration" label="Duration" />
      <.menu_item value="hit-rate" label="Hit rate" />
    </.dropdown>
    <.dropdown id="dropdown-size-medium" label="Ran at" secondary_text="Sort by:" size="medium">
      <.menu_item value="ran-at" label="Ran at" />
      <.menu_item value="duration" label="Duration" />
      <.menu_item value="hit-rate" label="Hit rate" />
    </.dropdown>
    """
  end

  example "With icons",
    description: "The `icon` slot adds an icon to the trigger. Items take a 16px `icon` too." do
    ~H"""
    <.dropdown id="dropdown-icons" label="Last 30 days">
      <:icon><.calendar /></:icon>
      <.menu_item value="last-7-days" label="Last 7 days">
        <:icon><.clock_hour_4 /></:icon>
      </.menu_item>
      <.menu_item value="last-30-days" label="Last 30 days" selected>
        <:icon><.clock_hour_4 /></:icon>
      </.menu_item>
      <.menu_item value="last-12-months" label="Last 12 months">
        <:icon><.clock_hour_4 /></:icon>
      </.menu_item>
    </.dropdown>
    """
  end

  example "Icon only", description: "A compact trigger for row actions in tables and cards." do
    ~H"""
    <.dropdown id="dropdown-icon-only" icon_only>
      <:icon><.dots_vertical /></:icon>
      <.menu_item value="edit" label="Edit endpoint">
        <:icon><.pencil /></:icon>
      </.menu_item>
      <.menu_item value="rotate" label="Rotate secret">
        <:icon><.reload /></:icon>
      </.menu_item>
      <.menu_separator />
      <.menu_item value="delete" label="Delete endpoint" variant="destructive">
        <:icon><.trash /></:icon>
      </.menu_item>
    </.dropdown>
    """
  end

  example "Descriptions", description: "A `description` adds a second line under the label." do
    ~H"""
    <.dropdown id="dropdown-descriptions" label="Admin">
      <.menu_item
        value="user"
        label="User"
        description="Can view projects, builds, and test runs."
      >
        <:icon><.user /></:icon>
      </.menu_item>
      <.menu_item
        value="admin"
        label="Admin"
        description="Can also manage members, billing, and tokens."
      >
        <:icon><.users /></:icon>
      </.menu_item>
    </.dropdown>
    """
  end

  example "Search", description: "A search input at the top of the menu filters long lists." do
    ~H"""
    <.dropdown id="dropdown-search" label="All schemes" secondary_text="Scheme:">
      <:search>
        <input type="text" placeholder="Search..." data-part="search-input" />
      </:search>
      <.menu_item value="all" label="All schemes" />
      <.menu_item value="App" label="App" />
      <.menu_item value="AppTests" label="AppTests" />
      <.menu_item value="AppUITests" label="AppUITests" />
      <.menu_item value="Core" label="Core" />
      <.menu_item value="CoreTests" label="CoreTests" />
      <.menu_item value="Networking" label="Networking" />
      <.menu_item value="NetworkingTests" label="NetworkingTests" />
    </.dropdown>
    """
  end

  example "Checkboxes", description: "Items with `checked` render a checkbox for choosing several options." do
    ~H"""
    <.dropdown id="dropdown-checkboxes" label="Mon, Wed, Fri">
      <.menu_item value="monday" label="Monday" checked={true} />
      <.menu_item value="tuesday" label="Tuesday" checked={false} />
      <.menu_item value="wednesday" label="Wednesday" checked={true} />
      <.menu_item value="thursday" label="Thursday" checked={false} />
      <.menu_item value="friday" label="Friday" checked={true} />
    </.dropdown>
    """
  end

  example "Inline dropdown", description: "The label shows the current value." do
    ~H"""
    <.inline_dropdown id="inline-dropdown-default" label="English">
      <.menu_item value="en" label="English" />
      <.menu_item value="es" label="Español" />
      <.menu_item value="ja" label="日本語" />
      <.menu_item value="ko" label="한국어" />
      <.menu_item value="ru" label="Русский" />
    </.inline_dropdown>
    """
  end

  example "Inline dropdown with icon", description: "The `icon` slot adds an icon before the label." do
    ~H"""
    <.inline_dropdown id="inline-dropdown-icon" label="English">
      <:icon><.language /></:icon>
      <.menu_item value="en" label="English" />
      <.menu_item value="es" label="Español" />
      <.menu_item value="ja" label="日本語" />
    </.inline_dropdown>
    """
  end

  example "Inline dropdown actions", description: "A Manage menu for actions on the content it sits next to." do
    ~H"""
    <.inline_dropdown id="inline-dropdown-actions-example" label="Manage">
      <.menu_item value="settings" label="Connection settings">
        <:icon><.settings /></:icon>
      </.menu_item>
      <.menu_item value="remove" label="Remove connection">
        <:icon><.trash /></:icon>
      </.menu_item>
    </.inline_dropdown>
    """
  end

  example "Inline dropdown disabled" do
    ~H"""
    <.inline_dropdown id="inline-dropdown-disabled-example" label="Manage" disabled>
      <.menu_item value="remove" label="Remove connection" />
    </.inline_dropdown>
    """
  end

  example "Button dropdown", description: "The main button runs the action. The trigger opens the menu." do
    ~H"""
    <.button_dropdown id="button-dropdown-default" label="Copy page">
      <.menu_item value="copy-markdown" label="Copy page" />
      <.menu_item value="view-markdown" label="View as Markdown" />
    </.button_dropdown>
    """
  end

  example "Button dropdown sizes", description: "Large is the default, and medium is the only other size." do
    ~H"""
    <.button_dropdown id="button-dropdown-medium" label="Share preview" size="medium">
      <.menu_item value="copy-link" label="Copy link" />
      <.menu_item value="show-qr-code" label="Show QR code" />
    </.button_dropdown>
    <.button_dropdown id="button-dropdown-large" label="Share preview" size="large">
      <.menu_item value="copy-link" label="Copy link" />
      <.menu_item value="show-qr-code" label="Show QR code" />
    </.button_dropdown>
    """
  end

  example "Button dropdown with icons",
    description:
      "Icons in the button and in the items make the actions easier to scan. For a copy action, give the icon `active_name=\"check\"` and set the main button's `data-state` to `copied` for a moment after copying: the copy icon swaps to a check, then back." do
    ~H"""
    <.button_dropdown id="button-dropdown-icons" label="Copy page">
      <:icon_left>
        <.icon
          id="button-dropdown-icons-copy"
          name="copy"
          active_name="check"
          transition="crossfade_scale"
          watch="[data-part='main-button']"
          active_state="copied"
        />
      </:icon_left>
      <.menu_item
        value="copy-markdown"
        label="Copy page"
        description="Copy page as Markdown for LLMs"
      >
        <:icon><.copy /></:icon>
      </.menu_item>
      <.menu_item
        value="view-markdown"
        label="View as Markdown"
        description="View this page as plain text"
      >
        <:icon><.markdown /></:icon>
        <:extra><.external_link /></:extra>
      </.menu_item>
    </.button_dropdown>
    """
  end

  example "Button dropdown menu width",
    description: "The menu opens aligned with the button's left edge, at least 150px wide or as wide as the button." do
    ~H"""
    <.button_dropdown id="button-dropdown-download" label="Download">
      <:icon_left><.download /></:icon_left>
      <.menu_item value="ipa" label="Download .ipa" />
      <.menu_item value="app" label="Download .app" />
    </.button_dropdown>
    """
  end

  example "Button dropdown disabled" do
    ~H"""
    <.button_dropdown id="button-dropdown-disabled-example" label="Retry build" disabled>
      <.menu_item value="retry-failed" label="Retry failed targets" />
      <.menu_item value="retry-all" label="Retry all targets" />
    </.button_dropdown>
    """
  end
end
