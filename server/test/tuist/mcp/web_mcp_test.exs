defmodule Tuist.MCP.WebMCPTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Tuist.Environment
  alias Tuist.MCP.Server
  alias Tuist.MCP.WebMCP

  @pages ~w(overview builds tests remote-execution module-cache bundles previews snapshots project-settings connect projects workflows runners webhooks sandboxes account-tokens organization pulse)
  @build_systems ~w(xcode gradle bazel cargo mix once)

  setup do
    stub(Environment, :tuist_hosted?, fn -> true end)
    stub(Environment, :codebase_search_enabled?, fn -> true end)
    :ok
  end

  test "names pages from their dashboard paths" do
    project = %{build_system: :xcode}
    organization = %{organization_id: 1}
    user = %{organization_id: nil}

    assert WebMCP.dashboard_page("/acme/app", organization, project) == "overview"
    assert WebMCP.dashboard_page("/acme/app/tests/test-runs/1", organization, project) == "tests"
    assert WebMCP.dashboard_page("/acme/app/once/test-runs/1", organization, project) == "tests"
    assert WebMCP.dashboard_page("/acme/app/once/runs/1", organization, project) == "builds"
    assert WebMCP.dashboard_page("/acme/app/gradle-cache", organization, project) == "builds"
    assert WebMCP.dashboard_page("/acme/app/remote-execution", organization, project) == "remote-execution"
    assert WebMCP.dashboard_page("/acme/app/settings/automations", organization, project) == "project-settings"
    # An account page whose name matches a project page is the account's.
    assert WebMCP.dashboard_page("/acme/settings/tokens/1", user, nil) == "account-tokens"
    assert WebMCP.dashboard_page("/acme/settings", organization, nil) == "organization"
    assert WebMCP.dashboard_page("/acme/settings", user, nil) == nil
    assert WebMCP.dashboard_page("/acme", user, nil) == "projects"
    assert WebMCP.dashboard_page("/acme/cache", organization, nil) == nil
  end

  test "all Pulse pages offer the same read tools" do
    organization = %{organization_id: 1}

    pulse_tools =
      ~w(query_pulse get_pulse_analytics get_pulse_error_issue query_pulse_metrics list_pulse_labels search_pulse_logs search_pulse_traces get_pulse_trace)

    for path <- ["", "metrics", "logs", "traces", "errors", "errors/issues/abc"] do
      assert WebMCP.dashboard_page("/acme/pulse/#{path}", organization, nil) == "pulse"
    end

    assert pulse_tools -- Map.keys(WebMCP.account_server("pulse", nil).tools) == []
    assert Map.keys(WebMCP.public_server().tools) -- pulse_tools == Map.keys(WebMCP.public_server().tools)

    for page <- @pages -- ["pulse"] do
      assert Enum.all?(pulse_tools, &(not Map.has_key?(WebMCP.account_server(page, nil).tools, &1)))
    end
  end

  test "every read-only tool is offered on some page, and no page offers more than 40 tools" do
    page_tools =
      for page <- @pages, build_system <- @build_systems do
        server = WebMCP.account_server(page, build_system)
        assert map_size(server.tools) <= 40, "#{page} (#{build_system}) offers #{map_size(server.tools)} tools"
        assert Enum.all?(Map.values(server.tools), & &1.annotations().readOnlyHint)
        Map.keys(server.tools)
      end

    read_only = for {name, module} <- Server.server().tools, module.annotations().readOnlyHint, do: name

    # Notification rules span every account the user belongs to, so no account page offers them.
    account_spanning = ~w(list_notification_events list_notification_condition_options list_notification_rules)
    # Amp workspace connections, Claude environments, the Devin integration,
    # organization AI configuration, account images and vaults need account `:update`
    # even to read, so browser agents never get them.
    admin_only =
      ~w(list_amp_workspace_connections list_claude_environments get_devin_integration get_organization_ai_configuration list_account_images get_account_image list_vaults list_vault_events
         list_account_image_versions get_account_image_usage
         list_account_image_builds get_account_image_build)

    # The device and command tools run commands in the guest or read what they
    # printed, and resume a paused sandbox,
    # so browser agents, which get these tools without asking, never get them.
    guest_commands =
      ~w(list_sandbox_devices get_sandbox_device_ui get_sandbox_screenshot list_sandbox_commands get_simulator_logs list_simulator_crashes get_simulator_crash
         get_simulator_clipboard list_simulator_apps list_simulator_network_requests get_simulator_network_request
         export_simulator_network_har)

    # Browser tools inherit page access; organization-wide analytics are exclusive to explicit MCP connections.
    not_offered = account_spanning ++ admin_only ++ guest_commands ++ ["get_organization_context"]

    assert read_only -- (not_offered ++ List.flatten(page_tools)) == []
    assert not_offered -- List.flatten(page_tools) == not_offered
  end
end
