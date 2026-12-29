defmodule TuistWeb.Components.DevinIntegration do
  @moduledoc false
  use TuistWeb, :live_component
  use Noora

  alias Tuist.Accounts.Account
  alias Tuist.Authorization
  alias Tuist.FeatureFlags
  alias Tuist.Repo
  alias Tuist.Sandboxes.DevinIntegrations
  alias TuistWeb.Components.AgentEgressPolicy
  alias TuistWeb.Errors.UnauthorizedError

  @impl true
  def update(assigns, socket) do
    {:ok, socket |> assign(assigns) |> assign(error: nil, form_version: 0) |> load()}
  end

  @impl true
  def handle_event("open", _, socket),
    do: {:noreply, socket |> load() |> assign(error: nil) |> push_event("open-modal", %{id: "connect-devin-modal"})}

  def handle_event("cancel", _, socket), do: {:noreply, close(socket, "connect-devin-modal")}

  def handle_event("confirm-disconnect", _, socket),
    do: {:noreply, socket |> load() |> push_event("open-modal", %{id: "disconnect-devin-modal"})}

  def handle_event("cancel-disconnect", _, socket), do: {:noreply, close(socket, "disconnect-devin-modal")}

  def handle_event("save", %{"api_token" => token}, socket) do
    case DevinIntegrations.connect(socket.assigns.account.id, socket.assigns.current_user, %{"api_token" => token}) do
      {:ok, _} ->
        {:noreply, socket |> load() |> close("connect-devin-modal")}

      # Never assign the submitted token or its changeset to the LiveView.
      {:error, reason} ->
        {:noreply, assign(socket, error: error_message(reason))}
    end
  end

  def handle_event("select_egress_policy", %{"policy" => policy}, socket) do
    result =
      DevinIntegrations.choose_egress_policy(
        socket.assigns.account.id,
        socket.assigns.current_user,
        AgentEgressPolicy.policy_id(policy)
      )

    error = if match?({:ok, _}, result), do: nil, else: AgentEgressPolicy.error_message()
    {:noreply, socket |> load() |> assign(policy_error: error)}
  end

  def handle_event("disconnect", _, socket) do
    _ = DevinIntegrations.disconnect(socket.assigns.account.id, socket.assigns.current_user)
    {:noreply, socket |> load() |> close("disconnect-devin-modal")}
  end

  defp close(socket, modal) do
    socket
    |> push_event("close-modal", %{id: modal})
    |> assign(error: nil, form_version: socket.assigns.form_version + 1)
  end

  defp error_message(reason) when reason in [:invalid_token, :unauthorized],
    do:
      dgettext(
        "dashboard_integrations",
        "Devin refused the token. Use a service user token (cog_…) with the Outposts write permission."
      )

  defp error_message(:different_devin_account),
    do:
      dgettext(
        "dashboard_integrations",
        "This token belongs to another Devin account. Disconnect Devin first, then connect the new account."
      )

  defp error_message(%Ecto.Changeset{}),
    do:
      dgettext(
        "dashboard_integrations",
        "Could not save the connection. This Devin account may already be connected to another Tuist account."
      )

  defp error_message(_reason), do: dgettext("dashboard_integrations", "Could not reach Devin. Try again in a moment.")

  defp load(socket) do
    account = Repo.get!(Account, socket.assigns.account.id)

    if Authorization.authorize(:account_agent_integrations_update, socket.assigns.current_user, account) != :ok do
      raise UnauthorizedError
    end

    integration = account.id |> DevinIntegrations.get() |> DevinIntegrations.public_status()

    assign(socket,
      account: account,
      integration: integration && integration.enabled && integration,
      policies: AgentEgressPolicy.policies(account),
      available: FeatureFlags.devin_integration_enabled?(account)
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section
      hidden={not @available}
      id={@id}
      data-part="devin-card-section"
      class="noora-card__section"
    >
      <div data-part="header-row">
        <div data-part="header">
          <span data-part="title">Devin</span>
          <span data-part="subtitle">
            {dgettext(
              "dashboard_integrations",
              "Run Devin sessions on Tuist sandboxes, including Macs with Xcode for building and testing Apple apps."
            )}
          </span>
        </div>
        <div data-part="actions">
          <.button
            :if={@integration}
            type="button"
            label={dgettext("dashboard_integrations", "Replace token")}
            variant="secondary"
            phx-click="open"
            phx-target={@myself}
          />
          <.button
            :if={@integration}
            type="button"
            label={dgettext("dashboard_integrations", "Disconnect")}
            variant="secondary"
            phx-click="confirm-disconnect"
            phx-target={@myself}
          />
          <.button
            :if={@available && !@integration}
            id="connect-devin-button"
            type="button"
            label={dgettext("dashboard_integrations", "Connect")}
            variant="primary"
            phx-click="open"
            phx-target={@myself}
          />
        </div>
      </div>
      <.alert
        :if={@integration && @integration.last_error}
        status="warning"
        type="secondary"
        size="small"
        title={@integration.last_error}
      />
      <ul :if={@integration} data-part="devin-outposts">
        <li>
          <span data-part="name">tuist-macos</span>
          <span data-part="meta">
            {dgettext("dashboard_integrations", "Mac sandboxes with Xcode")}
          </span>
        </li>
        <li>
          <span data-part="name">tuist-linux</span>
          <span data-part="meta">{dgettext("dashboard_integrations", "Linux sandboxes")}</span>
          <AgentEgressPolicy.policy_dropdown
            id="devin-policy"
            selected={@integration.egress_policy_id}
            policies={@policies}
            target={@myself}
          />
        </li>
      </ul>
      <span :if={@integration && @policies != []} data-part="policy-note">
        {dgettext(
          "dashboard_integrations",
          "New Linux sessions follow the network policy you pick, unless Devin restricts the session's network itself. They always reach Devin."
        )}
      </span>
      <span :if={assigns[:policy_error]} id="devin-policy-error" data-part="form-error">
        {@policy_error}
      </span>
      <.modal
        :if={@available}
        id="connect-devin-modal"
        title={dgettext("dashboard_integrations", "Connect Devin")}
        header_size="large"
      >
        <:trigger :let={attrs}>
          <button type="button" hidden aria-hidden="true" tabindex="-1" {attrs} />
        </:trigger>
        <.content_divider />
        <form
          id={"devin-token-form-#{@form_version}"}
          phx-submit="save"
          phx-target={@myself}
          data-part="devin-form"
          autocomplete="off"
        >
          <.alert :if={@error} status="error" type="secondary" size="small" title={@error} />
          <ol>
            <li>
              {dgettext(
                "dashboard_integrations",
                "In Devin, open Settings → Devin API → Service users and create a service user whose role has the Outposts write permission."
              )}
            </li>
            <li>
              {dgettext(
                "dashboard_integrations",
                "Paste its token below. Tuist creates the tuist-macos and tuist-linux outposts in your Devin account and runs their sessions in this account's sandboxes."
              )}
            </li>
          </ol>
          <.text_input
            id={"devin-api-token-#{@form_version}"}
            name="api_token"
            type="password"
            input_type="password"
            label={dgettext("dashboard_integrations", "Service user token")}
            placeholder="cog_…"
            value=""
            required
            show_required
            hint={dgettext("dashboard_integrations", "Stored encrypted and never shown again.")}
          />
          <div data-part="actions">
            <.button
              type="button"
              label={dgettext("dashboard_integrations", "Cancel")}
              variant="secondary"
              phx-click="cancel"
              phx-target={@myself}
            />
            <.button
              type="submit"
              label={dgettext("dashboard_integrations", "Connect")}
              variant="primary"
            />
          </div>
        </form>
      </.modal>
      <.modal
        :if={@available}
        id="disconnect-devin-modal"
        title={dgettext("dashboard_integrations", "Disconnect Devin")}
        description={
          dgettext(
            "dashboard_integrations",
            "Tuist stops running sessions from the tuist-macos and tuist-linux outposts and deletes the sandboxes of running sessions. The token stored in Tuist is removed."
          )
        }
        header_size="large"
      >
        <:trigger :let={attrs}>
          <button type="button" hidden aria-hidden="true" tabindex="-1" {attrs} />
        </:trigger>
        <.content_divider />
        <div data-part="devin-form">
          <div data-part="actions">
            <.button
              type="button"
              label={dgettext("dashboard_integrations", "Cancel")}
              variant="secondary"
              phx-click="cancel-disconnect"
              phx-target={@myself}
            />
            <.button
              type="button"
              label={dgettext("dashboard_integrations", "Disconnect")}
              variant="primary"
              phx-click="disconnect"
              phx-target={@myself}
            />
          </div>
        </div>
      </.modal>
    </section>
    """
  end
end
