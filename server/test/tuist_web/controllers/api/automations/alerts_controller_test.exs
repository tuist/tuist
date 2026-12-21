defmodule TuistWeb.API.Automations.AlertsControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use Mimic

  alias Tuist.Automations
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.AutomationsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistWeb.Authentication

  setup do
    stub(Tuist.License, :get_license, fn ->
      {:ok,
       %Tuist.License{
         id: "test",
         features: [],
         expiration_date: Date.add(Date.utc_today(), 365),
         valid: true
       }}
    end)

    :ok
  end

  defp setup_project(%{conn: conn}) do
    user = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account_id: user.account.id)
    conn = Authentication.put_current_user(conn, user)
    %{conn: conn, user: user, project: project}
  end

  defp api_path(project, suffix \\ ""),
    do: "/api/projects/#{project.account.name}/#{project.name}/automations/alerts#{suffix}"

  describe "GET /api/projects/:account_handle/:project_handle/automations/alerts" do
    setup :setup_project

    test "lists alerts for a project", %{conn: conn, project: project} do
      a1 = AutomationsFixtures.automation_alert_fixture(project: project, name: "First")

      a2 =
        AutomationsFixtures.automation_alert_fixture(
          project: project,
          name: "Second",
          trigger_actions: [
            %{
              "type" => "send_slack",
              "channel" => "C123",
              "message" => "Alert",
              "webhook_url_encrypted" => "ciphertext"
            }
          ]
        )

      _other = AutomationsFixtures.automation_alert_fixture()

      response = conn |> get(api_path(project)) |> json_response(:ok)

      ids = Enum.map(response["alerts"], & &1["id"])
      assert MapSet.new(ids) == MapSet.new([a1.id, a2.id])

      second = Enum.find(response["alerts"], &(&1["id"] == a2.id))
      refute get_in(second, ["trigger_actions", Access.at(0), "webhook_url_encrypted"])
    end
  end

  describe "POST /api/projects/:account_handle/:project_handle/automations/alerts" do
    setup :setup_project

    test "creates an alert rule", %{conn: conn, project: project} do
      body = %{
        "name" => "Auto-quarantine",
        "account_rule_id" => Ecto.UUID.generate(),
        "monitor_type" => "flakiness_rate",
        "trigger_config" => %{"threshold" => 10, "window_type" => "last_days", "window" => "30d"},
        "trigger_actions" => [%{"type" => "change_state", "state" => "muted"}]
      }

      response =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(api_path(project), JSON.encode!(body))
        |> json_response(:created)

      assert response["name"] == "Auto-quarantine"
      assert response["monitor_type"] == "flakiness_rate"
      assert [%{"type" => "change_state", "state" => "muted"}] = response["trigger_actions"]
      assert {:ok, %{account_rule_id: nil}} = Automations.get_alert(response["id"])
    end

    test "creates a reliability-rate alert rule", %{conn: conn, project: project} do
      body = %{
        "name" => "Auto-quarantine unreliable tests",
        "monitor_type" => "reliability_rate",
        "trigger_config" => %{
          "threshold" => 90,
          "window_type" => "last_days",
          "window" => "30d",
          "comparison" => "lt"
        },
        "trigger_actions" => [%{"type" => "change_state", "state" => "muted"}]
      }

      response =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(api_path(project), JSON.encode!(body))
        |> json_response(:created)

      assert response["monitor_type"] == "reliability_rate"
      assert response["trigger_config"]["comparison"] == "lt"
    end

    test "returns 422 when validation fails (e.g. blank name)", %{conn: conn, project: project} do
      body = %{
        "name" => "",
        "monitor_type" => "flakiness_rate",
        "trigger_config" => %{"threshold" => 10, "window_type" => "last_days", "window" => "30d"},
        "trigger_actions" => [%{"type" => "change_state", "state" => "muted"}]
      }

      response =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(api_path(project), JSON.encode!(body))
        |> json_response(:unprocessable_entity)

      assert response["message"] =~ "name"
    end
  end

  describe "GET /api/projects/:account_handle/:project_handle/automations/alerts/:id" do
    setup :setup_project

    test "returns the alert rule when it belongs to the project", %{conn: conn, project: project} do
      automation = AutomationsFixtures.automation_alert_fixture(project: project)
      response = conn |> get(api_path(project, "/#{automation.id}")) |> json_response(:ok)
      assert response["id"] == automation.id
    end

    test "returns 404 when the alert rule belongs to a different project", %{conn: conn, project: project} do
      other = AutomationsFixtures.automation_alert_fixture()
      conn = get(conn, api_path(project, "/#{other.id}"))
      assert json_response(conn, :not_found)
    end

    test "returns 404 when the alert rule does not exist", %{conn: conn, project: project} do
      conn = get(conn, api_path(project, "/#{Ecto.UUID.generate()}"))
      assert json_response(conn, :not_found)
    end
  end

  describe "account-managed alerts" do
    setup :setup_project

    test "allows reads but forbids changing or deleting the project binding", %{conn: conn, project: project} do
      alert = AutomationsFixtures.automation_alert_fixture(project: project)
      assert {:ok, _} = Automations.AccountRules.promote(project.account_id, alert, :all, %{})
      path = api_path(project, "/#{alert.id}")

      update =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(path, JSON.encode!(%{"enabled" => false}))

      error = %{"message" => "Manage this automation at the account level."}
      assert json_response(update, :forbidden) == error
      assert json_response(delete(conn, path), :forbidden) == error
      assert %{"enabled" => true} = json_response(get(conn, path), :ok)
    end
  end

  describe "PUT /api/projects/:account_handle/:project_handle/automations/alerts/:id" do
    setup :setup_project

    test "updates the alert rule", %{conn: conn, project: project} do
      automation = AutomationsFixtures.automation_alert_fixture(project: project, enabled: true)

      response =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(api_path(project, "/#{automation.id}"), JSON.encode!(%{"enabled" => false}))
        |> json_response(:ok)

      refute response["enabled"]
    end

    test "returns 404 for an alert rule in another project", %{conn: conn, project: project} do
      other = AutomationsFixtures.automation_alert_fixture()

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(api_path(project, "/#{other.id}"), JSON.encode!(%{"enabled" => false}))

      assert json_response(conn, :not_found)
    end

    test "ignores fields the update schema does not declare, such as project_id", %{conn: conn, project: project} do
      automation = AutomationsFixtures.automation_alert_fixture(project: project, enabled: true)
      victim_project = ProjectsFixtures.project_fixture()

      conn
      |> put_req_header("content-type", "application/json")
      |> put(
        api_path(project, "/#{automation.id}"),
        JSON.encode!(%{
          "project_id" => victim_project.id,
          "account_rule_id" => Ecto.UUID.generate(),
          "baseline_established_at" => "2026-01-01T00:00:00Z",
          "enabled" => false
        })
      )
      |> json_response(:ok)

      {:ok, reloaded} = Automations.get_alert(automation.id)
      assert reloaded.project_id == project.id
      assert is_nil(reloaded.account_rule_id)
      assert reloaded.baseline_established_at == automation.baseline_established_at
      refute reloaded.enabled
      assert Automations.list_alerts(victim_project.id) == []
    end
  end

  describe "DELETE /api/projects/:account_handle/:project_handle/automations/alerts/:id" do
    setup :setup_project

    test "deletes the alert rule", %{conn: conn, project: project} do
      automation = AutomationsFixtures.automation_alert_fixture(project: project)

      conn = delete(conn, api_path(project, "/#{automation.id}"))
      assert response(conn, :no_content)
      assert {:error, :not_found} = Automations.get_alert(automation.id)
    end

    test "returns 404 for an alert rule in another project", %{conn: conn, project: project} do
      other = AutomationsFixtures.automation_alert_fixture()
      conn = delete(conn, api_path(project, "/#{other.id}"))
      assert json_response(conn, :not_found)
      assert {:ok, _} = Automations.get_alert(other.id)
    end
  end
end
