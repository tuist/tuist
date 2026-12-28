defmodule TuistWeb.UserPermissionsLive do
  @moduledoc """
  The User permissions tab of an organization's Members page, where admins choose
  what the User role allows. Admin and Viewer keep fixed permissions. One set
  applies to every way a member reaches Tuist: the web app, the CLI, the API and
  agents connected through MCP.

  The editor groups the permission catalog into switches. A switch is on when
  the role holds every key it covers. What Viewer holds has no switch, because
  User always includes it. Five more have none. Three hand out more than the
  role holds: managing sign-on, whose SCIM tokens can make anyone an admin;
  workload identities, whose trust policies grant account-wide CI access; and
  agent integrations, whose workspaces also get sandboxes and remote builds.
  Images and Luft workspaces stay with admins, as before roles held permissions.
  `Tuist.Accounts.OrganizationRole` refuses to store those five.

  Each switch saves as it is flipped, to the role's
  `Tuist.Accounts.OrganizationRole` row, which `Tuist.Authorization.Access`
  reads on the next request. Resetting to the defaults saves at once too.
  """
  use TuistWeb, :live_view
  use Noora

  alias Tuist.Accounts
  alias Tuist.Authorization
  alias Tuist.Authorization.Permissions
  alias Tuist.FeatureFlags
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.Errors.UnauthorizedError

  @never_agent ~w(account:roles:write account:organization:delete)

  @impl true
  def mount(_params, _session, %{assigns: %{selected_account: account, current_user: user}} = socket) do
    if not Accounts.organization?(account) or not FeatureFlags.user_permissions_enabled?(account) do
      raise NotFoundError
    end

    if Authorization.authorize(:organization_read, user, account) != :ok do
      raise UnauthorizedError, dgettext("dashboard_account", "You are not authorized to perform this action.")
    end

    {:ok, organization} = Accounts.get_organization_by_id(account.organization_id)

    socket =
      socket
      |> assign(
        head_title: "#{dgettext("dashboard_account", "User permissions")} · #{account.name} · Tuist",
        organization: organization,
        can_edit?: may_edit?(user, account),
        save_error: nil,
        failed_saves: 0
      )
      |> load_role()

    {:ok, socket}
  end

  @impl true
  def handle_event("toggle", %{"switch" => switch_id}, %{assigns: %{can_edit?: true}} = socket) do
    switch = Enum.find(switches(), &(&1.id == switch_id))

    cond do
      is_nil(switch) -> {:noreply, socket}
      # The page may have been open since before the member stopped being an admin.
      may_edit?(socket.assigns.current_user, socket.assigns.selected_account) -> {:noreply, flip(socket, switch)}
      true -> {:noreply, assign(socket, can_edit?: false)}
    end
  end

  def handle_event("reset-defaults", _params, %{assigns: %{can_edit?: true}} = socket) do
    if may_edit?(socket.assigns.current_user, socket.assigns.selected_account),
      do: {:noreply, socket |> load_role() |> save(Permissions.for_preset(:user))},
      else: {:noreply, assign(socket, can_edit?: false)}
  end

  # Members who can't edit see disabled controls; ignore events sent anyway.
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp may_edit?(user, account), do: Authorization.authorize(:user_permissions_update, user, account) == :ok

  # Applies what the member saw and flipped to the role as it is stored now, so a
  # page opened earlier doesn't undo what another admin changed since.
  defp flip(%{assigns: %{permissions: shown}} = socket, switch) do
    socket = load_role(socket)
    save(socket, set(socket.assigns.permissions, switch, not held?(shown, switch)))
  end

  defp save(%{assigns: %{current_user: user}} = socket, permissions) do
    attrs = %{
      permissions: Enum.to_list(permissions),
      # The stored row still has a separate agent column; mirror the single
      # set into it, minus the keys that column can never hold.
      agent_permissions: permissions |> MapSet.difference(MapSet.new(@never_agent)) |> Enum.to_list()
    }

    case Accounts.update_organization_role(socket.assigns.role, attrs, actor: user, source: :dashboard) do
      {:ok, _role} ->
        socket |> load_role() |> assign(save_error: nil)

      {:error, changeset} ->
        message =
          changeset
          |> Ecto.Changeset.traverse_errors(fn {msg, _opts} -> msg end)
          |> Enum.map_join("; ", fn {field, msgs} -> "#{field} #{Enum.join(msgs, ", ")}" end)

        assign(socket, save_error: message, failed_saves: socket.assigns.failed_saves + 1)
    end
  end

  defp load_role(socket) do
    role = socket.assigns.organization |> Accounts.organization_roles() |> Enum.find(&(&1.preset == :user))
    assign(socket, role: role, permissions: MapSet.new(role.permissions))
  end

  ## Switch rules

  defp set(permissions, switch, true), do: MapSet.union(permissions, MapSet.new(with_requirements(switch)))

  defp set(permissions, switch, false) do
    keys = [switch | dependents(switch)] |> Enum.flat_map(& &1.keys) |> MapSet.new()
    MapSet.difference(permissions, keys)
  end

  defp with_requirements(%{requires: nil, keys: keys}), do: keys

  defp with_requirements(%{requires: required, keys: keys}),
    do: keys ++ with_requirements(Enum.find(switches(), &(&1.id == required)))

  defp dependents(switch) do
    direct = Enum.filter(switches(), &(&1.requires == switch.id))
    direct ++ Enum.flat_map(direct, &dependents/1)
  end

  defp held?(set, switch), do: Enum.all?(switch.keys, &MapSet.member?(set, &1))

  ## Catalog presentation

  defp areas do
    [
      {:organization, dgettext("dashboard_account", "Organization")},
      {:members, dgettext("dashboard_account", "Members")},
      {:billing, dgettext("dashboard_account", "Billing")},
      {:access, dgettext("dashboard_account", "Access and security")},
      {:integrations, dgettext("dashboard_account", "Integrations")},
      {:projects, dgettext("dashboard_account", "Projects")},
      {:insights, dgettext("dashboard_account", "Insights")},
      {:cache, dgettext("dashboard_account", "Cache")},
      {:runners, dgettext("dashboard_account", "Runners")},
      {:sandboxes, dgettext("dashboard_account", "Sandboxes")}
    ]
  end

  defp switches do
    [
      sw(
        "org-manage",
        :organization,
        dgettext("dashboard_account", "Manage organization settings"),
        dgettext("dashboard_account", "Rename the organization and change its general settings."),
        ["account:organization:write"]
      ),
      sw(
        "org-delete",
        :organization,
        dgettext("dashboard_account", "Delete organization"),
        dgettext("dashboard_account", "Permanently delete the organization and everything in it."),
        ["account:organization:delete"]
      ),
      sw(
        "members-invite",
        :members,
        dgettext("dashboard_account", "Invite members"),
        dgettext("dashboard_account", "See pending invitations, invite people and cancel invitations."),
        ["account:invitations:read", "account:invitations:write"]
      ),
      sw(
        "members-manage",
        :members,
        dgettext("dashboard_account", "Manage members"),
        dgettext("dashboard_account", "Change members' roles and remove members."),
        ["account:members:write"]
      ),
      sw(
        "billing-manage",
        :billing,
        dgettext("dashboard_account", "Manage billing"),
        dgettext("dashboard_account", "See the plan and invoices, and change the plan and payment method."),
        ["account:billing:read", "account:billing:write"]
      ),
      sw(
        "tokens-view",
        :access,
        dgettext("dashboard_account", "View account tokens"),
        dgettext("dashboard_account", "See the account tokens and when they were last used."),
        ["account:tokens:read"]
      ),
      sw(
        "tokens-manage",
        :access,
        dgettext("dashboard_account", "Manage account tokens"),
        dgettext("dashboard_account", "Create and revoke tokens that act for the whole account."),
        ["account:tokens:write"],
        requires: "tokens-view"
      ),
      sw(
        "secrets-view",
        :access,
        dgettext("dashboard_account", "View secrets"),
        dgettext(
          "dashboard_account",
          "See the vaults, their secrets' names, what receives them and their activity, never the values."
        ),
        ["account:secrets:read"]
      ),
      sw(
        "secrets-manage",
        :access,
        dgettext("dashboard_account", "Manage secrets"),
        dgettext(
          "dashboard_account",
          "Change vaults and their secrets, choose what receives them, and reach into jobs that did."
        ),
        ["account:secrets:write"],
        requires: "secrets-view"
      ),
      sw(
        "audit-log-view",
        :access,
        dgettext("dashboard_account", "View audit log"),
        dgettext(
          "dashboard_account",
          "See who changed the account's vaults, webhooks, trust policies, images and connections."
        ),
        ["account:audit_log:read"]
      ),
      sw(
        "integrations-manage",
        :integrations,
        dgettext("dashboard_account", "Manage integrations"),
        dgettext("dashboard_account", "Connect GitHub and other services, and manage webhooks and AI settings."),
        ["account:integrations:write", "account:webhooks:write", "account:ai:write"]
      ),
      sw(
        "projects-create",
        :projects,
        dgettext("dashboard_account", "Create projects"),
        dgettext("dashboard_account", "Add new projects to the organization."),
        ["account:projects:create"]
      ),
      sw(
        "projects-manage",
        :projects,
        dgettext("dashboard_account", "Manage project settings"),
        dgettext("dashboard_account", "Change settings, notifications and repository connections."),
        ["project:admin:write"]
      ),
      sw(
        "projects-delete",
        :projects,
        dgettext("dashboard_account", "Delete projects"),
        dgettext("dashboard_account", "Permanently delete a project and its data."),
        ["project:delete"]
      ),
      sw(
        "insights-write",
        :insights,
        dgettext("dashboard_account", "Upload results"),
        dgettext(
          "dashboard_account",
          "Upload builds, tests, runs, bundles and previews, mark tests flaky, and download run session archives."
        ),
        # An archive can hold credentials that write, so only those who may write read it.
        ~w(project:builds:write project:tests:write project:runs:write project:runs:read_session project:bundles:write project:previews:write)
      ),
      sw(
        "insights-delete",
        :insights,
        dgettext("dashboard_account", "Delete bundles and previews"),
        dgettext("dashboard_account", "Remove uploaded bundles and previews."),
        ["project:bundles:delete", "project:previews:delete"]
      ),
      sw(
        "alerts-manage",
        :insights,
        dgettext("dashboard_account", "Manage alerts"),
        dgettext("dashboard_account", "Create and change alert rules."),
        ["project:alerts:write"]
      ),
      sw(
        "cache-write",
        :cache,
        dgettext("dashboard_account", "Write to the cache"),
        dgettext("dashboard_account", "Upload artifacts, within the organization's cache write policy."),
        ["account:cache:write", "project:cache:write"]
      ),
      sw(
        "cache-settings",
        :cache,
        dgettext("dashboard_account", "Cache settings"),
        dgettext("dashboard_account", "Change the write policy and custom cache endpoints."),
        ["account:cache_settings:write"]
      ),
      sw(
        "runners-manage",
        :runners,
        dgettext("dashboard_account", "Manage runners"),
        dgettext("dashboard_account", "Change runner profiles, volumes and remote builds."),
        ["account:runners:write", "account:remote_builds:write"]
      ),
      sw(
        "runners-interactive",
        :runners,
        dgettext("dashboard_account", "Interactive access"),
        dgettext(
          "dashboard_account",
          "Open a shell or screen into running jobs. Jobs that received the account's secrets also need Manage secrets."
        ),
        ["account:runners:interactive"]
      ),
      sw(
        "sandboxes-write",
        :sandboxes,
        dgettext("dashboard_account", "Create and use sandboxes"),
        dgettext("dashboard_account", "Start sandboxes and run commands in them."),
        ["account:sandboxes:write"]
      ),
      sw(
        "sandboxes-manage",
        :sandboxes,
        dgettext("dashboard_account", "Manage sandboxes"),
        dgettext("dashboard_account", "Pause, resume, archive and delete sandboxes."),
        ["account:sandboxes:manage"]
      ),
      sw(
        "sandbox-settings",
        :sandboxes,
        dgettext("dashboard_account", "Sandbox settings"),
        dgettext("dashboard_account", "Change sandbox settings and prebuilds."),
        ["account:sandbox_settings:write"]
      )
    ]
  end

  defp sw(id, area, label, description, keys, opts \\ []) do
    %{
      id: id,
      area: area,
      label: label,
      description: description,
      keys: keys,
      requires: Keyword.get(opts, :requires)
    }
  end

  ## Rendering

  @impl true
  def render(assigns) do
    ~H"""
    <div id="members">
      <h2 data-part="title">{dgettext("dashboard_account", "Members")}</h2>
      <div data-part="members-section">
        <div id="members-tabs">
          <div data-part="root">
            <.tab_menu_horizontal data-part="list">
              <.tab_menu_horizontal_item
                label={dgettext("dashboard_account", "All members")}
                navigate={~p"/#{@selected_account.name}/members"}
              />
              <.tab_menu_horizontal_item
                :if={
                  Authorization.authorize(:invitation_read, @current_user, @selected_account) == :ok
                }
                label={dgettext("dashboard_account", "Invitations")}
                navigate={~p"/#{@selected_account.name}/members?tab=invitations"}
              />
              <.tab_menu_horizontal_item
                label={dgettext("dashboard_account", "User permissions")}
                selected
              />
            </.tab_menu_horizontal>
            <div data-part="content">
              <div id="user-permissions">
                <.alert
                  :if={@save_error}
                  id="user-permissions-error"
                  status="error"
                  type="secondary"
                  size="small"
                  title={@save_error}
                />
                <.card icon="lock" title={dgettext("dashboard_account", "Permissions")}>
                  <.card_section>
                    <.table
                      :for={{area, area_label} <- areas()}
                      id={"area-#{area}"}
                      rows={Enum.filter(switches(), &(&1.area == area))}
                      row_key={&"switch-#{&1.id}"}
                    >
                      <:col :let={switch} label={area_label}>
                        <.text_and_description_cell
                          label={switch.label}
                          description={switch.description}
                          truncate={false}
                        />
                      </:col>
                      <:col :let={switch} label={dgettext("dashboard_account", "Allowed")}>
                        <.button_cell>
                          <:button>
                            <%!-- A new ID redraws the switch from what is stored after a
                                 failed save, when the browser already shows it flipped. --%>
                            <.toggle
                              id={"toggle-#{switch.id}-#{@can_edit?}-#{@failed_saves}"}
                              checked={held?(@permissions, switch)}
                              disabled={not @can_edit?}
                              phx-click="toggle"
                              phx-value-switch={switch.id}
                              aria-label={switch.label}
                            />
                          </:button>
                        </.button_cell>
                      </:col>
                    </.table>
                    <div :if={@can_edit?} data-part="actions">
                      <.button
                        id="reset-defaults"
                        label={dgettext("dashboard_account", "Reset to defaults")}
                        variant="secondary"
                        size="medium"
                        phx-click="reset-defaults"
                        data-confirm={
                          dgettext(
                            "dashboard_account",
                            "Reset the User role to its default permissions? This applies to every member with the User role."
                          )
                        }
                        disabled={MapSet.equal?(@permissions, Permissions.for_preset(:user))}
                      />
                    </div>
                  </.card_section>
                </.card>
              </div>
            </div>
          </div>
        </div>
      </div>
    </div>
    """
  end
end
