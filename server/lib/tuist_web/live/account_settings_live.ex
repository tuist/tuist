defmodule TuistWeb.AccountSettingsLive do
  @moduledoc false
  use TuistWeb, :live_view
  use Noora

  import Phoenix.Component

  alias Phoenix.HTML.Form
  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AccountCacheEndpoint
  alias Tuist.Authorization
  alias Tuist.Locale, as: SharedLocale
  alias TuistWeb.Errors.UnauthorizedError

  @impl true
  def mount(_params, _uri, %{assigns: %{selected_account: selected_account, current_user: current_user}} = socket) do
    if Authorization.authorize(:account_update, current_user, selected_account) != :ok and
         not own_deleted_organization?(current_user, selected_account) do
      raise UnauthorizedError,
            dgettext("dashboard_account", "You are not authorized to perform this action.")
    end

    can_delete? = Authorization.authorize(:account_delete, current_user, selected_account) == :ok
    can_change_cache? = Authorization.authorize(:account_cache_settings_update, current_user, selected_account) == :ok
    rename_account_form = to_form(Account.update_changeset(selected_account, %{}))
    delete_organization_form = confirmation_form("delete-organization")
    delete_user_form = confirmation_form("delete-user")
    region_form = to_form(Account.update_changeset(selected_account, %{region: Atom.to_string(selected_account.region)}))
    add_cache_endpoint_form = to_form(AccountCacheEndpoint.create_changeset(%{}))
    cache_endpoints = Accounts.list_account_cache_endpoints(selected_account)
    cache_endpoints_visible? = can_change_cache? and Accounts.custom_cache_endpoints_available?(selected_account)

    preferred_locale_form =
      to_form(%{"preferred_locale" => current_user.preferred_locale || "browser"})

    socket =
      socket
      |> assign(rename_account_form: rename_account_form)
      |> assign(delete_organization_form: delete_organization_form)
      |> assign(delete_user_form: delete_user_form)
      |> assign(region_form: region_form)
      |> assign(add_cache_endpoint_form: add_cache_endpoint_form)
      |> assign(cache_endpoints: cache_endpoints)
      |> assign(can_delete?: can_delete?, cache_endpoints_visible?: cache_endpoints_visible?)
      |> assign(preferred_locale_form: preferred_locale_form)
      |> assign(:head_title, "#{dgettext("dashboard_account", "Settings")} · #{selected_account.name} · Tuist")

    {:ok, socket}
  end

  @personal_events ~w(
    rename_account close-rename-account-modal
    delete_user close-delete-user-modal
    select_preferred_locale
  )

  @impl true
  def handle_event(
        event,
        _params,
        %{assigns: %{selected_account: %Account{organization_deleted_at: %DateTime{}}}} = socket
      )
      when event not in @personal_events do
    {:noreply, socket}
  end

  def handle_event("rename_account", params, %{assigns: %{selected_account: selected_account}} = socket) do
    %{"account" => %{"name" => name}} = params

    if not manages_user?(socket.assigns.current_user, selected_account) do
      raise UnauthorizedError,
            dgettext("dashboard_account", "You are not authorized to perform this action.")
    end

    case Accounts.update_account(selected_account, %{name: name}) do
      {:ok, account} ->
        socket = push_navigate(socket, to: ~p"/#{account.name}/settings")

        {:noreply, socket}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, rename_account_form: to_form(changeset))}

      _error ->
        {:noreply, socket}
    end
  end

  def handle_event("close-rename-organization-modal", _, socket) do
    socket = push_event(socket, "close-modal", %{id: "rename-organization-modal"})

    {:noreply, socket}
  end

  def handle_event("delete_organization", %{"name" => name} = _params, %{assigns: %{selected_account: account}} = socket) do
    authorize!(socket, :account_delete)

    socket =
      if name == account.name do
        {:ok, organization} = Accounts.get_organization_by_id(account.organization_id)

        Accounts.delete_organization!(organization)

        push_navigate(socket, to: ~p"/")
      else
        assign(socket, delete_organization_form: confirmation_form("delete-organization"))
      end

    {:noreply, socket}
  end

  def handle_event("close-delete-organization-modal", _, socket) do
    socket =
      socket
      |> push_event("close-modal", %{id: "delete-organization-modal"})
      |> assign(delete_organization_form: confirmation_form("delete-organization"))

    {:noreply, socket}
  end

  def handle_event("close-rename-account-modal", _, socket) do
    socket = push_event(socket, "close-modal", %{id: "rename-account-modal"})

    {:noreply, socket}
  end

  def handle_event("delete_user", %{"name" => name} = _params, %{assigns: %{selected_account: account}} = socket) do
    socket =
      if name == account.name and manages_user?(socket.assigns.current_user, account) do
        case account.user_id |> Accounts.get_user_by_id() |> Accounts.delete_user() do
          {:ok, _} ->
            push_navigate(socket, to: ~p"/")

          {:error, :organization_has_members} ->
            socket
            |> push_event("close-modal", %{id: "delete-user-modal"})
            |> put_flash(:error, dgettext("dashboard_account", "Remove the other members before deleting your account."))
        end
      else
        assign(socket, delete_user_form: confirmation_form("delete-user"))
      end

    {:noreply, socket}
  end

  def handle_event("close-delete-user-modal", _, socket) do
    socket =
      socket
      |> push_event("close-modal", %{id: "delete-user-modal"})
      |> assign(delete_user_form: confirmation_form("delete-user"))

    {:noreply, socket}
  end

  def handle_event(
        "select_preferred_locale",
        %{"value" => [value]},
        %{assigns: %{current_user: current_user, selected_account: selected_account}} = socket
      ) do
    preferred_locale = if value == "browser", do: nil, else: value

    {:ok, _user} = Accounts.update_user_preferred_locale(current_user, preferred_locale)

    {:noreply, push_navigate(socket, to: ~p"/#{selected_account.name}/settings")}
  end

  def handle_event("select_region", %{"value" => [value]}, %{assigns: %{selected_account: selected_account}} = socket) do
    region = if is_atom(value), do: value, else: String.to_existing_atom(value)

    {:ok, account} = Accounts.update_account(selected_account, %{region: region})
    region_form = to_form(Account.update_changeset(account, %{region: Atom.to_string(account.region)}))

    socket =
      socket
      |> assign(selected_account: account)
      |> assign(region_form: region_form)

    {:noreply, socket}
  end

  def handle_event(
        "create_cache_endpoint",
        %{"account_cache_endpoint" => %{"url" => url}},
        %{assigns: %{selected_account: selected_account}} = socket
      ) do
    authorize!(socket, :account_cache_settings_update)

    case Accounts.create_account_cache_endpoint(selected_account, %{url: url}) do
      {:ok, _endpoint} ->
        cache_endpoints = Accounts.list_account_cache_endpoints(selected_account)
        add_cache_endpoint_form = to_form(AccountCacheEndpoint.create_changeset(%{}))

        socket =
          socket
          |> assign(cache_endpoints: cache_endpoints)
          |> assign(add_cache_endpoint_form: add_cache_endpoint_form)
          |> push_event("close-modal", %{id: "add-cache-endpoint-modal"})

        {:noreply, socket}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, add_cache_endpoint_form: to_form(changeset))}
    end
  end

  def handle_event("delete_cache_endpoint", %{"id" => endpoint_id}, socket) do
    case delete_cache_endpoint(socket, endpoint_id) do
      {:ok, cache_endpoints} ->
        {:noreply, assign(socket, cache_endpoints: cache_endpoints)}

      :error ->
        {:noreply, socket}
    end
  end

  def handle_event("confirm_delete_last_cache_endpoint", %{"id" => endpoint_id}, socket) do
    case delete_cache_endpoint(socket, endpoint_id) do
      {:ok, cache_endpoints} ->
        socket =
          socket
          |> assign(cache_endpoints: cache_endpoints)
          |> push_event("close-modal", %{id: "delete-endpoint-#{endpoint_id}-modal"})

        {:noreply, socket}

      :error ->
        {:noreply, socket}
    end
  end

  def handle_event("close-delete-endpoint-modal-" <> endpoint_id, _, socket) do
    socket = push_event(socket, "close-modal", %{id: "delete-endpoint-#{endpoint_id}-modal"})

    {:noreply, socket}
  end

  def handle_event("close-add-cache-endpoint-modal", _, socket) do
    add_cache_endpoint_form = to_form(AccountCacheEndpoint.create_changeset(%{}))

    socket =
      socket
      |> push_event("close-modal", %{id: "add-cache-endpoint-modal"})
      |> assign(add_cache_endpoint_form: add_cache_endpoint_form)

    {:noreply, socket}
  end

  def handle_event(
        "toggle_custom_cache_endpoints",
        %{"checked" => checked},
        %{assigns: %{selected_account: selected_account}} = socket
      ) do
    authorize!(socket, :account_cache_settings_update)

    {:ok, updated_account} =
      Accounts.update_account(selected_account, %{custom_cache_endpoints_enabled: checked})

    {:noreply, assign(socket, selected_account: updated_account)}
  end

  # The page opens for anyone who may change the account's settings; deleting
  # it and its cache endpoints take permissions of their own.
  defp authorize!(%{assigns: %{current_user: user, selected_account: account}}, action) do
    if Authorization.authorize(action, user, account) != :ok do
      raise UnauthorizedError,
            dgettext("dashboard_account", "You are not authorized to perform this action.")
    end
  end

  # Both deletions ask for the name, on the same page when the organization is
  # also a person's account, so each input needs its own ID.
  defp confirmation_form(id), do: to_form(%{"name" => ""}, id: id)

  # Nobody holds a permission on what is left of the account, but its person
  # still has a username, a language and a sign-in to manage or delete.
  defp own_deleted_organization?(user, account),
    do: Accounts.organization_deleted?(account) and account.user_id == user.id

  # Other admins of an organization that is also a person's account can delete
  # the organization, but must not rename or delete the person.
  defp manages_user?(user, account),
    do: is_nil(account.user_id) or is_nil(account.organization_id) or account.user_id == user.id

  defp delete_cache_endpoint(socket, endpoint_id) do
    authorize!(socket, :account_cache_settings_update)
    selected_account = socket.assigns.selected_account

    with endpoint when not is_nil(endpoint) <- Accounts.get_account_cache_endpoint(selected_account, endpoint_id),
         {:ok, _} <- Accounts.delete_account_cache_endpoint(endpoint) do
      {:ok, Accounts.list_account_cache_endpoints(selected_account)}
    else
      _ -> :error
    end
  end

  attr(:rename_account_form, Form, required: true)

  def username_section(assigns) do
    ~H"""
    <.card_section data-part="rename-card-section">
      <div data-part="header">
        <span data-part="title">
          {dgettext("dashboard_account", "Update username")}
        </span>
        <span data-part="subtitle">
          {dgettext(
            "dashboard_account",
            "Updating your username can have unintended consequences."
          )}
        </span>
      </div>
      <div data-part="content">
        <.form
          data-part="form"
          for={@rename_account_form}
          id="rename-account"
          phx-submit="rename_account"
        >
          <.modal
            id="rename-account-modal"
            title={dgettext("dashboard_account", "Update your username?")}
            header_size="large"
            on_dismiss="close-rename-account-modal"
          >
            <:trigger :let={attrs}>
              <.button
                label={dgettext("dashboard_account", "Update username")}
                variant="destructive"
                size="medium"
                {attrs}
              />
            </:trigger>
            <.content_divider />
            <.alert
              status="error"
              type="secondary"
              size="small"
              title={dgettext("dashboard_account", "Renaming can have unexpected consequences")}
            />
            <.text_input
              field={@rename_account_form[:name]}
              type="basic"
              placeholder={dgettext("dashboard_account", "Username")}
            />
            <.content_divider />
            <:footer>
              <.modal_footer>
                <:action>
                  <.button
                    type="reset"
                    label={dgettext("dashboard_account", "Cancel")}
                    variant="secondary"
                    phx-click="close-rename-account-modal"
                  />
                </:action>
                <:action>
                  <.button
                    type="submit"
                    label={dgettext("dashboard_account", "Rename")}
                    variant="destructive"
                  />
                </:action>
              </.modal_footer>
            </:footer>
          </.modal>
        </.form>
      </div>
    </.card_section>
    """
  end

  attr(:preferred_locale_form, :any, required: true)

  def preferred_locale_section(assigns) do
    languages = [%{code: "browser", label: dgettext("dashboard_account", "Browser default")} | SharedLocale.languages()]
    assigns = assign(assigns, :languages, languages)

    ~H"""
    <.card_section data-part="dashboard-language-card-section">
      <div data-part="header">
        <span data-part="title">
          {dgettext("dashboard_account", "Dashboard language")}
        </span>
        <span data-part="subtitle">
          {dgettext("dashboard_account", "Choose your preferred dashboard language.")}
        </span>
      </div>
      <div data-part="content">
        <label data-part="select-label">
          {dgettext("dashboard_account", "Language")}
        </label>
        <.select
          id="dashboard-language-selection"
          field={@preferred_locale_form[:preferred_locale]}
          label={dgettext("dashboard_account", "Language")}
          on_value_change="select_preferred_locale"
        >
          <:item
            :for={lang <- @languages}
            value={lang.code}
            label={
              if Map.has_key?(lang, :native), do: "#{lang.native} (#{lang.label})", else: lang.label
            }
            icon="language"
          />
        </.select>
      </div>
    </.card_section>
    """
  end

  attr(:region_form, Form, required: true)
  attr(:selected_account, Account, required: true)

  def region_selection_section(assigns) do
    ~H"""
    <.card_section data-part="region-card-section">
      <div data-part="header">
        <span data-part="title">
          {dgettext("dashboard_account", "Storage region")}
        </span>
        <span data-part="subtitle">
          {dgettext(
            "dashboard_account",
            "Choose where your artifacts, like module cache binaries, are stored for legal compliance."
          )}
        </span>
      </div>
      <div data-part="content">
        <label data-part="select-label">
          {dgettext("dashboard_account", "Select region")}
        </label>
        <.select
          id="region-selection"
          field={@region_form[:region]}
          label={dgettext("dashboard_account", "Region")}
          on_value_change="select_region"
        >
          <:item value="all" label={dgettext("dashboard_account", "All regions")} icon="world" />
          <:item value="europe" label={dgettext("dashboard_account", "Europe")} icon="world" />
          <:item value="usa" label={dgettext("dashboard_account", "United States")} icon="world" />
        </.select>
      </div>
    </.card_section>
    """
  end

  attr(:cache_endpoints, :list, required: true)
  attr(:add_cache_endpoint_form, Form, required: true)
  attr(:custom_cache_endpoints_enabled, :boolean, required: true)

  def cache_endpoints_section(assigns) do
    ~H"""
    <.card_section data-part="cache-endpoints-card-section">
      <div data-part="header">
        <div data-part="toggle-row">
          <.toggle
            id={"custom-cache-endpoints-toggle-#{@custom_cache_endpoints_enabled}"}
            checked={@custom_cache_endpoints_enabled}
            data-on-checked-change="toggle_custom_cache_endpoints"
          />
          <span data-part="title">
            {dgettext("dashboard_account", "Cache endpoints")}
          </span>
        </div>
        <span data-part="subtitle">
          {dgettext(
            "dashboard_account",
            "Configure custom cache endpoints for self-hosted cache setups. When enabled, Tuist will read from and write to these endpoints instead of the default Tuist-hosted cache."
          )}
        </span>
      </div>
      <div data-part="button-container">
        <.form
          for={@add_cache_endpoint_form}
          id="add-cache-endpoint-form"
          phx-submit="create_cache_endpoint"
        >
          <.modal
            id="add-cache-endpoint-modal"
            title={dgettext("dashboard_account", "Add cache endpoint")}
            header_size="large"
            on_dismiss="close-add-cache-endpoint-modal"
          >
            <:trigger :let={attrs}>
              <.button
                id={"add-cache-endpoint-button-#{@custom_cache_endpoints_enabled}"}
                label={dgettext("dashboard_account", "Add endpoint")}
                variant="secondary"
                size="medium"
                disabled={!@custom_cache_endpoints_enabled}
                type="button"
                {attrs}
              />
            </:trigger>
            <.content_divider />
            <div data-part="modal-content">
              <.text_input
                field={@add_cache_endpoint_form[:url]}
                type="basic"
                label={dgettext("dashboard_account", "Endpoint URL")}
                placeholder="https://cache.example.com"
              />
            </div>
            <.content_divider />
            <:footer>
              <.modal_footer>
                <:action>
                  <.button
                    type="reset"
                    label={dgettext("dashboard_account", "Cancel")}
                    variant="secondary"
                    phx-click="close-add-cache-endpoint-modal"
                  />
                </:action>
                <:action>
                  <.button
                    type="submit"
                    label={dgettext("dashboard_account", "Add")}
                    variant="primary"
                  />
                </:action>
              </.modal_footer>
            </:footer>
          </.modal>
        </.form>
      </div>
      <div :if={@custom_cache_endpoints_enabled || !Enum.empty?(@cache_endpoints)} data-part="content">
        <.alert
          :if={!@custom_cache_endpoints_enabled}
          status="information"
          type="secondary"
          size="small"
          title={
            dgettext(
              "dashboard_account",
              "Custom cache endpoints are disabled. Tuist will use the default Tuist-hosted cache."
            )
          }
        />
        <.alert
          :if={@custom_cache_endpoints_enabled and Enum.empty?(@cache_endpoints)}
          status="information"
          type="secondary"
          size="small"
          title={
            dgettext(
              "dashboard_account",
              "No custom cache endpoints configured. Tuist will use the default Tuist-hosted cache until endpoints are added."
            )
          }
        />
        <.table
          :if={@custom_cache_endpoints_enabled and not Enum.empty?(@cache_endpoints)}
          id="cache-endpoints-table"
          rows={@cache_endpoints}
        >
          <:col :let={endpoint} label={dgettext("dashboard_account", "URL")}>
            <.text_cell label={endpoint.url} />
          </:col>
          <:col :let={endpoint} label="">
            <%= if length(@cache_endpoints) == 1 do %>
              <.modal
                id={"delete-endpoint-#{endpoint.id}-modal"}
                title={dgettext("dashboard_account", "Delete last cache endpoint?")}
                header_size="large"
                on_dismiss={"close-delete-endpoint-modal-#{endpoint.id}"}
              >
                <:trigger :let={attrs}>
                  <.button
                    type="button"
                    label={dgettext("dashboard_account", "Delete")}
                    variant="destructive"
                    size="small"
                    {attrs}
                  />
                </:trigger>
                <.content_divider />
                <div data-part="content">
                  <.alert
                    status="warning"
                    type="secondary"
                    size="small"
                    title={
                      dgettext(
                        "dashboard_account",
                        "Removing the last custom cache endpoint will switch your organization back to Tuist-hosted caching. This affects all builds across your organization."
                      )
                    }
                  />
                </div>
                <.content_divider />
                <:footer>
                  <.modal_footer>
                    <:action>
                      <.button
                        type="button"
                        label={dgettext("dashboard_account", "Cancel")}
                        variant="secondary"
                        phx-click={"close-delete-endpoint-modal-#{endpoint.id}"}
                      />
                    </:action>
                    <:action>
                      <.button
                        type="button"
                        label={dgettext("dashboard_account", "Delete")}
                        variant="destructive"
                        phx-click="confirm_delete_last_cache_endpoint"
                        phx-value-id={endpoint.id}
                      />
                    </:action>
                  </.modal_footer>
                </:footer>
              </.modal>
            <% else %>
              <.button
                type="button"
                label={dgettext("dashboard_account", "Delete")}
                variant="destructive"
                size="small"
                phx-click="delete_cache_endpoint"
                phx-value-id={endpoint.id}
              />
            <% end %>
          </:col>
        </.table>
      </div>
    </.card_section>
    """
  end
end
