defmodule TuistWeb.VaultsLive do
  @moduledoc "An account's vaults (`Tuist.Secrets`) and the log of all of them, deleted ones included."
  use TuistWeb, :live_view
  use Noora

  import TuistWeb.VaultComponents

  alias Tuist.Authorization
  alias Tuist.Environment
  alias Tuist.Secrets

  @doc "Whether `user` may see the account's vaults."
  def available?(user, account),
    do: Environment.runners_available?() and Authorization.authorize(:secrets_read, user, account) == :ok

  @doc "Raises unless the user may see the account's vaults."
  def authorize!(user, account) do
    if not available?(user, account) do
      raise TuistWeb.Errors.UnauthorizedError,
            dgettext("dashboard_account", "You are not authorized to perform this action.")
    end
  end

  @impl true
  def mount(_params, _uri, %{assigns: %{selected_account: account, current_user: user}} = socket) do
    authorize!(user, account)

    {:ok,
     socket
     |> assign(:head_title, "#{dgettext("dashboard_account", "Vaults")} · #{account.name} · Tuist")
     |> assign(:can_update, Authorization.authorize(:secrets_update, user, account) == :ok)
     |> assign(:vaults, Secrets.list_vaults(account))
     |> assign(:form_number, 0)
     |> assign(:error, nil)}
  end

  @impl true
  def handle_params(_params, uri, %{assigns: %{selected_account: account, current_user: user}} = socket) do
    # The role may have changed since the page was opened.
    authorize!(user, account)
    {:noreply, assign_events(socket, uri)}
  end

  @impl true
  def handle_event("create_vault", %{"vault" => %{"name" => name}}, %{assigns: assigns} = socket) do
    %{selected_account: account, current_user: user} = assigns

    with :ok <- Authorization.authorize(:secrets_update, user, account),
         {:ok, vault} <- Secrets.create_vault(account, String.trim(name), Secrets.actor(user, :dashboard)) do
      {:noreply, push_navigate(socket, to: ~p"/#{account.name}/settings/vaults/#{vault.id}")}
    else
      {:error, reason} -> {:noreply, assign(socket, :error, error_message(reason))}
    end
  end

  def handle_event("close_vault", _params, socket),
    do: {:noreply, push_event(socket, "close-modal", %{id: "create-vault-modal"})}

  # However it closes, the next one starts empty. A new id gives the input a new
  # element, which keeps what was typed otherwise.
  def handle_event("vault_modal_open_change", %{"open" => false}, socket),
    do: {:noreply, socket |> assign(:error, nil) |> update(:form_number, &(&1 + 1))}

  def handle_event("vault_modal_open_change", _params, socket), do: {:noreply, socket}

  def handle_event(event, params, %{assigns: %{selected_account: account}} = socket)
      when event in ["add_filter", "update_filter"],
      do: filter_events(event, params, socket, ~p"/#{account.name}/settings/vaults")

  defp error_message(:forbidden), do: dgettext("dashboard_account", "You are not authorized to perform this action.")

  defp error_message(%Ecto.Changeset{errors: [name: {_message, [validation: :required]}]}),
    do: dgettext("dashboard_account", "Enter a name.")

  defp error_message(reason), do: Secrets.error_message(reason)

  defp connections_label([]), do: dgettext("dashboard_account", "Nothing")

  defp connections_label([connection | more]) do
    project = project_label(Secrets.connection_project(connection))
    target = "#{feature_label(connection.feature)}: #{project}"

    if more == [],
      do: target,
      else: dgettext("dashboard_account", "%{access} and %{count} more", access: target, count: length(more))
  end

  defp last_used_at(vault),
    do: vault.secrets |> Enum.map(& &1.last_used_at) |> Enum.reject(&is_nil/1) |> Enum.max(DateTime, fn -> nil end)

  @impl true
  def render(assigns) do
    ~H"""
    <div id="account-vaults-settings">
      <h1 data-part="title">{dgettext("dashboard_account", "Settings")}</h1>
      <TuistWeb.AppLayoutComponents.settings_tab_menu
        selected_account={@selected_account}
        current_path={@current_path}
        current_user={@current_user}
      />

      <.card_section data-part="vaults-card">
        <div data-part="header">
          <div data-part="title-group">
            <span data-part="title">{dgettext("dashboard_account", "Vaults")}</span>
            <span data-part="subtitle">
              {dgettext(
                "dashboard_account",
                "Groups of secrets that your remote builds receive as environment variables. Nothing receives a vault's secrets until you connect it."
              )}
            </span>
          </div>
          <div :if={@can_update} data-part="actions">
            <.modal
              id="create-vault-modal"
              title={dgettext("dashboard_account", "Create vault")}
              on_dismiss="close_vault"
              on_open_change="vault_modal_open_change"
            >
              <:trigger :let={attrs}>
                <.button
                  label={dgettext("dashboard_account", "Create vault")}
                  variant="secondary"
                  size="medium"
                  {attrs}
                />
              </:trigger>

              <.content_divider />
              <.form for={%{}} as={:vault} id="create-vault-form" phx-submit="create_vault">
                <div data-part="modal-body">
                  <.alert :if={@error} status="error" type="secondary" size="small" title={@error} />
                  <%!-- The server never gets what is typed before it is saved, so --%>
                  <%!-- it must not redraw the input to show an error. --%>
                  <div id={"vault-inputs-#{@form_number}"} data-part="inputs" phx-update="ignore">
                    <.text_input
                      id={"vault-name-#{@form_number}"}
                      name="vault[name]"
                      type="basic"
                      label={dgettext("dashboard_account", "Name")}
                      sublabel={
                        dgettext("dashboard_account", "Letters, digits, hyphens and underscores.")
                      }
                      value=""
                      placeholder="ios-release"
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
                      phx-click="close_vault"
                    />
                  </:action>
                  <:action>
                    <.button
                      label={dgettext("dashboard_account", "Create vault")}
                      variant="primary"
                      type="submit"
                      form="create-vault-form"
                    />
                  </:action>
                </.modal_footer>
              </:footer>
            </.modal>
          </div>
        </div>

        <div data-part="vaults-table">
          <.table
            id="vaults-table"
            rows={@vaults}
            row_navigate={&~p"/#{@selected_account.name}/settings/vaults/#{&1.id}"}
          >
            <:col :let={vault} label={dgettext("dashboard_account", "Name")}>
              <.text_cell label={vault.name} />
            </:col>
            <:col :let={vault} label={dgettext("dashboard_account", "Connected to")}>
              <.text_cell label={connections_label(vault.connections)} />
            </:col>
            <:col :let={vault} label={dgettext("dashboard_account", "Secrets")}>
              <.text_cell label={length(vault.secrets)} />
            </:col>
            <:col :let={vault} label={dgettext("dashboard_account", "Last used")}>
              <.text_cell label={last_used_label(last_used_at(vault))} />
            </:col>
            <:empty_state>
              <.table_empty_state
                title={dgettext("dashboard_account", "No vaults yet")}
                subtitle={
                  dgettext(
                    "dashboard_account",
                    "Create one for the credentials your builds need, such as a registry token."
                  )
                }
              />
            </:empty_state>
          </.table>
        </div>
      </.card_section>

      <.card_section data-part="activity-card">
        <div data-part="header">
          <div data-part="title-group">
            <span data-part="title">{dgettext("dashboard_account", "Activity")}</span>
            <span data-part="subtitle">
              {dgettext(
                "dashboard_account",
                "Changes to vaults and the jobs that received or were refused a secret, newest first."
              )}
            </span>
          </div>
        </div>
        <div data-part="activity-table">
          <.vault_events_table
            account={@selected_account}
            events={@events}
            page={@page}
            has_next_page={@has_next_page}
            uri={@uri}
            available_filters={@available_filters}
            active_filters={@active_filters}
            show_vault
          />
        </div>
      </.card_section>
    </div>
    """
  end
end
