defmodule TuistWeb.Components.GrokBuildIntegration do
  @moduledoc false
  use TuistWeb, :live_component
  use Noora

  alias Tuist.Accounts.Account
  alias Tuist.Authorization
  alias Tuist.FeatureFlags
  alias Tuist.Repo
  alias Tuist.Sandboxes.GrokBuildIntegrations
  alias TuistWeb.Errors.UnauthorizedError

  @impl true
  def update(assigns, socket) do
    {:ok, socket |> assign(assigns) |> assign(error: nil, form_version: 0) |> load()}
  end

  @impl true
  def handle_event("open", _, socket),
    do: {:noreply, socket |> load() |> assign(error: nil) |> push_event("open-modal", %{id: "connect-grok-build-modal"})}

  def handle_event("cancel", _, socket), do: {:noreply, close(socket, "connect-grok-build-modal")}

  def handle_event("confirm-disconnect", _, socket),
    do: {:noreply, socket |> load() |> push_event("open-modal", %{id: "disconnect-grok-build-modal"})}

  def handle_event("cancel-disconnect", _, socket), do: {:noreply, close(socket, "disconnect-grok-build-modal")}

  def handle_event("save", %{"api_key" => key}, socket) do
    case GrokBuildIntegrations.connect(socket.assigns.account.id, socket.assigns.current_user, %{"api_key" => key}) do
      {:ok, _} ->
        {:noreply, socket |> load() |> close("connect-grok-build-modal")}

      # Never assign the submitted key or its changeset to the LiveView.
      {:error, reason} ->
        {:noreply, assign(socket, error: error_message(reason))}
    end
  end

  def handle_event("disconnect", _, socket) do
    _ = GrokBuildIntegrations.disconnect(socket.assigns.account.id, socket.assigns.current_user)
    {:noreply, socket |> load() |> close("disconnect-grok-build-modal")}
  end

  defp close(socket, modal) do
    socket
    |> push_event("close-modal", %{id: modal})
    |> assign(error: nil, form_version: socket.assigns.form_version + 1)
  end

  defp error_message(reason) when reason in [:invalid_key, :unauthorized],
    do:
      dgettext(
        "dashboard_integrations",
        "Grok Build refused the key. Use a team service account API key with the agent scope."
      )

  defp error_message(:different_grok_team),
    do:
      dgettext(
        "dashboard_integrations",
        "This key belongs to another Grok Build team. Disconnect Grok Build first, then connect the new team."
      )

  defp error_message(%Ecto.Changeset{}),
    do:
      dgettext(
        "dashboard_integrations",
        "Could not save the connection. This Grok Build team may already be connected to another Tuist account."
      )

  defp error_message(_reason),
    do: dgettext("dashboard_integrations", "Could not reach Grok Build. Try again in a moment.")

  defp load(socket) do
    account = Repo.get!(Account, socket.assigns.account.id)

    if Authorization.authorize(:account_agent_integrations_update, socket.assigns.current_user, account) != :ok do
      raise UnauthorizedError
    end

    integration = account.id |> GrokBuildIntegrations.get() |> GrokBuildIntegrations.public_status()

    assign(socket,
      account: account,
      integration: integration && integration.enabled && integration,
      available: FeatureFlags.grok_build_integration_enabled?(account)
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section
      hidden={not @available}
      id={@id}
      data-part="grok-build-card-section"
      class="noora-card__section"
    >
      <div data-part="header-row">
        <div data-part="header">
          <span data-part="title">Grok Build</span>
          <span data-part="subtitle">
            {dgettext(
              "dashboard_integrations",
              "Run Grok Build Cloud Agents on Tuist sandboxes, including Macs with Xcode for building and testing Apple apps."
            )}
          </span>
        </div>
        <div data-part="actions">
          <.button
            :if={@integration}
            type="button"
            label={dgettext("dashboard_integrations", "Replace key")}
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
            id="connect-grok-build-button"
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
      <ul :if={@integration} data-part="grok-build-pools">
        <li>
          <span data-part="name">tuist-macos</span>
          <span data-part="meta">
            {dgettext("dashboard_integrations", "Mac sandboxes with Xcode")}
          </span>
        </li>
        <li>
          <span data-part="name">tuist-linux</span>
          <span data-part="meta">{dgettext("dashboard_integrations", "Linux sandboxes")}</span>
        </li>
      </ul>
      <.modal
        :if={@available}
        id="connect-grok-build-modal"
        title={dgettext("dashboard_integrations", "Connect Grok Build")}
        header_size="large"
      >
        <:trigger :let={attrs}>
          <button type="button" hidden aria-hidden="true" tabindex="-1" {attrs} />
        </:trigger>
        <.content_divider />
        <form
          id={"grok-build-key-form-#{@form_version}"}
          phx-submit="save"
          phx-target={@myself}
          data-part="grok-build-form"
          autocomplete="off"
        >
          <.alert :if={@error} status="error" type="secondary" size="small" title={@error} />
          <ol>
            <li>
              {dgettext(
                "dashboard_integrations",
                "In Grok Build's Cloud Agents dashboard, turn on self-hosted machines and SCM token minting."
              )}
            </li>
            <li>
              {dgettext(
                "dashboard_integrations",
                "Create a service account whose repository access covers all repositories of the team's connected Git providers, and copy its API key."
              )}
            </li>
            <li>
              {dgettext(
                "dashboard_integrations",
                "Paste the key below. Tuist registers the tuist-macos and tuist-linux pools in your team and runs their agents in this account's sandboxes."
              )}
            </li>
          </ol>
          <.text_input
            id={"grok-build-api-key-#{@form_version}"}
            name="api_key"
            type="password"
            input_type="password"
            label={dgettext("dashboard_integrations", "Service account API key")}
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
        id="disconnect-grok-build-modal"
        title={dgettext("dashboard_integrations", "Disconnect Grok Build")}
        description={
          dgettext(
            "dashboard_integrations",
            "Tuist stops running agents from the tuist-macos and tuist-linux pools and deletes the sandboxes of running and paused agents. The key stored in Tuist is removed."
          )
        }
        header_size="large"
      >
        <:trigger :let={attrs}>
          <button type="button" hidden aria-hidden="true" tabindex="-1" {attrs} />
        </:trigger>
        <.content_divider />
        <div data-part="grok-build-form">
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
