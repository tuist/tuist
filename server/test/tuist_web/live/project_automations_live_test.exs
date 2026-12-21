defmodule TuistWeb.ProjectAutomationsLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use TuistTestSupport.Cases.LiveCase
  use TuistTestSupport.Cases.StubCase, dashboard_project: true

  import Phoenix.LiveViewTest

  alias Tuist.Accounts
  alias Tuist.Automations
  alias Tuist.Automations.AccountRules
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.AutomationsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  setup do
    stub(Automations, :count_existing_matches, fn _alert -> 0 end)
    :ok
  end

  describe "project signals" do
    setup context do
      {:ok, endpoint, _secret} =
        Tuist.Webhooks.create_endpoint(context.organization.account.id, %{
          "name" => "Project updates",
          "url" => "https://example.com/updates",
          "event_types" => ["automation.triggered", "automation.recovered"]
        })

      {:ok, lv, _} = open(context.conn, context.organization, context.project)
      render_hook(lv, "open_create_automation_modal", %{})
      render_hook(lv, "update_create_automation_form_name", %{"value" => "Project updates"})
      %{lv: lv, endpoint_id: endpoint.id}
    end

    test "requires an email recipient and saves it alongside a webhook", %{
      lv: lv,
      endpoint_id: id,
      organization: organization
    } do
      render_hook(lv, "update_create_automation_form_metric", %{"data" => "spend"})
      add_webhook(lv, "trigger", id)
      html = render_hook(lv, "add_create_automation_form_trigger_action", %{"data" => "send_email"})
      assert html =~ "Select recipient"
      render_hook(lv, "save_automation", %{})
      assert AccountRules.list(organization.account.id) == []
      [recipient | _] = Automations.email_recipients(organization.account)
      render_hook(lv, "select_email_recipient", %{"data" => recipient, "context" => "trigger", "index" => "1"})
      render_hook(lv, "save_automation", %{})
      assert [rule] = AccountRules.list(organization.account.id)
      assert [%{"type" => "send_webhook"}, %{"type" => "send_email", "recipient" => ^recipient}] = rule.trigger_actions
    end

    test "spend skips projects and saves decimal amounts as cents", %{lv: lv, endpoint_id: id, organization: organization} do
      html = render_hook(lv, "update_create_automation_form_metric", %{"data" => "spend"})
      assert html =~ "Exceeds (USD)"
      refute html =~ "automation-where-toggle"
      refute html =~ "automation-recovery-toggle"
      document = Floki.parse_document!(html)
      [name_event] = Floki.attribute(document, "#automation-name-form", "phx-change")
      [amount_event] = Floki.attribute(document, "#automation-spend-form", "phx-change")
      render_change(lv, name_event, %{"value" => "Budget warning for runners"})
      add_webhook(lv, "trigger", id)
      render_hook(lv, "update_automation_spend", %{"field" => "measure", "value" => "projected"})
      render_hook(lv, "update_automation_spend", %{"field" => "product", "value" => "runners"})

      for amount <- ["0", "-1", "1.005", "100abc"] do
        assert render_change(lv, amount_event, %{"value" => amount}) =~ "Enter a positive USD amount"
        render_hook(lv, "save_automation", %{})
        assert AccountRules.list(organization.account.id) == []
      end

      render_change(lv, amount_event, %{"value" => "19.99"})
      render_hook(lv, "save_automation", %{})
      assert [rule] = AccountRules.list(organization.account.id)
      assert rule.name == "Budget warning for runners"
      assert rule.trigger_config == %{"threshold_cents" => 1999, "measure" => "projected", "product" => "runners"}
      assert rule.alerts == []
    end

    test "requires a signal before showing configuration or saving", %{lv: lv, project: project} do
      document = Floki.parse_document!(render(lv))
      assert document |> Floki.find("#automation-condition-panel") |> Floki.text() =~ "Choose a signal"

      assert [_] = Floki.find(document, "#automation-where-toggle:not([disabled])")

      for section <- ["actions", "recovery"] do
        assert [_] = Floki.find(document, "#automation-#{section}-toggle[disabled]")
      end

      assert Floki.find(document, "#apply-existing-matches-count") == []

      assert Floki.find(document, "[phx-click=save_automation][disabled]") != []
      refute document |> Floki.find("#automation-condition-panel") |> Floki.text() =~ "Comparison"
      render_hook(lv, "save_automation", %{})
      assert Automations.list_alerts(project.id) == []

      html = render_hook(lv, "update_create_automation_form_metric", %{"data" => "flakiness_rate"})
      assert html =~ "Comparison"
      assert html =~ "Apply to existing matches"
      html = render_hook(lv, "update_create_automation_form_metric", %{"data" => "preview_published"})
      refute html =~ "Comparison"
      refute html =~ "Apply to existing matches"
      refute html =~ "automation-recovery-toggle"
      assert html =~ "automation-actions-toggle"
    end

    test "groups the signal picker and removes test controls and grouped delivery", %{lv: lv} do
      html = render(lv)
      assert html =~ "Choose a signal"

      assert html
             |> Floki.parse_document!()
             |> Floki.find("[data-part=automation-signal-group]")
             |> Enum.map(&Floki.text/1) == ~w(Organization Tests Builds Cache Bundles Previews)

      render_hook(lv, "update_create_automation_form_metric", %{"data" => "flakiness_rate"})
      render_hook(lv, "toggle_create_automation_form_recovery", %{})
      render_hook(lv, "update_create_automation_form_metric", %{"data" => "build_failed"})
      render_hook(lv, "add_create_automation_form_trigger_action", %{"data" => "send_slack"})

      html =
        render_hook(lv, "update_create_automation_form_action_delivery", %{
          "context" => "trigger",
          "index" => "0",
          "data" => "grouped"
        })

      assert html =~ "{{automation.name}}"
      refute html =~ "{{test_case."
      refute html =~ "create-automation-trigger-action-delivery"
      refute html =~ "digest_message"
      refute html =~ "automation-recovery-panel"
      refute html =~ "Only apply to tests"
      refute html =~ "apply-existing-matches"
      refute html =~ "create-automation-threshold"
      refute html =~ "Change state"
      refute html =~ "Mark test as flaky"
    end

    for signal <- ~w(build_failed test_run_failed preview_published) do
      test "saves #{signal} with no test or recovery state", %{lv: lv, project: project, endpoint_id: id} do
        signal = unquote(signal)
        render_hook(lv, "toggle_create_automation_form_apply_existing_matches", %{})
        render_hook(lv, "update_create_automation_form_metric", %{"data" => signal})
        render_hook(lv, "toggle_create_automation_form_recovery", %{})
        render_hook(lv, "add_create_automation_form_trigger_action", %{"data" => "change_state"})
        add_webhook(lv, "trigger", id)
        render_hook(lv, "save_automation", %{})

        assert [automation] = Automations.list_alerts(project.id)
        assert automation.monitor_type == signal
        assert automation.trigger_config == %{}
        assert [%{"type" => "send_webhook", "webhook_endpoint_id" => ^id}] = automation.trigger_actions
        refute automation.recovery_enabled
        assert automation.recovery_actions == []
        assert automation.recovery_config == %{}
      end
    end

    for {signal, fields} <- [
          {"build_run_duration",
           %{"metric" => "average", "scheme" => "App", "rolling_window_size" => 30, "environment" => "ci"}},
          {"test_run_duration",
           %{"metric" => "p90", "scheme" => "Suite", "rolling_window_size" => 40, "environment" => "local"}},
          {"cache_hit_rate",
           %{"metric" => "p50", "git_branch" => "main", "rolling_window_size" => 50, "environment" => "any"}},
          {"bundle_size", %{"metric" => "download_size", "git_branch" => "release", "bundle_name" => "App"}}
        ] do
      test "creates and edits #{signal} with automatic recovery", %{lv: lv, project: project, endpoint_id: id} do
        signal = unquote(signal)
        config = Map.put(unquote(Macro.escape(fields)), "deviation_percentage", 12.5)
        render_hook(lv, "update_create_automation_form_window", %{"value" => "bad"})
        render_hook(lv, "update_create_automation_form_metric", %{"data" => signal})
        add_webhook(lv, "trigger", id)
        render_hook(lv, "toggle_create_automation_form_recovery", %{})
        add_webhook(lv, "recovery", id)
        refute render(lv) =~ "create-automation-recovery-condition-dropdown"
        refute render(lv) =~ "apply-existing-matches"

        render_hook(lv, "update_automation_regression", %{"field" => "deviation_percentage", "value" => "0"})
        render_hook(lv, "save_automation", %{})
        assert [] = Automations.list_alerts(project.id)

        for {field, value} <- config do
          render_hook(lv, "update_automation_regression", %{"field" => field, "value" => to_string(value)})
        end

        render_hook(lv, "save_automation", %{})
        assert [automation] = Automations.list_alerts(project.id)
        assert automation.monitor_type == signal
        assert automation.trigger_config == config
        assert automation.recovery_enabled
        assert automation.recovery_config == %{}
        assert [%{"type" => "send_webhook", "webhook_endpoint_id" => ^id}] = automation.recovery_actions

        html = render_hook(lv, "edit_automation", %{"id" => automation.id})
        assert html =~ "12.5%"
        render_hook(lv, "update_automation_regression", %{"field" => "deviation_percentage", "value" => "15"})
        render_hook(lv, "save_automation", %{})
        assert [updated] = Automations.list_alerts(project.id)
        assert updated.trigger_config == %{config | "deviation_percentage" => 15.0}
      end
    end
  end

  defp add_webhook(lv, context, id) do
    render_hook(lv, "add_create_automation_form_#{context}_action", %{"data" => "send_webhook"})
    render_hook(lv, "update_create_automation_form_action_webhook", %{"context" => context, "index" => "0", "data" => id})
  end

  describe "existing match preview" do
    test "loads asynchronously, refreshes the condition, and never shows an obsolete result", context do
      test_pid = self()

      stub(Automations, :count_existing_matches, fn alert ->
        send(test_pid, {:counting, self(), alert.trigger_config})

        receive do
          {:count, count} -> count
        end
      end)

      {:ok, lv, _html} = open(context.conn, context.organization, context.project)
      html = open_flakiness_form(lv)
      assert html =~ "Counting matching tests"
      assert html =~ "unless they recover and then match again"
      assert_receive {:counting, first_task, %{"threshold" => 10.0}}

      monitor = Process.monitor(first_task)
      render_hook(lv, "update_create_automation_form_threshold", %{"value" => "25"})
      assert_receive {:DOWN, ^monitor, :process, ^first_task, _}
      assert_receive {:counting, second_task, %{"threshold" => 25.0}}, 1000
      send(second_task, {:count, 24})
      assert render_async(lv) =~ "24 tests that currently match"

      render_hook(lv, "toggle_create_automation_form_trigger_state", %{"data" => "muted"})
      assert_receive {:counting, third_task, %{"states" => ["muted"]}}, 1000
      send(third_task, {:count, 1})
      assert render_async(lv) =~ "1 test that currently matches"

      html = render_hook(lv, "update_create_automation_form_threshold", %{"value" => ""})
      refute html =~ "1 test that currently matches"
      assert render(lv) =~ "Complete a valid condition"
      refute_receive {:counting, _, _}

      render_hook(lv, "update_create_automation_form_metric", %{"data" => "test_updated"})
      refute has_element?(lv, "#apply-existing-matches-count")
      refute_receive {:counting, _, _}
    end

    test "debounces edits and bounds async state while cancelling in-flight counts", context do
      test_pid = self()

      stub(Automations, :count_existing_matches, fn alert ->
        send(test_pid, {:counting, self(), alert.trigger_config["threshold"]})

        receive do
          :finish -> 1
        end
      end)

      {:ok, lv, _} = open(context.conn, context.organization, context.project)
      open_flakiness_form(lv)
      assert_receive {:counting, first, 10.0}

      for value <- ["1", "12", "12.", "12.5"] do
        render_hook(lv, "update_create_automation_form_threshold", %{"value" => value})
      end

      refute_receive {:counting, _, _}, 200
      assert_receive {:counting, second, 12.5}, 1000
      refute Process.alive?(first)
      render_hook(lv, "update_create_automation_form_threshold", %{"value" => "20"})
      assert_receive {:counting, third, 20.0}, 1000
      refute Process.alive?(second)
      state = :sys.get_state(lv.pid)
      assert map_size(state.socket.private.live_async) == 1
      send(third, :finish)
      assert render_async(lv) =~ "1 test that currently matches"
    end

    test "invalid conditions cannot be saved and unknown sections preserve the form", context do
      {:ok, lv, _} = open(context.conn, context.organization, context.project)
      open_flakiness_form(lv)
      render_hook(lv, "update_create_automation_form_name", %{"value" => "Valid name"})

      for value <- ["", "oops", "101"] do
        render_hook(lv, "update_create_automation_form_threshold", %{"value" => value})
        assert render(lv) =~ "Complete a valid condition."
        assert render(lv) =~ ~s(disabled="" type="button" phx-click="save_automation")
        render_hook(lv, "save_automation", %{})
        assert Automations.list_alerts(context.project.id) == []
      end

      assert render_hook(lv, "toggle_create_automation_form_section", %{"section" => "unexpected"}) =~ "Valid name"
      render_hook(lv, "update_create_automation_form_threshold", %{"value" => "25"})
      render_hook(lv, "save_automation", %{})
      assert [automation] = Automations.list_alerts(context.project.id)
      assert automation.trigger_config["threshold"] == 25.0
    end

    test "editing shows pending actions and an unchecked save cancels them", context do
      automation =
        AutomationsFixtures.automation_alert_fixture(
          project: context.project,
          baseline_established_at: nil,
          trigger_config: %{
            "threshold" => 10,
            "window_type" => "last_days",
            "window" => "30d",
            "apply_actions_to_existing_matches" => true
          }
        )

      {:ok, lv, _} = open(context.conn, context.organization, context.project)
      render_hook(lv, "edit_automation", %{"id" => automation.id})
      assert render(lv) =~ "cancel any remaining actions"
      render_hook(lv, "save_automation", %{})
      updated = Repo.reload!(automation)
      refute updated.trigger_config["apply_actions_to_existing_matches"]
      assert updated.baseline_generation == automation.baseline_generation + 1
    end

    test "an unchecked save cancels pending actions after narrowing an account rule to one project", context do
      account = context.organization.account
      other = ProjectsFixtures.project_fixture(account_id: account.id)
      {:ok, lv, _} = open(context.conn, context.organization, context.project)
      open_flakiness_form(lv)
      render_hook(lv, "update_create_automation_form_name", %{"value" => "Shared rule"})
      render_hook(lv, "toggle_target_project", %{"id" => to_string(other.id)})
      render_hook(lv, "save_automation", %{})
      assert [%{id: rule_id, alerts: [_, _]}] = AccountRules.list(account.id)

      render_hook(lv, "edit_automation", %{"id" => rule_id})
      render_hook(lv, "toggle_target_project", %{"id" => to_string(other.id)})
      render_hook(lv, "toggle_create_automation_form_apply_existing_matches", %{})
      render_hook(lv, "save_automation", %{})
      assert [%{id: ^rule_id, alerts: [binding]} = rule] = AccountRules.list(account.id)
      refute Map.has_key?(rule.trigger_config, "apply_actions_to_existing_matches")
      assert binding.trigger_config["apply_actions_to_existing_matches"]

      render_hook(lv, "edit_automation", %{"id" => rule_id})
      assert render(lv) =~ "cancel any remaining actions"
      refute render(lv) =~ "Save and apply actions"
      render_hook(lv, "save_automation", %{})
      updated = Repo.reload!(binding)
      refute updated.trigger_config["apply_actions_to_existing_matches"]
      assert updated.baseline_generation == binding.baseline_generation + 1
    end

    test "cancels the in-flight count when the dialog closes without the dismiss button", context do
      test_pid = self()

      stub(Automations, :count_existing_matches, fn _alert ->
        send(test_pid, {:counting, self()})

        receive do
          :finish -> 1
        end
      end)

      {:ok, lv, _} = open(context.conn, context.organization, context.project)
      open_flakiness_form(lv)
      assert_receive {:counting, task}

      # Escape and click-outside close the dialog client-side and only reach the
      # server through `on_open_change`, never through `on_dismiss`.
      render_hook(lv, "create_automation_modal_open_change", %{"open" => false})

      monitor = Process.monitor(task)
      assert_receive {:DOWN, ^monitor, :process, ^task, _}
      refute render(lv) =~ "Counting matching tests"
    end

    test "an unchanged save records no revision and leaves trigger_config alone", context do
      # The form normalises the threshold and always emits a comparison, so the
      # fixture starts from the config a dashboard save would produce. Any
      # remaining diff is then the one this test is about.
      automation =
        AutomationsFixtures.automation_alert_fixture(
          project: context.project,
          trigger_config: %{
            "threshold" => 10.0,
            "comparison" => "gte",
            "window_type" => "last_days",
            "window" => "30d"
          }
        )

      revisions_before = length(Automations.list_alert_revisions(automation.id))

      {:ok, lv, _} = open(context.conn, context.organization, context.project)
      render_hook(lv, "edit_automation", %{"id" => automation.id})
      render_hook(lv, "save_automation", %{})

      reloaded = Repo.reload!(automation)
      refute Map.has_key?(reloaded.trigger_config, "apply_actions_to_existing_matches")
      assert reloaded.trigger_config == automation.trigger_config
      assert length(Automations.list_alert_revisions(automation.id)) == revisions_before
    end

    test "a malformed recovery window blocks save instead of silently doing nothing", context do
      {:ok, lv, _} = open(context.conn, context.organization, context.project)
      open_flakiness_form(lv)
      render_hook(lv, "update_create_automation_form_name", %{"value" => "Recovery window"})
      render_hook(lv, "toggle_create_automation_form_recovery", %{})
      html = render_hook(lv, "update_create_automation_form_recovery_window", %{"value" => "14"})

      assert html =~ ~s(disabled="" type="button" phx-click="save_automation")
      render_hook(lv, "save_automation", %{})
      assert Automations.list_alerts(context.project.id) == []

      render_hook(lv, "update_create_automation_form_recovery_window", %{"value" => "14d"})
      render_hook(lv, "save_automation", %{})
      assert [automation] = Automations.list_alerts(context.project.id)
      assert automation.recovery_config["window"] == "14d"
    end

    test "window inputs an event-driven monitor hides do not block its save", context do
      {:ok, lv, _} = open(context.conn, context.organization, context.project)
      open_flakiness_form(lv)
      render_hook(lv, "update_create_automation_form_name", %{"value" => "On update"})
      render_hook(lv, "update_create_automation_form_window", %{"value" => "14"})
      render_hook(lv, "update_create_automation_form_rolling_window_size", %{"value" => "0"})

      # `test_updated` hides both window fields entirely, so a value left behind
      # from the metric the user started on must not disable a Save they have
      # no field to correct.
      render_hook(lv, "update_create_automation_form_metric", %{"data" => "test_updated"})
      # `test_updated` strips the default flaky label action, so restore one to
      # isolate the window inputs as the only thing that could disable Save.
      html = render_hook(lv, "add_create_automation_form_trigger_action", %{"data" => "change_state"})
      refute html =~ ~s(disabled="" type="button" phx-click="save_automation")

      html = render_hook(lv, "update_create_automation_form_window_type", %{"data" => "rolling"})
      refute html =~ ~s(disabled="" type="button" phx-click="save_automation")

      render_hook(lv, "save_automation", %{})
      assert [automation] = Automations.list_alerts(context.project.id)
      assert automation.monitor_type == "test_updated"
    end

    test "shows failure without blocking save and refreshes when reopened for editing", context do
      stub(Automations, :count_existing_matches, fn _alert -> exit(:unavailable) end)
      {:ok, lv, _html} = open(context.conn, context.organization, context.project)
      open_flakiness_form(lv)
      assert render_async(lv) =~ "Match count unavailable. You can still save."

      render_hook(lv, "update_create_automation_form_name", %{"value" => "Preview unavailable"})
      render_hook(lv, "save_automation", %{})
      assert [automation] = Automations.list_alerts(context.project.id)

      stub(Automations, :count_existing_matches, fn _alert -> 0 end)
      render_hook(lv, "edit_automation", %{"id" => automation.id})
      assert render_async(lv) =~ "0 tests that currently match"
    end
  end

  defp open(conn, organization, project) do
    live(conn, ~p"/#{organization.account.name}/automations/rules?#{[project_id: project.id]}")
  end

  defp open_flakiness_form(lv) do
    render_hook(lv, "open_create_automation_modal", %{})
    render_hook(lv, "update_create_automation_form_metric", %{"data" => "flakiness_rate"})
    render_hook(lv, "add_create_automation_form_trigger_action", %{"data" => "add_label_flaky"})
  end

  describe "page rendering" do
    test "requires an explicit scope and never applies a backlog to all projects", context do
      account = context.organization.account
      other = ProjectsFixtures.project_fixture(account_id: account.id)
      {:ok, lv, _} = live(context.conn, ~p"/#{account.name}/automations/rules")
      open_flakiness_form(lv)
      render_hook(lv, "update_create_automation_form_name", %{"value" => "All tests"})
      render_hook(lv, "save_automation", %{})
      assert [] = Automations.list_alerts(context.project.id)
      render_hook(lv, "toggle_target_project", %{"id" => to_string(other.id)})
      render_hook(lv, "toggle_create_automation_form_apply_existing_matches", %{})
      render_hook(lv, "set_target_scope", %{"scope" => "all"})
      refute has_element?(lv, "[phx-click=toggle_create_automation_form_apply_existing_matches]")
      render_hook(lv, "toggle_create_automation_form_apply_existing_matches", %{})
      render_hook(lv, "save_automation", %{})
      assert [%{all_projects: true, alerts: alerts}] = AccountRules.list(account.id)
      assert length(alerts) == 2
      refute Enum.any?(alerts, &Automations.Alerts.Alert.apply_actions_to_existing_matches?/1)
      assert has_element?(lv, "[data-part=project-history] button", "All projects")

      document = Floki.parse_document!(render(lv))

      for alert <- alerts do
        assert Floki.attribute(document, "[data-value='#{alert.id}']", "href") == [
                 "/#{account.name}/automations/rules/#{alert.id}"
               ]
      end
    end

    test "redirects legacy settings bookmarks to the filtered organization list", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      target = ~p"/#{organization.account.name}/automations/rules?#{[project_id: project.id]}"

      assert {:error, {:redirect, %{to: ^target}}} =
               live(conn, ~p"/#{organization.account.name}/#{project.name}/settings/automations")

      assert {:error, {:redirect, %{to: ^target}}} =
               live(conn, ~p"/#{organization.account.name}/settings/automations?#{[project_id: project.id]}")
    end

    test "expands an existing automation without changing its history link", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      other = ProjectsFixtures.project_fixture(account_id: organization.account.id)
      foreign = ProjectsFixtures.project_fixture()
      alert = AutomationsFixtures.automation_alert_fixture(project: project)
      {:ok, lv, _} = open(conn, organization, project)
      render_hook(lv, "edit_automation", %{"id" => alert.id})
      for id <- [other.id, foreign.id], do: render_hook(lv, "toggle_target_project", %{"id" => to_string(id)})
      render_hook(lv, "save_automation", %{})
      assert [%{account_rule_id: rule_id, id: original}] = Automations.list_alerts(project.id)
      assert original == alert.id
      assert rule_id
      assert has_element?(lv, "[data-part=project-history] a .noora-badge", project.name)
      assert has_element?(lv, "[data-part=project-history] a .noora-badge", other.name)
      refute has_element?(lv, "[data-part=project-history] button", "All projects")
      assert [%{account_rule_id: ^rule_id}] = Automations.list_alerts(other.id)
      assert [] = Automations.list_alerts(foreign.id)
      render_hook(lv, "edit_automation", %{"id" => rule_id})
      render_hook(lv, "update_create_automation_form_name", %{"value" => "Shared rule"})
      render_hook(lv, "save_automation", %{})
      assert [%{name: "Shared rule"}] = Automations.list_alerts(other.id)
      render_hook(lv, "delete_automation", %{"id" => rule_id})
      assert [] = Automations.list_alerts(other.id)
      assert [] = Automations.list_alerts(project.id)
    end

    test "shows the empty state when no automations exist", %{conn: conn, organization: organization, project: project} do
      {:ok, lv, html} = open(conn, organization, project)

      assert has_element?(lv, "[data-part=active-filters]", project.name)
      assert html =~ "No automations yet"
    end

    test "combines search and filters with a legacy project scope and reapplies them after edits", context do
      %{project: project, organization: organization, conn: conn} = context
      rule = AutomationsFixtures.automation_alert_fixture(project: project, name: "Zulu test")
      AutomationsFixtures.automation_alert_fixture(project: project, name: "Alpha test", enabled: false)
      AutomationsFixtures.automation_alert_fixture(project: project, name: "Other")
      {:ok, lv, _} = open(conn, organization, project)
      lv |> form("form[phx-change=search-automations]", search: "TEST") |> render_change()
      refute has_element?(lv, "tbody", "Other")
      assert has_element?(lv, "tbody tr:first-child", "Alpha test")

      [sort_path] =
        lv
        |> render()
        |> Floki.parse_document!()
        |> Floki.attribute("#automations-sort-by-content-portal a[data-value='enabled']", "href")

      render_patch(lv, sort_path)
      assert has_element?(lv, "tbody tr:first-child", "Zulu test")

      for {id, value} <- [{"enabled", "true"}, {"signal", "flakiness_rate"}, {"action", "change_state"}] do
        render_hook(lv, "add_filter", %{"value" => id})
        render_hook(lv, "update_filter", %{"type" => "change_value", "payload_filter_id" => id, "value" => value})
      end

      assert has_element?(lv, "[data-part=active-filters]", project.name)
      assert has_element?(lv, "tbody", "Zulu test")
      refute has_element?(lv, "tbody", "Alpha test")
      render_hook(lv, "toggle_automation_enabled", %{"id" => rule.id})
      assert render(lv) =~ "No matching automations"
      lv |> element("button[phx-value-type=clear]") |> render_click()
      refute has_element?(lv, "[data-part=active-filters]")
      assert has_element?(lv, "tbody", "Alpha test")
      refute has_element?(lv, "tbody", "Other")
    end

    test "lists existing automations in the table", %{conn: conn, organization: organization, project: project} do
      automation = AutomationsFixtures.automation_alert_fixture(project: project, name: "My automation")
      other = ProjectsFixtures.project_fixture(account: organization.account, name: "automations")
      AutomationsFixtures.automation_alert_fixture(project: other, name: "Other automation")

      {:ok, lv, html} = open(conn, organization, project)

      assert html =~ "My automation"
      refute html =~ "Other automation"
      refute html =~ "No automations yet"
      assert html =~ automation.id
      assert render_patch(lv, ~p"/#{organization.account.name}/automations/rules") =~ "Other automation"
      assert has_element?(lv, "a[href='/#{organization.account.name}/automations/rules']", "Automations")
      assert {:ok, _, _} = live(conn, ~p"/#{organization.account.name}/#{other.name}")
    end

    test "links each automation to its detail page", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      automation = AutomationsFixtures.automation_alert_fixture(project: project, name: "Auto-quarantine")

      {:ok, live_view, _html} = open(conn, organization, project)

      assert has_element?(
               live_view,
               "a[href='/#{organization.account.name}/automations/rules/#{automation.id}']"
             )
    end

    test "does not let a regular project member forge automation mutations", %{
      organization: organization,
      project: project
    } do
      regular_user = AccountsFixtures.user_fixture()
      Accounts.add_user_to_organization(regular_user, organization, role: :user)
      automation = AutomationsFixtures.automation_alert_fixture(project: project, name: "Protected automation")

      conn = log_in_user(build_conn(), regular_user)
      {:ok, live_view, html} = open(conn, organization, project)

      refute html =~ "Add automation"
      refute has_element?(live_view, "button[phx-click='delete_automation']")

      open_flakiness_form(live_view)
      render_hook(live_view, "update_create_automation_form_name", %{"value" => "Forged automation"})
      render_hook(live_view, "save_automation", %{})
      render_hook(live_view, "delete_automation", %{"id" => automation.id})

      assert [%{id: id}] = Automations.list_alerts(project.id)
      assert id == automation.id
    end
  end

  describe "creating an automation" do
    test "opens one section at a time and preserves the configuration when switching sections", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      {:ok, lv, _html} = open(conn, organization, project)
      html = open_flakiness_form(lv)
      document = Floki.parse_document!(html)
      assert Floki.attribute(document, "#automation-condition-toggle", "aria-expanded") == ["true"]
      assert Floki.attribute(document, "#automation-actions-toggle", "aria-expanded") == ["false"]
      assert Floki.attribute(document, "#automation-recovery-toggle", "aria-expanded") == ["false"]

      render_hook(lv, "update_create_automation_form_threshold", %{"value" => "25"})
      render_hook(lv, "toggle_create_automation_form_section", %{"section" => "actions"})
      html = render(lv)
      document = Floki.parse_document!(html)
      assert Floki.attribute(document, "#automation-condition-toggle", "aria-expanded") == ["false"]
      assert Floki.attribute(document, "#automation-actions-toggle", "aria-expanded") == ["true"]
      assert document |> Floki.find("#automation-condition-toggle") |> Floki.text() =~ "25%"

      render_hook(lv, "toggle_create_automation_form_section", %{"section" => "recovery"})
      render_hook(lv, "toggle_create_automation_form_recovery", %{})
      html = render_hook(lv, "toggle_create_automation_form_section", %{"section" => "actions"})

      assert html |> Floki.parse_document!() |> Floki.find("#automation-recovery-toggle") |> Floki.text() =~
               "After 14d without a trigger: Unmark test as flaky."

      render_hook(lv, "update_create_automation_form_name", %{"value" => "Folded automation"})
      render_hook(lv, "save_automation", %{})
      assert [automation] = Automations.list_alerts(project.id)
      assert automation.trigger_config["threshold"] == 25
      assert automation.recovery_enabled

      html = render_hook(lv, "edit_automation", %{"id" => automation.id})

      document = Floki.parse_document!(html)

      for section <- ["condition", "actions", "recovery"] do
        assert Floki.attribute(document, "#automation-#{section}-toggle", "aria-expanded") == ["false"]
      end

      assert document |> Floki.find("#automation-condition-toggle") |> Floki.text() =~ "25%"

      assert document |> Floki.find("#automation-actions-toggle") |> Floki.text() =~
               "For each matching test: Mark test as flaky."

      assert document |> Floki.find("#automation-recovery-toggle") |> Floki.text() =~ "After 14d without a trigger"
    end

    test "applies once on creation and resets the checkbox when editing", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      {:ok, lv, _html} = open(conn, organization, project)
      open_flakiness_form(lv)
      render_hook(lv, "update_create_automation_form_name", %{"value" => "Recover healthy tests"})
      html = render_hook(lv, "toggle_create_automation_form_apply_existing_matches", %{})
      assert html =~ "Create and apply actions"
      render_hook(lv, "save_automation", %{})

      assert [automation] = Automations.list_alerts(project.id)
      assert automation.trigger_config["apply_actions_to_existing_matches"]

      render_hook(lv, "edit_automation", %{"id" => automation.id})
      html = render(lv)
      assert html =~ "create-automation-apply-existing-matches-checkbox-#{automation.id}"
      assert html =~ ~s(aria-checked="false")
      refute html =~ "Save and apply actions"
      render_hook(lv, "save_automation", %{})
      assert Repo.reload!(automation).baseline_generation == automation.baseline_generation + 1

      render_hook(lv, "edit_automation", %{"id" => automation.id})
      html = render_hook(lv, "toggle_create_automation_form_apply_existing_matches", %{})
      assert html =~ "Save and apply actions"
      render_hook(lv, "save_automation", %{})
      assert Repo.reload!(automation).baseline_generation == automation.baseline_generation + 2

      render_hook(lv, "edit_automation", %{"id" => automation.id})
      render_hook(lv, "update_create_automation_form_threshold", %{"value" => "20"})
      render_hook(lv, "save_automation", %{})
      refute Repo.reload!(automation).trigger_config["apply_actions_to_existing_matches"]
    end

    test "enabling existing-match actions from the form resets a silent baseline", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      automation = AutomationsFixtures.automation_alert_fixture(project: project)
      {:ok, lv, _html} = open(conn, organization, project)
      render_hook(lv, "edit_automation", %{"id" => automation.id})
      render_hook(lv, "toggle_create_automation_form_apply_existing_matches", %{})
      render_hook(lv, "save_automation", %{})

      updated = Repo.reload!(automation)
      assert updated.trigger_config["apply_actions_to_existing_matches"]
      assert updated.baseline_established_at == nil
      assert updated.baseline_generation == automation.baseline_generation + 1
    end

    test "creates an automation through the modal form", %{conn: conn, organization: organization, project: project} do
      {:ok, lv, _html} = open(conn, organization, project)

      open_flakiness_form(lv)
      render_hook(lv, "update_create_automation_form_name", %{"value" => "Auto-quarantine"})
      render_hook(lv, "save_automation", %{})

      assert [automation] = Automations.list_alerts(project.id)
      refute automation.trigger_config["apply_actions_to_existing_matches"]
      assert automation.name == "Auto-quarantine"
      assert automation.monitor_type == "flakiness_rate"
      assert [%{"type" => "add_label", "label" => "flaky"}] = automation.trigger_actions
    end

    test "preserves the metric-specific threshold default when switching metrics", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      {:ok, lv, _html} = open(conn, organization, project)

      render_hook(lv, "open_create_automation_modal", %{})
      render_hook(lv, "update_create_automation_form_name", %{"value" => "Flaky runs"})
      render_hook(lv, "update_create_automation_form_metric", %{"data" => "flaky_run_count"})
      document = Floki.parse_document!(render(lv))
      assert document |> Floki.find("#automation-actions-toggle") |> Floki.text() =~ "No actions selected."
      assert [_] = Floki.find(document, "[phx-click=save_automation][disabled]")
      render_hook(lv, "add_create_automation_form_trigger_action", %{"data" => "add_label_flaky"})
      render_hook(lv, "save_automation", %{})

      assert [automation] = Automations.list_alerts(project.id)
      assert automation.monitor_type == "flaky_run_count"
      assert automation.trigger_config["threshold"] == 3
    end

    test "creates a test duration automation with its threshold in seconds and keeps it across an edit", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      {:ok, lv, _html} = open(conn, organization, project)

      open_flakiness_form(lv)
      render_hook(lv, "update_create_automation_form_name", %{"value" => "Slow tests"})
      render_hook(lv, "update_create_automation_form_window_type", %{"data" => "rolling"})
      render_hook(lv, "toggle_create_automation_form_trigger_state", %{"data" => "enabled"})
      html = render_hook(lv, "update_create_automation_form_metric", %{"data" => "test_duration"})

      # A slow test isn't flaky: the flaky label gives way to a Slack message.
      assert html =~ "is slower than the threshold of automation"
      refute html =~ "Mark test as flaky"
      # The duration trigger has no state filter, and one picked earlier is dropped.
      refute html =~ "create-automation-trigger-states"
      # Flaky labels don't apply to slow tests, in either action menu (rendered
      # in portals, which only `render/1` includes).
      refute render(lv) =~ "add_label_flaky"
      refute render(lv) =~ "remove_label_flaky"

      render_hook(lv, "update_create_automation_form_statistic", %{"data" => "average"})
      render_hook(lv, "update_create_automation_form_threshold", %{"value" => "2.5"})
      render_hook(lv, "update_create_automation_form_window", %{"value" => "7d"})
      html = render_hook(lv, "add_create_automation_form_trigger_action", %{"data" => "change_state"})

      # The default Slack action has no channel yet: the summary leaves it out
      # and the automation can't be created until one is picked.
      refute html =~ "Slack: not configured"
      render_hook(lv, "save_automation", %{})
      assert [] = Automations.list_alerts(project.id)

      render_hook(lv, "delete_create_automation_form_trigger_action", %{"index" => "0"})
      render_hook(lv, "save_automation", %{})

      expected = %{
        "statistic" => "average",
        "threshold" => 2500,
        "comparison" => "gte",
        "window_type" => "last_days",
        "window" => "7d"
      }

      assert [%{monitor_type: "test_duration", trigger_config: ^expected} = automation] =
               Automations.list_alerts(project.id)

      assert [%{"type" => "change_state", "state" => "muted"}] = automation.trigger_actions

      render_hook(lv, "edit_automation", %{"id" => automation.id})
      render_hook(lv, "save_automation", %{})

      assert [%{trigger_config: ^expected}] = Automations.list_alerts(project.id)
    end

    test "defaults reliability-rate automations to less-than 90 percent", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      {:ok, lv, _html} = open(conn, organization, project)

      render_hook(lv, "open_create_automation_modal", %{})
      render_hook(lv, "update_create_automation_form_name", %{"value" => "Low reliability"})
      render_hook(lv, "update_create_automation_form_metric", %{"data" => "reliability_rate"})
      render_hook(lv, "add_create_automation_form_trigger_action", %{"data" => "change_state"})
      render_hook(lv, "save_automation", %{})

      assert [automation] = Automations.list_alerts(project.id)
      assert automation.monitor_type == "reliability_rate"
      assert automation.trigger_config["comparison"] == "lt"
      assert automation.trigger_config["threshold"] == 90.0
    end

    test "switching the comparison to lt persists it without touching threshold or actions", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      {:ok, lv, _html} = open(conn, organization, project)

      render_hook(lv, "open_create_automation_modal", %{})
      render_hook(lv, "update_create_automation_form_name", %{"value" => "Cleanup"})
      render_hook(lv, "update_create_automation_form_metric", %{"data" => "flaky_run_count"})
      render_hook(lv, "add_create_automation_form_trigger_action", %{"data" => "add_label_flaky"})
      render_hook(lv, "update_create_automation_form_comparison", %{"data" => "lt"})
      render_hook(lv, "save_automation", %{})

      assert [automation] = Automations.list_alerts(project.id)
      assert automation.monitor_type == "flaky_run_count"
      assert automation.trigger_config["comparison"] == "lt"
      # Threshold stays at the metric default (3) — switching comparison
      # doesn't clobber whatever the user typed.
      assert automation.trigger_config["threshold"] == 3
      assert [%{"type" => "add_label", "label" => "flaky"}] = automation.trigger_actions
    end

    test "supports adding multiple actions and dropping the change_state option once added", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      {:ok, lv, _html} = open(conn, organization, project)

      open_flakiness_form(lv)
      render_hook(lv, "update_create_automation_form_name", %{"value" => "Multi-action"})
      render_hook(lv, "add_create_automation_form_trigger_action", %{"data" => "change_state"})
      render_hook(lv, "save_automation", %{})

      assert [automation] = Automations.list_alerts(project.id)

      assert [
               %{"type" => "add_label", "label" => "flaky"},
               %{"type" => "change_state", "state" => "muted"}
             ] = automation.trigger_actions
    end

    test "adds a send_webhook action that only saves once an endpoint subscribed to the event is picked", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      {:ok, endpoint, _secret} =
        Tuist.Webhooks.create_endpoint(organization.account.id, %{
          "name" => "Amp flaky triage",
          "url" => "https://example.com/amp",
          "event_types" => ["automation.triggered"]
        })

      {:ok, lv, _html} = open(conn, organization, project)

      open_flakiness_form(lv)
      render_hook(lv, "update_create_automation_form_name", %{"value" => "Wake Amp"})
      html = render_hook(lv, "add_create_automation_form_trigger_action", %{"data" => "send_webhook"})
      assert html =~ "Amp flaky triage"
      assert html =~ ~s(disabled="" type="button" phx-click="save_automation")

      render_hook(lv, "save_automation", %{})
      assert [] = Automations.list_alerts(project.id)

      render_hook(lv, "update_create_automation_form_action_webhook", %{
        "data" => endpoint.id,
        "index" => "1",
        "context" => "trigger"
      })

      render_hook(lv, "save_automation", %{})

      assert [automation] = Automations.list_alerts(project.id)
      endpoint_id = endpoint.id

      assert [
               %{"type" => "add_label"},
               %{
                 "type" => "send_webhook",
                 "webhook_endpoint_id" => ^endpoint_id,
                 "webhook_endpoint_name" => "Amp flaky triage"
               }
             ] = automation.trigger_actions
    end

    test "switches a Slack action to grouped, then daily delivery, keeping its line template", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      alert =
        AutomationsFixtures.automation_alert_fixture(
          project: project,
          trigger_actions: [%{"type" => "send_slack", "channel" => "C123", "channel_name" => "ios", "message" => "Flaky"}]
        )

      {:ok, lv, _html} = open(conn, organization, project)

      html = render_hook(lv, "edit_automation", %{"id" => alert.id})
      assert html =~ "One message per test as soon as it matches."
      assert html =~ "create-automation-trigger-action-message-0"

      html =
        render_hook(lv, "update_create_automation_form_action_delivery", %{
          "data" => "grouped",
          "index" => "0",
          "context" => "trigger"
        })

      assert html =~ "Waits 5 minutes"
      refute html =~ "create-automation-trigger-action-message-0"
      assert html =~ "create-automation-trigger-action-digest-message-0"

      render_hook(lv, "update_create_automation_form_action_digest_message", %{
        "value" => "{{test_case.name}} · {{event}}",
        "index" => "0",
        "context" => "trigger"
      })

      html =
        render_hook(lv, "update_create_automation_form_action_delivery", %{
          "data" => "daily",
          "index" => "0",
          "context" => "trigger"
        })

      assert html =~ "Sends one message a day at 09:00"
      refute html =~ "create-automation-trigger-action-message-0"
      assert html =~ "{{test_case.name}} · {{event}}"

      render_hook(lv, "save_automation", %{})

      assert {:ok,
              %{
                trigger_actions: [
                  %{
                    "delivery" => "daily",
                    "channel" => "C123",
                    "digest_message" => "{{test_case.name}} · {{event}}"
                  }
                ]
              }} = Automations.get_alert(alert.id)
    end

    test "deleting all trigger actions does not save (validation rejects empty list)", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      {:ok, lv, _html} = open(conn, organization, project)

      open_flakiness_form(lv)
      render_hook(lv, "update_create_automation_form_name", %{"value" => "Empty actions"})
      render_hook(lv, "delete_create_automation_form_trigger_action", %{"index" => "0"})
      render_hook(lv, "save_automation", %{})

      assert Automations.list_alerts(project.id) == []
    end

    test "defaults to last_days window_type with the existing window string", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      {:ok, lv, _html} = open(conn, organization, project)

      open_flakiness_form(lv)
      render_hook(lv, "update_create_automation_form_name", %{"value" => "Default"})
      render_hook(lv, "save_automation", %{})

      assert [automation] = Automations.list_alerts(project.id)
      assert automation.trigger_config["window_type"] == "last_days"
      assert automation.trigger_config["window"] == "30d"
      refute Map.has_key?(automation.trigger_config, "rolling_window_size")
    end

    test "switching to rolling window persists rolling_window_size and drops the days window", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      {:ok, lv, _html} = open(conn, organization, project)

      open_flakiness_form(lv)
      render_hook(lv, "update_create_automation_form_name", %{"value" => "Rolling"})
      render_hook(lv, "update_create_automation_form_window_type", %{"data" => "rolling"})
      render_hook(lv, "update_create_automation_form_rolling_window_size", %{"value" => "50"})
      render_hook(lv, "save_automation", %{})

      assert [automation] = Automations.list_alerts(project.id)
      assert automation.trigger_config["window_type"] == "rolling"
      assert automation.trigger_config["rolling_window_size"] == 50
      refute Map.has_key?(automation.trigger_config, "window")
    end

    test "ignores window_type values that are not in the allowlist", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      {:ok, lv, _html} = open(conn, organization, project)

      open_flakiness_form(lv)
      render_hook(lv, "update_create_automation_form_name", %{"value" => "Bogus"})
      render_hook(lv, "update_create_automation_form_window_type", %{"data" => "weekly"})
      render_hook(lv, "save_automation", %{})

      assert [automation] = Automations.list_alerts(project.id)
      assert automation.trigger_config["window_type"] == "last_days"
    end

    test "disables Save when rolling_window_size is above the cap", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      {:ok, lv, _html} = open(conn, organization, project)

      open_flakiness_form(lv)
      render_hook(lv, "update_create_automation_form_name", %{"value" => "Over cap"})
      render_hook(lv, "update_create_automation_form_window_type", %{"data" => "rolling"})
      render_hook(lv, "update_create_automation_form_rolling_window_size", %{"value" => "1001"})

      # The Save button itself is rendered as disabled, so the user can't
      # click it and the changeset's cap is never exercised silently.
      assert render(lv) =~
               ~s(<button class="noora-button" data-variant="primary" data-size="large" disabled="" type="button" phx-click="save_automation"><span>Create</span></button>)

      # And even if we force the click, no alert is created.
      render_hook(lv, "save_automation", %{})
      assert Automations.list_alerts(project.id) == []
    end

    test "re-enables Save when rolling_window_size is brought within the cap", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      {:ok, lv, _html} = open(conn, organization, project)

      open_flakiness_form(lv)
      render_hook(lv, "update_create_automation_form_name", %{"value" => "Within cap"})
      render_hook(lv, "update_create_automation_form_window_type", %{"data" => "rolling"})
      render_hook(lv, "update_create_automation_form_rolling_window_size", %{"value" => "1001"})
      render_hook(lv, "update_create_automation_form_rolling_window_size", %{"value" => "75"})

      render_hook(lv, "save_automation", %{})
      assert [automation] = Automations.list_alerts(project.id)
      assert automation.trigger_config["rolling_window_size"] == 75
    end

    test "rolling recovery window persists rolling_window_size and drops the days window", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      {:ok, lv, _html} = open(conn, organization, project)

      open_flakiness_form(lv)
      render_hook(lv, "update_create_automation_form_name", %{"value" => "Rolling recovery"})
      render_hook(lv, "toggle_create_automation_form_recovery", %{})
      render_hook(lv, "update_create_automation_form_recovery_window_type", %{"data" => "rolling"})

      render_hook(lv, "update_create_automation_form_recovery_rolling_window_size", %{
        "value" => "25"
      })

      render_hook(lv, "save_automation", %{})

      assert [automation] = Automations.list_alerts(project.id)
      assert automation.recovery_config["window_type"] == "rolling"
      assert automation.recovery_config["rolling_window_size"] == 25
      refute Map.has_key?(automation.recovery_config, "window")
    end

    test "no-new-flaky-runs recovery persists the condition and survives an edit", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      {:ok, lv, _html} = open(conn, organization, project)

      open_flakiness_form(lv)
      render_hook(lv, "update_create_automation_form_name", %{"value" => "Quiet recovery"})
      render_hook(lv, "toggle_create_automation_form_recovery", %{})
      render_hook(lv, "update_create_automation_form_recovery_condition", %{"data" => "no_new_matches"})
      render_hook(lv, "save_automation", %{})

      expected = %{"window_type" => "last_days", "window" => "14d", "condition" => "no_new_matches"}
      assert [%{recovery_config: ^expected} = automation] = Automations.list_alerts(project.id)

      render_hook(lv, "edit_automation", %{"id" => automation.id})
      render_hook(lv, "save_automation", %{})

      assert [%{recovery_config: ^expected}] = Automations.list_alerts(project.id)
    end

    test "last_days recovery window persists window string", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      {:ok, lv, _html} = open(conn, organization, project)

      open_flakiness_form(lv)
      render_hook(lv, "update_create_automation_form_name", %{"value" => "Days recovery"})
      render_hook(lv, "toggle_create_automation_form_recovery", %{})
      render_hook(lv, "save_automation", %{})

      assert [automation] = Automations.list_alerts(project.id)
      assert automation.recovery_config["window_type"] == "last_days"
      assert automation.recovery_config["window"] == "14d"
      refute Map.has_key?(automation.recovery_config, "rolling_window_size")
    end

    test "persists trigger and recovery state filters", %{conn: conn, organization: organization, project: project} do
      {:ok, lv, _html} = open(conn, organization, project)

      open_flakiness_form(lv)
      render_hook(lv, "update_create_automation_form_name", %{"value" => "State-aware recovery"})
      render_hook(lv, "toggle_create_automation_form_trigger_state", %{"data" => "enabled"})
      render_hook(lv, "toggle_create_automation_form_recovery", %{})
      render_hook(lv, "toggle_create_automation_form_recovery_state", %{"data" => "muted"})
      render_hook(lv, "save_automation", %{})

      assert [automation] = Automations.list_alerts(project.id)
      assert automation.trigger_config["states"] == ["enabled"]
      assert automation.recovery_config["states"] == ["muted"]
    end

    test "state filters are multi-select", %{conn: conn, organization: organization, project: project} do
      {:ok, lv, _html} = open(conn, organization, project)

      open_flakiness_form(lv)
      render_hook(lv, "update_create_automation_form_name", %{"value" => "Reliability for live tests"})
      render_hook(lv, "toggle_create_automation_form_trigger_state", %{"data" => "enabled"})
      render_hook(lv, "toggle_create_automation_form_trigger_state", %{"data" => "muted"})
      # Toggling the same state again removes it.
      render_hook(lv, "toggle_create_automation_form_trigger_state", %{"data" => "muted"})
      render_hook(lv, "save_automation", %{})

      assert [automation] = Automations.list_alerts(project.id)
      assert automation.trigger_config["states"] == ["enabled"]
    end

    test "creates a test_updated automation subscribed to the default marked_flaky event", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      {:ok, lv, _html} = open(conn, organization, project)

      render_hook(lv, "open_create_automation_modal", %{})
      render_hook(lv, "update_create_automation_form_name", %{"value" => "Quarantine on manual mark"})
      render_hook(lv, "update_create_automation_form_metric", %{"data" => "test_updated"})
      render_hook(lv, "add_create_automation_form_trigger_action", %{"data" => "change_state"})
      render_hook(lv, "save_automation", %{})

      assert [automation] = Automations.list_alerts(project.id)
      assert automation.monitor_type == "test_updated"
      assert automation.trigger_config == %{"events" => ["marked_flaky"]}
      assert [%{"type" => "change_state", "state" => "muted"}] = automation.trigger_actions
    end

    test "toggle_create_automation_form_event adds and removes events from the subscription", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      {:ok, lv, _html} = open(conn, organization, project)

      render_hook(lv, "open_create_automation_modal", %{})
      render_hook(lv, "update_create_automation_form_name", %{"value" => "State subscriber"})
      render_hook(lv, "update_create_automation_form_metric", %{"data" => "test_updated"})
      # Default events = ["marked_flaky"]; subscribe to state_changed_to_muted too.
      render_hook(lv, "toggle_create_automation_form_event", %{"data" => "state_changed_to_muted"})
      # Unsubscribe from marked_flaky.
      render_hook(lv, "toggle_create_automation_form_event", %{"data" => "marked_flaky"})
      render_hook(lv, "add_create_automation_form_trigger_action", %{"data" => "change_state"})
      render_hook(lv, "save_automation", %{})

      assert [automation] = Automations.list_alerts(project.id)
      assert automation.trigger_config["events"] == ["state_changed_to_muted"]
    end

    test "hides threshold/window/recovery section for test_updated", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      {:ok, lv, _html} = open(conn, organization, project)

      open_flakiness_form(lv)
      # Toggle recovery on before switching — the type switch must force it off.
      render_hook(lv, "toggle_create_automation_form_recovery", %{})
      render_hook(lv, "update_create_automation_form_metric", %{"data" => "test_updated"})

      # Re-render explicitly so we assert against the full post-event DOM,
      # not just the hook's reply payload. This catches stale window /
      # threshold / recovery inputs that the gate would let through.
      html = render(lv)

      refute html =~ "create-automation-threshold"
      refute html =~ ~s(id="create-automation-window")
      refute html =~ ~s(id="create-automation-window-type-dropdown")
      refute html =~ ~s(id="create-automation-rolling-window-size")
      refute html =~ "create-automation-recovery-days"
      refute html =~ "create-automation-recovery-toggle"
      refute html =~ "create-automation-apply-existing-matches-checkbox"
      # The inline events multi-select renders instead.
      assert html =~ "create-automation-events"
      assert html =~ "create-automation-event-marked_flaky"
    end

    test "switching to test_updated forces recovery off", %{conn: conn, organization: organization, project: project} do
      {:ok, lv, _html} = open(conn, organization, project)

      open_flakiness_form(lv)
      render_hook(lv, "toggle_create_automation_form_recovery", %{})
      render_hook(lv, "update_create_automation_form_metric", %{"data" => "test_updated"})
      render_hook(lv, "update_create_automation_form_name", %{"value" => "Mark trigger"})
      render_hook(lv, "add_create_automation_form_trigger_action", %{"data" => "change_state"})
      render_hook(lv, "save_automation", %{})

      assert [automation] = Automations.list_alerts(project.id)
      refute automation.recovery_enabled
    end

    test "requires an event selection before saving a test_updated automation", context do
      {:ok, lv, _html} = open(context.conn, context.organization, context.project)
      render_hook(lv, "open_create_automation_modal", %{})
      render_hook(lv, "update_create_automation_form_metric", %{"data" => "test_updated"})
      render_hook(lv, "update_create_automation_form_name", %{"value" => "State change"})
      render_hook(lv, "add_create_automation_form_trigger_action", %{"data" => "change_state"})
      render_hook(lv, "toggle_create_automation_form_event", %{"data" => "marked_flaky"})
      assert render(lv) =~ ~s(disabled="" type="button" phx-click="save_automation")
      assert render(lv) =~ "Complete a valid condition."
      render_hook(lv, "save_automation", %{})
      assert Automations.list_alerts(context.project.id) == []

      render_hook(lv, "toggle_create_automation_form_event", %{"data" => "marked_flaky"})
      refute render(lv) =~ ~s(disabled="" type="button" phx-click="save_automation")
      render_hook(lv, "save_automation", %{})
      assert [automation] = Automations.list_alerts(context.project.id)
      assert automation.trigger_config["events"] == ["marked_flaky"]
    end

    test "Save is disabled when switching to test_updated strips the only action", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      {:ok, lv, _html} = open(conn, organization, project)

      open_flakiness_form(lv)
      render_hook(lv, "update_create_automation_form_metric", %{"data" => "test_updated"})
      render_hook(lv, "update_create_automation_form_name", %{"value" => "Mark trigger"})

      assert render(lv) =~
               ~s(<button class="noora-button" data-variant="primary" data-size="large" disabled="" type="button" phx-click="save_automation"><span>Create</span></button>)

      # Adding an action re-enables Save.
      render_hook(lv, "add_create_automation_form_trigger_action", %{"data" => "change_state"})

      refute render(lv) =~
               ~s(<button class="noora-button" data-variant="primary" data-size="large" disabled="" type="button" phx-click="save_automation"><span>Create</span></button>)
    end
  end

  describe "editing an automation" do
    test "edit_automation populates the form and save_automation updates the existing automation", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      automation = AutomationsFixtures.automation_alert_fixture(project: project, name: "Original")

      {:ok, lv, _html} = open(conn, organization, project)

      render_hook(lv, "edit_automation", %{"id" => automation.id})
      render_hook(lv, "update_create_automation_form_name", %{"value" => "Renamed"})
      render_hook(lv, "save_automation", %{})

      assert [updated] = Automations.list_alerts(project.id)
      assert updated.id == automation.id
      assert updated.name == "Renamed"
    end

    test "edit_automation does nothing for an automation in another project", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      other = AutomationsFixtures.automation_alert_fixture()
      {:ok, lv, _html} = open(conn, organization, project)
      render_hook(lv, "edit_automation", %{"id" => other.id})
      assert {:ok, ^other} = Automations.get_alert(other.id)
    end
  end

  describe "toggling and deleting" do
    test "toggle_automation_enabled flips the enabled flag", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      automation = AutomationsFixtures.automation_alert_fixture(project: project, enabled: true)
      {:ok, lv, _html} = open(conn, organization, project)
      render_hook(lv, "toggle_automation_enabled", %{"id" => automation.id})
      assert {:ok, %{enabled: false}} = Automations.get_alert(automation.id)
    end

    test "can disable an existing automation whose rolling window is now unsupported", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      automation =
        AutomationsFixtures.automation_alert_fixture(
          project: project,
          enabled: true,
          trigger_config: %{
            "threshold" => 10,
            "window_type" => "rolling",
            "rolling_window_size" => 75
          }
        )

      automation
      |> Ecto.Changeset.change(
        trigger_config: %{
          "threshold" => 10,
          "window_type" => "rolling",
          "rolling_window_size" => 1001
        }
      )
      |> Repo.update!()

      {:ok, lv, _html} = open(conn, organization, project)
      render_hook(lv, "toggle_automation_enabled", %{"id" => automation.id})

      assert {:ok, %{enabled: false}} = Automations.get_alert(automation.id)
    end

    test "keeps an unsupported legacy automation disabled and explains how to enable it", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      automation =
        AutomationsFixtures.automation_alert_fixture(
          project: project,
          enabled: false,
          trigger_config: %{
            "threshold" => 10,
            "window_type" => "rolling",
            "rolling_window_size" => 75
          }
        )

      automation
      |> Ecto.Changeset.change(
        trigger_config: %{
          "threshold" => 10,
          "window_type" => "rolling",
          "rolling_window_size" => 1001
        }
      )
      |> Repo.update!()

      {:ok, lv, _html} = open(conn, organization, project)
      html = render_hook(lv, "toggle_automation_enabled", %{"id" => automation.id})

      assert html =~ "This automation uses an unsupported trigger configuration. Edit it before enabling it."
      assert {:ok, %{enabled: false}} = Automations.get_alert(automation.id)
    end

    test "delete_automation removes the automation", %{conn: conn, organization: organization, project: project} do
      automation = AutomationsFixtures.automation_alert_fixture(project: project)
      {:ok, lv, _html} = open(conn, organization, project)
      render_hook(lv, "delete_automation", %{"id" => automation.id})
      assert {:error, :not_found} = Automations.get_alert(automation.id)
    end

    test "delete_automation does not delete an automation in another project", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      other = AutomationsFixtures.automation_alert_fixture()
      {:ok, lv, _html} = open(conn, organization, project)
      render_hook(lv, "delete_automation", %{"id" => other.id})
      assert {:ok, ^other} = Automations.get_alert(other.id)
    end
  end

  describe "branch scope" do
    test "the summary describes reliability as trunk-scoped rather than across branches", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      AutomationsFixtures.automation_alert_fixture(
        project: project,
        monitor_type: "reliability_rate",
        trigger_config: %{"threshold" => 90, "comparison" => "lt", "window_type" => "last_days", "window" => "30d"}
      )

      {:ok, _lv, html} = open(conn, organization, project)

      assert html =~ "on the default branch"
      refute html =~ "across branches"
    end
  end
end
