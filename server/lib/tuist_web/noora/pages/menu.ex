defmodule TuistWeb.Noora.Pages.Menu do
  @moduledoc false
  use TuistWeb.Noora.Page,
    title: "Menu",
    description:
      "A list of actions or links that opens from a trigger. Every trigger opens the same menu, so items look and behave the same everywhere: Dropdown, Button dropdown, Select, Filter, and Breadcrumbs list these items too.",
    components: [{Noora.Menu, :menu}, {Noora.Menu, :menu_item}, {Noora.Menu, :menu_separator}],
    guidelines: [
      "Use a menu for actions on one thing, such as a project or a run. Keep it to about ten items.",
      "Write labels as a verb and a noun in sentence case, such as Rename project. Add … only when the item opens a dialog.",
      "Put destructive items last, after a separator, with a specific label such as Delete project.",
      "Give an item either a 16px `icon` or a 20px `image` (an avatar or a logo). Keep leading content consistent within a menu so labels line up.",
      "Use `sublabel` for a short qualifier and `description` for a sentence. A description makes the item two lines tall.",
      "Mark the current choice with `selected`. It shows a check at the end of the item; it highlights like any other item only when hovered or reached with the keyboard.",
      "Use `checked` for options people pick several of, such as visible columns. Items toggle as they're chosen, keep the menu open, and send `on_select` with the new `checked`.",
      "Disable items that aren't available instead of hiding them, so the menu keeps its shape. Keyboard navigation skips them.",
      "For a row that needs its own layout, such as a chart legend entry with a colored dot and a value, put it in the item's inner block instead of `label`.",
      "Long labels truncate. Use `truncate=\"middle\"` for identifiers such as schemes, branches, and project names, so both ends stay readable; keep the default end truncation for actions."
    ]

  example "Default",
    description: "Choosing an item sends `on_select` with its `value` and closes the menu. Destructive items go last." do
    ~H"""
    <.dropdown id="menu-default" label="Actions">
      <.menu_item value="rename" label="Rename project" />
      <.menu_item value="duplicate" label="Duplicate project" />
      <.menu_item value="transfer" label="Transfer project…" />
      <.menu_separator />
      <.menu_item value="delete" label="Delete project" variant="destructive" />
    </.dropdown>
    """
  end

  example "Dots",
    description:
      "An `icon_only` dropdown with a dots icon opens the menu, for overflow actions on a row or card. The `label` names it for screen readers." do
    ~H"""
    <.dropdown id="menu-dots" label="More actions" icon_only>
      <:icon><.dots_vertical /></:icon>
      <.menu_item value="logs" label="View build logs" />
      <.menu_item value="runs" label="View test runs" />
      <.menu_item value="analytics" label="View analytics" />
    </.dropdown>
    """
  end

  example "Disabled items",
    description: "Disabled items stay in place and keyboard navigation skips them, including destructive ones." do
    ~H"""
    <.dropdown id="menu-disabled" label="Manage">
      <.menu_item value="invite" label="Invite member" />
      <.menu_item value="transfer" label="Transfer ownership" sublabel="Admins only" disabled />
      <.menu_separator />
      <.menu_item value="remove" label="Remove member" variant="destructive" disabled />
    </.dropdown>
    """
  end

  example "Link items", description: "`href`, `navigate`, or `patch` turn an item into a link." do
    ~H"""
    <.dropdown id="menu-links" label="Help">
      <.menu_item value="docs" label="Documentation" href="https://docs.tuist.dev" target="_blank" />
      <.menu_item value="changelog" label="Changelog" href="#link-items" />
      <.menu_item value="status" label="Status" href="https://status.tuist.dev" target="_blank" />
    </.dropdown>
    """
  end

  example "Prefix and suffix",
    description: "A 16px `icon` or 20px `image` before the label, and `extra` content such as a badge after it." do
    ~H"""
    <.dropdown id="menu-prefix-icons" label="Edit">
      <.menu_item value="rename" label="Rename">
        <:icon><.pencil /></:icon>
      </.menu_item>
      <.menu_item value="copy" label="Copy link">
        <:icon><.copy /></:icon>
      </.menu_item>
      <.menu_item value="runners" label="Runners">
        <:icon><.settings /></:icon>
        <:extra><.badge label="New" color="primary" style="light-fill" /></:extra>
      </.menu_item>
    </.dropdown>
    <.dropdown id="menu-prefix-images" label="ios-app">
      <.menu_item value="ios-app" label="ios-app" truncate="middle" selected>
        <:image><img src="/images/build-systems/xcode.png" alt="" /></:image>
      </.menu_item>
      <.menu_item value="android-app" label="android-app" truncate="middle">
        <:image><img src="/images/build-systems/gradle.png" alt="" /></:image>
      </.menu_item>
      <.menu_item value="server" label="server" truncate="middle">
        <:image><img src="/images/build-systems/mix.png" alt="" /></:image>
      </.menu_item>
    </.dropdown>
    """
  end

  example "Shortcuts", description: "Put a shortcut key in `extra` to show how to reach the action from the keyboard." do
    ~H"""
    <.dropdown id="menu-shortcuts" label="File">
      <.menu_item value="new" label="New project">
        <:extra>
          <.shortcut_key size="small">⌘N</.shortcut_key>
        </:extra>
      </.menu_item>
      <.menu_item value="search" label="Search">
        <:extra>
          <.shortcut_key size="small">⌘K</.shortcut_key>
        </:extra>
      </.menu_item>
      <.menu_item value="settings" label="Settings">
        <:extra>
          <.shortcut_key size="small">⌘,</.shortcut_key>
        </:extra>
      </.menu_item>
    </.dropdown>
    """
  end

  example "Checkbox items",
    description:
      "`checked` makes an item a checkbox for choosing several options. Items toggle in place and the menu stays open while people toggle.",
    layout: :start do
    ~H"""
    <.dropdown id="menu-checkboxes" label="Status, Duration">
      <.menu_item value="status" label="Status" checked={true} />
      <.menu_item value="duration" label="Duration" checked={true} />
      <.menu_item value="branch" label="Branch" checked={false} />
      <.menu_item value="ran-by" label="Ran by" checked={false} />
    </.dropdown>
    <.dropdown id="menu-checkbox-icons" label="iOS, watchOS">
      <.menu_item value="ios" label="iOS" checked={true}>
        <:icon><.device_mobile /></:icon>
      </.menu_item>
      <.menu_item value="macos" label="macOS" checked={false}>
        <:icon><.device_desktop /></:icon>
      </.menu_item>
      <.menu_item value="watchos" label="watchOS" checked={true}>
        <:icon><.device_watch /></:icon>
      </.menu_item>
    </.dropdown>
    """
  end

  example "Selected",
    description: "`selected` marks the current choice with a check, for menus that pick one option." do
    ~H"""
    <.dropdown id="menu-selected" label="Last 7 days">
      <.menu_item value="24h" label="Last 24 hours" />
      <.menu_item value="7d" label="Last 7 days" selected />
      <.menu_item value="30d" label="Last 30 days" />
    </.dropdown>
    """
  end

  example "Descriptions",
    description:
      "A `sublabel` qualifies the label; a `description` adds a second line. In a button dropdown, the main button runs the action and the chevron opens the menu." do
    ~H"""
    <.button_dropdown id="menu-descriptions" label="Copy page">
      <:icon_left>
        <.icon
          id="menu-descriptions-copy"
          name="copy"
          active_name="check"
          transition="crossfade_scale"
          watch="[data-part='main-button']"
          active_state="copied"
        />
      </:icon_left>
      <.menu_item value="markdown" label="Copy as Markdown" sublabel="LLMs">
        <:icon><.copy /></:icon>
      </.menu_item>
      <.menu_item
        value="view"
        label="View as Markdown"
        description="Open this page as plain text in a new tab."
      >
        <:icon><.external_link /></:icon>
      </.menu_item>
    </.button_dropdown>
    """
  end
end
