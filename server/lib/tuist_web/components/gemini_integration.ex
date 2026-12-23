defmodule TuistWeb.Components.GeminiIntegration do
  @moduledoc """
  Connects Google Gemini Managed Agents self-hosted environments from
  Settings → Integrations in one form.

  - **Create with API key** (default): takes a one-time Gemini API key, creates
    a `self_hosted` environment via Google's API, stores only the returned
    `environment_key` encrypted, starts polling immediately, and never persists
    the API key.
  - **Existing environment**: connects a `self_hosted` environment the customer
    already created with Google, storing its `environment_key` encrypted.

  Secrets go from the submitted form straight into the domain call and are
  never assigned to the socket.
  """
  use TuistWeb, :live_component
  use Noora

  alias Tuist.Accounts.Account
  alias Tuist.Authorization
  alias Tuist.FeatureFlags
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Sandbox
  alias TuistWeb.Components.AgentEgressPolicy
  alias TuistWeb.Components.AgentEnvironmentImage
  alias TuistWeb.Errors.UnauthorizedError

  @api_keys_url "https://aistudio.google.com/apikey"

  @impl true
  def update(assigns, socket) do
    account_changed? =
      not Map.has_key?(socket.assigns, :form_version) or
        socket.assigns.account.id != assigns.account.id

    socket = assign(socket, assigns)
    socket = if account_changed?, do: reset(socket), else: socket
    {:ok, load(socket)}
  end

  @impl true
  def handle_event("open", _params, socket) do
    _ = authorized_sandboxes_account!(socket)
    {:noreply, socket |> load() |> reset() |> push_event("open-modal", %{id: "connect-gemini-modal"})}
  end

  def handle_event("cancel", _params, socket) do
    {:noreply, socket |> reset() |> push_event("close-modal", %{id: "connect-gemini-modal"})}
  end

  def handle_event("mode", %{"mode" => mode}, socket) do
    mode = if mode == "existing", do: :existing, else: :api_key
    {:noreply, assign(socket, mode: mode, error: nil, field_errors: %{})}
  end

  def handle_event("connect", params, socket) do
    account = authorized_sandboxes_account!(socket)
    mode = socket.assigns.mode
    {platform, vcpus, memory_mb} = parse_shape(Map.get(params, "shape", ""))
    name = trimmed(params, "name")

    base_attrs =
      then(
        %{
          kind: :gemini_managed_agents,
          platform: platform,
          vcpus: vcpus,
          memory_mb: memory_mb
        },
        fn attrs -> if name == "", do: attrs, else: Map.put(attrs, :name, name) end
      )

    with {:ok, mode_attrs} <- mode_attrs(mode, params),
         {:ok, _agent_environment} <-
           Sandboxes.create_agent_environment(account, Map.merge(base_attrs, mode_attrs), socket.assigns.current_user) do
      {:noreply, socket |> reset() |> load() |> push_event("close-modal", %{id: "connect-gemini-modal"})}
    else
      {:field_errors, errors} ->
        {:noreply, assign(socket, field_errors: errors, error: nil)}

      {:error, {:gemini_create_failed, :unauthorized}} ->
        {:noreply,
         assign(socket,
           field_errors: %{},
           error:
             dgettext("dashboard_integrations", "Google rejected the Gemini API key. Check that you copied all of it.")
         )}

      {:error, {:gemini_create_failed, _reason}} ->
        {:noreply,
         assign(socket,
           field_errors: %{},
           error: dgettext("dashboard_integrations", "Could not create a Gemini environment. Try again.")
         )}

      {:error, :credentials_revoked} ->
        {:noreply,
         assign(socket,
           field_errors: %{},
           error: dgettext("dashboard_integrations", "Could not connect the environment.")
         )}

      # Never assign the submitted secrets or their changeset to the LiveView.
      {:error, %Ecto.Changeset{} = changeset} ->
        message =
          if changeset.errors[:anthropic_environment_id],
            do:
              dgettext(
                "dashboard_integrations",
                "Could not connect the environment. Check the ID or whether it is already connected."
              ),
            else: dgettext("dashboard_integrations", "Could not connect the environment.")

        {:noreply, assign(socket, field_errors: %{}, error: message)}
    end
  end

  def handle_event("select_egress_policy", %{"id" => id, "policy" => policy}, socket) do
    account = authorized_account!(socket)

    case AgentEgressPolicy.select(account, id, policy) do
      :ok -> {:noreply, socket |> assign(policy_error: nil) |> load()}
      {:error, message} -> {:noreply, socket |> assign(policy_error: message) |> load()}
    end
  end

  def handle_event("select_environment_image", %{"id" => id, "image" => image_id}, socket) do
    account = authorized_account!(socket)

    case AgentEnvironmentImage.select(account, id, image_id) do
      :ok -> {:noreply, socket |> assign(image_error: nil) |> load()}
      {:error, message} -> {:noreply, socket |> assign(image_error: message) |> load()}
    end
  end

  def handle_event("disconnect", %{"id" => id}, socket) do
    account = authorized_sandboxes_account!(socket)

    with {env_id, ""} <- Integer.parse(to_string(id)),
         {:ok, env} <- Sandboxes.get_agent_environment(account, env_id),
         true <- env.kind == :gemini_managed_agents do
      _ = Sandboxes.delete_agent_environment(env)
    end

    {:noreply, load(socket)}
  end

  defp mode_attrs(:api_key, params) do
    case trimmed(params, "gemini_api_key") do
      "" -> {:field_errors, %{"gemini_api_key" => dgettext("dashboard_integrations", "can't be blank")}}
      api_key -> {:ok, %{gemini_api_key: api_key}}
    end
  end

  defp mode_attrs(:existing, params) do
    missing =
      for field <- ["environment_id", "environment_key"], trimmed(params, field) == "", into: %{} do
        {field, dgettext("dashboard_integrations", "can't be blank")}
      end

    if missing == %{} do
      {:ok,
       %{
         anthropic_environment_id: trimmed(params, "environment_id"),
         environment_key: trimmed(params, "environment_key")
       }}
    else
      {:field_errors, missing}
    end
  end

  defp trimmed(params, key), do: params |> Map.get(key, "") |> to_string() |> String.trim()

  defp reset(socket) do
    assign(socket,
      mode: :api_key,
      field_errors: %{},
      error: nil,
      form_version: Map.get(socket.assigns, :form_version, 0) + 1
    )
  end

  defp load(socket) do
    account = authorized_account!(socket)

    environments =
      account
      |> Sandboxes.list_agent_environments()
      |> Enum.filter(&(&1.kind == :gemini_managed_agents))

    assign(socket,
      account: account,
      environments: environments,
      images: AgentEnvironmentImage.images(account),
      policies: AgentEgressPolicy.policies(account),
      available: FeatureFlags.sandboxes_enabled?(account)
    )
  end

  defp authorized_account!(socket) do
    account = Repo.get!(Account, socket.assigns.account.id)

    if Authorization.authorize(:account_agent_integrations_update, socket.assigns.current_user, account) != :ok do
      raise UnauthorizedError
    end

    account
  end

  defp authorized_sandboxes_account!(socket) do
    account = authorized_account!(socket)

    if not FeatureFlags.sandboxes_enabled?(account) do
      raise UnauthorizedError, "Sandboxes are not enabled for this account."
    end

    account
  end

  defp shape_options do
    for platform <- [:linux, :darwin], {vcpus, memory_mb} <- Sandbox.shapes(platform) do
      {"#{platform}-#{vcpus}-#{memory_mb}", shape_label(platform, vcpus, memory_mb)}
    end
  end

  defp shape_label(:darwin, vcpus, memory_mb), do: "macOS · #{vcpus} vCPU · #{div(memory_mb, 1024)} GB"

  defp shape_label(_linux, _vcpus, memory_mb),
    do: "Linux · #{div(memory_mb, 1024)} GB · up to #{Sandbox.burst_vcpus()} vCPU"

  defp parse_shape(shape) do
    with [platform, vcpus, memory_mb] when platform in ["linux", "darwin"] <- String.split(shape, "-"),
         {vcpus, ""} <- Integer.parse(vcpus),
         {memory_mb, ""} <- Integer.parse(memory_mb) do
      {String.to_existing_atom(platform), vcpus, memory_mb}
    else
      _ -> {:linux, 2, 4096}
    end
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, api_keys_url: @api_keys_url)

    ~H"""
    <section
      hidden={not @available}
      id={@id}
      data-part="gemini-card-section"
      class="noora-card__section"
    >
      <div data-part="header-row">
        <div data-part="header">
          <span data-part="title">Gemini</span>
          <span data-part="subtitle">
            {dgettext(
              "dashboard_integrations",
              "Run Google Gemini Managed Agents on Tuist sandboxes."
            )}
          </span>
        </div>
        <div data-part="actions">
          <.button
            :if={@available}
            id="connect-gemini-button"
            type="button"
            label={
              if @environments == [],
                do: dgettext("dashboard_integrations", "Connect"),
                else: dgettext("dashboard_integrations", "Connect environment")
            }
            variant="primary"
            phx-click="open"
            phx-target={@myself}
          />
        </div>
      </div>
      <ul :if={@environments != []} data-part="gemini-environments">
        <li :for={environment <- @environments} data-part="gemini-environment">
          <span data-part="name">{environment.name || environment.anthropic_environment_id}</span>
          <code>{environment.anthropic_environment_id}</code>
          <.button
            id={"gemini-env-copy-#{environment.id}"}
            variant="secondary"
            size="small"
            icon_only
            type="button"
            phx-hook="Clipboard"
            data-clipboard-value={environment.anthropic_environment_id}
            aria-label={dgettext("dashboard_integrations", "Copy environment ID")}
          >
            <.copy />
          </.button>
          <span data-part="meta">
            {shape_label(environment.platform, environment.vcpus, environment.memory_mb)}
          </span>
          <AgentEnvironmentImage.image_dropdown
            environment={environment}
            images={@images}
            target={@myself}
          />
          <AgentEgressPolicy.policy_dropdown
            :if={environment.platform == :linux}
            id={"environment-policy-#{environment.id}"}
            selected={environment.egress_policy_id}
            policies={@policies}
            target={@myself}
            environment_id={environment.id}
          />
          <.button
            id={"gemini-env-disconnect-#{environment.id}"}
            variant="secondary"
            size="small"
            type="button"
            label={dgettext("dashboard_integrations", "Disconnect")}
            phx-click="disconnect"
            phx-value-id={environment.id}
            phx-target={@myself}
          />
        </li>
      </ul>
      <span
        :if={@policies != [] and Enum.any?(@environments, &(&1.platform == :linux))}
        data-part="policy-note"
      >
        {dgettext(
          "dashboard_integrations",
          "New Linux sessions follow the network policy you pick. They always reach Google's Gemini API."
        )}
      </span>
      <span :if={assigns[:policy_error]} id={"#{@id}-policy-error"} data-part="form-error">
        {@policy_error}
      </span>
      <span :if={assigns[:image_error]} id={"#{@id}-image-error"} data-part="form-error">
        {@image_error}
      </span>
      <.modal
        :if={@available}
        id="connect-gemini-modal"
        title={dgettext("dashboard_integrations", "Connect Gemini Managed Agents")}
        header_size="large"
      >
        <:trigger :let={attrs}>
          <button type="button" hidden aria-hidden="true" tabindex="-1" {attrs} />
        </:trigger>
        <.content_divider />
        <div data-part="gemini-connect">
          <.button_group id="gemini-mode-selector" size="medium">
            <.button_group_item
              label={dgettext("dashboard_integrations", "Create with API key")}
              phx-click="mode"
              phx-value-mode="api_key"
              phx-target={@myself}
              data-selected={@mode == :api_key}
            />
            <.button_group_item
              label={dgettext("dashboard_integrations", "Existing environment")}
              phx-click="mode"
              phx-value-mode="existing"
              phx-target={@myself}
              data-selected={@mode == :existing}
            />
          </.button_group>

          <form
            id={"gemini-connect-form-#{@form_version}"}
            phx-submit="connect"
            phx-target={@myself}
            autocomplete="off"
          >
            <.alert
              :if={@error}
              id="gemini-connect-error"
              status="error"
              type="secondary"
              size="small"
              title={@error}
            />

            <div :if={@mode == :api_key} data-part="group">
              <p>
                {dgettext(
                  "dashboard_integrations",
                  "Tuist uses your Gemini API key once to create a self-hosted environment on Google's API, stores only the returned environment key encrypted, and never persists your API key."
                )}
                <.link_button
                  href={@api_keys_url}
                  target="_blank"
                  rel="noopener noreferrer"
                  label={dgettext("dashboard_integrations", "Google AI Studio")}
                  variant="primary"
                  underline
                />
              </p>
              <.text_input
                id={"gemini-api-key-#{@form_version}"}
                name="gemini_api_key"
                type="password"
                input_type="password"
                label={dgettext("dashboard_integrations", "Gemini API key")}
                placeholder="AIza…"
                value=""
                show_required
                error={@field_errors["gemini_api_key"]}
              />
            </div>

            <div :if={@mode == :existing} data-part="group">
              <div data-part="grid">
                <.text_input
                  id={"gemini-environment-id-#{@form_version}"}
                  name="environment_id"
                  value=""
                  label={dgettext("dashboard_integrations", "Environment ID")}
                  placeholder="2d08f6d4-…"
                  show_required
                  error={@field_errors["environment_id"]}
                />
                <.text_input
                  id={"gemini-environment-key-#{@form_version}"}
                  name="environment_key"
                  type="password"
                  input_type="password"
                  label={dgettext("dashboard_integrations", "Environment key")}
                  value=""
                  show_required
                  error={@field_errors["environment_key"]}
                />
              </div>
            </div>

            <div data-part="group">
              <div data-part="grid">
                <.text_input
                  id={"gemini-name-#{@form_version}"}
                  name="name"
                  value=""
                  label={dgettext("dashboard_integrations", "Name")}
                  placeholder={dgettext("dashboard_integrations", "Gemini Linux")}
                />
                <div data-part="field">
                  <.label label={dgettext("dashboard_integrations", "Sandbox shape")} />
                  <.select
                    id="gemini-shape"
                    name="shape"
                    value="linux-2-4096"
                    label={dgettext("dashboard_integrations", "Sandbox shape")}
                  >
                    <:item :for={{value, label} <- shape_options()} value={value} label={label} />
                  </.select>
                </div>
              </div>
            </div>

            <div data-part="actions">
              <.button
                type="button"
                variant="secondary"
                label={dgettext("dashboard_integrations", "Cancel")}
                phx-click="cancel"
                phx-target={@myself}
              />
              <.button
                type="submit"
                variant="primary"
                label={dgettext("dashboard_integrations", "Connect")}
                phx-disable-with={dgettext("dashboard_integrations", "Connecting…")}
              />
            </div>
          </form>
        </div>
      </.modal>
    </section>
    """
  end
end
