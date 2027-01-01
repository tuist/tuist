defmodule TuistWeb.VaultLive do
  @moduledoc "One vault of an account (`Tuist.Secrets`): its secrets, what receives them, and its log."
  use TuistWeb, :live_view
  use Noora

  import TuistWeb.VaultComponents

  alias Phoenix.LiveView.AsyncResult
  alias Tuist.Authorization
  alias Tuist.Checks
  alias Tuist.Secrets
  alias Tuist.Utilities.DateFormatter
  alias TuistWeb.VaultsLive

  @impl true
  def mount(%{"vault_id" => id}, _uri, %{assigns: %{selected_account: account, current_user: user}} = socket) do
    VaultsLive.authorize!(user, account)

    case Secrets.get_vault(account, id) do
      {:ok, vault} ->
        {:ok,
         socket
         |> assign(:head_title, "#{vault.name} · #{dgettext("dashboard_account", "Vaults")} · #{account.name} · Tuist")
         |> assign(:can_update, Authorization.authorize(:secrets_update, user, account) == :ok)
         |> assign(:projects, Secrets.projects(account))
         |> assign(:checks_available, Checks.available?(account))
         |> assign_repositories()
         |> assign(:vault, vault)
         |> assign(:error, nil)
         |> assign(:form_number, 0)
         |> reset_forms()}

      {:error, :vault_not_found} ->
        raise TuistWeb.Errors.NotFoundError, dgettext("dashboard_account", "Vault not found.")
    end
  end

  # GitHub answers this, and slowly for an organization with many repositories.
  defp assign_repositories(%{assigns: %{checks_available: true, can_update: true, selected_account: account}} = socket),
    do: assign_async(socket, :repositories, fn -> {:ok, %{repositories: Checks.installed_repositories(account)}} end)

  defp assign_repositories(socket), do: assign(socket, :repositories, AsyncResult.ok([]))

  @impl true
  def handle_params(_params, uri, %{assigns: %{selected_account: account, current_user: user}} = socket) do
    # The role may have changed since the page was opened.
    VaultsLive.authorize!(user, account)
    {:noreply, assign_events(socket, uri, vault_id: socket.assigns.vault.id)}
  end

  @impl true
  def handle_event("add_secret", %{"secret" => params}, %{assigns: %{vault: vault}} = socket) do
    name = String.trim(params["name"] || "")

    result =
      cond do
        name == "" -> {:error, dgettext("dashboard_account", "Enter a name.")}
        params["value"] in [nil, ""] -> {:error, dgettext("dashboard_account", "Enter a value.")}
        true -> change(socket, &Secrets.create_secret(vault, name, params["value"], &1))
      end

    finish(result, socket, "add-secret-modal")
  end

  def handle_event("open_value", %{"name" => name}, socket),
    do: {:noreply, socket |> assign(:changing, name) |> push_event("open-modal", %{id: "secret-value-modal"})}

  def handle_event("change_value", %{"value" => value}, %{assigns: %{vault: vault, changing: name}} = socket) do
    result =
      if value == "",
        do: {:error, dgettext("dashboard_account", "Enter a value.")},
        else: change(socket, &Secrets.change_value(vault, name, value, &1))

    finish(result, socket, "secret-value-modal")
  end

  def handle_event("delete_secret", %{"name" => name}, %{assigns: %{vault: vault}} = socket),
    do: socket |> change(&Secrets.delete_secret(vault, name, &1)) |> finish(socket)

  def handle_event("select_feature", %{"value" => [feature]}, socket),
    do: {:noreply, assign(socket, connecting: feature, form_error: nil)}

  def handle_event("connect", params, %{assigns: %{vault: vault, connecting: feature}} = socket) do
    result =
      case {feature, params["target"]} do
        {"workflows", target} when target in [nil, ""] -> {:error, dgettext("dashboard_account", "Select a repository")}
        {_feature, target} when target in [nil, ""] -> {:error, dgettext("dashboard_account", "Select a project")}
        {feature, target} -> change(socket, &Secrets.connect(vault, feature, target, &1))
      end

    finish(result, socket, "connect-vault-modal")
  end

  def handle_event("disconnect", %{"feature" => feature, "target" => target}, %{assigns: %{vault: vault}} = socket),
    do: socket |> change(&Secrets.disconnect(vault, feature, target, &1)) |> finish(socket)

  def handle_event("delete_vault", _params, %{assigns: %{selected_account: account, vault: vault}} = socket) do
    case change(socket, &Secrets.delete_vault(vault, &1)) do
      {:ok, socket} -> {:noreply, push_navigate(socket, to: ~p"/#{account.name}/settings/vaults")}
      {:error, message} -> {:noreply, socket |> assign(:error, message) |> close("delete-vault-modal")}
    end
  end

  def handle_event("close_add", _params, socket), do: {:noreply, close(socket, "add-secret-modal")}
  def handle_event("close_value", _params, socket), do: {:noreply, close(socket, "secret-value-modal")}
  def handle_event("close_connect", _params, socket), do: {:noreply, close(socket, "connect-vault-modal")}
  def handle_event("close_delete", _params, socket), do: {:noreply, close(socket, "delete-vault-modal")}

  def handle_event(event, params, %{assigns: %{selected_account: account, vault: vault}} = socket)
      when event in ["add_filter", "update_filter"],
      do: filter_events(event, params, socket, ~p"/#{account.name}/settings/vaults/#{vault.id}")

  # However they close, the next one starts empty.
  def handle_event("modal_open_change", %{"open" => false}, socket), do: {:noreply, reset_forms(socket)}
  def handle_event("modal_open_change", _params, socket), do: {:noreply, socket}

  defp close(socket, id), do: push_event(socket, "close-modal", %{id: id})

  # An error shows in the modal that asked for the change, or else on the page.
  defp finish(result, socket, modal \\ nil)
  defp finish({:ok, socket}, _socket, nil), do: {:noreply, socket}
  defp finish({:ok, socket}, _socket, modal), do: {:noreply, close(socket, modal)}
  defp finish({:error, message}, socket, nil), do: {:noreply, assign(socket, :error, message)}
  defp finish({:error, message}, socket, _modal), do: {:noreply, assign(socket, :form_error, message)}

  # The role may have changed since the page was opened.
  defp change(%{assigns: %{current_user: user, selected_account: account}} = socket, fun) do
    with :ok <- Authorization.authorize(:secrets_update, user, account),
         {:ok, vault} <- fun.(Secrets.actor(user, :dashboard)) do
      socket = assign(socket, vault: vault, error: nil)
      {:ok, assign_events(socket, URI.to_string(socket.assigns.uri), vault_id: vault.id)}
    else
      {:error, :forbidden} ->
        {:error, dgettext("dashboard_account", "You are not authorized to perform this action.")}

      {:error, reason} ->
        {:error, Secrets.error_message(reason)}
    end
  end

  defp reset_forms(socket) do
    socket
    # Gives the inputs new elements, which keep what was typed otherwise.
    |> update(:form_number, &(&1 + 1))
    |> assign(:form_error, nil)
    |> assign(:changing, nil)
    |> assign(:connecting, "remote_builds")
  end

  defp receivers([]), do: dgettext("dashboard_account", "Nothing receives it until you connect the vault.")

  defp receivers(connections) do
    connections
    |> Enum.group_by(& &1.feature, &target_label(Secrets.connection_target(&1)))
    |> Enum.sort(:desc)
    |> Enum.map_join(" ", fn {feature, targets} -> receivers(feature, Enum.join(targets, ", ")) end)
  end

  defp receivers("remote_builds", projects),
    do: dgettext("dashboard_account", "Remote builds of these projects will receive it: %{projects}.", projects: projects)

  defp receivers("workflows", repositories),
    do:
      dgettext("dashboard_account", "Workflows of these repositories will receive it: %{repositories}.",
        repositories: repositories
      )

  # The runs `Tuist.Secrets` trusts.
  defp trusted_runs("remote_builds"), do: dgettext("dashboard_account", "Started by someone who can manage secrets")
  defp trusted_runs("workflows"), do: dgettext("dashboard_account", "Started by a push to the default branch")

  defp connect_note("remote_builds") do
    dgettext(
      "dashboard_account",
      "Its remote builds receive every secret in this vault, but only when someone signed in who can manage secrets starts them."
    )
  end

  defp connect_note("workflows") do
    dgettext(
      "dashboard_account",
      "Its workflows receive every secret in this vault, but only when a push to the default branch starts them. Anyone who can push to that branch can read them, so protect it. Workflows of pull requests never receive any."
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id="account-vault-settings">
      <.button
        navigate={~p"/#{@selected_account.name}/settings/vaults"}
        variant="secondary"
        size="medium"
        label={dgettext("dashboard_account", "Vaults")}
        data-part="back-button"
      >
        <:icon_left><.arrow_left /></:icon_left>
      </.button>

      <div data-part="detail-header">
        <div data-part="title-group">
          <span data-part="eyebrow">{dgettext("dashboard_account", "Vault")}</span>
          <h2 data-part="vault-name">{@vault.name}</h2>
        </div>
        <div :if={@can_update} data-part="actions">
          <.modal
            id="delete-vault-modal"
            title={dgettext("dashboard_account", "Delete vault?")}
            header_type="warning"
            header_size="large"
            on_dismiss="close_delete"
          >
            <:trigger :let={attrs}>
              <.button
                label={dgettext("dashboard_account", "Delete")}
                variant="secondary"
                size="medium"
                {attrs}
              />
            </:trigger>
            <div data-part="delete-vault-modal-content">
              <p data-part="delete-vault-message">
                {dgettext(
                  "dashboard_account",
                  "Delete %{name} and all of its secrets? Jobs that need them will fail. Its activity stays in the account's log.",
                  name: @vault.name
                )}
              </p>
            </div>
            <.content_divider />
            <:footer>
              <.modal_footer>
                <:action>
                  <.button
                    label={dgettext("dashboard_account", "Cancel")}
                    variant="secondary"
                    type="button"
                    phx-click="close_delete"
                  />
                </:action>
                <:action>
                  <.button
                    label={dgettext("dashboard_account", "Delete")}
                    variant="destructive"
                    type="button"
                    phx-click="delete_vault"
                  />
                </:action>
              </.modal_footer>
            </:footer>
          </.modal>
        </div>
      </div>

      <.alert :if={@error} status="error" type="secondary" size="small" title={@error} />

      <.card icon="lock" title={dgettext("dashboard_account", "Secrets")} data-part="secrets-card">
        <:actions :if={@can_update}>
          <.modal
            id="add-secret-modal"
            title={dgettext("dashboard_account", "Add secret")}
            on_dismiss="close_add"
            on_open_change="modal_open_change"
          >
            <:trigger :let={attrs}>
              <.button
                label={dgettext("dashboard_account", "Add secret")}
                variant="secondary"
                size="medium"
                {attrs}
              />
            </:trigger>
            <.content_divider />
            <.form for={%{}} as={:secret} id="add-secret-form" phx-submit="add_secret">
              <div data-part="modal-body">
                <.alert
                  :if={@form_error}
                  status="error"
                  type="secondary"
                  size="small"
                  title={@form_error}
                />
                <%!-- The server never gets what is typed before it is saved, so --%>
                <%!-- it must not redraw these inputs to show an error. --%>
                <%!-- The server refuses more than 32 KB. The browser would cut a --%>
                <%!-- longer value without saying so, so its limit is higher. --%>
                <div id={"secret-inputs-#{@form_number}"} data-part="inputs" phx-update="ignore">
                  <.text_input
                    id={"secret-name-#{@form_number}"}
                    name="secret[name]"
                    type="basic"
                    label={dgettext("dashboard_account", "Name")}
                    sublabel={dgettext("dashboard_account", "The environment variable jobs see.")}
                    value=""
                    placeholder="NPM_TOKEN"
                    autocomplete="off"
                  />
                  <.text_area
                    id={"secret-value-#{@form_number}"}
                    name="secret[value]"
                    label={dgettext("dashboard_account", "Value")}
                    sublabel={dgettext("dashboard_account", "It won't be shown again.")}
                    value=""
                    rows={3}
                    max_length={65_536}
                    show_character_count={false}
                    autocomplete="off"
                  />
                </div>
                <p data-part="receivers">{receivers(@vault.connections)}</p>
              </div>
            </.form>
            <.content_divider />
            <:footer>
              <.modal_footer>
                <:action>
                  <.button
                    label={dgettext("dashboard_account", "Cancel")}
                    variant="secondary"
                    type="button"
                    phx-click="close_add"
                  />
                </:action>
                <:action>
                  <.button
                    label={dgettext("dashboard_account", "Add secret")}
                    variant="primary"
                    type="submit"
                    form="add-secret-form"
                  />
                </:action>
              </.modal_footer>
            </:footer>
          </.modal>
        </:actions>
        <.card_section data-part="secrets-card-section">
          <.table id="vault-secrets-table" rows={@vault.secrets}>
            <:col :let={secret} label={dgettext("dashboard_account", "Name")}>
              <.text_cell label={secret.name} />
            </:col>
            <:col :let={secret} label={dgettext("dashboard_account", "Last used")}>
              <.text_cell label={last_used_label(secret.last_used_at)} />
            </:col>
            <:col :let={secret} label={dgettext("dashboard_account", "Updated")}>
              <.text_cell label={DateFormatter.from_now(secret.updated_at)} />
            </:col>
            <:col :let={secret} :if={@can_update} label="">
              <.button_cell>
                <:button>
                  <.dropdown id={"secret-actions-#{secret.id}"} icon_only>
                    <:icon><.dots_vertical /></:icon>
                    <.menu_item
                      label={dgettext("dashboard_account", "Change value")}
                      value="change"
                      on_click="open_value"
                      phx-value-name={secret.name}
                    >
                      <:icon><.pencil /></:icon>
                    </.menu_item>
                    <.menu_item
                      label={dgettext("dashboard_account", "Delete")}
                      value="delete"
                      on_click="delete_secret"
                      phx-value-name={secret.name}
                      data-confirm={
                        dgettext("dashboard_account", "Delete %{name}? Jobs that need it will fail.",
                          name: secret.name
                        )
                      }
                    >
                      <:icon><.trash /></:icon>
                    </.menu_item>
                  </.dropdown>
                </:button>
              </.button_cell>
            </:col>
            <:empty_state>
              <.table_empty_state
                title={dgettext("dashboard_account", "No secrets yet")}
                subtitle={
                  dgettext(
                    "dashboard_account",
                    "Add a credential your builds need, such as a registry token."
                  )
                }
              />
            </:empty_state>
          </.table>
        </.card_section>
      </.card>

      <.card
        icon="link_icon"
        title={dgettext("dashboard_account", "Connected to")}
        data-part="connections-card"
      >
        <:actions :if={@can_update}>
          <.modal
            id="connect-vault-modal"
            title={dgettext("dashboard_account", "Connect vault")}
            on_dismiss="close_connect"
            on_open_change="modal_open_change"
          >
            <:trigger :let={attrs}>
              <.button
                label={dgettext("dashboard_account", "Connect")}
                variant="secondary"
                size="medium"
                {attrs}
              />
            </:trigger>
            <.content_divider />
            <.form for={%{}} id="connect-vault-form" phx-submit="connect">
              <div data-part="modal-body">
                <.alert
                  :if={@form_error}
                  status="error"
                  type="secondary"
                  size="small"
                  title={@form_error}
                />
                <div :if={@checks_available} data-part="field">
                  <.label label={dgettext("dashboard_account", "Received by")} />
                  <.select
                    id={"connect-vault-feature-#{@form_number}"}
                    name="feature"
                    label={feature_label(@connecting)}
                    value={@connecting}
                    on_value_change="select_feature"
                  >
                    <:item value="remote_builds" label={feature_label("remote_builds")} />
                    <:item value="workflows" label={feature_label("workflows")} />
                  </.select>
                </div>
                <div :if={@connecting == "workflows"} data-part="field">
                  <.label label={dgettext("dashboard_account", "Repository")} />
                  <.select
                    id={"connect-vault-repository-#{@form_number}"}
                    name="target"
                    label={
                      if @repositories.loading,
                        do: dgettext("dashboard_account", "Loading repositories"),
                        else: dgettext("dashboard_account", "Select a repository")
                    }
                    value=""
                    disabled={!@repositories.ok? or @repositories.result == []}
                    hint={
                      if @repositories.failed || @repositories.result == [],
                        do:
                          dgettext(
                            "dashboard_account",
                            "No repositories found. Install Tuist's GitHub App under Settings > Integrations."
                          )
                    }
                  >
                    <:item
                      :for={repository <- @repositories.result || []}
                      value={repository}
                      label={repository}
                    />
                  </.select>
                </div>
                <div :if={@connecting == "remote_builds"} data-part="field">
                  <.label label={dgettext("dashboard_account", "Project")} />
                  <.select
                    id={"connect-vault-project-#{@form_number}"}
                    name="target"
                    label={dgettext("dashboard_account", "Select a project")}
                    value=""
                  >
                    <:item :for={project <- @projects} value={project} label={project} />
                    <:item value="*" label={dgettext("dashboard_account", "All projects")} />
                  </.select>
                </div>
                <p data-part="receivers">{connect_note(@connecting)}</p>
              </div>
            </.form>
            <.content_divider />
            <:footer>
              <.modal_footer>
                <:action>
                  <.button
                    label={dgettext("dashboard_account", "Cancel")}
                    variant="secondary"
                    type="button"
                    phx-click="close_connect"
                  />
                </:action>
                <:action>
                  <.button
                    label={dgettext("dashboard_account", "Connect")}
                    variant="primary"
                    type="submit"
                    form="connect-vault-form"
                  />
                </:action>
              </.modal_footer>
            </:footer>
          </.modal>
        </:actions>
        <.card_section data-part="connections-card-section">
          <.table id="vault-connections-table" rows={@vault.connections}>
            <:col :let={connection} label={dgettext("dashboard_account", "Connection")}>
              <.text_cell label={target_label(Secrets.connection_target(connection))} />
            </:col>
            <:col :let={connection} label={dgettext("dashboard_account", "Received by")}>
              <.text_and_description_cell
                label={feature_label(connection.feature)}
                description={trusted_runs(connection.feature)}
              />
            </:col>
            <:col :let={connection} :if={@can_update} label="">
              <.button_cell>
                <:button>
                  <.dropdown id={"connection-actions-#{connection.id}"} icon_only>
                    <:icon><.dots_vertical /></:icon>
                    <.menu_item
                      label={dgettext("dashboard_account", "Disconnect")}
                      value="disconnect"
                      on_click="disconnect"
                      phx-value-feature={connection.feature}
                      phx-value-target={Secrets.connection_target(connection)}
                      data-confirm={
                        dgettext(
                          "dashboard_account",
                          "Disconnect? Jobs that need its secrets will fail."
                        )
                      }
                    >
                      <:icon><.trash /></:icon>
                    </.menu_item>
                  </.dropdown>
                </:button>
              </.button_cell>
            </:col>
            <:empty_state>
              <.table_empty_state
                title={dgettext("dashboard_account", "Not connected")}
                subtitle={
                  dgettext(
                    "dashboard_account",
                    "Connect the vault to the jobs that need its secrets."
                  )
                }
              />
            </:empty_state>
          </.table>
        </.card_section>
      </.card>

      <.card
        icon="history"
        title={dgettext("dashboard_account", "Activity")}
        data-part="activity-card"
      >
        <.card_section data-part="activity-card-section">
          <.vault_events_table
            account={@selected_account}
            events={@events}
            page={@page}
            has_next_page={@has_next_page}
            uri={@uri}
            available_filters={@available_filters}
            active_filters={@active_filters}
          />
        </.card_section>
      </.card>

      <.modal
        :if={@can_update}
        id="secret-value-modal"
        title={
          if @changing,
            do: dgettext("dashboard_account", "Change the value of %{name}", name: @changing),
            else: dgettext("dashboard_account", "Change value")
        }
        on_dismiss="close_value"
        on_open_change="modal_open_change"
      >
        <:trigger :let={attrs}>
          <button type="button" hidden aria-hidden="true" tabindex="-1" {attrs} />
        </:trigger>
        <.content_divider />
        <.form for={%{}} id="secret-value-form" phx-submit="change_value">
          <div data-part="modal-body">
            <.alert
              :if={@form_error}
              status="error"
              type="secondary"
              size="small"
              title={@form_error}
            />
            <div id={"new-value-input-#{@form_number}"} data-part="inputs" phx-update="ignore">
              <.text_area
                id={"new-value-#{@form_number}"}
                name="value"
                label={dgettext("dashboard_account", "New value")}
                sublabel={dgettext("dashboard_account", "Jobs that are still queued receive it too.")}
                value=""
                rows={3}
                max_length={65_536}
                show_character_count={false}
                autocomplete="off"
              />
            </div>
          </div>
        </.form>
        <.content_divider />
        <:footer>
          <.modal_footer>
            <:action>
              <.button
                label={dgettext("dashboard_account", "Cancel")}
                variant="secondary"
                type="button"
                phx-click="close_value"
              />
            </:action>
            <:action>
              <.button
                label={dgettext("dashboard_account", "Save")}
                variant="primary"
                type="submit"
                form="secret-value-form"
              />
            </:action>
          </.modal_footer>
        </:footer>
      </.modal>
    </div>
    """
  end
end
