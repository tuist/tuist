defmodule AtlasWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use AtlasWeb, :html
  use Noora

  import AtlasWeb.CoreComponents, only: []

  alias AtlasWeb.DashboardNavigation
  alias Phoenix.LiveView.JS

  embed_templates "layouts/*"

  attr :flash, :map, required: true
  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <div data-part="app-content">
      <.flash_group flash={@flash} />
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :item, :map, required: true
  attr :selected_path, :string, required: true

  defp navigation_item(assigns) do
    ~H"""
    <.sidebar_item
      id={@item.id}
      label={@item.title}
      icon={@item.icon}
      navigate={@item.path}
      selected={DashboardNavigation.pathname(@item) == @selected_path}
    />
    """
  end

  attr :flash, :map, required: true

  @doc """
  Says why `AtlasWeb.EventScopes` refused an action. It has its own flash key because
  dashboard pages choose where to show their `:info` and `:error` flashes, and some
  show none.
  """
  def refusal(assigns) do
    ~H"""
    <div :if={message = Phoenix.Flash.get(@flash, :refused)} data-part="refusal" role="alert">
      <%!-- Clears the flash on the server. `dismissible` only hides the element, which would hide the next refusal too. --%>
      <.alert id="flash-refused" type="secondary" status="error" size="small" title={message}>
        <:action>
          <.dismiss_icon
            size="small"
            data-part="dismiss-refusal"
            phx-click={JS.push("lv:clear-flash", value: %{key: "refused"})}
          />
        </:action>
      </.alert>
    </div>
    """
  end

  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.alert
        :if={Phoenix.Flash.get(@flash, :info)}
        id="flash-info"
        type="secondary"
        status="success"
        size="small"
        title={Phoenix.Flash.get(@flash, :info)}
        dismissible
      />
      <.alert
        :if={Phoenix.Flash.get(@flash, :error)}
        id="flash-error"
        type="secondary"
        status="error"
        size="small"
        title={Phoenix.Flash.get(@flash, :error)}
        dismissible
      />

      <.alert
        id="client-error"
        type="secondary"
        status="warning"
        size="small"
        title={gettext("Connection lost. Attempting to reconnect...")}
        phx-disconnected={
          JS.show(to: ".phx-client-error #client-error") |> JS.remove_attribute("hidden")
        }
        phx-connected={JS.hide(to: "#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      />

      <.alert
        id="server-error"
        type="secondary"
        status="error"
        size="small"
        title={gettext("Something went wrong. Attempting to reconnect...")}
        phx-disconnected={
          JS.show(to: ".phx-server-error #server-error") |> JS.remove_attribute("hidden")
        }
        phx-connected={JS.hide(to: "#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      />
    </div>
    """
  end
end
