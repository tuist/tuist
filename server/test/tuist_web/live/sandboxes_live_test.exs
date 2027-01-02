defmodule TuistWeb.SandboxesLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use TuistTestSupport.Cases.LiveCase
  use Mimic

  import Ecto.Query
  import Phoenix.LiveViewTest
  import TuistTestSupport.Fixtures.SandboxesFixtures

  alias Tuist.Accounts
  alias Tuist.FeatureFlags
  alias Tuist.RateLimit.InMemory
  alias Tuist.Repo
  alias Tuist.Sandboxes.Capacity
  alias Tuist.Sandboxes.EgressLog
  alias Tuist.Sandboxes.EgressPolicies
  alias Tuist.Sandboxes.Events
  alias Tuist.Sandboxes.Nodes
  alias Tuist.Sandboxes.RepositorySnapshotBuild
  alias Tuist.Sandboxes.Sandbox
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistWeb.Errors.NotFoundError

  setup %{conn: conn} do
    user = AccountsFixtures.user_fixture()

    %{account: account} =
      AccountsFixtures.organization_fixture(name: "sandbox-org", creator: user, preload: [:account])

    conn = conn |> assign(:selected_account, account) |> log_in_user(user)
    %{conn: conn, user: user, account: account}
  end

  defp log_in_with_role(conn, account, role) do
    member = AccountsFixtures.user_fixture()
    {:ok, organization} = Accounts.get_organization_by_id(account.organization_id)
    Accounts.add_user_to_organization(member, organization, role: role)
    conn |> recycle() |> assign(:selected_account, account) |> log_in_user(member)
  end

  test "snapshot history shows failed output safely and only to administrators", %{conn: conn, account: account} do
    environment = agent_environment_fixture(account: account)
    {:ok, build} = Tuist.Sandboxes.DiskSnapshots.start_build(environment, "acme/app", "hash")

    RepositorySnapshotBuild.finish(build.id, "failed",
      stderr: "<script>alert('setup')</script>",
      logs_available: true
    )

    {:ok, view, _} = live(conn, ~p"/#{account.name}/sandboxes/prebuilds")
    assert has_element?(view, "#prebuilds-table", "acme/app")
    render_async(view, 5_000)
    assert has_element?(view, "#widget-prebuilds", "1")
    assert has_element?(view, "#widget-prebuilds-success-rate", "0.0%")
    assert has_element?(view, "#widget-prebuild-build_duration", "p50 prebuild duration")

    assert has_element?(
             view,
             "#sidebar-sandboxes a[href='/#{account.name}/sandboxes/prebuilds'] [data-selected]"
           )

    refute has_element?(view, "#sidebar-sandboxes a[href='/#{account.name}/sandboxes/instances'] [data-selected]")
    {:ok, detail, _} = live(conn, ~p"/#{account.name}/sandboxes/prebuilds/#{build.id}")
    # The Logs tab shows the output, searchable and escaped.
    refute has_element?(detail, "#prebuild-output-viewport")

    {:ok, output, _} = live(conn, ~p"/#{account.name}/sandboxes/prebuilds/#{build.id}?tab=logs")
    assert has_element?(output, "#prebuild-output-viewport [data-part='log-line']", "alert('setup')")
    refute has_element?(output, "#prebuild-output-viewport script")
    output |> form("#prebuild-output [data-part='logs-search-form']", %{"search" => "nothing like it"}) |> render_change()
    assert has_element?(output, "#prebuild-output-viewport", "No log lines match your search.")
    member_conn = log_in_with_role(conn, account, :user)
    assert_raise NotFoundError, fn -> live(member_conn, ~p"/#{account.name}/sandboxes/prebuilds") end
  end

  test "the prebuilds table searches, filters and sorts", %{conn: conn, account: account} do
    environment = agent_environment_fixture(account: account)
    now = DateTime.utc_now(:second)

    prebuild = fn repository, state, minutes_ago, seconds ->
      started = DateTime.add(now, -minutes_ago, :minute)

      Repo.insert!(%RepositorySnapshotBuild{
        id: Ecto.UUID.generate(),
        account_id: account.id,
        agent_environment_id: environment.id,
        repository: repository,
        setup_sha256: "hash",
        platform: "darwin",
        template: "macos",
        vcpus: 6,
        state: state,
        started_at: started,
        finished_at: DateTime.add(started, seconds, :second),
        inserted_at: started,
        updated_at: started
      })
    end

    # Newest first by default, but the slowest is the oldest.
    slow = prebuild.("acme/app", "ready", 30, 900)
    failed = prebuild.("acme/graph", "failed", 20, 60)
    quick = prebuild.("acme/app", "ready", 10, 120)

    row_ids = fn lv ->
      lv |> element("#prebuilds-table") |> render() |> Floki.parse_fragment!() |> Floki.attribute("tbody tr", "id")
    end

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/prebuilds")
    assert row_ids.(lv) == Enum.map([quick, failed, slow], &"prebuild-#{&1.id}")
    assert has_element?(lv, "#prebuild-#{failed.id} [data-type='status_badge']", "Failed")

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/prebuilds?sort_by=duration")
    assert row_ids.(lv) == Enum.map([slow, quick, failed], &"prebuild-#{&1.id}")

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/prebuilds?search=graph")
    assert row_ids.(lv) == ["prebuild-#{failed.id}"]

    params = %{
      "filter_state_op" => "!=",
      "filter_state_val" => "failed",
      "filter_repository_op" => "==",
      "filter_repository_val" => "acme/app"
    }

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/prebuilds?#{params}")
    assert row_ids.(lv) == Enum.map([quick, slow], &"prebuild-#{&1.id}")
    assert has_element?(lv, "[data-part='active-filters']", "Repository")
  end

  describe "feature flag" do
    test "the pages do not exist while the flag is off", %{conn: conn, account: account} do
      stub(FeatureFlags, :sandboxes_enabled?, fn _ -> false end)

      for path <- [
            "/#{account.name}/sandboxes",
            "/#{account.name}/sandboxes/instances"
          ] do
        assert_raise NotFoundError, fn -> live(conn, path) end
      end
    end

    test "the sidebar links to sandboxes only while the flag is on", %{conn: conn, account: account} do
      {:ok, _lv, html} = live(conn, ~p"/#{account.name}/members")
      assert html =~ ~s(href="/#{account.name}/sandboxes")

      stub(FeatureFlags, :sandboxes_enabled?, fn _ -> false end)
      {:ok, _lv, html} = live(conn, ~p"/#{account.name}/members")
      refute html =~ ~s(href="/#{account.name}/sandboxes")
    end
  end

  describe "overview" do
    test "shows how to start a sandbox from the CLI when the account has no sandboxes", %{
      conn: conn,
      account: account
    } do
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes")

      assert has_element?(lv, "#sandboxes-empty-state", "Run agents in sandboxes")
      assert has_element?(lv, "#sandboxes-empty-state", "tuist sandbox create")
      refute has_element?(lv, "#sandboxes")
    end

    test "shows the most recent sandboxes and current usage", %{conn: conn, account: account} do
      oldest = sandbox_fixture(account: account, amp_orb_id: "orb-oldest", state: :paused)
      recent = for i <- 1..4, do: sandbox_fixture(account: account, amp_orb_id: "orb-recent-#{i}", state: :paused)
      sandbox_fixture(account: account, amp_orb_id: "orb-active", residency_work_id: "amp:orb-active")
      Repo.update_all(from(s in Sandbox, where: s.id == ^oldest.id), set: [inserted_at: ~U[2026-01-01 00:00:00Z]])

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes")

      assert has_element?(lv, "#sandboxes-recent a[href='/#{account.name}/sandboxes/instances']", "View more")
      assert has_element?(lv, "#sandboxes-recent tbody tr", "orb-active")
      refute has_element?(lv, "#sandbox-#{oldest.id}")
      assert Enum.all?(recent, &has_element?(lv, "#sandbox-#{&1.id}"))
      refute has_element?(lv, "#sandboxes-concurrency-sandboxes")
      refute has_element?(lv, "#sandboxes-empty-state")
      assert has_element?(lv, "#sandboxes-concurrency-vcpus", "1 of 32 in use now")
      refute has_element?(lv, "#sandboxes-concurrency-disk")
    end

    test "charts the account's sandbox history", %{conn: conn, account: account} do
      sandbox = sandbox_fixture(account: account, amp_orb_id: "orb-history")
      Events.record(sandbox, "created")
      Events.record(sandbox, "started", Events.boot("disk_snapshot", 1_500))
      Events.record(sandbox_fixture(amp_orb_id: "orb-of-another-account"), "created")

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes")
      render_async(lv, 5_000)

      assert has_element?(lv, "#widget-sandboxes-created", "1")
      assert has_element?(lv, "#widget-sandboxes-time-to-start", "p50 Time to start")
      refute has_element?(lv, "#widget-sandboxes-time-to-start", "No data yet")
      assert has_element?(lv, "#widget-sandboxes-setup", "No data yet")
      assert has_element?(lv, "#sandboxes-created-chart")

      render_click(lv, "select_widget", %{"widget" => "time_to_start"})
      render_async(lv, 5_000)

      assert_patch(lv, ~p"/#{account.name}/sandboxes?widget=time_to_start")
      assert has_element?(lv, "#sandboxes-time-to-start-chart")
    end
  end

  describe "instances" do
    test "lists the account's sandboxes", %{conn: conn, account: account} do
      active = sandbox_fixture(account: account, amp_orb_id: "orb-active", residency_work_id: "amp:orb-active")
      paused = sandbox_fixture(account: account, amp_orb_id: "orb-paused", state: :paused, vcpus: 4, memory_mb: 8192)
      archived = sandbox_fixture(account: account, amp_orb_id: "orb-archived", state: :archived, node_name: nil)
      other = sandbox_fixture(amp_orb_id: "orb-of-another-account")

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/instances")

      assert has_element?(lv, "#sandbox-#{active.id}", "orb-active")
      assert has_element?(lv, "#sandboxes-table th", "Instance")
      refute has_element?(lv, "#sandboxes-table th", "Name")
      refute has_element?(lv, "#sandbox-#{active.id} td:first-child [data-part=sublabel]")
      assert has_element?(lv, "#sandbox-#{active.id}", "Active")
      assert has_element?(lv, "#sandbox-#{paused.id}", "Paused")
      assert has_element?(lv, "#sandbox-#{paused.id} td:nth-child(4)", "4")
      assert has_element?(lv, "#sandbox-#{paused.id} td:nth-child(5)", "8 GB")
      assert has_element?(lv, "#sandbox-#{paused.id} td:nth-child(6)", "10 GB")
      assert has_element?(lv, "#sandboxes-table th", "Memory")
      refute has_element?(lv, "#sandboxes-table th", "Resources")
      assert has_element?(lv, "#sandbox-#{archived.id}", "Archived")
      refute has_element?(lv, "#sandbox-#{other.id}")
      refute has_element?(lv, "#sandboxes-table th", "Source")
      refute has_element?(lv, "[data-part='pagination']")
    end

    test "shows one compact identifier while preserving full IDs", %{conn: conn, account: account} do
      amp_id = "amp-019a1234-5678-7000-8000-123456abcdef"
      amp = sandbox_fixture(account: account, amp_orb_id: amp_id, state: :paused)
      short = sandbox_fixture(account: account, anthropic_session_id: "sesn_1234567890123456789", state: :paused)
      long = sandbox_fixture(account: account, anthropic_session_id: "sesn_12345678901234567890", state: :paused)
      standalone = sandbox_fixture(account: account, state: :paused)

      for path <- ["/#{account.name}/sandboxes", "/#{account.name}/sandboxes/instances"] do
        {:ok, lv, _html} = live(conn, path)

        for {sandbox, full_id, label} <- [
              {amp, amp_id, "amp-019a…56abcdef"},
              {short, "sesn_1234567890123456789", "sesn_1234567890123456789"},
              {long, "sesn_12345678901234567890", "sesn_123…34567890"}
            ] do
          assert has_element?(lv, "#sandbox-#{sandbox.id} td:first-child [title='#{full_id}'] [data-part=label]", label)
          refute has_element?(lv, "#sandbox-#{sandbox.id} td:first-child [data-part=sublabel]")
        end

        assert has_element?(lv, "#sandbox-#{standalone.id} td:first-child [title='#{standalone.id}']")
      end

      {:ok, lv, _html} = live(conn, "/#{account.name}/sandboxes/#{amp.id}")
      assert has_element?(lv, "h1", amp_id)
      assert has_element?(lv, "[data-part=metadata]", amp.id)
    end

    test "shows username, verified email and authenticated Anthropic creators without linking accounts", %{
      conn: conn,
      account: account,
      user: user
    } do
      user |> Ecto.Changeset.change(email_verified_at: DateTime.utc_now(:second)) |> Repo.update!()
      matched = sandbox_fixture(account: account, state: :paused)
      reported = sandbox_fixture(account: account, state: :paused)
      verified_email = sandbox_fixture(account: account, state: :paused)
      unknown = sandbox_fixture(account: account, state: :paused)

      environment = agent_environment_fixture(account: account)
      session = agent_session_fixture(account: account, agent_environment: environment, created_by_user_id: user.id)

      anthropic =
        sandbox_fixture(
          account: account,
          state: :paused,
          agent_environment_id: environment.id,
          anthropic_session_id: session.anthropic_session_id
        )

      matched
      |> Ecto.Changeset.change(
        amp_creator_user_id: "user_matched",
        amp_creator_username: String.upcase(user.account.name),
        amp_creator_name: String.upcase(user.account.name)
      )
      |> Repo.update!()

      reported
      |> Ecto.Changeset.change(
        amp_creator_user_id: "user_reported",
        amp_creator_username: "amp-only-creator",
        amp_creator_name: "creator@example.com"
      )
      |> Repo.update!()

      verified_email
      |> Ecto.Changeset.change(
        amp_creator_user_id: "user_verified_email",
        amp_creator_username: "different-amp-username",
        amp_creator_name: user.email,
        amp_creator_email: String.upcase(user.email)
      )
      |> Repo.update!()

      for path <- [
            "/#{account.name}/sandboxes",
            "/#{account.name}/sandboxes/instances?filter_status_op=%3D%3D&filter_status_val=paused"
          ] do
        {:ok, lv, _html} = live(conn, path)
        assert has_element?(lv, "#sandbox-#{matched.id} [data-actor-source=matched]", user.account.name)
        refute has_element?(lv, "[data-actor-source=verified]")
        assert has_element?(lv, "#sandbox-#{reported.id} [data-actor-source=reported]", "creator@example.com")
        assert has_element?(lv, "#sandbox-#{verified_email.id} [data-actor-source=matched]", user.account.name)
        assert has_element?(lv, "#sandbox-#{anthropic.id} [data-actor-source=matched]", user.account.name)
        assert has_element?(lv, "#sandbox-#{unknown.id} [data-actor-source=unknown]", "Unknown")
      end

      for sandbox <- [matched, verified_email, anthropic] do
        {:ok, lv, _html} = live(conn, "/#{account.name}/sandboxes/#{sandbox.id}")
        assert has_element?(lv, "[data-actor-source=matched]", user.account.name)
      end
    end

    test "searches sandboxes by their name or id", %{conn: conn, account: account} do
      wanted = sandbox_fixture(account: account, amp_orb_id: "orb-wanted")
      unwanted = sandbox_fixture(account: account, amp_orb_id: "orb-unwanted")
      session = sandbox_fixture(account: account, anthropic_session_id: "sesn_wanted")
      id_part = String.slice(wanted.id, 9, 9)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/instances")
      lv |> form("#sandboxes-search-form") |> render_change(%{"search" => id_part})

      assert_patch(lv, "/#{account.name}/sandboxes/instances?search=#{id_part}")
      assert has_element?(lv, "#sandbox-#{wanted.id}")
      refute has_element?(lv, "#sandbox-#{unwanted.id}")

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/instances?search=orb-want")
      assert has_element?(lv, "#sandbox-#{wanted.id}")
      refute has_element?(lv, "#sandbox-#{unwanted.id}")
      refute has_element?(lv, "#sandbox-#{session.id}")

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/instances?search=SESN_WANT")
      assert has_element?(lv, "#sandbox-#{session.id}")
      refute has_element?(lv, "#sandbox-#{wanted.id}")

      # LIKE wildcards are matched literally.
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/instances?search=%")
      refute has_element?(lv, "#sandbox-#{wanted.id}")
      assert has_element?(lv, "#sandboxes-table", "No sandboxes found")
    end

    test "filters sandboxes by status and size", %{conn: conn, account: account} do
      active = sandbox_fixture(account: account, amp_orb_id: "orb-active", residency_work_id: "amp:orb-active")
      idle = sandbox_fixture(account: account, amp_orb_id: "orb-idle")
      big_idle = sandbox_fixture(account: account, amp_orb_id: "orb-big-idle", vcpus: 8, memory_mb: 16_384)
      failed = sandbox_fixture(account: account, amp_orb_id: "orb-failed", state: :error, error_message: "boom")

      {:ok, lv, _html} =
        live(
          conn,
          ~p"/#{account.name}/sandboxes/instances?#{%{"filter_status_op" => "==", "filter_status_val" => "idle"}}"
        )

      assert has_element?(lv, "#sandbox-#{idle.id}")
      assert has_element?(lv, "#sandbox-#{big_idle.id}")
      refute has_element?(lv, "#sandbox-#{active.id}")
      refute has_element?(lv, "#sandbox-#{failed.id}")

      params = %{
        "filter_status_op" => "!=",
        "filter_status_val" => "failed",
        "filter_vcpus_op" => "==",
        "filter_vcpus_val" => "8"
      }

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/instances?#{params}")

      assert has_element?(lv, "#sandbox-#{big_idle.id}")
      refute has_element?(lv, "#sandbox-#{idle.id}")
      refute has_element?(lv, "#sandbox-#{active.id}")
      assert has_element?(lv, "[data-part='active-filters']", "vCPUs")
    end

    test "sorts sandboxes by instance and last activity", %{conn: conn, account: account} do
      b = sandbox_fixture(account: account, amp_orb_id: "orb-b", last_active_at: ~U[2026-01-03 00:00:00Z])
      a = sandbox_fixture(account: account, amp_orb_id: "orb-a", last_active_at: ~U[2026-01-01 00:00:00Z])
      c = sandbox_fixture(account: account, amp_orb_id: "orb-c", last_active_at: ~U[2026-01-02 00:00:00Z])

      row_ids = fn lv ->
        lv |> element("#sandboxes-table") |> render() |> Floki.parse_fragment!() |> Floki.attribute("tbody tr", "id")
      end

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/instances?sort_by=name")
      assert row_ids.(lv) == Enum.map([a, b, c], &"sandbox-#{&1.id}")

      lv |> element("#sandboxes-table th a", "Instance") |> render_click()
      assert row_ids.(lv) == Enum.map([c, b, a], &"sandbox-#{&1.id}")

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/instances?sort_by=last_active")
      assert row_ids.(lv) == Enum.map([b, c, a], &"sandbox-#{&1.id}")
    end

    test "pages through filtered sandboxes", %{conn: conn, account: account} do
      start = ~U[2026-01-01 00:00:00Z]

      paused =
        for i <- 1..22 do
          sandbox = sandbox_fixture(account: account, amp_orb_id: "orb-paused-#{i}", state: :paused)
          inserted_at = DateTime.add(start, i, :minute)
          Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox.id), set: [inserted_at: inserted_at])
          sandbox
        end

      running = sandbox_fixture(account: account, amp_orb_id: "orb-running")
      [oldest, second_oldest | _] = paused
      filter = "filter_status_op=%3D%3D&filter_status_val=paused"

      {:ok, lv, _html} = live(conn, "/#{account.name}/sandboxes/instances?#{filter}")

      assert has_element?(lv, "#sandbox-#{Enum.at(paused, 2).id}")
      refute has_element?(lv, "#sandbox-#{second_oldest.id}")
      refute has_element?(lv, "#sandbox-#{running.id}")

      lv |> element("[data-part='pagination'] a", "Next") |> render_click()

      assert_patch(lv, "/#{account.name}/sandboxes/instances?#{filter}&page=2")
      assert has_element?(lv, "#sandbox-#{oldest.id}")
      assert has_element?(lv, "#sandbox-#{second_oldest.id}")
      refute has_element?(lv, "#sandbox-#{Enum.at(paused, 2).id}")
      assert has_element?(lv, "[data-part='pagination'] a", "Prev")
      refute has_element?(lv, "[data-part='pagination'] a", "Next")

      render_patch(lv, ~p"/#{account.name}/sandboxes/instances")
      assert has_element?(lv, "#sandbox-#{running.id}")
      assert has_element?(lv, "[data-part='pagination'] a", "Next")
    end

    test "creates a persistent Linux sandbox of the chosen shape and opens it", %{conn: conn, account: account} do
      stub(Tuist.Environment, :sandbox_archive_after_hours, fn -> 24 end)

      expect(Capacity, :place, fn %Sandbox{platform: :linux, memory_mb: 8192} = sandbox ->
        sandbox |> Ecto.Changeset.change(node_name: "node-a", node_uid: "node-uid") |> Repo.update!()
        {:ok, "node-a"}
      end)

      expect(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{}} end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/instances")
      lv |> element("#sandbox-create-modal [data-part=trigger]") |> render_click()
      render_hook(lv, "select_create_shape", %{"value" => ["4-8192"]})
      render_hook(lv, "toggle_create_persistent", %{})
      render_hook(lv, "create_sandbox", %{"name" => "my-box"})

      {path, _flash} = assert_redirect(lv, 5_000)
      sandbox = Repo.get_by!(Sandbox, name: "my-box")
      assert path == "/#{account.name}/sandboxes/#{sandbox.id}"
      assert sandbox.account_id == account.id
      assert sandbox.persistent
    end

    test "boots a Mac with the chosen Xcode, and the default Xcode on its warm template",
         %{conn: conn, account: account} do
      stub(Tuist.Environment, :macos_sandbox_xcode_versions, fn -> ["26.6", "26.1.1"] end)
      test_pid = self()

      expect(Capacity, :place, 2, fn %Sandbox{platform: :darwin} = sandbox ->
        send(test_pid, {:template, sandbox.template})
        sandbox |> Ecto.Changeset.change(node_name: "mac-1", node_uid: "node-uid") |> Repo.update!()
        {:ok, "mac-1"}
      end)

      stub(Nodes, :call, fn "mac-1", "create", _args, _opts -> {:ok, %{}} end)

      for {xcode, template} <- [{"26.1.1", "macos-xcode-26-1-1"}, {"26.6", "macos"}] do
        {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/instances")
        lv |> element("#sandbox-create-modal [data-part=trigger]") |> render_click()
        html = render_hook(lv, "select_create_platform", %{"value" => ["darwin"]})
        assert html =~ "Xcode version"
        refute html =~ "(default)"
        refute html =~ "sandbox-create-persistent"
        render_hook(lv, "select_create_xcode", %{"value" => [xcode]})
        render_hook(lv, "create_sandbox", %{"name" => ""})

        assert_redirect(lv, 5_000)
        assert_received {:template, ^template}
      end
    end

    test "boots another macOS release's image of the Xcode chosen for it", %{conn: conn, account: account} do
      stub(Tuist.Environment, :macos_sandbox_xcode_versions, fn -> ["26.6"] end)

      stub(Tuist.Environment, :macos_sandbox_bundles, fn ->
        [%{name: "bundle-27-macos-27", os_version: "macos-27", xcode_versions: ["27.2"]}]
      end)

      template = "macos-bundle-27-macos-27-xcode-27-2"

      expect(Capacity, :place, fn %Sandbox{platform: :darwin, template: ^template} = sandbox ->
        sandbox |> Ecto.Changeset.change(node_name: "mac-1", node_uid: "node-uid") |> Repo.update!()
        {:ok, "mac-1"}
      end)

      expect(Nodes, :call, fn "mac-1", "create", %{template: ^template, xcode_version: "27.2"}, _opts -> {:ok, %{}} end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/instances")
      lv |> element("#sandbox-create-modal [data-part=trigger]") |> render_click()
      render_hook(lv, "select_create_platform", %{"value" => ["darwin"]})
      html = render_hook(lv, "select_create_os_version", %{"value" => ["macos-27"]})
      assert html =~ ~s(id="sandbox-create-xcode-macos-27")
      refute html =~ ~s(data-value="26.6")
      render_hook(lv, "create_sandbox", %{"name" => ""})

      assert_redirect(lv, 5_000)
    end

    test "finishes a create whose page was left while it waited for a host", %{conn: conn, account: account} do
      test_pid = self()

      expect(Capacity, :place, fn sandbox ->
        send(test_pid, {:placing, self()})
        receive do: (:host_free -> :ok)
        sandbox |> Ecto.Changeset.change(node_name: "node-a", node_uid: "node-uid") |> Repo.update!()
        {:ok, "node-a"}
      end)

      expect(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{}} end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/instances")
      page = Process.monitor(lv.pid)
      lv |> element("#sandbox-create-modal [data-part=trigger]") |> render_click()
      render_hook(lv, "create_sandbox", %{"name" => "left-behind"})
      assert_receive {:placing, creator}, 5_000
      create = Process.monitor(creator)

      {:ok, _overview, _html} = live_redirect(lv, to: ~p"/#{account.name}/sandboxes")
      assert_receive {:DOWN, ^page, :process, _pid, _reason}, 5_000
      send(creator, :host_free)
      assert_receive {:DOWN, ^create, :process, _pid, _reason}, 5_000

      assert %Sandbox{state: :running, node_name: "node-a"} = Repo.get_by!(Sandbox, name: "left-behind")
    end

    test "shows why a create was refused and keeps the form open", %{conn: conn, account: account} do
      sandbox_fixture(account: account, name: "taken", state: :paused)
      reject(&Capacity.place/1)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/instances")
      lv |> element("#sandbox-create-modal [data-part=trigger]") |> render_click()
      render_hook(lv, "create_sandbox", %{"name" => "taken"})
      html = render_async(lv, 5_000)

      assert html =~ "Another sandbox is already named taken."
      assert html =~ "Create sandbox"
      refute html =~ "Creating…"
    end

    test "offers creating only to members who may create sandboxes", %{conn: conn, account: account} do
      {:ok, lv, _html} = live(log_in_with_role(conn, account, :user), ~p"/#{account.name}/sandboxes/instances")
      assert has_element?(lv, "#sandbox-create-modal")

      {:ok, lv, _html} = live(log_in_with_role(conn, account, :viewer), ~p"/#{account.name}/sandboxes/instances")
      refute has_element?(lv, "#sandbox-create-modal")
    end
  end

  describe "network" do
    test "sums the account's traffic by verdict and destination, and lists the sandboxes behind one", %{
      conn: conn,
      account: account
    } do
      first = sandbox_fixture(account: account, name: "builder", state: :running, node_name: "node-a")
      second = sandbox_fixture(account: account, name: "reviewer", state: :running, node_name: "node-a")
      other_account = sandbox_fixture(state: :running, node_name: "node-a")
      now = System.system_time(:millisecond)

      record = fn host, verdict, count ->
        %{
          "kind" => "dns",
          "host" => host,
          "verdict" => verdict,
          "count" => count,
          "first_seen_ms" => now,
          "last_seen_ms" => now
        }
      end

      :ok =
        EgressLog.ingest("node-a", %{
          "sandboxes" => [
            %{
              "sandbox_id" => first.id,
              "records" => [
                record.("tracker.test", "denied", 7),
                record.("github.com", "allowed", 30),
                record.("github.com", "observed", 10),
                # The connection that followed a lookup isn't a second attempt.
                %{
                  "kind" => "connection",
                  "host" => "github.com",
                  "addr" => "140.82.121.4",
                  "port" => 443,
                  "protocol" => "tcp",
                  "verdict" => "allowed",
                  "count" => 40,
                  "first_seen_ms" => now,
                  "last_seen_ms" => now
                }
              ]
            },
            %{"sandbox_id" => second.id, "records" => [record.("tracker.test", "denied", 5)]},
            %{"sandbox_id" => other_account.id, "records" => [record.("elsewhere.test", "denied", 99)]}
          ]
        })

      # Overview charts attempts by outcome; the table is its own tab.
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/network")
      refute has_element?(lv, "#sandbox-network-table")
      assert has_element?(lv, "#sandbox-network-attempts-chart")
      assert has_element?(lv, "#sandbox-network-date-range-picker[data-selected-preset='last-30-days']")
      %{period: period} = TuistWeb.SandboxNetworkLive.date_range(%{"traffic-date-range" => "last-24-hours"})

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/network?tab=destinations")

      rows =
        lv
        |> element("#sandbox-network-table")
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find("tbody tr")
        |> Enum.map(fn row ->
          row |> Floki.find("td") |> Enum.map(&(&1 |> Floki.text(sep: " ") |> String.split() |> Enum.join(" ")))
        end)

      # One row per destination with each outcome's attempts, busiest first;
      # the connection after github.com's lookup isn't a second attempt;
      # other accounts stay out.
      assert [
               ["github.com", "Would block 10 Allowed 30", "1", "40" | _],
               ["tracker.test", "Blocked 12", "2", "12" | _]
             ] = rows

      # The chart counts attempts the same way, in the current hour's bar.
      chart = EgressLog.attempts_over_time(account.id, period)
      assert length(chart.dates) in 24..26
      assert {List.last(chart.denied), List.last(chart.observed), List.last(chart.allowed)} == {12, 10, 30}
      assert Enum.sum(chart.denied ++ chart.observed ++ chart.allowed) == 52

      github = EgressLog.attempts_over_time(account.id, period, destination: "github.com")
      assert {Enum.sum(github.denied), Enum.sum(github.observed), Enum.sum(github.allowed)} == {0, 10, 30}

      {:ok, lv, _html} =
        live(
          conn,
          "/#{account.name}/sandboxes/network?tab=destinations&filter_outcome_op=%3D%3D&filter_outcome_val=allowed"
        )

      assert has_element?(lv, "#sandbox-network-table", "github.com")
      refute has_element?(lv, "#sandbox-network-table", "tracker.test")

      {:ok, lv, _html} =
        live(conn, "/#{account.name}/sandboxes/network?tab=destinations&sort_by=sandboxes&sort_order=desc")

      assert lv |> element("#sandbox-network-table tbody tr:first-child") |> render() =~ "tracker.test"

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/network/github.com")
      assert lv |> element("#sandbox-network-destination-allowed") |> render() =~ ">30<"
      assert lv |> element("#sandbox-network-destination-denied") |> render() =~ ">0<"
      refute has_element?(lv, "#sandbox-network-destination-sandboxes-table")

      lv |> element("#sandbox-network-destination-tab-sandboxes") |> render_click()
      assert has_element?(lv, "#sandbox-network-destination-sandboxes-table", "builder")
      refute has_element?(lv, "#sandbox-network-destination-sandboxes-table", "reviewer")

      lv |> element("#sandbox-network-destination-tab-connections") |> render_click()
      assert has_element?(lv, "#sandbox-network-destination-connections-table", "140.82.121.4:443")

      # tracker.test was only looked up, so it has no Connections tab.
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/network/tracker.test")
      refute has_element?(lv, "#sandbox-network-destination-tab-connections")
    end

    test "admins create, edit and delete egress policies; members only read them", %{
      conn: conn,
      user: user,
      account: account
    } do
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/network")
      lv |> element("#sandbox-egress-policy-new") |> render_click()
      # The modal's form renders through a portal, which selectors don't reach.
      save = &render_submit(lv, "save_policy", %{"policy" => &1})

      assert save.(%{"name" => "Bad Name", "entries" => "github.com"}) =~ "must be lowercase letters"
      save.(%{"name" => "ci", "entries" => "GitHub.com\n*.npmjs.org", "mode" => "observe", "default" => "true"})

      assert {:ok, %{egress: %{"domains" => ["github.com", "*.npmjs.org"], "mode" => "observe"}, default: true} = policy} =
               EgressPolicies.get(account.id, "ci")

      assert has_element?(lv, "#sandbox-egress-policies-table", "Default")
      assert has_element?(lv, "#sandbox-egress-policies-table", "2 destinations")

      render_click(lv, "edit_policy", %{"id" => policy.id})
      save.(%{"name" => "ci", "entries" => "", "default" => "false"})

      assert {:ok, %{egress: %{"domains" => [], "mode" => "enforce"}, default: false}} =
               EgressPolicies.get(account.id, "ci")

      assert has_element?(lv, "#sandbox-egress-policies-table", "No internet")

      member = log_in_with_role(conn, account, :user)
      {:ok, member_lv, _html} = live(member, ~p"/#{account.name}/sandboxes/network")
      assert has_element?(member_lv, "#sandbox-egress-policies-table", "ci")
      refute has_element?(member_lv, "#sandbox-egress-policy-new")

      # Its writes are refused, whatever the page shows.
      Process.flag(:trap_exit, true)
      catch_exit(render_click(member_lv, "request_delete_policy", %{"id" => policy.id}))

      # Too many changes: the form and the delete say so and change nothing.
      stub(InMemory, :hit, fn _key, _window, _limit, _increment -> {:deny, 90_000} end)
      render_click(lv, "edit_policy", %{"id" => policy.id})
      assert save.(%{"name" => "renamed", "entries" => ""}) =~ "too often. Retry in 2 minutes."
      render_click(lv, "request_delete_policy", %{"id" => policy.id})
      render_click(lv, "confirm_delete_policy")
      assert has_element?(lv, "#sandbox-flash-error", "too often. Retry in 2 minutes.")
      assert {:ok, _policy} = EgressPolicies.get(account.id, "ci")
      stub(InMemory, :hit, fn _key, _window, _limit, _increment -> {:allow, 1} end)

      render_click(lv, "request_delete_policy", %{"id" => policy.id})
      render_click(lv, "confirm_delete_policy")
      assert {:error, :egress_policy_not_found} = EgressPolicies.get(account.id, "ci")
      refute has_element?(lv, "#sandbox-egress-policies-table [data-policy-name]")
      refute has_element?(lv, "#sandbox-flash-error")

      by = "user #{user.id}"

      assert [{:policy_created, ^by}, {:policy_updated, ^by}, {:policy_deleted, ^by}] =
               Repo.all(
                 from(c in Tuist.Sandboxes.EgressChange,
                   where: c.policy_id == ^policy.id,
                   order_by: c.id,
                   select: {c.action, c.actor}
                 )
               )
    end
  end

  describe "sandbox" do
    test "a sandbox's Network tab shows the policy it follows, without a way to change it", %{
      conn: conn,
      account: account
    } do
      {:ok, policy} = EgressPolicies.create(account.id, %{name: "ci", egress: %{"domains" => ["github.com"]}})

      sandbox =
        sandbox_fixture(
          account: account,
          state: :archived,
          node_name: nil,
          egress: policy.egress,
          egress_policy_id: policy.id
        )

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/#{sandbox.id}?tab=network")
      assert has_element?(lv, "#sandbox-network-policy-card", "Policy: ci")
      assert has_element?(lv, "#sandbox-network-policy-card", "github.com")
      refute has_element?(lv, "#sandbox-network-policy-card button")
      refute has_element?(lv, "#sandbox-network-policy-card form")
    end

    test "only those who may reach inside a sandbox see its traffic", %{conn: conn, account: account} do
      egress = %{"cidrs" => [], "domains" => ["github.com"], "mode" => "enforce"}
      creator_only = sandbox_fixture(account: account, state: :archived, node_name: nil, egress: egress)
      member = log_in_with_role(conn, account, :user)

      {:ok, lv, _html} = live(member, ~p"/#{account.name}/sandboxes/#{creator_only.id}?tab=network")
      assert has_element?(lv, "#sandbox-egress-log")

      # The setting applies to pages already open.
      account |> Ecto.Changeset.change(sandbox_creator_only_access: true) |> Repo.update!()
      send(lv.pid, :refresh)
      refute has_element?(lv, "#sandbox-egress-log")
      orb = sandbox_fixture(account: account, state: :archived, node_name: nil, egress: egress, amp_orb_id: "orb-1")

      for sandbox <- [creator_only, orb] do
        {:ok, lv, _html} = live(member, ~p"/#{account.name}/sandboxes/#{sandbox.id}?tab=network")
        refute has_element?(lv, "#sandbox-egress-log")
        assert has_element?(lv, "#sandbox-network-traffic-card", "Only people who can run commands in this sandbox")
      end
    end

    test "a sandbox's Network tab marks the destinations no sandbox in the account reached before", %{
      conn: conn,
      account: account
    } do
      now = DateTime.utc_now()
      older = sandbox_fixture(account: account, node_name: "node-a", inserted_at: DateTime.add(now, -20, :day))

      sandbox =
        sandbox_fixture(
          account: account,
          node_name: "node-a",
          inserted_at: DateTime.add(now, -1, :hour),
          egress: %{"cidrs" => [], "domains" => ["github.com"], "mode" => "observe"}
        )

      lookup = fn host, at ->
        ms = DateTime.to_unix(at, :millisecond)

        %{
          "kind" => "dns",
          "host" => host,
          "verdict" => "observed",
          "count" => 1,
          "first_seen_ms" => ms,
          "last_seen_ms" => ms
        }
      end

      :ok =
        EgressLog.ingest("node-a", %{
          "sandboxes" => [
            %{"sandbox_id" => older.id, "records" => [lookup.("github.com", DateTime.add(now, -10, :day))]},
            %{
              "sandbox_id" => sandbox.id,
              "records" => [lookup.("github.com", now), lookup.("telemetry.example", now)]
            }
          ]
        })

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/#{sandbox.id}?tab=network")

      # Only telemetry.example's row carries the New badge.
      new_rows =
        lv
        |> element("#sandbox-egress-log")
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find("tbody tr")
        |> Enum.map(&Floki.text/1)
        |> Enum.filter(&(&1 =~ "New"))

      assert [row] = new_rows
      assert row =~ "telemetry.example"
    end

    test "a sandbox's traffic is a log to page through, search, filter and sort", %{conn: conn, account: account} do
      now = DateTime.utc_now()
      egress = %{"cidrs" => [], "domains" => ["github.com"], "mode" => "enforce"}
      sandbox = sandbox_fixture(account: account, node_name: "node-a", egress: egress)

      record = fn minutes_ago, attrs ->
        ms = now |> DateTime.add(-minutes_ago, :minute) |> DateTime.to_unix(:millisecond)
        Map.merge(%{"kind" => "dns", "count" => 1, "first_seen_ms" => ms, "last_seen_ms" => ms}, attrs)
      end

      # 26 lookups of one name stay 26 rows, a minute apart. Each asked for A
      # and AAAA at once, which is one attempt.
      lookups = for i <- 1..26, do: record.(i, %{"host" => "github.com", "verdict" => "allowed", "count" => 2})
      summed_since = now |> DateTime.add(-30 * 60 - 5, :second) |> DateTime.to_unix(:millisecond)

      others = [
        record.(30, %{"host" => "api.test", "verdict" => "denied", "count" => 2, "first_seen_ms" => summed_since}),
        record.(60, %{"host" => "Tracker.test", "verdict" => "denied", "count" => 1500}),
        record.(2 * 24 * 60, %{
          "kind" => "connection",
          "addr" => "198.51.100.7",
          "port" => 443,
          "protocol" => "tcp",
          "verdict" => "denied",
          "count" => 3
        })
      ]

      :ok =
        EgressLog.ingest("node-a", %{"sandboxes" => [%{"sandbox_id" => sandbox.id, "records" => lookups ++ others}]})

      # Each row without its last column, the time.
      rows = fn lv ->
        lv
        |> element("#sandbox-egress-log")
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find("tbody tr")
        |> Enum.map(fn row ->
          row
          |> Floki.find("td")
          |> Enum.map(&(&1 |> Floki.text(sep: " ") |> String.split() |> Enum.join(" ")))
          |> Enum.drop(-1)
        end)
      end

      open = fn query ->
        {:ok, lv, _html} = live(conn, "/#{account.name}/sandboxes/#{sandbox.id}?tab=network#{query}")
        lv
      end

      lv = open.("")
      assert rows.(lv) == List.duplicate(["github.com", "Lookup", "Allowed"], 25)

      lv |> element("#sandbox-network-traffic-card a", "Next") |> render_click()

      last_page = [
        ["github.com", "Lookup", "Allowed"],
        ["api.test ×2", "Lookup", "Blocked"],
        ["Tracker.test ×1,500", "Lookup", "Blocked"],
        ["198.51.100.7:443 ×3", "TCP", "Blocked"]
      ]

      assert rows.(lv) == last_page
      send(lv.pid, :refresh)
      assert rows.(lv) == last_page

      # Searching goes back to the first page.
      lv |> form("#sandbox-traffic-search-form", %{"search" => "tracker"}) |> render_change()
      assert [["Tracker.test" <> _ | _]] = rows.(lv)

      assert [["198.51.100.7:443" <> _ | _]] = rows.(open.("&filter_type_op=%3D%3D&filter_type_val=tcp"))

      assert [["api.test" <> _ | _], ["Tracker.test" <> _ | _], ["198.51.100.7:443" <> _ | _]] =
               rows.(open.("&filter_outcome_op=%21%3D&filter_outcome_val=allowed"))

      assert ["198.51.100.7:443" <> _ | _] = "&sort_by=destination" |> open.() |> rows.() |> hd()
      assert [_github, _api, ["Tracker.test" <> _ | _]] = rows.(open.("&traffic-date-range=last-24-hours&page=2"))

      # Times are the viewer's, with UTC on hover.
      conn = put_req_cookie(conn, "user_timezone", "Asia/Tokyo")
      {:ok, lv, _html} = live(conn, "/#{account.name}/sandboxes/#{sandbox.id}?tab=network&search=tracker")
      at = DateTime.add(now, -60, :minute)
      table = lv |> element("#sandbox-egress-log") |> render()
      assert table =~ at |> DateTime.add(9, :hour) |> Calendar.strftime("%a %-d %b %H:%M:%S")
      assert table =~ Calendar.strftime(at, "%Y-%m-%d %H:%M:%S UTC")
    end

    test "a macOS sandbox's Screen tab streams its screen as it opens", %{conn: conn, account: account} do
      stub(Tuist.Environment, :sandbox_ports_domain, fn -> "ports.example.net" end)
      # simstream already serves, so opening the view runs one status check.
      stub(Tuist.Sandboxes, :exec, fn _sandbox, _cmd, _opts -> {:ok, %{exit_code: 0, stdout: "running\n", stderr: ""}} end)

      mac = sandbox_fixture(account: account, platform: :darwin, template: "macos")
      linux = sandbox_fixture(account: account)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/#{mac.id}")
      assert has_element?(lv, "[data-part='tabs']")
      refute has_element?(lv, "#sandbox-screen-card")

      lv |> element("[data-part='tabs'] a", "Screen") |> render_click()
      assert_patch(lv, "/#{account.name}/sandboxes/#{mac.id}?tab=screen")
      assert has_element?(lv, "#sandbox-screen[phx-hook='DesktopScreen']")
      render_async(lv, 5_000)

      assert_push_event(lv, "desktop-view", %{url: url, token: token})
      %URI{scheme: "wss", host: host, query: query} = URI.parse(url)
      [exposure_id | _domain] = String.split(host, ".")

      assert {:ok, %{port: 3290}} =
               Tuist.Sandboxes.Ports.validate(exposure_id, URI.decode_query(query)["tuist_port_grant"])

      assert byte_size(token) > 20
      refute has_element?(lv, "#sandbox-screen-start")
      assert has_element?(lv, "#sandbox-screen-fullscreen")

      render_patch(lv, ~p"/#{account.name}/sandboxes/#{mac.id}?tab=overview")
      refute has_element?(lv, "#sandbox-screen-card")

      # The view's dashboard_url opens straight onto the streaming tab.
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/#{mac.id}?tab=screen")
      render_async(lv, 5_000)
      assert_push_event(lv, "desktop-view", %{url: _})

      # Network belongs to Linux sandboxes and Screen to macOS ones; the other's link opens Overview.
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/#{mac.id}?tab=network")
      refute has_element?(lv, "[data-part='tabs'] a", "Network")
      refute has_element?(lv, "#sandbox-network-policy-card")

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/#{linux.id}?tab=screen")
      refute has_element?(lv, "[data-part='tabs'] a", "Screen")
      refute has_element?(lv, "#sandbox-screen-card")
      refute has_element?(lv, "#sandbox-network-policy-card")

      lv |> element("[data-part='tabs'] a", "Network") |> render_click()
      assert_patch(lv, "/#{account.name}/sandboxes/#{linux.id}?tab=network")
      assert has_element?(lv, "#sandbox-network-policy-card")
      send(lv.pid, :refresh)
      assert has_element?(lv, "#sandbox-network-policy-card")
    end

    test "shows the sandbox's details", %{conn: conn, account: account} do
      sandbox = sandbox_fixture(account: account, amp_orb_id: "orb-details", state: :error, error_message: "jail died")

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/#{sandbox.id}")

      assert has_element?(lv, "h1", "orb-details")
      assert has_element?(lv, "#sandbox-error", "jail died")
      refute has_element?(lv, "#sandbox-amp-managed")
      assert has_element?(lv, ~s([data-part="back-button"][href="/#{account.name}/sandboxes/instances"]), "Instances")
      assert has_element?(lv, ~s(#sidebar-sandboxes a[href="/#{account.name}/sandboxes/instances"] [data-selected]))
    end

    test "shows a named sandbox by its name, with its labels", %{conn: conn, account: account} do
      sandbox = sandbox_fixture(account: account, name: "thread-42", labels: %{"team" => "ios", "app" => "main"})

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/#{sandbox.id}")
      assert has_element?(lv, "h1", "thread-42")
      assert has_element?(lv, ~s([data-part="metadata"]), "app=main, team=ios")

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/instances?search=thread-4")
      assert has_element?(lv, "#sandbox-#{sandbox.id}", "thread-42")
    end

    test "does not show another account's sandbox", %{conn: conn, account: account} do
      sandbox = sandbox_fixture(amp_orb_id: "orb-of-another-account")

      assert_raise NotFoundError, fn -> live(conn, ~p"/#{account.name}/sandboxes/#{sandbox.id}") end
    end

    test "pauses an idle sandbox", %{conn: conn, account: account} do
      sandbox = sandbox_fixture(account: account, node_name: "node-a")
      expect(Nodes, :call, fn "node-a", "pause", %{sandbox_id: id}, _opts when id == sandbox.id -> {:ok, %{}} end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/#{sandbox.id}")
      lv |> element("#sandbox-pause") |> render_click()
      render_async(lv, 5_000)

      assert Repo.get!(Sandbox, sandbox.id).state == :paused
      assert has_element?(lv, "h1 + .noora-badge", "Paused")
    end

    test "does not offer to pause a sandbox an agent is working in", %{conn: conn, account: account} do
      sandbox = sandbox_fixture(account: account, residency_work_id: "amp:orb")

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/#{sandbox.id}")

      refute has_element?(lv, "#sandbox-pause")
      assert has_element?(lv, "#sandbox-delete")
    end

    test "deletes a sandbox", %{conn: conn, account: account} do
      sandbox = sandbox_fixture(account: account, amp_orb_id: "orb-delete", node_name: "node-a")
      expect(Nodes, :call, fn "node-a", "delete", %{sandbox_id: id}, _opts when id == sandbox.id -> {:ok, %{}} end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/#{sandbox.id}")
      lv |> element("#sandbox-delete") |> render_click()
      render_click(lv, "delete", %{})

      assert_redirect(lv, ~p"/#{account.name}/sandboxes/instances", 5_000)
      refute Repo.get(Sandbox, sandbox.id)
    end

    test "queues a paused sandbox with a full in-rack budget and shows its archive progress", %{
      conn: conn,
      account: account
    } do
      sandbox_fixture(
        account: AccountsFixtures.account_fixture(),
        state: :archived,
        node_name: nil,
        archive_store: "gra-v1",
        archive_bytes: 500 * 1024 * 1024 * 1024,
        archived_at: DateTime.utc_now()
      )

      sandbox = sandbox_fixture(account: account, state: :paused, node_name: "node-a", paused_at: DateTime.utc_now())

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/#{sandbox.id}")
      lv |> element("#sandbox-archive", "Archive") |> render_click()
      render_async(lv, 5_000)

      assert [%{args: %{"sandbox_id" => id}}] = all_enqueued(worker: Tuist.Sandboxes.Workers.ArchiveSandboxesWorker)
      assert id == sandbox.id
      assert has_element?(lv, "#sandbox-flash-info", "Archiving started")

      # While the node uploads, the button says so and cannot be pressed again.
      sandbox |> Ecto.Changeset.change(archive_upload_id: "upload-1") |> Repo.update!()
      send(lv.pid, :refresh)
      assert has_element?(lv, "#sandbox-archive[disabled]", "Archiving…")

      Repo.update!(Ecto.Changeset.change(Repo.reload!(sandbox), state: :archived, node_name: nil, archive_upload_id: nil))
      send(lv.pid, :refresh)
      refute has_element?(lv, "#sandbox-archive")
      assert has_element?(lv, "#sandbox-resume")
    end

    test "Amp Orbs are archived from the dashboard but restored by Amp", %{conn: conn, account: account} do
      paused =
        sandbox_fixture(
          account: account,
          amp_orb_id: "orb-paused",
          state: :paused,
          node_name: "node-a",
          paused_at: DateTime.utc_now()
        )

      archived = sandbox_fixture(account: account, amp_orb_id: "orb-archived", state: :archived, node_name: nil)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/#{paused.id}")
      assert has_element?(lv, "#sandbox-archive")

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/#{archived.id}")
      refute has_element?(lv, "#sandbox-resume")
      refute has_element?(lv, "#sandbox-archive")
    end

    test "members who aren't admins manage sandboxes", %{conn: conn, account: account} do
      sandbox = sandbox_fixture(account: account, node_name: "node-a")
      expect(Nodes, :call, fn "node-a", "pause", _args, _opts -> {:ok, %{}} end)
      conn = log_in_with_role(conn, account, :user)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/#{sandbox.id}")
      assert has_element?(lv, "#sandbox-delete")
      lv |> element("#sandbox-pause") |> render_click()
      render_async(lv, 5_000)

      assert Repo.get!(Sandbox, sandbox.id).state == :paused
    end

    test "read-only members cannot manage sandboxes", %{conn: conn, account: account} do
      sandbox = sandbox_fixture(account: account)
      reject(&Nodes.call/4)
      conn = log_in_with_role(conn, account, :viewer)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/sandboxes/#{sandbox.id}")

      refute has_element?(lv, "#sandbox-pause")
      refute has_element?(lv, "#sandbox-delete")
      render_click(lv, "pause", %{})
      render_click(lv, "archive", %{})
      render_click(lv, "delete", %{})
      assert Repo.get!(Sandbox, sandbox.id).state == :running
    end
  end
end
