defmodule TuistWeb.PreviewLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use TuistTestSupport.Cases.LiveCase
  use TuistTestSupport.Cases.StubCase, dashboard_project: true

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Tuist.AppBuilds
  alias Tuist.Repo
  alias Tuist.Sandboxes.Simulator
  alias Tuist.Sandboxes.Simulators
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.AppBuildsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistWeb.Errors.NotFoundError

  setup %{project: project} do
    preview = AppBuildsFixtures.preview_fixture(project: project)
    app_build = AppBuildsFixtures.app_build_fixture(preview: preview)
    AppBuilds.update_preview_with_app_build(preview.id, app_build)

    %{preview: preview}
  end

  for os <- ["iOS", "Android"] do
    @mobile_os os
    test "offers an explicit native handoff on #{@mobile_os}", %{conn: conn, project: project, preview: preview} do
      stub(UAParser, :parse, fn _ -> %UAParser.UA{os: %UAParser.OperatingSystem{family: @mobile_os}} end)
      path = ~p"/#{project.account.name}/#{project.name}/previews/#{preview.id}"
      {:ok, view, _html} = live(conn, path)

      assert has_element?(view, "#preview-open-in-app", "Open in app")
      href = view |> element("#preview-open-in-app") |> render() |> Floki.parse_fragment!() |> Floki.attribute("href")
      assert href == ["tuist://app#{path}?#{URI.encode_query(%{"server" => TuistWeb.Endpoint.url()})}"]
      assert has_element?(view, "a[href='#{path}/download']", "Download")
    end
  end

  test "renders release notes as escaped plain text", %{conn: conn, organization: organization, project: project} do
    notes = "Fix sign-in\n<script>alert('test')</script>"
    preview = AppBuildsFixtures.preview_fixture(project: project, release_notes: notes)
    app_build = AppBuildsFixtures.app_build_fixture(preview: preview)
    AppBuilds.update_preview_with_app_build(preview.id, app_build)

    {:ok, lv, html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/previews/#{preview.id}")

    assert has_element?(lv, "[data-part='release-notes-card']", "Fix sign-in")
    assert html =~ "&lt;script&gt;"
    refute html =~ "<script>alert"
  end

  test "omits release notes when none were uploaded", %{
    conn: conn,
    organization: organization,
    project: project,
    preview: preview
  } do
    {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/previews/#{preview.id}")
    refute has_element?(lv, "[data-part='release-notes-card']")
  end

  test "lets the preview page be embedded in an iframe on another site", %{
    conn: conn,
    organization: organization,
    project: project,
    preview: preview
  } do
    # When
    conn = get(conn, ~p"/#{organization.account.name}/#{project.name}/previews/#{preview.id}")

    # Then
    assert [csp] = get_resp_header(conn, "content-security-policy")
    assert csp =~ "frame-ancestors *;"
  end

  test "keeps the previews list out of iframes on other sites", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    # When
    conn = get(conn, ~p"/#{organization.account.name}/#{project.name}/previews")

    # Then
    assert [csp] = get_resp_header(conn, "content-security-policy")
    assert csp =~ "frame-ancestors 'self';"
  end

  test "renders none as a commit when git_commit_sha",
       %{
         conn: conn,
         organization: organization,
         project: project
       } do
    # Given
    preview = AppBuildsFixtures.preview_fixture(git_commit_sha: nil, project: project)

    app_build =
      AppBuildsFixtures.app_build_fixture(preview: preview, supported_platforms: [:ios, :macos])

    AppBuilds.update_preview_with_app_build(preview.id, app_build)

    # When
    {:ok, lv, _html} =
      live(conn, ~p"/#{organization.account.name}/#{project.name}/previews/#{preview.id}")

    # Then
    assert has_element?(lv, "div[data-part='metadata'] span[data-part='label']", "None")
  end

  for {platform, type} <- [{:macos, :executable}, {:linux, :executable}, {:macos, :app_bundle}] do
    @platform platform
    @build_type type
    test "shows CLI instructions for a desktop #{type} preview on #{platform}", %{conn: conn, project: project} do
      preview =
        AppBuildsFixtures.preview_fixture(project: project, display_name: "tuist", version: nil, bundle_identifier: nil)

      build = AppBuildsFixtures.app_build_fixture(preview: preview, type: @build_type, supported_platforms: [@platform])
      AppBuilds.update_preview_with_app_build(preview.id, build)

      {:ok, view, _html} = live(conn, ~p"/#{project.account.name}/#{project.name}/previews/#{preview.id}")

      assert has_element?(view, "[data-part='install-app-card']", "Run preview")
      assert has_element?(view, "[data-part='install-app-card'] .tuist-terminal", "tuist run")
      assert has_element?(view, "#desktop-preview-trust-alert", "not sandboxed")
      refute has_element?(view, "#preview-run-button")
      refute has_element?(view, "#preview-open-in-app")
      refute has_element?(view, "#download-tuist-app-alert")
      refute has_element?(view, "[data-part='device-not-available']")
      refute has_element?(view, "[data-part='version']")

      if @build_type == :executable do
        assert has_element?(view, "[data-part='preview-type']", "CLI")
        assert has_element?(view, "img[src='/app/images/cli-icon.svg'][alt='Command-line preview']")
        refute has_element?(view, "#preview-header-icon")
      else
        refute has_element?(view, "[data-part='preview-type']", "CLI")
        assert has_element?(view, "#preview-header-icon[phx-hook='ImageFallback']")
      end
    end
  end

  test "it shows supported platforms", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    # Given
    preview = AppBuildsFixtures.preview_fixture(project: project)

    app_build =
      AppBuildsFixtures.app_build_fixture(preview: preview, supported_platforms: [:ios, :macos])

    AppBuilds.update_preview_with_app_build(preview.id, app_build)

    # When
    {:ok, lv, _html} =
      live(conn, ~p"/#{organization.account.name}/#{project.name}/previews/#{preview.id}")

    # Then
    assert has_element?(lv, ".noora-tag span", "iOS")
    assert has_element?(lv, ".noora-tag span", "macOS")
  end

  test "it does not show run button when family is iOS and preview_type is :app_bundle",
       %{
         conn: conn,
         organization: organization,
         project: project
       } do
    # Given
    preview = AppBuildsFixtures.preview_fixture(project: project)
    app_build = AppBuildsFixtures.app_build_fixture(preview: preview, type: :app_bundle)
    AppBuilds.update_preview_with_app_build(preview.id, app_build)

    stub(UAParser, :parse, fn _ -> %UAParser.UA{os: %UAParser.OperatingSystem{family: "iOS"}} end)

    # When
    {:ok, lv, _html} =
      live(conn, ~p"/#{organization.account.name}/#{project.name}/previews/#{preview.id}")

    # Then
    refute has_element?(lv, "#preview-run-button span", "Run")
  end

  test "it shows run button when family is iOS", %{
    conn: conn,
    organization: organization,
    project: project,
    preview: preview
  } do
    # Given
    stub(UAParser, :parse, fn _ ->
      %UAParser.UA{os: %UAParser.OperatingSystem{family: "macOS"}}
    end)

    # When
    {:ok, lv, _html} =
      live(conn, ~p"/#{organization.account.name}/#{project.name}/previews/#{preview.id}")

    # Then
    assert has_element?(lv, "#preview-run-button span", "Run")
  end

  test "it shows run button for android preview on macOS", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    # Given
    preview = AppBuildsFixtures.preview_fixture(project: project, supported_platforms: [:android])

    app_build =
      AppBuildsFixtures.app_build_fixture(
        preview: preview,
        type: :apk,
        supported_platforms: [:android]
      )

    AppBuilds.update_preview_with_app_build(preview.id, app_build)

    stub(UAParser, :parse, fn _ ->
      %UAParser.UA{os: %UAParser.OperatingSystem{family: "macOS"}}
    end)

    # When
    {:ok, lv, _html} =
      live(conn, ~p"/#{organization.account.name}/#{project.name}/previews/#{preview.id}")

    # Then
    html = render(lv)
    assert has_element?(lv, "#preview-run-dropdown-button", "Run")

    assert ["tuist:open-preview?" <> _] =
             html |> Floki.parse_document!() |> Floki.find("#preview-run-button") |> Floki.attribute("href")
  end

  test "it requires authenticated user when the preview is :app_bundle", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    # Given
    conn = conn |> delete(~p"/users/log_out") |> recycle()
    preview = AppBuildsFixtures.preview_fixture(git_commit_sha: nil, project: project)
    app_build = AppBuildsFixtures.app_build_fixture(preview: preview, type: :app_bundle)
    AppBuilds.update_preview_with_app_build(preview.id, app_build)

    # When
    path = ~p"/#{organization.account.name}/#{project.name}/previews/#{preview.id}"
    got = live(conn, path)

    # Then
    assert got == {:error, {:redirect, %{to: ~p"/users/log_in?#{%{return_to: path}}", flash: %{}}}}
  end

  test "it does not require authenticated user when the preview is :public", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    # Given
    conn = conn |> delete(~p"/users/log_out") |> recycle()
    preview = AppBuildsFixtures.preview_fixture(project: project, visibility: :public)
    app_build = AppBuildsFixtures.app_build_fixture(preview: preview, type: :ipa)
    AppBuilds.update_preview_with_app_build(preview.id, app_build)

    # When
    {:ok, lv, _html} =
      live(conn, ~p"/#{organization.account.name}/#{project.name}/previews/#{preview.id}")

    # Then
    assert has_element?(lv, "#preview-run-button span", "Run")
  end

  test "it requires authenticated user when navigating from a public preview to another project's private preview", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    # Given
    conn = conn |> delete(~p"/users/log_out") |> recycle()
    public_preview = AppBuildsFixtures.preview_fixture(project: project, visibility: :public)

    AppBuilds.update_preview_with_app_build(
      public_preview.id,
      AppBuildsFixtures.app_build_fixture(preview: public_preview)
    )

    private_project = [visibility: :private] |> ProjectsFixtures.project_fixture() |> Repo.preload(:account)
    private_preview = AppBuildsFixtures.preview_fixture(project: private_project, display_name: "SecretApp")

    AppBuilds.update_preview_with_app_build(
      private_preview.id,
      AppBuildsFixtures.app_build_fixture(preview: private_preview, type: :ipa)
    )

    {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/previews/#{public_preview.id}")

    # When
    path = ~p"/#{private_project.account.name}/#{private_project.name}/previews/#{private_preview.id}"
    got = live_redirect(lv, to: path)

    # Then
    login_path = ~p"/users/log_in?#{%{return_to: path}}"
    assert {:error, {:redirect, %{to: ^login_path}}} = got
  end

  test "it requires authenticated user when navigating to a public preview under another project's URL", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    # Given
    conn = conn |> delete(~p"/users/log_out") |> recycle()
    public_preview = AppBuildsFixtures.preview_fixture(project: project, visibility: :public)
    private_project = [visibility: :private] |> ProjectsFixtures.project_fixture() |> Repo.preload(:account)
    {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/previews/#{public_preview.id}")

    # When
    path = ~p"/#{private_project.account.name}/#{private_project.name}/previews/#{public_preview.id}"
    got = live_redirect(lv, to: path)

    # Then
    login_path = ~p"/users/log_in?#{%{return_to: path}}"
    assert {:error, {:redirect, %{to: ^login_path}}} = got
  end

  test "it does not require authenticated user when navigating from a public preview to another project's public preview",
       %{conn: conn, organization: organization, project: project} do
    # Given
    conn = conn |> delete(~p"/users/log_out") |> recycle()
    public_preview = AppBuildsFixtures.preview_fixture(project: project, visibility: :public)
    other_project = [visibility: :private] |> ProjectsFixtures.project_fixture() |> Repo.preload(:account)

    other_preview =
      AppBuildsFixtures.preview_fixture(project: other_project, visibility: :public, display_name: "OtherApp")

    {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/previews/#{public_preview.id}")

    # When
    got = live_redirect(lv, to: ~p"/#{other_project.account.name}/#{other_project.name}/previews/#{other_preview.id}")

    # Then
    assert {:ok, _lv, html} = got
    assert html =~ "OtherApp"
  end

  test "it hides delete button for public preview when logged out", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    # Given
    conn = conn |> delete(~p"/users/log_out") |> recycle()
    preview = AppBuildsFixtures.preview_fixture(project: project, visibility: :public)
    app_build = AppBuildsFixtures.app_build_fixture(preview: preview, type: :ipa)
    AppBuilds.update_preview_with_app_build(preview.id, app_build)

    # When
    {:ok, lv, _html} =
      live(conn, ~p"/#{organization.account.name}/#{project.name}/previews/#{preview.id}")

    # Then
    refute has_element?(lv, "button[data-part='delete-button']")
  end

  test "it allows members to delete previews", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    # Given
    preview = AppBuildsFixtures.preview_fixture(project: project)
    app_build = AppBuildsFixtures.app_build_fixture(preview: preview)
    AppBuilds.update_preview_with_app_build(preview.id, app_build)

    {:ok, lv, _html} =
      live(conn, ~p"/#{organization.account.name}/#{project.name}/previews/#{preview.id}")

    # When
    lv |> element("button[data-part='delete-button']") |> render_click()

    # Then
    assert_redirect(lv, ~p"/#{organization.account.name}/#{project.name}/previews")
    assert {:error, :not_found} = AppBuilds.preview_by_id(preview.id)
  end

  test "raises not found error when the preview does not exist", %{conn: conn} do
    # When / Then
    assert_raise NotFoundError, fn ->
      get(conn, ~p"/tuist/ios_app_with_frameworks/previews/01911326-4444-771b-8dfa-7d1fc5082eb9")
    end
  end

  test "raises not found error when the preview is not accessible by the current user", %{
    conn: conn
  } do
    # Given
    preview =
      AppBuildsFixtures.app_build_fixture()

    # When / Then
    assert_raise NotFoundError, fn ->
      get(conn, ~p"/tuist/ios_app_with_frameworks/previews/#{preview.id}")
    end
  end

  test "shows track when set", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    # Given
    preview = AppBuildsFixtures.preview_fixture(project: project, track: "beta")
    app_build = AppBuildsFixtures.app_build_fixture(preview: preview)
    AppBuilds.update_preview_with_app_build(preview.id, app_build)

    # When
    {:ok, lv, _html} =
      live(conn, ~p"/#{organization.account.name}/#{project.name}/previews/#{preview.id}")

    # Then
    assert has_element?(lv, "div[data-part='title']", "Track")
    assert has_element?(lv, "div[data-part='metadata'] span[data-part='label']", "beta")
  end

  test "does not show track row when track is empty", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    # Given
    preview = AppBuildsFixtures.preview_fixture(project: project, track: "")
    app_build = AppBuildsFixtures.app_build_fixture(preview: preview)
    AppBuilds.update_preview_with_app_build(preview.id, app_build)

    # When
    {:ok, lv, _html} =
      live(conn, ~p"/#{organization.account.name}/#{project.name}/previews/#{preview.id}")

    # Then
    refute has_element?(lv, "div[data-part='title']", "Track")
  end

  describe "Run in simulator" do
    setup %{project: project} do
      preview = AppBuildsFixtures.preview_fixture(project: project, supported_platforms: [:ios_simulator])
      AppBuildsFixtures.app_build_fixture(preview: preview, type: :app_bundle, supported_platforms: [:ios_simulator])
      %{runnable: preview}
    end

    test "boots a new simulator that fits the build and takes the person to it to launch the preview", %{
      conn: conn,
      user: user,
      project: project,
      runnable: preview
    } do
      account_id = project.account.id
      user_id = user.id
      # A teammate's simulator is not taken over.
      insert_simulator(account_id, AccountsFixtures.user_fixture().id, :ios, :ready)

      expect(Simulators, :create, fn %{id: ^account_id}, "iPhone 18 Pro", opts ->
        assert opts[:platform] == :ios
        assert opts[:wait_ms] == 0
        assert opts[:created_by_user_id] == user_id
        {:ok, insert_simulator(account_id, user_id, :ios, :creating)}
      end)

      {:ok, view, html} = live(conn, ~p"/#{project.account.name}/#{project.name}/previews/#{preview.id}")
      # The menu renders through a portal, out of `element/2`'s reach.
      assert [_] = html |> Floki.parse_document!() |> Floki.find("#preview-run-in-browser")

      assert ["tuist:open-preview?" <> _] =
               html |> Floki.parse_document!() |> Floki.find("#preview-run-button") |> Floki.attribute("href")

      view |> element("#preview-run-dropdown-button") |> render_click()

      {path, _flash} = assert_redirect(view)
      [simulator] = Repo.all(from(s in Simulator, where: s.created_by_user_id == ^user_id))
      assert path == "/#{project.account.name}/simulators/#{simulator.id}?preview=#{preview.id}"
    end

    test "reuses the person's own simulator of the build's platform", %{
      conn: conn,
      user: user,
      project: project,
      runnable: preview
    } do
      own = insert_simulator(project.account.id, user.id, :ios, :ready)
      insert_simulator(project.account.id, user.id, :android, :ready)
      reject(&Simulators.create/3)

      {:ok, view, _} = live(conn, ~p"/#{project.account.name}/#{project.name}/previews/#{preview.id}")
      view |> element("#preview-run-dropdown-button") |> render_click()

      assert_redirect(view, "/#{project.account.name}/simulators/#{own.id}?preview=#{preview.id}")
    end

    test "shows why the simulator could not start", %{conn: conn, project: project, runnable: preview} do
      expect(Simulators, :create, fn _account, _device, _opts -> {:error, :allowance_exhausted} end)

      {:ok, view, _} = live(conn, ~p"/#{project.account.name}/#{project.name}/previews/#{preview.id}")
      view |> element("#preview-run-dropdown-button") |> render_click()
      render_async(view)

      assert has_element?(view, "#preview-run-in-simulator-error")
      refute has_element?(view, "#preview-run-starting")
      assert has_element?(view, "#preview-run-dropdown")
    end

    test "is not offered for a preview without a simulator build", %{
      conn: conn,
      project: project,
      preview: preview
    } do
      {:ok, view, _} = live(conn, ~p"/#{project.account.name}/#{project.name}/previews/#{preview.id}")

      assert has_element?(view, "#preview-run-button")
      refute has_element?(view, "#preview-run-dropdown")
    end

    test "is not offered without the account's cloud simulators flag", %{conn: conn, project: project, runnable: preview} do
      stub(Tuist.FeatureFlags, :cloud_simulators_enabled?, fn _account -> false end)

      {:ok, view, _} = live(conn, ~p"/#{project.account.name}/#{project.name}/previews/#{preview.id}")

      refute has_element?(view, "#preview-run-dropdown")
    end
  end

  defp insert_simulator(account_id, user_id, platform, state) do
    Repo.insert!(%Simulator{
      account_id: account_id,
      created_by_user_id: user_id,
      platform: platform,
      device_type: Simulators.default_device(platform),
      state: state,
      last_active_at: DateTime.utc_now(:second)
    })
  end
end
