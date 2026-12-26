defmodule TuistWeb.AppLayoutComponents do
  @moduledoc ~S"""
  A collection of components that are used from the layouts.
  """
  use TuistWeb, :live_component
  use Noora

  import TuistWeb.AccountDropdown

  alias Tuist.Authorization
  alias Tuist.FeatureFlags
  alias Tuist.MCP.WebMCP
  alias Tuist.Projects.Project
  alias TuistWeb.API.BuildEntityResources
  alias TuistWeb.Helpers.BuildEntityLabels

  attr(:selected_project, :map, required: true)
  attr(:selected_account, :map, required: true)
  attr(:selected_run, :map, required: true)
  attr(:current_path, :string, required: true)
  attr(:current_user, :map, required: true)

  attr(:previews_available, :boolean, default: false)

  def project_sidebar(assigns) do
    ~H"""
    <.sidebar>
      <TuistWeb.Components.DashboardSearch.trigger :if={@current_user} />
      <% overview_path = ~p"/#{@selected_account.name}/#{@selected_project.name}" %>
      <% entity_resources = BuildEntityResources.for_project(@selected_project) %>
      <.sidebar_item
        label={dgettext("dashboard", "Overview")}
        icon="smart_home"
        navigate={overview_path}
        selected={overview_path == @current_path}
      />
      <% once? = Project.once_project?(@selected_project) %>
      <% builds_root =
        if once?,
          do: ~p"/#{@selected_account.name}/#{@selected_project.name}/once/builds",
          else: ~p"/#{@selected_account.name}/#{@selected_project.name}/builds" %>
      <% build_runs_path =
        if once?,
          do: ~p"/#{@selected_account.name}/#{@selected_project.name}/once/build-runs",
          else: ~p"/#{@selected_account.name}/#{@selected_project.name}/builds/build-runs" %>
      <% tests_root =
        if once?,
          do: ~p"/#{@selected_account.name}/#{@selected_project.name}/once/tests",
          else: ~p"/#{@selected_account.name}/#{@selected_project.name}/tests" %>
      <% snapshots_path = ~p"/#{@selected_account.name}/#{@selected_project.name}/snapshots" %>
      <% test_runs_path =
        if once?,
          do: ~p"/#{@selected_account.name}/#{@selected_project.name}/once/test-runs",
          else: ~p"/#{@selected_account.name}/#{@selected_project.name}/tests/test-runs" %>
      <.sidebar_group
        :if={
          Project.xcode_project?(@selected_project) or Project.bazel_project?(@selected_project) or
            Project.mix_project?(@selected_project) or Project.cargo_project?(@selected_project) or
            once?
        }
        id="sidebar-builds"
        label={dgettext("dashboard", "Builds")}
        icon="versions"
        navigate={builds_root}
        selected={@current_path == builds_root}
        default_open={
          String.starts_with?(@current_path, builds_root) or
            Enum.any?(entity_resources, &String.starts_with?(@current_path, overview_path <> &1.path))
        }
        phx-update="ignore"
      >
        <.sidebar_item
          label={dgettext("dashboard", "Build Runs")}
          icon="chart_column"
          navigate={build_runs_path}
          selected={
            String.starts_with?(@current_path, build_runs_path) or
              (Project.cargo_project?(@selected_project) and
                 String.starts_with?(
                   @current_path,
                   "/#{@selected_account.name}/#{@selected_project.name}/builds/cargo-builds/"
                 )) or
              String.starts_with?(
                @current_path,
                "/#{@selected_account.name}/#{@selected_project.name}/builds/invocations"
              )
          }
        />
        <.sidebar_item
          :for={resource <- entity_resources}
          label={BuildEntityLabels.plural(resource.system, resource.kind)}
          icon="subtask"
          navigate={overview_path <> resource.path}
          selected={String.starts_with?(@current_path, overview_path <> resource.path)}
        />
      </.sidebar_group>
      <.sidebar_group
        :if={
          Project.xcode_project?(@selected_project) or Project.bazel_project?(@selected_project) or
            Project.mix_project?(@selected_project) or Project.cargo_project?(@selected_project) or
            once?
        }
        id="sidebar-tests"
        label={dgettext("dashboard", "Tests")}
        icon="subtask"
        navigate={tests_root}
        selected={@current_path == tests_root}
        default_open={
          String.starts_with?(@current_path, tests_root) or
            String.starts_with?(@current_path, snapshots_path)
        }
        phx-update="ignore"
      >
        <.sidebar_item
          label={dgettext("dashboard", "Test Runs")}
          icon="dashboard"
          navigate={test_runs_path}
          selected={
            String.starts_with?(@current_path, test_runs_path) or
              String.starts_with?(
                @current_path,
                "/#{@selected_account.name}/#{@selected_project.name}/tests/test-cases/runs"
              )
          }
        />
        <.sidebar_item
          label={dgettext("dashboard", "Test Cases")}
          icon="exchange"
          navigate={~p"/#{@selected_account.name}/#{@selected_project.name}/tests/test-cases"}
          selected={
            String.starts_with?(
              @current_path,
              ~p"/#{@selected_account.name}/#{@selected_project.name}/tests/test-cases"
            ) and
              not String.starts_with?(
                @current_path,
                "/#{@selected_account.name}/#{@selected_project.name}/tests/test-cases/runs"
              )
          }
        />
        <.sidebar_item
          :if={Tuist.Tests.Coverage.supported?(@selected_project)}
          label={dgettext("dashboard", "Code Coverage")}
          icon="umbrella"
          navigate={~p"/#{@selected_account.name}/#{@selected_project.name}/tests/coverage"}
          selected={
            String.starts_with?(
              @current_path,
              ~p"/#{@selected_account.name}/#{@selected_project.name}/tests/coverage"
            )
          }
        />
        <.sidebar_item
          :if={TuistWeb.TestSelectionsLive.enabled?(@selected_project)}
          label={dgettext("dashboard", "Test Selection")}
          icon="filter"
          navigate={~p"/#{@selected_account.name}/#{@selected_project.name}/tests/test-selection"}
          selected={
            String.starts_with?(
              @current_path,
              ~p"/#{@selected_account.name}/#{@selected_project.name}/tests/test-selection"
            )
          }
        />
        <.sidebar_item
          label={dgettext("dashboard", "Flaky Tests")}
          icon="progress_x"
          navigate={~p"/#{@selected_account.name}/#{@selected_project.name}/tests/flaky-tests"}
          selected={
            String.starts_with?(
              @current_path,
              ~p"/#{@selected_account.name}/#{@selected_project.name}/tests/flaky-tests"
            )
          }
        />
        <.sidebar_item
          label={dgettext("dashboard", "Quarantined Tests")}
          icon="lock"
          navigate={~p"/#{@selected_account.name}/#{@selected_project.name}/tests/quarantined-tests"}
          selected={
            String.starts_with?(
              @current_path,
              ~p"/#{@selected_account.name}/#{@selected_project.name}/tests/quarantined-tests"
            )
          }
        />
        <.sidebar_item
          :if={
            Project.xcode_project?(@selected_project) or Project.mix_project?(@selected_project) or
              Project.cargo_project?(@selected_project) or Project.once_project?(@selected_project)
          }
          label={dgettext("dashboard", "Shards")}
          icon="stack_2"
          navigate={~p"/#{@selected_account.name}/#{@selected_project.name}/tests/shards"}
          selected={
            String.starts_with?(
              @current_path,
              ~p"/#{@selected_account.name}/#{@selected_project.name}/tests/shards"
            )
          }
        />
        <.sidebar_item
          :if={Tuist.FeatureFlags.snapshots_enabled?(@selected_account)}
          label={dgettext("dashboard", "Snapshots")}
          icon="photo"
          navigate={snapshots_path}
          selected={String.starts_with?(@current_path, snapshots_path)}
        />
      </.sidebar_group>
      <.sidebar_item
        :if={Project.bazel_project?(@selected_project)}
        label={dgettext("dashboard", "Bazel Cache")}
        icon="server"
        navigate={~p"/#{@selected_account.name}/#{@selected_project.name}/bazel-cache"}
        selected={
          String.starts_with?(
            @current_path,
            ~p"/#{@selected_account.name}/#{@selected_project.name}/bazel-cache"
          )
        }
      />
      <.sidebar_item
        :if={Project.once_project?(@selected_project)}
        label={dgettext("dashboard", "Struo Cache")}
        icon="server"
        navigate={~p"/#{@selected_account.name}/#{@selected_project.name}/once-cache"}
        selected={
          String.starts_with?(
            @current_path,
            ~p"/#{@selected_account.name}/#{@selected_project.name}/once-cache"
          )
        }
      />
      <.sidebar_item
        :if={Project.bazel_project?(@selected_project) or once?}
        label={dgettext("dashboard", "Remote execution")}
        icon="cloud_computing"
        navigate={~p"/#{@selected_account.name}/#{@selected_project.name}/remote-execution"}
        selected={
          @current_path == ~p"/#{@selected_account.name}/#{@selected_project.name}/remote-execution"
        }
      />
      <.sidebar_item
        :if={Project.cargo_project?(@selected_project)}
        label={dgettext("dashboard", "Cargo Cache")}
        icon="server"
        navigate={~p"/#{@selected_account.name}/#{@selected_project.name}/cargo-cache"}
        selected={
          @current_path == ~p"/#{@selected_account.name}/#{@selected_project.name}/cargo-cache"
        }
      />
      <.sidebar_item
        :if={Project.mix_project?(@selected_project)}
        label={dgettext("dashboard", "Mix Cache")}
        icon="server"
        navigate={~p"/#{@selected_account.name}/#{@selected_project.name}/mix-cache"}
        selected={@current_path == ~p"/#{@selected_account.name}/#{@selected_project.name}/mix-cache"}
      />
      <.sidebar_group
        :if={Project.xcode_project?(@selected_project)}
        id="sidebar-module-cache"
        label={dgettext("dashboard", "Module Cache")}
        icon="database"
        navigate={~p"/#{@selected_account.name}/#{@selected_project.name}/module-cache"}
        selected={
          @current_path == ~p"/#{@selected_account.name}/#{@selected_project.name}/module-cache"
        }
        default_open={
          String.starts_with?(
            @current_path,
            ~p"/#{@selected_account.name}/#{@selected_project.name}/module-cache"
          ) or
            (not is_nil(@selected_run) and
               (@selected_run.name == "generate" or @selected_run.name == "cache"))
        }
        phx-update="ignore"
      >
        <.sidebar_item
          label={dgettext("dashboard", "Cache Runs")}
          icon="schema"
          navigate={~p"/#{@selected_account.name}/#{@selected_project.name}/module-cache/cache-runs"}
          selected={
            String.starts_with?(
              @current_path,
              ~p"/#{@selected_account.name}/#{@selected_project.name}/module-cache/cache-runs"
            ) or
              (not is_nil(@selected_run) and @selected_run.name == "cache")
          }
        />
        <.sidebar_item
          label={dgettext("dashboard", "Generations")}
          icon="filters"
          navigate={
            ~p"/#{@selected_account.name}/#{@selected_project.name}/module-cache/generate-runs"
          }
          selected={
            String.starts_with?(
              @current_path,
              ~p"/#{@selected_account.name}/#{@selected_project.name}/module-cache/generate-runs"
            ) or
              (not is_nil(@selected_run) and @selected_run.name == "generate")
          }
        />
        <.sidebar_item
          label={dgettext("dashboard", "Modules")}
          icon="apps"
          navigate={~p"/#{@selected_account.name}/#{@selected_project.name}/module-cache/modules"}
          selected={
            String.starts_with?(
              @current_path,
              ~p"/#{@selected_account.name}/#{@selected_project.name}/module-cache/modules"
            )
          }
        />
      </.sidebar_group>
      <.sidebar_item
        :if={Project.xcode_project?(@selected_project)}
        label={dgettext("dashboard", "Xcode Cache")}
        icon="server"
        navigate={~p"/#{@selected_account.name}/#{@selected_project.name}/xcode-cache"}
        selected={
          ~p"/#{@selected_account.name}/#{@selected_project.name}/xcode-cache" == @current_path
        }
      />
      <.sidebar_group
        :if={Project.gradle_project?(@selected_project)}
        id="sidebar-gradle-builds"
        label={dgettext("dashboard", "Builds")}
        icon="versions"
        navigate={~p"/#{@selected_account.name}/#{@selected_project.name}/builds"}
        selected={@current_path == ~p"/#{@selected_account.name}/#{@selected_project.name}/builds"}
        default_open={
          String.starts_with?(
            @current_path,
            ~p"/#{@selected_account.name}/#{@selected_project.name}/builds"
          )
        }
        phx-update="ignore"
      >
        <.sidebar_item
          label={dgettext("dashboard", "Build Runs")}
          icon="chart_column"
          navigate={~p"/#{@selected_account.name}/#{@selected_project.name}/builds/build-runs"}
          selected={
            String.starts_with?(
              @current_path,
              ~p"/#{@selected_account.name}/#{@selected_project.name}/builds/build-runs"
            )
          }
        />
        <.sidebar_item
          label={dgettext("dashboard", "Tasks")}
          icon="subtask"
          navigate={
            if Enum.any?(entity_resources, &(&1.key == :gradle_tasks)),
              do: overview_path <> "/builds/gradle/tasks",
              else: ~p"/#{@selected_account.name}/#{@selected_project.name}/builds/tasks"
          }
          selected={
            String.starts_with?(
              @current_path,
              ~p"/#{@selected_account.name}/#{@selected_project.name}/builds/tasks"
            ) or String.starts_with?(@current_path, overview_path <> "/builds/gradle/tasks")
          }
        />
      </.sidebar_group>
      <.sidebar_group
        :if={Project.gradle_project?(@selected_project)}
        id="sidebar-gradle-tests"
        label={dgettext("dashboard", "Tests")}
        icon="subtask"
        navigate={~p"/#{@selected_account.name}/#{@selected_project.name}/tests"}
        selected={@current_path == ~p"/#{@selected_account.name}/#{@selected_project.name}/tests"}
        default_open={
          String.starts_with?(
            @current_path,
            ~p"/#{@selected_account.name}/#{@selected_project.name}/tests"
          ) or String.starts_with?(@current_path, snapshots_path)
        }
        phx-update="ignore"
      >
        <.sidebar_item
          label={dgettext("dashboard", "Test Runs")}
          icon="dashboard"
          navigate={~p"/#{@selected_account.name}/#{@selected_project.name}/tests/test-runs"}
          selected={
            String.starts_with?(
              @current_path,
              ~p"/#{@selected_account.name}/#{@selected_project.name}/tests/test-runs"
            ) or
              String.starts_with?(
                @current_path,
                "/#{@selected_account.name}/#{@selected_project.name}/tests/test-cases/runs"
              )
          }
        />
        <.sidebar_item
          label={dgettext("dashboard", "Test Cases")}
          icon="exchange"
          navigate={~p"/#{@selected_account.name}/#{@selected_project.name}/tests/test-cases"}
          selected={
            String.starts_with?(
              @current_path,
              ~p"/#{@selected_account.name}/#{@selected_project.name}/tests/test-cases"
            ) and
              not String.starts_with?(
                @current_path,
                "/#{@selected_account.name}/#{@selected_project.name}/tests/test-cases/runs"
              )
          }
        />
        <.sidebar_item
          :if={Tuist.Tests.Coverage.supported?(@selected_project)}
          label={dgettext("dashboard", "Code Coverage")}
          icon="umbrella"
          navigate={~p"/#{@selected_account.name}/#{@selected_project.name}/tests/coverage"}
          selected={
            String.starts_with?(
              @current_path,
              ~p"/#{@selected_account.name}/#{@selected_project.name}/tests/coverage"
            )
          }
        />
        <.sidebar_item
          :if={TuistWeb.TestSelectionsLive.enabled?(@selected_project)}
          label={dgettext("dashboard", "Test Selection")}
          icon="filter"
          navigate={~p"/#{@selected_account.name}/#{@selected_project.name}/tests/test-selection"}
          selected={
            String.starts_with?(
              @current_path,
              ~p"/#{@selected_account.name}/#{@selected_project.name}/tests/test-selection"
            )
          }
        />
        <.sidebar_item
          label={dgettext("dashboard", "Flaky Tests")}
          icon="progress_x"
          navigate={~p"/#{@selected_account.name}/#{@selected_project.name}/tests/flaky-tests"}
          selected={
            String.starts_with?(
              @current_path,
              ~p"/#{@selected_account.name}/#{@selected_project.name}/tests/flaky-tests"
            )
          }
        />
        <.sidebar_item
          label={dgettext("dashboard", "Quarantined Tests")}
          icon="lock"
          navigate={~p"/#{@selected_account.name}/#{@selected_project.name}/tests/quarantined-tests"}
          selected={
            String.starts_with?(
              @current_path,
              ~p"/#{@selected_account.name}/#{@selected_project.name}/tests/quarantined-tests"
            )
          }
        />
        <.sidebar_item
          label={dgettext("dashboard", "Shards")}
          icon="stack_2"
          navigate={~p"/#{@selected_account.name}/#{@selected_project.name}/tests/shards"}
          selected={
            String.starts_with?(
              @current_path,
              ~p"/#{@selected_account.name}/#{@selected_project.name}/tests/shards"
            )
          }
        />
        <.sidebar_item
          :if={Tuist.FeatureFlags.snapshots_enabled?(@selected_account)}
          label={dgettext("dashboard", "Snapshots")}
          icon="photo"
          navigate={snapshots_path}
          selected={String.starts_with?(@current_path, snapshots_path)}
        />
      </.sidebar_group>
      <.sidebar_item
        :if={Project.gradle_project?(@selected_project)}
        label={dgettext("dashboard", "Gradle Cache")}
        icon="server"
        navigate={~p"/#{@selected_account.name}/#{@selected_project.name}/gradle-cache"}
        selected={
          @current_path == ~p"/#{@selected_account.name}/#{@selected_project.name}/gradle-cache"
        }
      />
      <.sidebar_item
        :if={Project.supports_previews?(@selected_project) or @previews_available}
        label={dgettext("dashboard", "Previews")}
        icon="devices"
        navigate={~p"/#{@selected_account.name}/#{@selected_project.name}/previews"}
        selected={
          String.starts_with?(
            @current_path,
            ~p"/#{@selected_account.name}/#{@selected_project.name}/previews"
          )
        }
      />
      <.sidebar_item
        :if={Project.supports_bundles?(@selected_project)}
        label={dgettext("dashboard", "Bundles")}
        icon="chart_donut_4"
        navigate={~p"/#{@selected_account.name}/#{@selected_project.name}/bundles"}
        selected={
          String.starts_with?(
            @current_path,
            ~p"/#{@selected_account.name}/#{@selected_project.name}/bundles"
          )
        }
      />
      <.sidebar_item
        :if={Tuist.Authorization.authorize(:project_update, @current_user, @selected_project) == :ok}
        label={dgettext("dashboard", "Project Settings")}
        icon="settings"
        navigate={~p"/#{@selected_account.name}/#{@selected_project.name}/settings"}
        selected={
          String.starts_with?(
            @current_path,
            ~p"/#{@selected_account.name}/#{@selected_project.name}/settings"
          )
        }
      />
    </.sidebar>
    """
  end

  attr(:selected_account, :map, required: true)
  attr(:current_path, :string, required: true)
  attr(:current_user, :map, required: true)

  def account_sidebar(assigns) do
    assigns =
      assign(assigns, :items, TuistWeb.DashboardNavigation.account(assigns.current_user, assigns.selected_account))

    ~H"""
    <.sidebar>
      <TuistWeb.Components.DashboardSearch.trigger :if={@current_user} />
      <%= for item <- @items do %>
        <%= if item.id do %>
          <.sidebar_group
            id={item.id}
            label={item.title}
            icon={item.icon}
            navigate={item.path}
            selected={
              item.path == @current_path or
                (item.id == "sidebar-pulse" and
                   String.starts_with?(@current_path, item.path <> "/symptoms/"))
            }
            default_open={
              Enum.any?(item.children, &String.starts_with?(@current_path, &1.path)) or
                (not is_nil(item.path) and String.starts_with?(@current_path, item.path))
            }
            phx-update={if item.id != "sidebar-pulse", do: "ignore"}
          >
            <.sidebar_item
              :for={child <- item.children}
              label={child.title}
              icon={child.icon}
              navigate={child.path}
              selected={
                cond do
                  item.id == "sidebar-sandboxes" and child.path == item.path <> "/instances" ->
                    String.starts_with?(@current_path, item.path <> "/") and
                      not String.starts_with?(@current_path, item.path <> "/prebuilds") and
                      not String.starts_with?(@current_path, item.path <> "/network")

                  item.id == "sidebar-pulse" ->
                    @current_path == child.path or
                      String.starts_with?(@current_path, child.path <> "/")

                  true ->
                    String.starts_with?(@current_path, child.path)
                end
              }
            />
          </.sidebar_group>
        <% else %>
          <.sidebar_item
            label={item.title}
            icon={item.icon}
            navigate={item.path}
            selected={
              String.starts_with?(@current_path, item.path) or
                (item.path == "/#{@selected_account.name}/projects" and
                   @current_path == "/#{@selected_account.name}")
            }
          />
        <% end %>
      <% end %>
    </.sidebar>
    """
  end

  attr(:selected_account, :map, required: true)
  attr(:current_path, :string, required: true)
  attr(:current_user, :map, required: true)

  def settings_tab_menu(assigns) do
    ~H"""
    <.tab_menu_horizontal>
      <% general_path = ~p"/#{@selected_account.name}/settings" %>
      <% tokens_path = ~p"/#{@selected_account.name}/settings/tokens" %>
      <% integrations_path = ~p"/#{@selected_account.name}/settings/integrations" %>
      <% vaults_path = ~p"/#{@selected_account.name}/settings/vaults" %>
      <% authentication_path = ~p"/#{@selected_account.name}/settings/authentication" %>
      <% sandboxes_path = ~p"/#{@selected_account.name}/settings/sandboxes" %>
      <% ai_path = ~p"/#{@selected_account.name}/settings/ai/routing" %>
      <% audit_log_path = ~p"/#{@selected_account.name}/settings/audit-log" %>
      <.tab_menu_horizontal_item
        :if={
          Tuist.Accounts.organization_deleted?(@selected_account) or
            Authorization.authorize(:account_update, @current_user, @selected_account) == :ok
        }
        label={dgettext("dashboard", "General")}
        selected={@current_path == general_path}
        navigate={general_path}
      />
      <.tab_menu_horizontal_item
        :if={Authorization.authorize(:account_token_read, @current_user, @selected_account) == :ok}
        label={dgettext("dashboard", "Tokens")}
        selected={String.starts_with?(@current_path, tokens_path)}
        navigate={tokens_path}
      />
      <.tab_menu_horizontal_item
        :if={
          Authorization.authorize(:account_integrations_update, @current_user, @selected_account) ==
            :ok
        }
        label={dgettext("dashboard", "Integrations")}
        selected={String.starts_with?(@current_path, integrations_path)}
        navigate={integrations_path}
      />
      <.tab_menu_horizontal_item
        :if={TuistWeb.VaultsLive.available?(@current_user, @selected_account)}
        label={dgettext("dashboard", "Vaults")}
        selected={String.starts_with?(@current_path, vaults_path)}
        navigate={vaults_path}
      />
      <.tab_menu_horizontal_item
        :if={
          Tuist.Accounts.organization_deleted?(@selected_account) or
            Authorization.authorize(
              :account_authentication_update,
              @current_user,
              @selected_account
            ) == :ok
        }
        label={dgettext("dashboard", "Authentication")}
        selected={String.starts_with?(@current_path, authentication_path)}
        navigate={authentication_path}
      />
      <.tab_menu_horizontal_item
        :if={TuistWeb.SandboxSettingsLive.available?(@current_user, @selected_account)}
        label={dgettext("dashboard", "Sandboxes")}
        selected={String.starts_with?(@current_path, sandboxes_path)}
        navigate={sandboxes_path}
      />
      <.tab_menu_horizontal_item
        :if={
          not is_nil(@selected_account.organization_id) and
            Authorization.authorize(:account_ai_update, @current_user, @selected_account) == :ok and
            FeatureFlags.organization_luft_enabled?(@selected_account)
        }
        label={dgettext("dashboard", "AI")}
        selected={String.starts_with?(@current_path, ai_path)}
        navigate={ai_path}
      />
      <.tab_menu_horizontal_item
        :if={Authorization.authorize(:audit_log_read, @current_user, @selected_account) == :ok}
        label={dgettext("dashboard", "Audit log")}
        selected={String.starts_with?(@current_path, audit_log_path)}
        navigate={audit_log_path}
      />
    </.tab_menu_horizontal>
    """
  end

  attr(:current_path, :string, required: true)

  def ops_sidebar(assigns) do
    ~H"""
    <.sidebar>
      <.sidebar_item
        label={dgettext("dashboard", "Cache")}
        icon="server"
        navigate={~p"/ops"}
        selected={@current_path == "/ops"}
      />
      <.sidebar_item
        label={dgettext("dashboard", "Kura")}
        icon="cube_send"
        navigate={~p"/ops/kura"}
        selected={String.starts_with?(@current_path, "/ops/kura")}
      />
      <.sidebar_item
        :if={Tuist.Environment.tuist_hosted?()}
        label={dgettext("dashboard", "Accounts")}
        icon="users"
        navigate={~p"/ops/accounts"}
        selected={String.starts_with?(@current_path, "/ops/accounts")}
      />
      <.sidebar_item
        label="Registry"
        icon="package"
        navigate={~p"/ops/registry"}
        selected={String.starts_with?(@current_path, "/ops/registry")}
      />
      <.sidebar_item
        label={dgettext("dashboard", "Database")}
        icon="database"
        navigate={~p"/ops/db"}
        selected={String.starts_with?(@current_path, "/ops/db")}
      />
      <.sidebar_item
        label={dgettext("dashboard", "LiveDashboard")}
        icon="dashboard"
        navigate={~p"/ops/dashboard"}
        selected={String.starts_with?(@current_path, "/ops/dashboard")}
      />
      <.sidebar_item
        label={dgettext("dashboard", "Jobs")}
        icon="stack_2"
        navigate={~p"/ops/oban"}
        selected={String.starts_with?(@current_path, "/ops/oban")}
      />
      <.sidebar_item
        label={dgettext("dashboard", "Flags")}
        icon="filter"
        navigate={~p"/ops/flags"}
        selected={String.starts_with?(@current_path, "/ops/flags")}
      />
      <.sidebar_item
        :if={Tuist.Environment.dev?()}
        label={dgettext("dashboard", "Emails")}
        icon="mail"
        navigate={~p"/ops/sent_emails"}
        selected={String.starts_with?(@current_path, "/ops/sent_emails")}
      />
      <.sidebar_item
        :if={Tuist.Environment.dev?() and not Tuist.Environment.dev_use_remote_storage?()}
        label={dgettext("dashboard", "Storage")}
        icon="database"
        href={"http://localhost:#{Tuist.Environment.minio_console_port()}"}
        target="_blank"
        rel="noopener noreferrer"
        external
      />
      <.sidebar_item
        label={dgettext("dashboard", "Errors")}
        icon="alert_triangle"
        href="https://atlas.tuist.dev/engineering/errors"
        target="_blank"
        rel="noopener noreferrer"
        external
      />
      <.sidebar_item
        label={dgettext("dashboard", "Grafana")}
        icon="chart_column"
        href="https://tuist.grafana.net"
        target="_blank"
        rel="noopener noreferrer"
        external
      />
    </.sidebar>
    """
  end

  attr(:breadcrumbs, :list, required: true)
  attr(:current_user, :map, required: true)
  attr(:selected_account, :map, default: nil)
  attr(:latest_app_release, :map, required: true)
  attr(:title, :string, default: nil)

  attr(:webmcp, :boolean,
    default: true,
    doc: "Whether the page registers the selected account's WebMCP tools; pages that are not that account's turn it off."
  )

  attr(:current_path, :string, default: nil, doc: "The page's path, which picks its WebMCP tools.")
  attr(:selected_project, :map, default: nil, doc: "The page's project, on project pages.")

  def headerbar(assigns) do
    ~H"""
    <% home =
      cond do
        @selected_account -> ~p"/#{@selected_account.name}/projects"
        @current_user && @current_user.account -> ~p"/dashboard"
        true -> ~p"/organizations/new"
      end %>
    <%!-- The WebMCP tools for this page of the account it belongs to; see
    assets/shared/js/webmcp.mjs. It changes with live navigation, unlike the
    root layout's endpoint for other pages. --%>
    <header
      class="headerbar"
      data-webmcp-endpoint={
        @webmcp && @current_user && @selected_account &&
          webmcp_endpoint(@selected_account, @selected_project, @current_path)
      }
    >
      <div data-part="left-section">
        <.link navigate={home}>
          <.tuist_mark class="headerbar__logo" aria-label={dgettext("dashboard", "Tuist Icon")} />
        </.link>
        <span :if={@title} data-part="title">{@title}</span>
        <.headerbar_breadcrumbs breadcrumbs={@breadcrumbs} id="headerbar-breadcrumbs" />
      </div>
      <div data-part="right-section">
        <.badge
          :if={Tuist.Environment.server_version_identifier()}
          label={Tuist.Environment.server_version_identifier()}
          color="attention"
          style="light-fill"
          size="medium"
        >
          <:icon><.git_branch /></:icon>
        </.badge>
        <.button
          variant="secondary"
          icon_only
          href={Tuist.Environment.get_url(:documentation)}
          target="_blank"
          rel="noopener noreferrer"
          aria-label={dgettext("dashboard", "Documentation")}
        >
          <.book />
        </.button>
        <%= if not is_nil(@current_user) do %>
          <.account_dropdown
            id="account-dropdown"
            latest_app_release={@latest_app_release}
            current_user={@current_user}
          />
        <% end %>
      </div>
    </header>
    <header class="mobile-headerbar">
      <div data-part="first-row">
        <div data-part="left-section">
          <.link navigate={home}>
            <.tuist_mark class="headerbar__logo" aria-label={dgettext("dashboard", "Tuist Icon")} />
          </.link>
          <span :if={@title} data-part="title">{@title}</span>
        </div>
        <div data-part="right-section">
          <button
            :if={@webmcp && @current_user}
            type="button"
            class="dashboard-search-trigger"
            phx-click={Phoenix.LiveView.JS.dispatch("dashboard-search:open")}
            aria-label={dgettext("dashboard", "Search Tuist")}
            aria-haspopup="dialog"
            aria-controls="dashboard-search-dialog"
          >
            <.search />
          </button>
          <%= if not is_nil(@current_user) do %>
            <.account_dropdown
              id="mobile-account-dropdown"
              avatar_size="xsmall"
              latest_app_release={@latest_app_release}
              current_user={@current_user}
            />
          <% end %>
        </div>
      </div>
      <%= if @breadcrumbs != [] do %>
        <.content_divider />
        <div data-part="second-row">
          <.headerbar_breadcrumbs breadcrumbs={@breadcrumbs} id="mobile-headerbar-breadcrumbs" />
        </div>
      <% end %>
    </header>
    <TuistWeb.Components.DashboardSearch.palette
      :if={@webmcp && @current_user}
      account={@selected_account}
      project={@selected_project}
      user={@current_user}
    />
    """
  end

  # Names the page rather than its full path, so the endpoint, and with it the
  # registered tools, only changes when navigation reaches a different page.
  defp webmcp_endpoint(account, project, path) do
    query =
      Enum.reject(
        [page: WebMCP.dashboard_page(path, account, project), build_system: project && project.build_system],
        fn {_key, value} -> is_nil(value) end
      )

    ~p"/api/webmcp/accounts/#{account.name}?#{query}"
  end

  attr(:id, :string, required: true)
  attr(:breadcrumbs, :list, required: true)

  def headerbar_breadcrumbs(assigns) do
    ~H"""
    <.breadcrumbs>
      <%= for {breadcrumb, index} <- Enum.with_index(@breadcrumbs) do %>
        <.breadcrumb
          id={"#{@id}-#{index}"}
          label={breadcrumb.label}
          href={
            Map.get(breadcrumb, :href) || (Enum.find(breadcrumb.items, & &1.selected) || %{})[:href]
          }
          show_avatar={Map.get(breadcrumb, :show_avatar, false)}
          avatar_color={Map.get(breadcrumb, :avatar_color)}
          image={Map.get(breadcrumb, :image)}
        >
          <:icon :if={Map.get(breadcrumb, :icon)}><.icon name={Map.get(breadcrumb, :icon)} /></:icon>
          <.breadcrumb_item
            :for={breadcrumb_item <- breadcrumb.items}
            id={"#{@id}-#{index}-item-#{breadcrumb_item.value}"}
            value={breadcrumb_item.value}
            label={breadcrumb_item.label}
            selected={breadcrumb_item.selected}
            href={breadcrumb_item.href}
            show_avatar={Map.get(breadcrumb_item, :show_avatar, false)}
            avatar_color={Map.get(breadcrumb_item, :avatar_color)}
            icon={Map.get(breadcrumb_item, :icon)}
            image={Map.get(breadcrumb_item, :image)}
          />
          <:footer :if={Map.get(breadcrumb, :footer_items)}>
            <.breadcrumb_item
              :for={breadcrumb_item <- breadcrumb.footer_items}
              id={"#{@id}-#{index}-footer-#{breadcrumb_item.value}"}
              value={breadcrumb_item.value}
              label={breadcrumb_item.label}
              selected={breadcrumb_item.selected}
              href={breadcrumb_item.href}
              show_avatar={Map.get(breadcrumb_item, :show_avatar, false)}
              avatar_color={Map.get(breadcrumb_item, :avatar_color)}
              icon={Map.get(breadcrumb_item, :icon)}
              image={Map.get(breadcrumb_item, :image)}
            />
          </:footer>
        </.breadcrumb>
      <% end %>
    </.breadcrumbs>
    """
  end

  def append_breadcrumb(%Phoenix.LiveView.Socket{} = socket, breadcrumb) do
    Phoenix.Component.assign(
      socket,
      :breadcrumbs,
      Map.get(socket.assigns, :breadcrumbs, []) ++ [breadcrumb]
    )
  end
end
