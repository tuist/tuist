defmodule TuistWeb.IntegrationsLive do
  @moduledoc false
  use TuistWeb, :live_view
  use Noora

  alias Phoenix.LiveView.AsyncResult
  alias Tuist.Authorization
  alias Tuist.Billing.Entitlements
  alias Tuist.EntireTrails
  alias Tuist.Environment
  alias Tuist.Origin
  alias Tuist.Origin.Client, as: OriginClient
  alias Tuist.Projects
  alias Tuist.Runners.Bitrise
  alias Tuist.Runners.Buildkite
  alias Tuist.Runners.GitLab
  alias Tuist.Runners.Profile
  alias Tuist.Runners.Profiles
  alias Tuist.Utilities.DateFormatter
  alias Tuist.VCS
  alias Tuist.VCS.GitHubAppInstallation
  alias TuistWeb.Errors.UnauthorizedError

  # The fields the Buildkite modal renders an input for.
  @buildkite_form_fields [:organization_slug, :agent_token]

  @impl true
  def mount(_params, _uri, %{assigns: %{selected_account: selected_account, current_user: current_user}} = socket) do
    if Authorization.authorize(:account_integrations_update, current_user, selected_account) != :ok do
      raise UnauthorizedError,
            dgettext("dashboard_integrations", "You are not authorized to perform this action.")
    end

    selected_account = Tuist.Repo.preload(selected_account, [:github_app_installation, :projects])
    pending_or_installed = selected_account.github_app_installation
    # A row only counts as "installed" once GitHub has assigned an
    # installation_id via the post-install setup callback; manifest-flow
    # rows exist with credentials but `installation_id: nil` until then.
    github_installation =
      if pending_or_installed && pending_or_installed.installation_id, do: pending_or_installed

    vcs_connections = vcs_connections(selected_account)
    github_enterprise_available? = Entitlements.allows?(selected_account, :github_enterprise_server)
    github_app_configured? = Environment.github_app_configured?()

    # When github.com isn't configured (no `TUIST_GITHUB_APP_*` env
    # vars on the deployment) but the account is entitled to GHES,
    # default the UI to the Enterprise tab.
    default_to_enterprise? = github_enterprise_available? and not github_app_configured?

    socket =
      socket
      |> assign(selected_account: selected_account)
      |> assign(github_app_installation: github_installation)
      |> assign(vcs_connections: vcs_connections)
      |> assign(
        agent_integrations_visible?:
          Authorization.authorize(:account_agent_integrations_update, current_user, selected_account) == :ok
      )
      |> assign(origin_configured?: OriginClient.configured?())
      |> assign(origin_installations: Origin.list_installations(selected_account.id))
      |> assign(origin_error: nil)
      |> assign(selected_origin_installation_id: nil)
      |> assign(selected_origin_project_id: nil)
      |> assign(selected_origin_repository_full_handle: nil)
      |> select_default_origin_installation()
      |> assign_origin_details()
      |> assign(selected_project_id: nil)
      |> assign(selected_repository_full_handle: nil)
      |> assign(github_client_url: if(default_to_enterprise?, do: "", else: VCS.default_client_url()))
      |> assign(github_client_url_error: nil)
      |> assign(github_api_url: if(github_installation, do: github_installation.api_url || "", else: ""))
      |> assign(github_api_url_error: nil)
      |> assign(github_api_url_editable?: github_api_url_editable?(current_user, selected_account))
      |> assign(github_private_key_error: nil, github_credentials_flash: nil)
      |> assign(github_app_owner: "")
      |> assign(github_app_owner_error: nil)
      |> assign(show_github_enterprise_input: default_to_enterprise?)
      |> assign(github_enterprise_available?: github_enterprise_available?)
      |> assign(github_app_configured?: github_app_configured?)
      |> assign(github_card_visible?: github_card_visible?(selected_account, github_installation))
      |> assign(runner_integrations_visible?: Environment.runners_available?())
      |> assign(buildkite_field_errors: %{})
      |> assign(buildkite_form_error: nil)
      |> assign(buildkite_flash: nil)
      |> assign(buildkite_has_changes: false)
      |> assign_buildkite_installation()
      |> assign(gitlab_connections: GitLab.list_connections(selected_account.id), gitlab_error: nil)
      |> assign(
        bitrise_error: nil,
        bitrise_pool_error: nil,
        bitrise_flash: nil,
        bitrise_workspace_choices: nil,
        bitrise_pending_token: nil
      )
      |> assign_bitrise()
      |> assign_entire_integration(selected_account)
      |> assign(:head_title, "#{dgettext("dashboard_integrations", "Integrations")} · #{selected_account.name} · Tuist")
      |> then(fn socket ->
        if github_installation do
          assign_async(socket, :github_repositories, fn ->
            {:ok, repositories} = VCS.get_github_app_installation_repositories(github_installation)
            {:ok, %{github_repositories: repositories}}
          end)
        else
          assign(socket, github_repositories: %{ok?: true, result: [], loading: false})
        end
      end)
      |> load_entire_repositories()

    {:ok, socket}
  end

  def handle_event("select-entire-project", %{"project_id" => id}, socket) do
    {:noreply, assign(socket, entire_project_id: id)}
  end

  def handle_event("select-entire-repository", %{"repository" => key}, socket) do
    {:noreply, assign(socket, entire_repository_key: key)}
  end

  def handle_event("close-entire-connection-modal", _params, socket) do
    {:noreply, push_event(socket, "close-modal", %{id: "entire-connection-modal"})}
  end

  def handle_event("retry-entire-repositories", _params, socket) do
    {:noreply, load_entire_repositories(socket)}
  end

  def handle_event("create-entire-connection", _params, %{assigns: assigns} = socket) do
    with :ok <- Authorization.authorize(:account_integrations_update, assigns.current_user, assigns.selected_account),
         project when not is_nil(project) <- entire_selected_project(assigns),
         repository when not is_nil(repository) <- entire_selected_repository(assigns),
         {:ok, _} <-
           EntireTrails.connect(assigns.selected_account, %{
             project_id: project.id,
             installation_id: repository.installation_id,
             repository_id: repository.id
           }) do
      {:noreply,
       socket
       |> assign(entire_connections: EntireTrails.connections(assigns.selected_account))
       |> assign(entire_project_id: nil, entire_repository_key: nil)
       |> push_event("close-modal", %{id: "entire-connection-modal"})}
    else
      _ ->
        {:noreply,
         put_flash(socket, :error, dgettext("dashboard_integrations", "Could not connect the Entire repository."))}
    end
  end

  def handle_event("delete-entire-connection", %{"connection_id" => id}, %{assigns: assigns} = socket) do
    with :ok <- Authorization.authorize(:account_integrations_update, assigns.current_user, assigns.selected_account),
         {:ok, _} <- EntireTrails.disconnect(assigns.selected_account, id) do
      {:noreply, assign(socket, entire_connections: EntireTrails.connections(assigns.selected_account))}
    else
      _ -> {:noreply, socket}
    end
  end

  @impl true
  def handle_event("select-origin-installation", %{"installation_id" => id}, socket) do
    if Enum.any?(socket.assigns.origin_installations, &(&1.id == id)) do
      {:noreply,
       assign(socket,
         selected_origin_installation_id: id,
         selected_origin_repository_full_handle: nil,
         origin_error: nil
       )}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_event("select-origin-project", %{"project_id" => id}, socket) do
    project = Enum.find(get_available_projects(socket.assigns), &(to_string(&1.id) == id))
    {:noreply, assign(socket, selected_origin_project_id: project && project.id, origin_error: nil)}
  end

  @impl true
  def handle_event("select-origin-repository", %{"repository" => handle}, socket) do
    repository = Enum.find(get_available_origin_repositories(socket.assigns), &(&1.full_name == handle))

    {:noreply,
     assign(socket,
       selected_origin_repository_full_handle: repository && repository.full_name,
       origin_error: nil
     )}
  end

  @impl true
  def handle_event("close-add-origin-connection-modal", _params, socket) do
    {:noreply,
     socket
     |> reset_origin_selection()
     |> push_event("close-modal", %{id: "add-origin-connection-modal"})}
  end

  @impl true
  def handle_event("retry-origin-details", _params, socket) do
    {:noreply,
     socket
     |> assign(selected_origin_repository_full_handle: nil)
     |> assign_origin_details()}
  end

  @impl true
  def handle_event(
        "connect-origin-project",
        _params,
        %{assigns: %{selected_account: account, current_user: user} = assigns} = socket
      ) do
    with %{} = project <- get_selected_origin_project(assigns),
         %{} = repository <-
           Enum.find(
             get_available_origin_repositories(assigns),
             &(&1.full_name == assigns.selected_origin_repository_full_handle)
           ),
         {:ok, _} <-
           Origin.connect_project(
             account,
             user,
             assigns.selected_origin_installation_id,
             project.id,
             repository.full_name
           ) do
      {:noreply,
       socket
       |> assign(vcs_connections: vcs_connections(account, force: true))
       |> reset_origin_selection()
       |> push_event("close-modal", %{id: "add-origin-connection-modal"})}
    else
      _ ->
        {:noreply,
         assign(socket,
           origin_error:
             dgettext(
               "dashboard_integrations",
               "Could not connect this Origin repository. Check the installation's access and choose an unconnected project."
             )
         )}
    end
  end

  @impl true
  def handle_event("save-gitlab", params, %{assigns: %{selected_account: account}} = socket) do
    if Environment.runners_available?() do
      attrs =
        params
        |> Map.take(["_id", "url", "runner_token", "api_token"])
        |> Map.new(fn
          {"_id", value} -> {:id, String.trim(value)}
          {key, value} -> {String.to_existing_atom(key), String.trim(value)}
        end)

      case GitLab.save_connection(account.id, attrs) do
        {:ok, _} ->
          {:noreply,
           socket
           |> assign(gitlab_connections: GitLab.list_connections(account.id), gitlab_error: nil)
           |> push_event("close-modal", %{id: "connect-gitlab-modal"})}

        {:error, _} ->
          {:noreply,
           assign(
             socket,
             :gitlab_error,
             dgettext(
               "dashboard_integrations",
               "Check the GitLab URL and runner authentication token."
             )
           )}
      end
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_event("disconnect-gitlab", %{"id" => id}, %{assigns: %{selected_account: account}} = socket) do
    :ok = GitLab.delete_connection(account.id, id)
    {:noreply, assign(socket, :gitlab_connections, GitLab.list_connections(account.id))}
  end

  @impl true
  def handle_event("close-connect-gitlab-modal", _params, socket) do
    {:noreply, push_event(socket, "close-modal", %{id: "connect-gitlab-modal"})}
  end

  @impl true
  # The token is the only thing a customer pastes: Tuist reads the
  # workspace from it. A token that sees several workspaces is held in
  # the socket while the customer picks one.
  def handle_event("connect-bitrise", params, %{assigns: %{selected_account: account}} = socket) do
    if Environment.runners_available?() do
      api_token =
        case Map.get(params, "api_token") do
          token when token in [nil, ""] -> socket.assigns.bitrise_pending_token
          token -> token
        end

      case Bitrise.connect(account.id, api_token, Map.get(params, "workspace_slug")) do
        {:ok, _connection} ->
          {:noreply,
           socket
           |> assign(bitrise_error: nil, bitrise_workspace_choices: nil, bitrise_pending_token: nil)
           |> assign_bitrise()
           |> push_event("close-modal", %{id: "connect-bitrise-modal"})}

        {:choose_workspace, workspaces} ->
          {:noreply,
           assign(socket,
             bitrise_error: nil,
             bitrise_workspace_choices: workspaces,
             bitrise_pending_token: String.trim(api_token)
           )}

        {:error, reason} ->
          {:noreply, assign(socket, bitrise_error: bitrise_connect_error(reason))}
      end
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_event("rotate-bitrise-token", %{"api_token" => api_token}, %{assigns: %{selected_account: account}} = socket) do
    case Bitrise.connect(account.id, api_token) do
      {:ok, _connection} ->
        {:noreply,
         socket
         |> assign(
           bitrise_error: nil,
           bitrise_flash: {"success", dgettext("dashboard_integrations", "Bitrise API token updated.")}
         )
         |> assign_bitrise()}

      {:error, reason} ->
        {:noreply, assign(socket, bitrise_error: bitrise_connect_error(reason), bitrise_flash: nil)}
    end
  end

  @impl true
  def handle_event("disconnect-bitrise", _params, %{assigns: %{selected_account: account}} = socket) do
    :ok = Bitrise.delete_connection(account.id)
    {:noreply, socket |> assign(bitrise_error: nil, bitrise_flash: nil) |> assign_bitrise()}
  end

  @impl true
  def handle_event("add-bitrise-pool", params, %{assigns: %{selected_account: account}} = socket) do
    if Environment.runners_available?() do
      attrs =
        params
        |> Map.take(["stack_identifier", "profile_label", "intro_secret"])
        |> Map.new(fn {key, value} -> {String.to_existing_atom(key), String.trim(value)} end)
        |> then(&Map.put(&1, :name, available_pool_name(socket, Map.get(&1, :stack_identifier))))

      case Bitrise.save_pool(account.id, attrs) do
        {:ok, _pool} ->
          {:noreply,
           socket
           |> assign(bitrise_pool_error: nil, bitrise_flash: nil)
           |> assign_bitrise()
           |> push_event("close-modal", %{id: "add-bitrise-pool-modal"})}

        {:error, :no_connection} ->
          {:noreply,
           socket
           |> assign(bitrise_pool_error: nil)
           |> assign_bitrise()
           |> push_event("close-modal", %{id: "add-bitrise-pool-modal"})}

        {:error, :unknown_profile} ->
          {:noreply,
           assign(socket, bitrise_pool_error: dgettext("dashboard_integrations", "Choose one of your Tuist profiles."))}

        {:error, _reason} ->
          {:noreply,
           assign(socket,
             bitrise_pool_error: dgettext("dashboard_integrations", "Choose a runner pool and paste its pool token.")
           )}
      end
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_event("remove-bitrise-pool", %{"id" => id}, %{assigns: %{selected_account: account}} = socket) do
    case Integer.parse(id) do
      {pool_id, ""} -> :ok = Bitrise.delete_pool(account.id, pool_id)
      _ -> :ok
    end

    {:noreply, assign_bitrise(socket)}
  end

  @impl true
  def handle_event("reload-bitrise-pools", _params, socket) do
    {:noreply, assign_bitrise(socket)}
  end

  @impl true
  def handle_event("close-add-bitrise-pool-modal", _params, socket) do
    {:noreply,
     socket
     |> assign(bitrise_pool_error: nil)
     |> push_event("close-modal", %{id: "add-bitrise-pool-modal"})}
  end

  @impl true
  def handle_event("close-connect-bitrise-modal", _params, socket) do
    {:noreply,
     socket
     |> assign(bitrise_error: nil, bitrise_workspace_choices: nil, bitrise_pending_token: nil)
     |> push_event("close-modal", %{id: "connect-bitrise-modal"})}
  end

  @impl true
  def handle_event("close-add-connection-modal", _params, socket) do
    socket =
      socket
      |> clear_flash(:error)
      |> push_event("close-modal", %{id: "add-connection-modal"})

    {:noreply, socket}
  end

  @impl true
  def handle_event("close-connect-buildkite-modal", _params, socket) do
    {:noreply, push_event(socket, "close-modal", %{id: "connect-buildkite-modal"})}
  end

  @impl true
  def handle_event("connect-buildkite", params, %{assigns: %{selected_account: account}} = socket) do
    # Only what the modal showed: the slug and the token on first connect,
    # the token alone afterwards (the slug is edited on the card). The
    # stack key identifies this controller to Buildkite and scopes its
    # reservations, so it is derived from the account rather than typed: a
    # customer-chosen key that collided with another account's would hand
    # them each other's reservations.
    attrs =
      params
      |> Map.take(["organization_slug", "agent_token"])
      |> Map.new(fn {field, value} -> {String.to_existing_atom(field), String.trim(value)} end)
      |> Map.put(:stack_key, "tuist-#{account.id}")

    case Buildkite.upsert_installation(account.id, attrs) do
      {:ok, _installation} ->
        {:noreply,
         socket
         |> assign(buildkite_field_errors: %{}, buildkite_form_error: nil)
         |> assign_buildkite_installation()
         |> push_event("close-modal", %{id: "connect-buildkite-modal"})}

      {:error, changeset} ->
        {field_errors, form_error} = split_buildkite_errors(changeset)

        {:noreply, assign(socket, buildkite_field_errors: field_errors, buildkite_form_error: form_error)}
    end
  end

  @impl true
  def handle_event("validate-buildkite", params, %{assigns: %{buildkite_installation: installation}} = socket) do
    values = Map.merge(socket.assigns.buildkite_form_values, Map.take(params, ["organization_slug", "agent_token"]))

    has_changes =
      String.trim(values["organization_slug"]) != installation.organization_slug or
        String.trim(values["agent_token"]) != ""

    {:noreply, assign(socket, buildkite_form_values: values, buildkite_has_changes: has_changes, buildkite_flash: nil)}
  end

  @impl true
  def handle_event("save-buildkite", params, %{assigns: %{selected_account: account}} = socket) do
    token = params |> Map.get("agent_token", "") |> String.trim()
    attrs = %{organization_slug: params |> Map.get("organization_slug", "") |> String.trim()}

    # A blank token keeps the current one: it is never shown again, so
    # there is nothing for the customer to re-enter.
    attrs = if token == "", do: attrs, else: Map.put(attrs, :agent_token, token)

    case Buildkite.upsert_installation(account.id, attrs) do
      {:ok, _installation} ->
        {:noreply,
         socket
         |> assign(buildkite_field_errors: %{})
         |> assign(buildkite_flash: {"success", dgettext("dashboard_integrations", "Buildkite connection saved.")})
         |> assign_buildkite_installation()}

      {:error, changeset} ->
        {field_errors, form_error} = split_buildkite_errors(changeset)

        {:noreply,
         assign(socket,
           buildkite_field_errors: field_errors,
           buildkite_flash: if(form_error, do: {"error", form_error}),
           buildkite_form_values: Map.take(params, ["organization_slug", "agent_token"])
         )}
    end
  end

  @impl true
  def handle_event("disconnect-buildkite", _params, %{assigns: %{selected_account: account}} = socket) do
    :ok = Buildkite.delete_installation(account.id)

    {:noreply,
     socket
     |> assign(buildkite_field_errors: %{}, buildkite_form_error: nil, buildkite_flash: nil)
     |> assign_buildkite_installation()}
  end

  @impl true
  def handle_event("update-github-client-url", params, socket) do
    raw_url = Map.get(params, "github_client_url", socket.assigns.github_client_url)
    raw_owner = Map.get(params, "github_app_owner", socket.assigns.github_app_owner)
    raw_api_url = Map.get(params, "github_api_url", socket.assigns.github_api_url)
    {url, error} = validate_github_client_url(raw_url, socket.assigns.show_github_enterprise_input)
    # The registration link carries the API URL to the exchange that returns the
    # new App's credentials, so only those who may change it later may set it.
    {api_url, api_error} =
      validate_github_api_url(
        raw_api_url,
        socket.assigns.show_github_enterprise_input and
          github_api_url_editable?(socket.assigns.current_user, socket.assigns.selected_account)
      )

    {github_app_owner, github_app_owner_error} = validate_github_app_owner(raw_owner)

    socket =
      socket
      |> assign(github_client_url: url)
      |> assign(github_client_url_error: error)
      |> assign(github_api_url: api_url, github_api_url_error: api_error)
      |> assign(github_app_owner: github_app_owner)
      |> assign(github_app_owner_error: github_app_owner_error)

    {:noreply, socket}
  end

  @impl true
  def handle_event("validate-github-api-url", params, socket) do
    {url, error} =
      validate_github_api_url(
        Map.get(params, "github_api_url", ""),
        github_api_url_editable?(socket.assigns.current_user, socket.assigns.selected_account)
      )

    {:noreply, assign(socket, github_api_url: url, github_api_url_error: error)}
  end

  @impl true
  def handle_event("save-github-api-url", params, socket) do
    account = socket.assigns.selected_account

    if Authorization.authorize(:account_github_enterprise_api_url_update, socket.assigns.current_user, account) != :ok do
      raise UnauthorizedError,
            dgettext("dashboard_integrations", "You are not authorized to perform this action.")
    end

    with {:ok, installation} <- VCS.get_github_app_installation_for_account(account.id),
         true <- GitHubAppInstallation.enterprise?(installation),
         {:ok, updated} <- VCS.update_github_app_api_url(installation, Map.get(params, "github_api_url", "")) do
      {:noreply,
       socket
       |> assign(github_app_installation: updated, github_api_url: updated.api_url || "", github_api_url_error: nil)
       |> put_flash(:info, dgettext("dashboard_integrations", "GitHub API URL updated."))}
    else
      {:error, %Ecto.Changeset{}} ->
        {:noreply, assign(socket, github_api_url_error: dgettext("dashboard_integrations", "Invalid URL"))}

      _ ->
        {:noreply,
         put_flash(socket, :error, dgettext("dashboard_integrations", "GitHub Enterprise integration not found."))}
    end
  end

  @impl true
  def handle_event("close-" <> id, _params, socket)
      when id in ["github-private-key-modal", "github-webhook-secret-modal", "github-webhook-revoke-modal"] do
    {:noreply, socket |> assign(github_private_key_error: nil) |> push_event("close-modal", %{id: id})}
  end

  @impl true
  def handle_event("rotate-github-private-key", %{"private_key" => private_key}, socket) do
    with {:ok, installation} <- authorized_enterprise_installation(socket),
         {:ok, updated} <- VCS.rotate_github_app_private_key(installation, private_key) do
      {:noreply,
       socket
       |> push_event("close-modal", %{id: "github-private-key-modal"})
       |> assign(
         github_app_installation: updated,
         github_private_key_error: nil,
         github_credentials_flash:
           {"success",
            dgettext(
              "dashboard_integrations",
              "Private key updated. You can now delete the old key in the App's settings on GitHub."
            )}
       )}
    else
      {:error, reason} ->
        {:noreply,
         assign(socket, github_private_key_error: github_private_key_error(reason), github_credentials_flash: nil)}
    end
  end

  @impl true
  def handle_event("rotate-github-webhook-secret", params, socket) do
    with {:ok, installation} <- authorized_enterprise_installation(socket),
         {:ok, updated} <- rotate_webhook_secret(installation, params) do
      {:noreply,
       socket
       |> push_event("close-modal", %{id: "github-webhook-secret-modal"})
       |> push_event("close-modal", %{id: "github-webhook-revoke-modal"})
       |> assign(
         github_app_installation: updated,
         github_private_key_error: nil,
         github_credentials_flash:
           {"success",
            if(params["mode"] == "retire",
              do: dgettext("dashboard_integrations", "Previous webhook secret revoked."),
              else: dgettext("dashboard_integrations", "Webhook secret rotated.")
            )}
       )}
    else
      {:error, _reason} ->
        installation =
          case authorized_enterprise_installation(socket) do
            {:ok, installation} -> installation
            _ -> socket.assigns.github_app_installation
          end

        {:noreply,
         socket
         |> push_event("close-modal", %{id: "github-webhook-secret-modal"})
         |> assign(
           github_app_installation: installation,
           github_private_key_error: nil,
           github_credentials_flash:
             if(installation && installation.webhook_secret_rotation_pending,
               do: nil,
               else:
                 {"error",
                  dgettext(
                    "dashboard_integrations",
                    "Could not update webhook credentials. Refresh the page and try again."
                  )}
             )
         )}
    end
  end

  @impl true
  def handle_event("select-github-com", _params, socket) do
    socket =
      socket
      |> assign(show_github_enterprise_input: false)
      |> assign(github_client_url: VCS.default_client_url())
      |> assign(github_client_url_error: nil)
      |> assign(github_api_url: "", github_api_url_error: nil)
      |> assign(github_app_owner: "")
      |> assign(github_app_owner_error: nil)

    {:noreply, socket}
  end

  @impl true
  def handle_event("select-github-enterprise", _params, socket) do
    if socket.assigns.github_enterprise_available? do
      socket =
        socket
        |> assign(show_github_enterprise_input: true)
        # Don't pre-fill with the default github.com URL — the user has
        # to enter their GHES base URL. Leaving it as the default would
        # let an Enterprise-tab Install button silently install the
        # github.com App, which is exactly the wrong target.
        |> assign(github_client_url: "")
        |> assign(github_client_url_error: nil)
        |> assign(github_api_url: "", github_api_url_error: nil)
        |> assign(github_app_owner: "")
        |> assign(github_app_owner_error: nil)

      {:noreply, socket}
    else
      # Defense in depth: the tab is hidden in the UI for non-Enterprise
      # accounts, so reaching this branch implies a fabricated event.
      {:noreply, socket}
    end
  end

  @impl true
  def handle_event("select-project", %{"project_id" => project_id}, socket) do
    {:noreply, assign(socket, selected_project_id: String.to_integer(project_id))}
  end

  @impl true
  def handle_event("select-repository", %{"repository" => repository_full_handle}, socket) do
    {:noreply, socket |> clear_flash(:error) |> assign(selected_repository_full_handle: repository_full_handle)}
  end

  @impl true
  def handle_event(
        "create-connection",
        _params,
        %{
          assigns:
            %{
              selected_repository_full_handle: repository_full_handle,
              selected_account: selected_account,
              current_user: current_user
            } = assigns
        } = socket
      ) do
    project = get_selected_project(assigns)

    with %{} = installation <- assigns.github_app_installation,
         %{} = repository <- find_installation_repository(assigns, installation, repository_full_handle),
         {:ok, _connection} <-
           Projects.create_vcs_connection(%{
             project_id: if(project, do: project.id),
             provider: :github,
             repository_full_handle: repository.full_name,
             created_by_id: current_user.id,
             github_app_installation_id: installation.id
           }) do
      sync_default_branch(project, repository)
      vcs_connections = vcs_connections(selected_account, force: true)

      socket =
        socket
        |> clear_flash()
        |> assign(vcs_connections: vcs_connections)
        |> assign(selected_project_id: nil)
        |> assign(selected_repository_full_handle: nil)
        |> push_event("close-modal", %{id: "add-connection-modal"})

      {:noreply, socket}
    else
      {:error, _changeset} ->
        {:noreply,
         put_flash(socket, :error, dgettext("dashboard_integrations", "The project connection could not be created."))}

      nil ->
        {:noreply,
         put_flash(
           socket,
           :error,
           dgettext(
             "dashboard_integrations",
             "The selected repository is not accessible to this account's GitHub App installation."
           )
         )}
    end
  end

  @impl true
  def handle_event("delete-connection", %{"connection_id" => connection_id}, %{assigns: assigns} = socket) do
    %{selected_account: selected_account, current_user: current_user} = assigns

    with {:ok, connection} <- Projects.get_vcs_connection(connection_id),
         connection = Tuist.Repo.preload(connection, project: [:account]),
         :ok <- Authorization.authorize(:account_integrations_update, current_user, connection.project.account) do
      {:ok, _} = Projects.delete_vcs_connection(connection)
      vcs_connections = vcs_connections(selected_account, force: true)
      {:noreply, assign(socket, vcs_connections: vcs_connections)}
    else
      _ -> {:noreply, socket}
    end
  end

  # When a project is connected to a GitHub repository, adopt the
  # repository's default branch as the project's baseline branch. The
  # repository list already carries `default_branch`, so this is a free
  # metadata copy with no extra GitHub call. Only the initial connection
  # syncs; a later manual edit in project settings is preserved.
  defp sync_default_branch(nil, _repository), do: :ok

  defp sync_default_branch(project, %{default_branch: default_branch})
       when is_binary(default_branch) and default_branch != "" do
    Projects.update_project(project, %{default_branch: default_branch})
  end

  defp sync_default_branch(_project, _repository), do: :ok

  # The dropdown only lists repositories the installation can access, but
  # the event payload is client-controlled, so the selection is checked
  # against the installation's repositories on the server before linking.
  # The list loaded at mount is reused; it is fetched again only if that
  # load hasn't succeeded.
  defp find_installation_repository(_assigns, _installation, repository_full_handle)
       when not is_binary(repository_full_handle), do: nil

  defp find_installation_repository(assigns, installation, repository_full_handle) do
    repositories =
      case assigns.github_repositories do
        %{ok?: true, result: repositories} ->
          repositories

        _ ->
          case VCS.get_github_app_installation_repositories(installation) do
            {:ok, repositories} -> repositories
            _ -> []
          end
      end

    Enum.find(repositories, &(&1.full_name == repository_full_handle))
  end

  defp get_available_projects(%{selected_account: selected_account, vcs_connections: vcs_connections}) do
    connected_project_ids = MapSet.new(vcs_connections, & &1.project_id)

    selected_account.projects
    |> Enum.reject(fn project -> MapSet.member?(connected_project_ids, project.id) end)
    |> Enum.sort_by(& &1.name, :asc)
  end

  attr(:connection, :map, required: true)
  attr(:actions_id, :string, required: true)
  slot(:repository_icon, required: true)

  defp project_connection(assigns) do
    ~H"""
    <.card_section data-part="connection-card-section" data-value={@connection.id}>
      <div data-part="header">
        <div data-part="item">
          <div data-part="icon"><.brand_tuist /></div>
          <span data-part="label">{@connection.project.name}</span>
        </div>
        <div data-part="icon"><.arrows_exchange /></div>
        <div data-part="item">
          <div data-part="icon">{render_slot(@repository_icon)}</div>
          <span data-part="label">{@connection.repository_full_handle}</span>
        </div>
      </div>
      <div data-part="footer">
        <span data-part="subtitle">{get_connection_info(@connection)}</span>
        <.inline_dropdown
          id={@actions_id}
          label={dgettext("dashboard_integrations", "Manage")}
        >
          <.menu_item
            label={dgettext("dashboard_integrations", "Remove connection")}
            value="remove"
            phx-click="delete-connection"
            phx-value-connection_id={@connection.id}
          >
            <:icon><.trash /></:icon>
          </.menu_item>
        </.inline_dropdown>
      </div>
    </.card_section>
    """
  end

  attr(:result, AsyncResult, required: true)

  defp origin_repository_status(assigns) do
    ~H"""
    <.alert
      :if={@result.loading}
      status="information"
      type="secondary"
      size="small"
      title={dgettext("dashboard_integrations", "Loading repositories...")}
    />
    <.alert
      :if={@result.failed}
      status="error"
      type="secondary"
      size="large"
      title={dgettext("dashboard_integrations", "Could not load Origin repositories")}
      description={
        dgettext(
          "dashboard_integrations",
          "Try again or manage the integration to check its repository access."
        )
      }
    >
      <:action>
        <.button
          label={dgettext("dashboard_integrations", "Retry")}
          variant="secondary"
          phx-click="retry-origin-details"
        />
      </:action>
    </.alert>
    """
  end

  defp assign_origin_details(socket) do
    %{selected_account: account, current_user: user, origin_installations: installations} = socket.assigns

    assign_async(
      socket,
      :origin_details,
      fn ->
        installations
        |> Enum.reduce_while({:ok, %{}}, fn installation, {:ok, details} ->
          case Origin.installation_details(account, user, installation.id) do
            {:ok, detail} -> {:cont, {:ok, Map.put(details, installation.id, detail)}}
            {:error, _} -> {:halt, {:error, :origin_unavailable}}
          end
        end)
        |> case do
          {:ok, details} -> {:ok, %{origin_details: details}}
          {:error, _} = error -> error
        end
      end,
      reset: true
    )
  end

  defp select_default_origin_installation(socket) do
    installation = List.first(socket.assigns.origin_installations)
    assign(socket, selected_origin_installation_id: installation && installation.id)
  end

  defp reset_origin_selection(socket) do
    assign(socket,
      selected_origin_project_id: nil,
      selected_origin_repository_full_handle: nil,
      origin_error: nil
    )
  end

  defp origin_installation_detail(assigns, id) do
    case assigns.origin_details do
      %{ok?: true, loading: nil, result: details} -> Map.get(details, id)
      _ -> nil
    end
  end

  defp origin_namespace_label(assigns, id) do
    case origin_installation_detail(assigns, id) do
      %{namespace: namespace} when is_binary(namespace) and namespace != "" -> namespace
      _ -> dgettext("dashboard_integrations", "Origin account")
    end
  end

  defp get_available_origin_repositories(assigns) do
    case origin_installation_detail(assigns, assigns.selected_origin_installation_id) do
      %{repositories: repositories} -> repositories
      _ -> []
    end
  end

  defp get_selected_origin_project(assigns) do
    projects = get_available_projects(assigns)

    case {assigns.selected_origin_project_id, projects} do
      {nil, [project]} -> project
      {id, _} -> Enum.find(projects, &(&1.id == id))
    end
  end

  defp get_available_repositories(%{github_repositories: github_repositories_async}) do
    repositories =
      if github_repositories_async.ok? do
        github_repositories_async.result
      else
        []
      end

    Enum.sort_by(repositories, & &1.full_name, :asc)
  end

  defp get_selected_project(assigns) do
    selected_id =
      case get_available_projects(assigns) do
        [single_project] when is_nil(assigns.selected_project_id) -> single_project.id
        _ -> assigns.selected_project_id
      end

    if selected_id do
      Enum.find(assigns.selected_account.projects, fn p -> p.id == selected_id end)
    end
  end

  defp get_connection_info(vcs_connection) do
    time_ago = DateFormatter.from_now(vcs_connection.inserted_at)

    if is_nil(Map.get(vcs_connection, :created_by)) do
      dgettext("dashboard_integrations", "Connected %{time_ago}", time_ago: time_ago)
    else
      dgettext("dashboard_integrations", "Connected %{time_ago} by %{name}",
        time_ago: time_ago,
        name: vcs_connection.created_by.account.name
      )
    end
  end

  # The Install button is disabled when:
  #   * The current URL has a validation error.
  #   * The Enterprise tab is showing and the URL is empty or still
  #     collapsed to the github.com default. Clicking Install in that
  #     state would silently target github.com from inside the GHES tab.
  #   * The github.com tab is showing but the deployment has no
  #     github.com App configured. The install URL embeds
  #     `TUIST_GITHUB_APP_NAME`, so without it the button sends the user
  #     to `https://github.com/apps//installations/new`, which 404s.
  defp install_button_disabled?(assigns) do
    not is_nil(assigns.github_client_url_error) or
      not is_nil(assigns.github_api_url_error) or
      not is_nil(assigns.github_app_owner_error) or
      (assigns.show_github_enterprise_input and
         (assigns.github_client_url in ["", nil] or
            assigns.github_client_url == VCS.default_client_url())) or
      (not assigns.show_github_enterprise_input and not assigns.github_app_configured?)
  end

  defp validate_github_client_url(raw_url, enterprise_tab?) do
    trimmed = raw_url |> to_string() |> String.trim()

    cond do
      trimmed == "" ->
        validate_empty_github_client_url(enterprise_tab?)

      enterprise_tab? and github_com_url?(trimmed) ->
        {trimmed, dgettext("dashboard_integrations", "Use a GitHub Enterprise Server URL")}

      true ->
        validate_non_empty_github_client_url(trimmed, enterprise_tab?)
    end
  end

  defp validate_empty_github_client_url(true) do
    # On the Enterprise tab the URL is required and must not silently
    # collapse to the github.com default — that would let the Install
    # button target github.com from inside the GHES tab.
    {"", dgettext("dashboard_integrations", "Required")}
  end

  defp validate_empty_github_client_url(false) do
    {VCS.default_client_url(), nil}
  end

  defp validate_non_empty_github_client_url(trimmed, enterprise_tab?) do
    case VCS.validate_client_url(trimmed) do
      {:ok, url} ->
        validate_enterprise_github_client_url(url, enterprise_tab?)

      {:error, _} ->
        {trimmed, dgettext("dashboard_integrations", "Invalid URL")}
    end
  end

  defp validate_enterprise_github_client_url(url, true) do
    if github_enterprise_base_url?(url) do
      {url, nil}
    else
      {url, dgettext("dashboard_integrations", "Use a GitHub Enterprise Server URL")}
    end
  end

  defp validate_enterprise_github_client_url(url, false) do
    {url, nil}
  end

  # Rechecked on each event, so a member who loses the right keeps no way to set it.
  defp github_api_url_editable?(user, account),
    do: Authorization.authorize(:account_github_enterprise_api_url_update, user, account) == :ok

  defp validate_github_api_url(_raw_url, false), do: {"", nil}

  defp validate_github_api_url(raw_url, true) do
    case VCS.validate_api_url(raw_url) do
      {:ok, url} -> {url || "", nil}
      {:error, _} -> {to_string(raw_url), dgettext("dashboard_integrations", "Invalid URL")}
    end
  end

  defp validate_github_app_owner(raw_owner) do
    trimmed = raw_owner |> to_string() |> String.trim()

    cond do
      trimmed == "" ->
        {"", nil}

      Regex.match?(~r/^[A-Za-z0-9](?:[A-Za-z0-9-]{0,37}[A-Za-z0-9])?$/, trimmed) ->
        {trimmed, nil}

      true ->
        {trimmed, dgettext("dashboard_integrations", "Invalid organization")}
    end
  end

  defp github_com_url?(url) do
    case URI.parse(url) do
      %URI{scheme: "https", host: "github.com"} -> true
      _ -> false
    end
  end

  defp github_enterprise_base_url?(url) do
    case URI.parse(url) do
      %URI{host: host, path: path, query: nil, fragment: nil} when is_binary(host) ->
        path in [nil, "", "/"]

      _ ->
        false
    end
  end

  # The GitHub integration card is shown when ANY of:
  #   * The github.com Tuist App env vars are set (the hosted Tuist server
  #     always has them);
  #   * An installation already exists for the account (GHES install
  #     persisted via the manifest flow even with no env vars);
  #   * The account is entitled to GHES (so they can start the manifest
  #     flow without github.com env vars on a self-hosted Tuist).
  defp github_card_visible?(account, github_installation) do
    Environment.github_app_configured?() or
      not is_nil(github_installation) or
      Entitlements.allows?(account, :github_enterprise_server)
  end

  # Rendered on both sides of the connected/not-connected split, so the
  # header is defined once.
  defp buildkite_header(assigns) do
    ~H"""
    <div data-part="header">
      <span data-part="title">{dgettext("dashboard_integrations", "Buildkite")}</span>
      <span data-part="subtitle">
        {dgettext(
          "dashboard_integrations",
          "Run Buildkite jobs on Tuist runners. Tuist watches the self-hosted queues in your cluster and runs what it finds there."
        )}
      </span>
    </div>
    """
  end

  attr :any_pools?, :boolean, required: true
  attr :paired?, :boolean, required: true

  defp bitrise_pools_status(%{any_pools?: false} = assigns) do
    ~H"""
    <div data-part="empty">
      <span data-part="hint">
        {dgettext(
          "dashboard_integrations",
          "This workspace has no self-hosted runner pools yet. Create one in Bitrise under Workspace settings, then Infrastructure."
        )}
      </span>
      <.button
        type="button"
        label={dgettext("dashboard_integrations", "Reload pools")}
        variant="secondary"
        size="small"
        phx-click="reload-bitrise-pools"
      />
    </div>
    """
  end

  defp bitrise_pools_status(assigns) do
    ~H"""
    <span :if={not @paired?} data-part="hint">
      {dgettext("dashboard_integrations", "No runner pools are paired yet.")}
    </span>
    """
  end

  # `pools` is nil when Bitrise could not list the workspace's pools, and
  # the stack ID is typed instead.
  attr :pools, :any, default: nil
  attr :profile_labels, :list, required: true
  attr :error, :string, default: nil

  defp bitrise_pool_modal(assigns) do
    ~H"""
    <form id="add-bitrise-pool-form" phx-submit="add-bitrise-pool">
      <.modal
        id="add-bitrise-pool-modal"
        title={dgettext("dashboard_integrations", "Add a runner pool")}
        description={
          dgettext(
            "dashboard_integrations",
            "Pair a Bitrise runner pool with the Tuist profile its builds should run on."
          )
        }
        header_size="large"
        on_dismiss="close-add-bitrise-pool-modal"
      >
        <:trigger :let={attrs}>
          <.button
            label={dgettext("dashboard_integrations", "Add pool")}
            variant="secondary"
            size="small"
            {attrs}
          />
        </:trigger>
        <.content_divider />
        <div data-part="add-bitrise-pool">
          <.alert :if={@error} status="error" type="secondary" size="small" title={@error} />
          <.bitrise_pool_fields pools={@pools} profile_labels={@profile_labels} />
          <div data-part="actions">
            <.button
              type="submit"
              label={dgettext("dashboard_integrations", "Add pool")}
              variant="primary"
            />
          </div>
        </div>
      </.modal>
    </form>
    """
  end

  attr :pools, :any, required: true
  attr :profile_labels, :list, required: true

  defp bitrise_pool_fields(assigns) do
    ~H"""
    <div data-part="fields">
      <div :if={@pools} data-part="field">
        <.label label={dgettext("dashboard_integrations", "Runner pool")} required />
        <.select
          id="bitrise-pool-stack"
          name="stack_identifier"
          label={dgettext("dashboard_integrations", "Runner pool")}
          value={List.first(@pools).stack_identifier}
        >
          <:item :for={pool <- @pools} value={pool.stack_identifier} label={pool.name} />
        </.select>
      </div>
      <.text_input
        :if={is_nil(@pools)}
        id="bitrise-pool-stack"
        name="stack_identifier"
        type="basic"
        label={dgettext("dashboard_integrations", "Stack ID")}
        hint={
          dgettext(
            "dashboard_integrations",
            "Tuist couldn't load your runner pools from Bitrise. Enter the pool's stack ID, which starts with agent-pool-."
          )
        }
        value=""
        required
        show_required
      />
      <div data-part="field">
        <.label
          label={dgettext("dashboard_integrations", "Tuist profile")}
          required
          tooltip={dgettext("dashboard_integrations", "The machine this pool's builds run on.")}
          tooltip_id="bitrise-pool-profile-tooltip"
        />
        <.select
          id="bitrise-pool-profile"
          name="profile_label"
          label={dgettext("dashboard_integrations", "Tuist profile")}
          value={TuistWeb.IntegrationsLive.default_bitrise_profile(@pools, @profile_labels)}
        >
          <:item :for={label <- @profile_labels} value={label} label={label} />
        </.select>
      </div>
      <.text_input
        id="bitrise-pool-secret"
        name="intro_secret"
        type="password"
        input_type="password"
        label={dgettext("dashboard_integrations", "Pool token")}
        label_tooltip={
          dgettext(
            "dashboard_integrations",
            "Bitrise shows a pool's token once, when you create the pool. If you didn't save it, create the pool again."
          )
        }
        value=""
        required
        show_required
      />
    </div>
    """
  end

  defp assign_bitrise(%{assigns: %{runner_integrations_visible?: false}} = socket) do
    assign(socket,
      bitrise_connection: nil,
      bitrise_pools: [],
      bitrise_profile_labels: [],
      bitrise_available_pools: AsyncResult.ok([])
    )
  end

  defp assign_bitrise(%{assigns: %{selected_account: account}} = socket) do
    connection = Bitrise.get_connection(account.id)

    socket =
      assign(socket,
        bitrise_connection: connection,
        bitrise_pools: if(connection, do: Bitrise.list_pools(account.id), else: []),
        bitrise_profile_labels:
          if(connection, do: Enum.map(Profiles.list_for_account(account), &Profile.dispatch_label/1), else: [])
      )

    # The pool picker reads the workspace's pools from Bitrise, which must
    # not hold up the page.
    if connection do
      account_id = account.id

      assign_async(socket, :bitrise_available_pools, fn ->
        case Bitrise.available_pools(account_id) do
          {:ok, pools} -> {:ok, %{bitrise_available_pools: pools}}
          {:error, reason} -> {:error, reason}
        end
      end)
    else
      assign(socket, bitrise_available_pools: AsyncResult.ok([]))
    end
  end

  defp available_pool_name(%{assigns: %{bitrise_available_pools: %AsyncResult{ok?: true, result: pools}}}, stack)
       when is_list(pools) do
    Enum.find_value(pools, &(&1.stack_identifier == stack && &1.name))
  end

  defp available_pool_name(_socket, _stack), do: nil

  defp bitrise_connect_error(reason) when reason in [:invalid_token, :unauthorized, :forbidden],
    do: dgettext("dashboard_integrations", "Bitrise rejected this API token.")

  defp bitrise_connect_error(:no_workspace),
    do: dgettext("dashboard_integrations", "This API token can't see any Bitrise workspace.")

  defp bitrise_connect_error(:workspace_not_visible),
    do:
      dgettext(
        "dashboard_integrations",
        "This API token can't see the connected workspace. Disconnect first to switch workspaces."
      )

  defp bitrise_connect_error(_reason),
    do: dgettext("dashboard_integrations", "Tuist couldn't reach Bitrise. Try again in a moment.")

  @doc """
  The profile the pool form starts on: the one named like the first pool
  offered, as the setup guide suggests naming pools, or the first profile.
  """
  def default_bitrise_profile([%{name: name} | _pools], profile_labels) do
    if name in profile_labels, do: name, else: List.first(profile_labels)
  end

  def default_bitrise_profile(_pools, profile_labels), do: List.first(profile_labels)

  @doc """
  The connected workspace's pools that are not bound to a profile yet.
  """
  def unconnected_bitrise_pools(available, connected) do
    connected_stacks = MapSet.new(connected, & &1.stack_identifier)
    Enum.reject(available, &MapSet.member?(connected_stacks, &1.stack_identifier))
  end

  defp assign_buildkite_installation(%{assigns: %{selected_account: account}} = socket) do
    installation = Buildkite.get_installation(account.id)

    socket
    |> assign(buildkite_installation: installation)
    |> assign(buildkite_has_changes: false)
    |> assign(
      buildkite_form_values: %{
        "organization_slug" => (installation && installation.organization_slug) || "",
        "agent_token" => ""
      }
    )
  end

  # Errors land on the input that caused them. `stack_key` is derived, not
  # typed, so it has no input to attach to and would be invisible as a
  # field error; it becomes a banner instead.
  defp split_buildkite_errors(changeset) do
    errors =
      Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
        Regex.replace(~r/%\{(\w+)\}/, message, fn _whole, key ->
          opts |> Keyword.get(String.to_existing_atom(key), "") |> to_string()
        end)
      end)

    {shown, hidden} = Enum.split_with(errors, fn {field, _} -> field in @buildkite_form_fields end)

    field_errors = Map.new(shown, fn {field, messages} -> {Atom.to_string(field), List.first(messages)} end)

    form_error =
      hidden
      |> Enum.flat_map(fn {field, messages} -> Enum.map(messages, &"#{field} #{&1}") end)
      |> List.first()

    {field_errors, form_error}
  end

  defp assign_entire_integration(socket, account) do
    enabled? = EntireTrails.enabled?(account)

    assign(socket,
      entire_enabled?: enabled?,
      entire_installed?: enabled? and EntireTrails.installations(account) != [],
      entire_connections: if(enabled?, do: EntireTrails.connections(account), else: []),
      entire_project_id: nil,
      entire_repository_key: nil
    )
  end

  defp load_entire_repositories(socket) do
    account = socket.assigns.selected_account

    if socket.assigns.entire_enabled? do
      assign_async(socket, :entire_repositories, fn ->
        with {:ok, repositories} <- EntireTrails.repositories(account) do
          {:ok, %{entire_repositories: Enum.sort_by(repositories, & &1.name)}}
        end
      end)
    else
      assign(socket, entire_repositories: %{ok?: true, result: [], loading: false, failed: nil})
    end
  end

  defp entire_available_projects(assigns) do
    connected = MapSet.new(assigns.entire_connections, & &1.project_id)
    assigns.selected_account.projects |> Enum.reject(&MapSet.member?(connected, &1.id)) |> Enum.sort_by(& &1.name)
  end

  defp entire_selected_project(assigns) do
    case entire_available_projects(assigns) do
      [project] -> project
      projects -> Enum.find(projects, &(to_string(&1.id) == assigns.entire_project_id))
    end
  end

  defp entire_available_repositories(assigns) do
    if assigns.entire_repositories.ok?, do: assigns.entire_repositories.result, else: []
  end

  defp entire_selected_repository(assigns) do
    Enum.find(entire_available_repositories(assigns), &(entire_repository_key(&1) == assigns.entire_repository_key))
  end

  defp entire_repository_key(repository), do: repository.installation_id <> ":" <> repository.id

  defp vcs_connections(account, opts \\ []) do
    force = Keyword.get(opts, :force, false)

    account =
      Tuist.Repo.preload(
        account,
        [
          projects: [vcs_connection: [created_by: [:account], project: []]]
        ],
        force: force
      )

    account.projects
    |> Enum.filter(& &1.vcs_connection)
    |> Enum.map(& &1.vcs_connection)
  end

  defp rotate_webhook_secret(installation, %{"mode" => "retire"}) do
    VCS.revoke_previous_github_app_webhook_secret(installation)
  end

  defp rotate_webhook_secret(installation, params) do
    VCS.rotate_github_app_webhook_secret(installation,
      revoke_previous: params["revoke_previous"] == "true" or params["mode"] == "emergency"
    )
  end

  defp authorized_enterprise_installation(socket) do
    account = socket.assigns.selected_account

    if Authorization.authorize(:account_integrations_update, socket.assigns.current_user, account) != :ok do
      raise UnauthorizedError,
            dgettext("dashboard_integrations", "You are not authorized to perform this action.")
    end

    case VCS.get_github_app_installation_for_account(account.id) do
      {:ok, installation} ->
        if GitHubAppInstallation.per_installation_credentials?(installation),
          do: {:ok, installation},
          else: {:error, :no_installation_credentials}

      {:error, _} ->
        {:error, :no_installation_credentials}
    end
  end

  defp github_private_key_error(:invalid_private_key),
    do: dgettext("dashboard_integrations", "Paste the complete PEM file, including its BEGIN and END lines.")

  defp github_private_key_error(:app_mismatch),
    do: dgettext("dashboard_integrations", "This key belongs to a different GitHub App.")

  defp github_private_key_error(:unauthorized),
    do: dgettext("dashboard_integrations", "GitHub did not accept this key for the App.")

  defp github_private_key_error(:no_installation_credentials),
    do: dgettext("dashboard_integrations", "GitHub Enterprise integration not found.")

  defp github_private_key_error(_),
    do:
      dgettext(
        "dashboard_integrations",
        "Tuist could not reach your GitHub API URL to check the key. The current key was kept."
      )
end
