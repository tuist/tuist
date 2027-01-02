defmodule Tuist.Automations.Workers.EmailNotificationWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Bamboo.Test
  use Mimic

  alias Tuist.Accounts
  alias Tuist.Automations
  alias Tuist.Automations.AccountRules
  alias Tuist.Automations.ActionExecutor
  alias Tuist.Automations.Actions.SendEmailAction
  alias Tuist.Automations.Alerts.Alert
  alias Tuist.Automations.Workers.EmailNotificationWorker
  alias Tuist.Tests
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.AutomationsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  setup do
    user = AccountsFixtures.user_fixture(handle: "member#{TuistTestSupport.Utilities.unique_integer()}")
    organization = AccountsFixtures.organization_fixture()
    Accounts.add_user_to_organization(user, organization)
    project = ProjectsFixtures.project_fixture(account: organization.account)
    action = %{"type" => "send_email", "recipient" => "@#{user.account.name}"}
    %{action: action, user: user, organization: organization, project: project}
  end

  test "typed recipients only receive mail while they belong to the workspace", %{user: user, organization: org} do
    recipient = "@user:#{user.id}"
    assert SendEmailAction.address(org.account.id, "spend", recipient) == user.email
    :ok = Accounts.remove_user_from_organization(user, org)
    refute SendEmailAction.address(org.account.id, "spend", recipient)
  end

  test "a departed recipient does not prevent disabling a project alert", %{
    project: project,
    action: action,
    user: user,
    organization: org
  } do
    alert = AutomationsFixtures.automation_alert_fixture(project: project, trigger_actions: [action])
    Accounts.remove_user_from_organization(user, org)

    assert {:ok, %{enabled: false} = disabled} = Automations.update_alert(alert, %{"enabled" => false})
    assert {:error, _} = Automations.update_alert(disabled, %{"enabled" => true})
  end

  test "a shared rule with a departed recipient can only be disabled without other edits", %{
    project: project,
    action: action,
    user: user,
    organization: org
  } do
    attrs = %{
      "name" => "Builds",
      "monitor_type" => "build_failed",
      "trigger_config" => %{},
      "trigger_actions" => [action]
    }

    {:ok, rule} = AccountRules.create(project.account_id, [project.id], attrs)
    Accounts.remove_user_from_organization(user, org)

    assert {:error, _} = AccountRules.update(rule, [project.id], %{enabled: false, name: "Updated"})
    assert {:error, _} = AccountRules.update(rule, :all, %{enabled: false})

    assert {:ok, %{enabled: false, alerts: [%{enabled: false}]} = disabled} =
             AccountRules.update(rule, [project.id], %{enabled: false})

    assert {:error, _} = AccountRules.update(disabled, [project.id], %{enabled: true})
  end

  test "rejects case variants of the same recipient within one phase", %{project: project, action: action} do
    alert = AutomationsFixtures.automation_alert_fixture(project: project, trigger_actions: [action])
    uppercase = Map.update!(action, "recipient", &String.upcase/1)
    assert Alert.changeset(alert, %{"trigger_actions" => [uppercase]}).valid?

    for field <- [:trigger_actions, :recovery_actions] do
      changeset = Alert.changeset(alert, %{field => [action, uppercase]})
      assert {"contains duplicate email recipients", _} = changeset.errors[field]
    end
  end

  test "rechecks membership before sending and never queues an address", %{
    action: action,
    project: project,
    user: user,
    organization: org
  } do
    alert =
      AutomationsFixtures.automation_alert_fixture(
        project: project,
        monitor_type: "build_failed",
        trigger_config: %{},
        trigger_actions: [action]
      )

    entity = %{type: :project, id: project.id, data: %{"build_id" => "build-42"}}
    assert :ok = ActionExecutor.execute_actions([action], alert, entity)
    assert [job] = all_enqueued(worker: EmailNotificationWorker)
    refute JSON.encode!(job.args) =~ user.email
    assert :ok = EmailNotificationWorker.perform(job)
    email = user.email
    assert_delivered_email_matches(%{to: [{_, ^email}], text_body: text})
    assert text =~ "/#{project.name}/builds/build-runs/build-42"
    Accounts.remove_user_from_organization(user, org)
    assert :ok = EmailNotificationWorker.perform(job)
    assert_no_emails_delivered()
  end

  test "recovery jobs require the recovery action even when the same trigger remains", %{action: action, project: project} do
    alert =
      AutomationsFixtures.automation_alert_fixture(
        project: project,
        trigger_actions: [action],
        recovery_enabled: true,
        recovery_actions: [action],
        recovery_config: %{"condition" => "no_new_matches", "window_type" => "last_days", "window" => "7d"}
      )

    id = Ecto.UUID.generate()

    expect(Tests, :get_test_case_by_id, fn ^id ->
      {:ok, %{project_id: project.id, module_name: "App", suite_name: "Login", name: "test<login>"}}
    end)

    assert :ok = ActionExecutor.execute_actions([action], alert, %{type: :test_case, id: id}, :recovered)
    assert [job] = all_enqueued(worker: EmailNotificationWorker)
    assert :ok = EmailNotificationWorker.perform(job)
    assert_delivered_email_matches(%{subject: subject, html_body: html})
    assert subject =~ "Automation recovered"
    assert html =~ "test&lt;login&gt;"
    assert html =~ "/tests/test-cases/#{id}"
    Repo.update!(Ecto.Changeset.change(alert, recovery_enabled: false))
    assert :ok = EmailNotificationWorker.perform(job)
    assert_no_emails_delivered()
  end

  test "rejects outsiders, billing for project rules, duplicates and grouped email", %{project: project, action: action} do
    alert = AutomationsFixtures.automation_alert_fixture(project: project)
    other = AccountsFixtures.account_fixture()

    for actions <- [
          [%{action | "recipient" => "@#{other.name}"}],
          [%{action | "recipient" => "billing"}],
          [action, action],
          [Map.put(action, "delivery", "grouped")]
        ] do
      refute Alert.changeset(alert, %{"trigger_actions" => actions}).valid?
    end
  end
end
