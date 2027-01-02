defmodule Tuist.MCP.Components.Tools.ProjectAndAutomationAlertToolsTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Tuist.Accounts.Account
  alias Tuist.Accounts.User
  alias Tuist.Automations
  alias Tuist.Automations.Alerts.Revision
  alias Tuist.MCP.Components.Tools.CreateAutomationAlert
  alias Tuist.MCP.Components.Tools.CreateWebhookEndpoint
  alias Tuist.MCP.Components.Tools.GetAutomationAlert
  alias Tuist.MCP.Components.Tools.GetProject
  alias Tuist.MCP.Components.Tools.ListAutomationAlertRevisions
  alias Tuist.MCP.Components.Tools.ListAutomationAlerts
  alias Tuist.MCP.Components.Tools.UpdateAutomationAlert
  alias Tuist.Projects
  alias Tuist.Webhooks
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.AutomationsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  describe "get_project" do
    test "returns dashboard configuration" do
      account = %{id: 1, name: "acme"}

      project = %{
        id: 2,
        account: account,
        name: "app",
        default_branch: "main",
        sandbox_prebuild_interval_hours: 24,
        visibility: :private,
        build_system: :xcode
      }

      stub(Projects, :get_project_by_account_and_project_handles, fn "acme", "app" -> project end)
      stub(Tuist.Authorization, :authorize, fn :project_read, :subject, ^project -> :ok end)
      stub(Projects, :get_repository_url, fn ^project -> "https://github.com/acme/app" end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}]} =
               GetProject.call(conn, %{"account_handle" => "acme", "project_handle" => "app"})

      assert JSON.decode!(text) == %{
               "build_system" => "xcode",
               "default_branch" => "main",
               "sandbox_prebuild_interval_hours" => 24,
               "full_handle" => "acme/app",
               "id" => 2,
               "repository_url" => "https://github.com/acme/app",
               "visibility" => "private"
             }
    end

    for build_system <- [:bazel, :once] do
      test "returns a #{build_system} project with schema-valid structured content" do
        account = %{id: 1, name: "acme"}

        project = %{
          id: 2,
          account: account,
          name: "app",
          default_branch: "main",
          sandbox_prebuild_interval_hours: nil,
          visibility: :private,
          build_system: unquote(build_system)
        }

        stub(Projects, :get_project_by_account_and_project_handles, fn "acme", "app" -> project end)
        stub(Tuist.Authorization, :authorize, fn :project_read, :subject, ^project -> :ok end)
        stub(Projects, :get_repository_url, fn ^project -> "https://github.com/acme/app" end)

        conn = %Plug.Conn{assigns: %{current_subject: :subject}}

        assert %{"structuredContent" => %{"build_system" => unquote(Atom.to_string(build_system))}} =
                 GetProject.call(conn, %{"account_handle" => "acme", "project_handle" => "app"})
      end
    end
  end

  describe "list_automation_alerts" do
    test "returns alerts for the authorized project" do
      project = %{id: 1, name: "app"}
      alert = alert_fixture(project.id)

      stub(Projects, :get_project_by_account_and_project_handles, fn "acme", "app" -> project end)
      stub(Tuist.Authorization, :authorize, fn :automation_alert_read, :subject, ^project -> :ok end)
      stub(Automations, :list_alerts, fn 1 -> [alert] end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}]} =
               ListAutomationAlerts.call(conn, %{"account_handle" => "acme", "project_handle" => "app"})

      assert %{"alerts" => [%{"id" => "alert-1", "name" => "Flaky test detection"}]} = JSON.decode!(text)

      refute get_in(JSON.decode!(text), ["alerts", Access.at(0), "trigger_actions", Access.at(1), "webhook_url_encrypted"])
    end
  end

  describe "get_automation_alert" do
    test "returns an authorized alert" do
      project = %{id: 1, name: "app"}
      alert = alert_fixture(project.id)

      stub(Automations, :get_alert, fn "alert-1" -> {:ok, alert} end)
      stub(Projects, :get_project_by_id, fn 1 -> project end)
      stub(Tuist.Authorization, :authorize, fn :automation_alert_read, :subject, ^project -> :ok end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}]} =
               GetAutomationAlert.call(conn, %{"alert_id" => "alert-1"})

      assert %{"id" => "alert-1", "monitor_type" => "flaky_run_count"} = JSON.decode!(text)
    end

    test "accepts a dashboard URL" do
      project = %{id: 1, name: "app"}
      alert = alert_fixture(project.id)

      stub(Automations, :get_alert, fn "alert-1" -> {:ok, alert} end)
      stub(Projects, :get_project_by_id, fn 1 -> project end)
      stub(Tuist.Authorization, :authorize, fn :automation_alert_read, :subject, ^project -> :ok end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}]} =
               GetAutomationAlert.call(conn, %{
                 "alert_id" => "https://tuist.dev/acme/app/settings/automations/alert-1"
               })

      assert JSON.decode!(text)["id"] == "alert-1"
    end
  end

  describe "automation revision redaction" do
    test "removes encrypted webhook fields from snapshots and changes" do
      revision = %Revision{
        id: "revision-1",
        event: "updated",
        source: "dashboard",
        actor: %User{id: 1, email: "user@example.com", account: %Account{name: "user"}},
        snapshot: %{
          "trigger_actions" => [%{"type" => "send_slack", "webhook_url_encrypted" => "ciphertext"}]
        },
        changes: %{
          "recovery_actions" => %{
            "from" => [%{"type" => "send_slack", "webhook_url_encrypted" => "old"}],
            "to" => [%{"type" => "send_slack", "webhook_url_encrypted" => "new"}]
          }
        },
        inserted_at: ~U[2026-08-28 10:00:00Z]
      }

      redacted = Automations.redact_revision(revision)

      refute get_in(redacted, [:snapshot, "trigger_actions", Access.at(0), "webhook_url_encrypted"])
      refute get_in(redacted, [:changes, "recovery_actions", "from", Access.at(0), "webhook_url_encrypted"])
      refute get_in(redacted, [:changes, "recovery_actions", "to", Access.at(0), "webhook_url_encrypted"])
    end
  end

  defp alert_fixture(project_id) do
    %{
      id: "alert-1",
      project_id: project_id,
      name: "Flaky test detection",
      enabled: true,
      monitor_type: "flaky_run_count",
      trigger_config: %{"threshold" => 3},
      cadence: "5m",
      trigger_actions: [
        %{"type" => "add_label", "label" => "flaky"},
        %{"type" => "send_slack", "channel" => "C123", "message" => "Alert", "webhook_url_encrypted" => "ciphertext"}
      ],
      recovery_enabled: true,
      recovery_config: %{"window" => "14d"},
      recovery_actions: [%{"type" => "remove_label", "label" => "flaky"}]
    }
  end

  describe "update_automation_alert" do
    test "updates project alerts but leaves account-managed alerts and their history intact" do
      user = AccountsFixtures.user_fixture(preload: [:account])
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)
      conn = %Plug.Conn{assigns: %{current_subject: user, current_user: user}}
      local = AutomationsFixtures.automation_alert_fixture(project: project)
      shared = AutomationsFixtures.automation_alert_fixture(project: project)
      assert {:ok, _} = Automations.AccountRules.promote(project.account_id, shared, :all, %{})

      assert %{"structuredContent" => %{"enabled" => false}} =
               UpdateAutomationAlert.call(conn, %{"alert_id" => local.id, "enabled" => false})

      assert %{"isError" => true, "content" => [%{"text" => "Manage this automation at the account level."}]} =
               UpdateAutomationAlert.call(conn, %{"alert_id" => shared.id, "enabled" => false})

      assert %{"structuredContent" => %{"enabled" => true}} = GetAutomationAlert.call(conn, %{"alert_id" => shared.id})

      assert %{"structuredContent" => %{"revisions" => [%{"event" => "created"}]}} =
               ListAutomationAlertRevisions.call(conn, %{"alert_id" => shared.id})
    end
  end

  describe "setting up a webhook automation" do
    test "an agent creates an endpoint with its own secret and an automation that targets it, without the secret in any output" do
      user = AccountsFixtures.user_fixture(preload: [:account])
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)
      conn = %Plug.Conn{assigns: %{current_subject: user, current_user: user}}
      secret = "agent-held-secret-" <> String.duplicate("x", 32)

      endpoint_result =
        CreateWebhookEndpoint.call(conn, %{
          "account_handle" => user.account.name,
          "name" => "Amp flaky triage",
          "url" => "https://ampcode.com/webhooks/example",
          "event_types" => ["automation.triggered", "automation.recovered"],
          "signing_secret" => secret
        })

      assert %{"structuredContent" => %{"id" => endpoint_id, "signing_secret_last_four" => "xxxx"}} = endpoint_result
      refute inspect(endpoint_result) =~ secret
      assert {:ok, %{signing_secret: ^secret}} = Webhooks.get_endpoint(endpoint_id)

      alert_result =
        CreateAutomationAlert.call(conn, %{
          "account_handle" => user.account.name,
          "project_handle" => project.name,
          "name" => "Flaky tests to Amp",
          "monitor_type" => "flaky_run_count",
          "trigger_config" => %{"threshold" => 3, "window" => "30d", "window_type" => "last_days"},
          "trigger_actions" => [%{"type" => "send_webhook", "webhook_endpoint_id" => endpoint_id}]
        })

      assert %{"structuredContent" => %{"id" => alert_id, "trigger_actions" => [%{"type" => "send_webhook"}]}} =
               alert_result

      assert {:ok, %{project_id: project_id}} = Automations.get_alert(alert_id)
      assert project_id == project.id
    end

    test "rejects a short signing secret and a send_webhook action pointing at another account's endpoint" do
      user = AccountsFixtures.user_fixture(preload: [:account])
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)
      other = AccountsFixtures.user_fixture(preload: [:account])
      conn = %Plug.Conn{assigns: %{current_subject: user, current_user: user}}

      assert %{"isError" => true} =
               CreateWebhookEndpoint.call(conn, %{
                 "account_handle" => user.account.name,
                 "name" => "Short",
                 "url" => "https://example.com/hook",
                 "event_types" => ["automation.triggered"],
                 "signing_secret" => "too-short"
               })

      {:ok, foreign, _} =
        Webhooks.create_endpoint(other.account.id, %{
          "name" => "Theirs",
          "url" => "https://example.com/theirs",
          "event_types" => ["automation.triggered"]
        })

      assert %{"isError" => true, "content" => [%{"text" => message}]} =
               CreateAutomationAlert.call(conn, %{
                 "account_handle" => user.account.name,
                 "project_handle" => project.name,
                 "name" => "Leak",
                 "monitor_type" => "flaky_run_count",
                 "trigger_config" => %{"threshold" => 3, "window" => "30d", "window_type" => "last_days"},
                 "trigger_actions" => [%{"type" => "send_webhook", "webhook_endpoint_id" => foreign.id}]
               })

      assert message =~ "outside this account"
    end
  end
end
