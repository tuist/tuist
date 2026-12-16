defmodule TuistWeb.DocsLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use TuistTestSupport.Cases.LiveCase, async: true
  use Mimic

  import Phoenix.LiveViewTest
  import TuistTestSupport.Fixtures.AccountsFixtures

  alias Tuist.Accounts
  alias Tuist.Docs.CLI
  alias Tuist.KeyValueStore
  alias TuistWeb.Helpers.OpenGraph

  setup do
    stub(Req, :get, fn _url, _opts ->
      {:ok, %{status: 200, body: %{"data" => []}}}
    end)

    stub(Accounts, :tuist_operator?, fn _ -> false end)

    # The overview's video list lives under one node-wide cache key, so tests
    # bypass it rather than see each other's results.
    stub(KeyValueStore, :get, fn
      [:docs, :latest_videos] -> nil
      key -> Mimic.call_original(KeyValueStore, :get, [key])
    end)

    stub(KeyValueStore, :get_or_update, fn
      [:docs, :latest_videos], _opts, fetch -> fetch.()
      key, opts, fetch -> Mimic.call_original(KeyValueStore, :get_or_update, [key, opts, fetch])
    end)

    :ok
  end

  test "release pages load their own components and remain usable when GitHub is unavailable", %{conn: conn} do
    stub(Tuist.Docs.ReleaseStatus, :get, fn component ->
      %{
        state: :unavailable,
        checked_at: nil,
        stable: nil,
        rc: nil,
        canary: nil,
        promotion: nil,
        schedule: [],
        workflow_url: "https://github.com/tuist/tuist/actions/workflows/#{component}-promote.yml"
      }
    end)

    {:ok, view, _html} = live(conn, "/en/docs/cli/release/channels")
    render_async(view, 5000)
    assert has_element?(view, ~s(#docs-release-status [data-component="cli"]), "Unavailable")

    assert has_element?(
             view,
             ~s(#docs-release-status a[href="/en/docs/cli/release/calendar"]),
             "View release calendar"
           )

    assert has_element?(view, "#the-channels")

    render_patch(view, "/en/docs/cli/release/calendar")
    render_async(view, 5000)
    assert has_element?(view, "h1", "Release calendar")
    assert has_element?(view, ~s(#docs-release-status [data-component="cli"]), "Unavailable")
    assert has_element?(view, ~s(main a[href="/en/docs/cli/release/channels"]), "Release channels")
    assert has_element?(view, ~s(#docs-release-status a), "View release workflow")
    refute has_element?(view, "#the-channels")

    render_patch(view, "/en/docs/guides/server/self-host/release/channels")
    render_async(view, 5000)
    refute has_element?(view, ~s(#docs-release-status [data-component="cli"]))

    for component <- [:server, :kura] do
      assert has_element?(view, ~s(#docs-release-status [data-component="#{component}"]), "Unavailable")
    end

    send(view.pid, :refresh_release_status)
    render_async(view, 5000)

    assert has_element?(
             view,
             ~s(#docs-release-status a[href="/en/docs/guides/server/self-host/release/calendar"]),
             "View release calendar"
           )

    assert has_element?(view, "#the-channels")

    render_patch(view, "/en/docs/guides/server/self-host/release/calendar")
    render_async(view, 5000)
    assert has_element?(view, "h1", "Release calendar")
    assert has_element?(view, ~s(main a[href="/en/docs/guides/server/self-host/release/channels"]), "Release channels")

    for component <- [:server, :kura] do
      assert has_element?(view, ~s(#docs-release-status [data-component="#{component}"]), "Unavailable")
    end
  end

  describe "preview build-system guides" do
    test "overview separates artifact types, publication workflows, and running previews", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/en/docs/guides/features/previews")

      for {system, name} <- [{"xcode", "Xcode"}, {"gradle", "Gradle"}, {"bazel", "Bazel"}, {"struo", "Struo"}] do
        assert has_element?(
                 view,
                 ~s(a[data-part="feature-card"][href="/en/docs/guides/features/previews/#{system}"]),
                 name
               )
      end

      for anchor <- ["what-you-can-preview", "publish-a-preview", "run-a-preview"] do
        assert has_element?(view, "main ##{anchor}")
      end

      assert has_element?(view, ~s(main a[href="/en/docs/guides/features/previews/types"]), "Supported types")

      for {client, label} <- [{"cli", "CLI"}, {"macos", "macOS app"}, {"ios", "iPhone app"}] do
        assert has_element?(
                 view,
                 ~s(main a[data-part="feature-card"][href="/en/docs/guides/features/previews/run/#{client}"]),
                 label
               )
      end
    end

    test "keeps the Struo guide accessible through Bazel", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/en/docs/guides/features/previews/bazel")

      assert has_element?(view, "#publish-from-once")
      assert has_element?(view, ~s(main a[href="/en/docs/guides/features/previews/struo"]))
    end

    test "publication guides link to common recipient guidance instead of repeating it", %{conn: conn} do
      {:ok, overview, _html} = live(conn, "/en/docs/guides/features/previews")

      for anchor <- ["run-a-preview", "visibility", "tracks", "readme-badge"] do
        assert has_element?(overview, "main ##{anchor}")
      end

      for system <- ["xcode", "gradle", "bazel", "struo"] do
        {:ok, view, _html} = live(conn, "/en/docs/guides/features/previews/" <> system)

        for anchor <- ["run-a-preview", "visibility", "tracks", "readme-badge"] do
          refute has_element?(view, "main ##{anchor}")
        end

        assert has_element?(view, ~s(main a[href="/en/docs/guides/features/previews#run-a-preview"]))
      end
    end

    test "GitHub integration links to the relocated preview comment instructions", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/en/docs/guides/integrations/gitforge/github")

      assert has_element?(
               view,
               ~s(main a[href="/en/docs/guides/features/previews/xcode#pullmerge-request-comments"])
             )

      {:ok, view, _html} = live(conn, "/en/docs/guides/features/previews/xcode")
      assert has_element?(view, "main #pullmerge-request-comments")
    end

    test "serves build, type, and recipient guides", %{conn: conn} do
      for {system, title, command} <- [
            {"xcode", "Xcode previews", "tuist share App"},
            {"gradle", "Gradle previews", "./gradlew :app:tuistShareDebug"},
            {"bazel", "Bazel previews", "--publish --project acme/app"},
            {"struo", "Struo previews", "--allow-on-build"},
            {"types", "Supported preview types", "--executable bin/my-tool"},
            {"run/cli", "Run previews with the CLI", "tuist run {url} -- --help"},
            {"run/macos", "Run previews with the macOS app", "brew install --cask tuist/tuist/tuist"},
            {"run/ios", "Run previews with the iPhone app", "monitorPreviewUpdates"}
          ] do
        {:ok, view, html} = live(conn, "/en/docs/guides/features/previews/" <> system)
        assert has_element?(view, "h1", title)
        assert html |> Floki.parse_document!() |> Floki.find("main") |> Floki.text() =~ command
      end
    end
  end

  describe "Rust documentation" do
    test "feature overviews link to Rust guides", %{conn: conn} do
      for path <- [
            "/guides/features/build-insights",
            "/guides/features/test-insights",
            "/guides/features/test-insights/flaky-tests",
            "/guides/features/test-sharding"
          ] do
        {:ok, view, _html} = live(conn, "/en/docs" <> path)
        assert has_element?(view, ~s(a[data-part="feature-card"][href="/en/docs#{path}/rust"]), "Rust")
      end
    end

    test "Rust feature pages render with a Rust sidebar logo", %{conn: conn} do
      for {path, heading} <- [
            {"build-insights/rust", "Rust build insights"},
            {"test-insights/rust", "Rust test insights"},
            {"test-insights/flaky-tests/rust", "Rust flaky tests"},
            {"test-sharding/rust", "Rust test sharding"}
          ] do
        {:ok, view, _html} = live(conn, "/en/docs/guides/features/" <> path)
        assert has_element?(view, "h1", heading)

        assert has_element?(
                 view,
                 ~s(a[href="/en/docs/guides/get-started/rust-project"] svg path[fill="currentColor"])
               )
      end
    end
  end

  describe "Struo documentation" do
    test "feature overviews link to served Struo guides", %{conn: conn} do
      for {path, heading} <- [
            {"cache", "Struo cache"},
            {"build-insights", "Struo build insights"},
            {"test-insights", "Struo test insights"},
            {"test-insights/flaky-tests", "Struo flaky tests"},
            {"test-sharding", "Struo test sharding"}
          ] do
        {:ok, overview, _html} = live(conn, "/en/docs/guides/features/" <> path)
        href = "/en/docs/guides/features/#{path}/struo"
        assert has_element?(overview, ~s(a[data-part="feature-card"][href="#{href}"]), "Struo")

        {:ok, view, _html} = live(conn, href)
        assert has_element?(view, "h1", heading)
        assert has_element?(view, ~s(a[href="/en/docs/guides/get-started/struo-project"] svg))
      end
    end
  end

  describe "docs overview" do
    test "renders the Install Tuist and Get started calls to action", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/en/docs")

      assert html =~ ~s(href="/en/docs/guides/install-tuist")
      assert html =~ ~s(href="/en/docs/guides/get-started")
    end

    test "keeps a single primary heading and section anchors on initial and live renders", %{conn: conn} do
      initial_html = conn |> get("/en/docs/") |> html_response(200)
      {:ok, view, _html} = live(conn, ~p"/en/docs/guides/get-started")
      live_html = render_patch(view, ~p"/en/docs")

      for html <- [initial_html, live_html] do
        document = Floki.parse_document!(html)
        assert document |> Floki.find("h1") |> Floki.text() == "One platform for faster build toolchains"
        assert length(Floki.find(document, "h1")) == 1

        for anchor <- ["learn-more", "open-source-and-community"] do
          assert length(Floki.find(document, "h2##{anchor}")) == 1
          assert Floki.find(document, ~s(a[href="##{anchor}"])) != []
        end
      end
    end

    test "loads the latest YouTube videos after the page renders, skipping Shorts", %{conn: conn} do
      test_pid = self()

      entries =
        Enum.map_join(
          [
            {"aaaaaaaaaaa", "Caching &amp; insights", "watch?v=aaaaaaaaaaa"},
            {"bbbbbbbbbbb", "A Short", "shorts/bbbbbbbbbbb"},
            {"ccccccccccc", "Selective testing", "watch?v=ccccccccccc"},
            {"ddddddddddd", "Previews", "watch?v=ddddddddddd"},
            {"eeeeeeeeeee", "Registry", "watch?v=eeeeeeeeeee"}
          ],
          fn {id, title, path} ->
            ~s(<entry><yt:videoId>#{id}</yt:videoId><title>#{title}</title>) <>
              ~s(<link rel="alternate" href="https://www.youtube.com/#{path}"/></entry>)
          end
        )

      feed = """
      <?xml version="1.0" encoding="UTF-8"?>
      <feed xmlns:yt="http://www.youtube.com/xml/schemas/2015" xmlns="http://www.w3.org/2005/Atom">
        <title>Tuist</title>
        #{entries}
      </feed>
      """

      stub(Req, :get, fn
        "https://www.youtube.com/feeds/videos.xml" <> _, _opts ->
          send(test_pid, :fetched_videos)
          {:ok, %{status: 200, body: feed}}

        _url, _opts ->
          {:ok, %{status: 404, body: ""}}
      end)

      initial_html = conn |> get(~p"/en/docs") |> html_response(200)
      refute_received :fetched_videos
      refute initial_html =~ ~s(id="see-tuist-in-action")

      {:ok, view, _html} = live(conn, ~p"/en/docs")
      document = view |> render_async(5000) |> Floki.parse_document!()

      cards = Floki.find(document, ~s([data-part="video-card"]))

      assert Enum.map(cards, &(&1 |> Floki.attribute("href") |> List.first())) == [
               "https://www.youtube.com/watch?v=aaaaaaaaaaa",
               "https://www.youtube.com/watch?v=ccccccccccc",
               "https://www.youtube.com/watch?v=ddddddddddd"
             ]

      assert document |> Floki.find(~s([data-part="video-card"] img)) |> Floki.attribute("src") |> List.first() ==
               "https://i.ytimg.com/vi/aaaaaaaaaaa/hq720.jpg"

      assert Floki.find(document, ~s(a[href="#see-tuist-in-action"])) != []

      assert document |> Floki.find(~s([data-part="video-card-info"])) |> List.first() |> Floki.text() =~
               "Caching & insights"

      assert document |> Floki.find("#docs-page-markdown") |> Floki.text() =~
               "- [Selective testing](https://www.youtube.com/watch?v=ccccccccccc)"
    end

    test "hides the video section when YouTube is unavailable", %{conn: conn} do
      stub(Req, :get, fn _url, _opts -> {:error, %Req.TransportError{reason: :timeout}} end)

      {:ok, view, _html} = live(conn, ~p"/en/docs")
      document = view |> render_async(5000) |> Floki.parse_document!()

      assert Floki.find(document, "#see-tuist-in-action") == []
      assert Floki.find(document, ~s(a[href="#see-tuist-in-action"])) == []
      assert Floki.find(document, ~s(a[href="https://www.youtube.com/@tuistdev"])) != []
    end

    test "does not repeat the getting-started guide title while retaining child-page context", %{conn: conn} do
      document =
        conn
        |> get(~p"/en/docs/guides/get-started")
        |> html_response(200)
        |> Floki.parse_document!()

      assert document |> Floki.find("title") |> Floki.text() |> String.trim() == "Get started · Guides · Tuist"

      {:ok, view, _html} = live(conn, ~p"/en/docs/guides/get-started")
      assert page_title(view) == "Get started · Guides · Tuist"

      render_patch(view, ~p"/en/docs/guides/get-started/existing-xcode-project")
      assert page_title(view) == "Xcode project · Get started · Guides · Tuist"
    end

    test "routes the generic cache card to the cache overview", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/en/docs")

      assert has_element?(
               lv,
               ~s(a#docs-cache-card[href="/en/docs/guides/features/cache"]),
               "Cache"
             )
    end

    test "labels the test cards Selection, Flakiness, and Insights", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/en/docs")
      {:ok, document} = Floki.parse_document(html)

      titles =
        document
        |> Floki.find(~s(#tests + p + [data-part="feature-cards"] [data-part="title"]))
        |> Enum.map(&Floki.text/1)

      assert titles == ["Selection", "Flakiness", "Insights"]
    end

    test "keeps the markdown overview's test card labels aligned", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/en/docs")
      {:ok, document} = Floki.parse_document(html)
      markdown = document |> Floki.find("#docs-page-markdown") |> Floki.text()

      assert markdown =~ "[Selection](/en/docs/guides/features/selective-testing)"
      assert markdown =~ "[Flakiness](/en/docs/guides/features/test-insights/flaky-tests)"
      assert markdown =~ "[Insights](/en/docs/guides/features/test-insights)"
    end

    test "shows build-system support where it applies to a feature card", %{conn: conn} do
      {:ok, lv, html} = live(conn, ~p"/en/docs")
      {:ok, document} = Floki.parse_document(html)

      supported_systems =
        document
        |> Floki.find(~s([data-part="feature-card"]))
        |> Map.new(fn card ->
          {card |> Floki.attribute("href") |> List.first(),
           Floki.attribute(card, ~s([data-part="supported-icon"]), "title")}
        end)

      assert supported_systems == %{
               "/en/docs/guides/features/cache" => ~w(apple gradle bazel elixir rust struo),
               "/en/docs/guides/features/build-insights" => ~w(apple gradle bazel elixir rust struo),
               "/en/docs/guides/features/selective-testing" => ~w(apple),
               "/en/docs/guides/features/test-insights/flaky-tests" => ~w(apple gradle bazel elixir rust struo),
               "/en/docs/guides/features/test-insights" => ~w(apple gradle bazel elixir rust struo),
               "/en/docs/guides/features/previews" => ~w(apple android struo),
               "/en/docs/guides/features/runners" => ~w(apple gradle bazel elixir rust struo),
               "/en/docs/guides/features/sandboxes" => []
             }

      assert length(Floki.find(document, ~s([data-part="supported-icon"][title="elixir"] svg))) ==
               5

      assert length(Floki.find(document, ~s([data-part="supported-icon"][title="rust"] svg))) == 5

      struo_logo = Floki.parse_fragment!(render_component(&Noora.Icon.brand_once/1, %{}))
      struo_logos = Floki.find(document, ~s([data-part="supported-icon"][title="struo"] svg))

      assert Enum.map(struo_logos, &Floki.attribute(&1, "path", "d")) ==
               List.duplicate(Floki.attribute(struo_logo, "path", "d"), 6)

      assert has_element?(lv, "#docs-cache-card", "Rust caching is experimental.")
      assert document |> Floki.find("#docs-page-markdown") |> Floki.text() =~ "Rust caching is experimental."
    end

    test "introduces compute with runners and sandboxes", %{conn: conn} do
      {:ok, lv, html} = live(conn, ~p"/en/docs")

      assert has_element?(lv, "h2#compute", "Compute")
      assert has_element?(lv, ~s(#docs-toc a[href="#compute"]), "Compute")

      assert has_element?(
               lv,
               ~s(a[data-part="feature-card"][href="/en/docs/guides/features/runners"]),
               "cache infrastructure colocated next to compute for the best results"
             )

      assert has_element?(
               lv,
               ~s(a[data-part="feature-card"][href="/en/docs/guides/features/sandboxes"]),
               "Linux or macOS sandboxes"
             )

      {:ok, document} = Floki.parse_document(html)
      markdown = document |> Floki.find("#docs-page-markdown") |> Floki.text()

      assert markdown =~ "## Compute"
      assert markdown =~ "[Runners](/en/docs/guides/features/runners)"
      assert markdown =~ "[Sandboxes](/en/docs/guides/features/sandboxes)"
      assert markdown =~ "cache infrastructure colocated next to compute for the best results"
    end

    test "positions Tuist as build infrastructure including Elixir, Rust, and Struo", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/en/docs")

      assert has_element?(lv, "h1", "One platform for faster build toolchains")
      assert has_element?(lv, "#learn-more", "Explore Tuist's capabilities")
      assert render(lv) =~ "Xcode, Gradle, Bazel, Elixir, Rust, and Struo projects"
      {:ok, document} = Floki.parse_document(render(lv))
      assert document |> Floki.find("#docs-page-markdown") |> Floki.text() =~ "Elixir, Rust, and Struo projects"
    end

    test "shows a Log in button with return_to when the user is not authenticated", %{
      conn: conn
    } do
      {:ok, _lv, html} = live(conn, ~p"/en/docs")

      assert html =~ ~s(href="/docs/login?return_to=%2Fen%2Fdocs")
      refute html =~ ~s(id="docs-account-dropdown")
    end

    test "shows the account dropdown with Dashboard primary action when authenticated", %{
      conn: conn
    } do
      user = user_fixture(preload: [:account])
      conn = log_in_user(conn, user)

      {:ok, _lv, html} = live(conn, ~p"/en/docs")

      assert html =~ ~s(id="docs-account-dropdown")
      assert html =~ "Dashboard"
      refute html =~ "Account settings"
      assert html =~ ~s(/users/log_out?return_to=%2Fen%2Fdocs)
    end

    test "renders the mobile account dropdown when authenticated", %{conn: conn} do
      user = user_fixture(preload: [:account])
      conn = log_in_user(conn, user)

      {:ok, _lv, html} = live(conn, ~p"/en/docs")

      assert html =~ ~s(id="docs-mobile-account-dropdown")
    end

    test "renders the mobile Log in button when unauthenticated", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/en/docs")

      [_, mobile_actions | _] = String.split(html, ~s(data-part="mobile-actions"))
      assert mobile_actions =~ ~s(href="/docs/login?return_to=%2Fen%2Fdocs")
      refute mobile_actions =~ ~s(id="docs-mobile-account-dropdown")
    end
  end

  describe "redirected docs URLs reached without an HTTP request" do
    test "a live patch to a renamed Once guide navigates to Struo with its query", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/en/docs/guides/install-tuist")

      assert {:error, {:live_redirect, %{to: "/en/docs/guides/features/cache/struo?tab=setup"}}} =
               render_patch(lv, "/en/docs/guides/features/cache/once?tab=setup")
    end

    test "navigates to the new page on a live patch to a moved page", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/en/docs/guides/install-tuist")

      assert {:error, {:live_redirect, %{to: "/en/docs/guides/features/bundle-insights?tab=size"}}} =
               render_patch(lv, "/en/docs/guides/features/bundle-size?tab=size")
    end

    test "navigates to the new page when a connected mount lands on a moved page", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/en/docs/guides/install-tuist")

      assert {:error, {:live_redirect, %{to: "/en/docs/guides/features/bundle-insights"}}} =
               live_redirect(lv, to: "/en/docs/guides/features/bundle-size")
    end

    test "redirects externally when the moved page lives on another site", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/en/docs/guides/install-tuist")

      assert {:error, {:redirect, %{to: "https://projectdescription.tuist.dev/documentation/projectdescription"}}} =
               render_patch(lv, "/en/docs/references/project-description")
    end

    test "still raises not found for pages without a redirect", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/en/docs/guides/install-tuist")
      Process.flag(:trap_exit, true)

      assert {{%TuistWeb.Errors.NotFoundError{}, _stacktrace}, _call} =
               catch_exit(render_patch(lv, "/en/docs/guides/does-not-exist"))
    end
  end

  describe "docs pages" do
    test "links the cache overview to the Elixir guide", %{conn: conn} do
      {:ok, view, _} = live(conn, ~p"/en/docs/guides/features/cache")
      assert has_element?(view, ~s(a[href="/en/docs/guides/features/cache/elixir"]), "Elixir cache")
    end

    test "links and serves the experimental Rust cache guide", %{conn: conn} do
      {:ok, overview, _} = live(conn, ~p"/en/docs/guides/features/cache")
      assert has_element?(overview, ~s(a[href="/en/docs/guides/features/cache/rust"]), "Rust cache")

      {:ok, view, html} = live(conn, ~p"/en/docs/guides/features/cache/rust")
      markdown = html |> Floki.parse_document!() |> Floki.find("#docs-page-markdown") |> Floki.text()
      assert markdown =~ "tuist cargo build --release"
      assert markdown =~ "cargo clean"
      assert markdown =~ "build-script runs"
      assert markdown =~ "Kura through the Remote Execution API (REAPI)"
      assert markdown =~ "server-issued cache credentials"
      assert markdown =~ "a checkout at another path reuses the same entries"
      refute markdown =~ "Mr. Boxington"
      refute markdown =~ "protected GitHub"
      assert has_element?(view, ~s(a[href="/en/docs/guides/get-started/rust-project"]))
      assert has_element?(view, ~s(a[href="/en/docs/guides/features/cache#restrict-uploads-to-ci"]))
      assert has_element?(view, ~s(a[href="/en/docs/guides/features/build-insights/rust#cache-measurements"]))
    end

    test "owns the shared Elixir setup in Get started", %{conn: conn} do
      {:ok, view, html} = live(conn, ~p"/en/docs/guides/get-started/elixir-project")
      markdown = html |> Floki.parse_document!() |> Floki.find("#docs-page-markdown") |> Floki.text()
      assert markdown =~ "mix tuist.setup --project account/project"
      assert markdown =~ "compile and test aliases"
      assert markdown =~ "enables dependency caching"
      assert markdown =~ "retries and CI sharding are optional"
      refute markdown =~ "Code.eval_string"
      refute markdown =~ "aliases: ["
      assert has_element?(view, "h2 a#set-up-tuist")
      assert has_element?(view, ~s(a[href="/en/docs/guides/features/cache/elixir"]))
    end

    test "feature guides link to shared Elixir setup instead of duplicating aliases", %{conn: conn} do
      for path <- [
            "/en/docs/guides/features/build-insights/elixir",
            "/en/docs/guides/features/test-insights/elixir",
            "/en/docs/guides/features/test-insights/flaky-tests/elixir",
            "/en/docs/guides/features/test-sharding/elixir",
            "/en/docs/guides/install-hex-package"
          ] do
        {:ok, view, html} = live(conn, path)
        markdown = html |> Floki.parse_document!() |> Floki.find("#docs-page-markdown") |> Floki.text()
        assert has_element?(view, ~s(a[href^="/en/docs/guides/get-started/elixir-project"]))
        refute markdown =~ "aliases: ["
      end
    end

    test "serves the Elixir cache guide with setup and safety boundaries", %{conn: conn} do
      {:ok, view, html} = live(conn, ~p"/en/docs/guides/features/cache/elixir")
      document = Floki.parse_document!(html)
      markdown = document |> Floki.find("#docs-page-markdown") |> Floki.text()
      assert markdown =~ "# Elixir cache"
      refute markdown =~ "mix tuist.setup"
      assert markdown =~ "no extra cache setup is needed"
      refute markdown =~ "Code.eval_string"
      refute markdown =~ "compile.exs"
      refute markdown =~ "deps.compile tuist_ex --include-children"
      assert markdown =~ "cache: true"
      assert markdown =~ "automatically selects supported Hex and Git dependencies"
      assert markdown =~ "nimble_options"
      assert markdown =~ "include secrets"
      assert markdown =~ "CAS Outputs"
      refute markdown =~ "deps.loadpaths --no-compile --no-deps-check"
      assert has_element?(view, ~s(a[href="/en/docs/guides/features/cache/elixir-advanced"]))
      assert has_element?(view, ~s(a[href="/en/docs/guides/get-started/elixir-project#set-up-tuist"]))
    end

    test "serves advanced Elixir cache settings separately", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/en/docs/guides/features/cache/elixir-advanced")
      markdown = html |> Floki.parse_document!() |> Floki.find("#docs-page-markdown") |> Floki.text()
      assert markdown =~ "audited dependency allowlist"
      assert markdown =~ "Portable reuse does not rewrite"
      assert markdown =~ "shared REAPI"
      assert markdown =~ "including secrets"
      assert markdown =~ "exclude:"
    end

    test "puts the page-owned template variables in a signed image URL", %{conn: conn} do
      {:ok, _live_view, html} = live(conn, ~p"/en/docs/guides/install-tuist")
      {:ok, document} = Floki.parse_document(html)
      [image] = Floki.attribute(document, "meta[property='og:image']", "content")
      uri = URI.parse(image)
      %{"token" => token} = URI.decode_query(uri.query)

      assert uri.path =~ ~r|\A/open-graph-images/[0-9a-f]{64}\.jpg\z|
      assert {:ok, params} = OpenGraph.verify_image_token(token)
      assert params["template"] == "docs"
      assert params["title"] == "Install Tuist"
      assert params["category"] == "Guides"
    end

    test "marks the page up as a TechArticle alongside its breadcrumbs", %{conn: conn} do
      {:ok, _live_view, html} = live(conn, ~p"/en/docs/guides/install-tuist")

      assert ["TechArticle", "BreadcrumbList"] = structured_data_types(html)
    end

    test "marks the docs landing page up as a TechArticle too", %{conn: conn} do
      {:ok, _live_view, html} = live(conn, ~p"/en/docs")

      assert "TechArticle" in structured_data_types(html)
    end

    test "links the page to its own markdown twin", %{conn: conn} do
      {:ok, _live_view, html} = live(conn, ~p"/en/docs/guides/install-tuist")
      {:ok, document} = Floki.parse_document(html)

      assert [markdown_url] = Floki.attribute(document, "link[type='text/markdown']", "href")
      assert markdown_url == Tuist.Environment.app_url(path: "/en/docs-markdown/guides/install-tuist")
    end

    @tag :locale
    test "redirects untranslated articles and runtime CLI pages to English, preserving the query", %{conn: conn} do
      source = Tuist.Docs.get_page("/en/guides/install-tuist")

      for {locale, path} <- [{"zh_Hans", "/guides/english-only"}, {"ar", "/cli/build/list"}] do
        page = %{source | slug: "/en#{path}"}
        stub(CLI, :get_pages, fn -> [page] end)
        stub(CLI, :get_page, fn slug -> if slug == page.slug, do: page end)
        destination = "/en/docs#{path}?utm_source=google&filter=a%2Fb"

        assert {:error, {:redirect, %{to: ^destination}}} =
                 live(conn, "/#{locale}/docs#{path}?utm_source=google&filter=a%2Fb")
      end
    end
  end

  describe "documentation language metadata" do
    @describetag :locale

    test "navigation segments follow the page language rather than the previous session", %{conn: conn} do
      for {locale, previous_locale} <- [{"ka", "en"}, {"en", "ka"}] do
        [guides, references, resources, builds] =
          Gettext.with_locale(TuistWeb.Gettext, locale, fn ->
            Enum.map(["Guides", "References", "Resources", "Builds"], &Gettext.dgettext(TuistWeb.Gettext, "docs", &1))
          end)

        conn = init_test_session(conn, %{locale: previous_locale})
        {:ok, view, html} = live(conn, "/#{locale}/docs")
        document = Floki.parse_document!(html)

        for {tab, label} <- [{"guides", guides}, {"references", references}, {"resources", resources}] do
          assert document |> Floki.find(~s(#docs-nav-tabs [data-tab="#{tab}"])) |> Floki.text() |> String.trim() == label
        end

        assert has_element?(view, "h2#builds", builds)
        assert has_element?(view, "#docs-toc a[href='#builds']", builds)
      end
    end

    test "an explicit docs language overrides the signed-in user's preference", %{conn: conn} do
      user = user_fixture()

      for {locale, preferred_locale} <- [{"en", "ka"}, {"ka", "en"}] do
        builds =
          Gettext.with_locale(TuistWeb.Gettext, locale, fn ->
            Gettext.dgettext(TuistWeb.Gettext, "docs", "Builds")
          end)

        {:ok, user} = Accounts.update_user_preferred_locale(user, preferred_locale)
        conn = conn |> log_in_user(user) |> get("/#{locale}/docs")
        document = conn |> html_response(200) |> Floki.parse_document!()

        assert document |> Floki.find("#docs-toc a[href='#builds']") |> Floki.text() |> String.trim() == builds

        {:ok, view, _html} = live(conn)
        assert has_element?(view, "#docs-toc a[href='#builds']", builds)
        assert has_element?(view, "h2#builds", builds)
      end
    end

    test "Struo sidebar links prefer current translations while keeping Once pages accessible", %{conn: conn} do
      for locale <- ~w(ja es) do
        {:ok, view, _html} = live(conn, "/#{locale}/docs")
        path = "/#{locale}/docs/guides/get-started/struo-project"
        legacy_path = "/#{locale}/docs/guides/get-started/once-project"

        assert has_element?(view, "#docs-sidebar a[href='#{path}']")
        refute has_element?(view, "#docs-sidebar a[href='#{legacy_path}']")

        for page_path <- [path, legacy_path] do
          {:ok, _view, html} = live(conn, page_path)
          assert Floki.attribute(Floki.parse_document!(html), "html", "lang") == [locale]
        end
      end
    end

    test "non-Latin sidebar sections have distinct collapsible IDs", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/ja/docs")
      document = Floki.parse_fragment!(render(view))
      ids = Floki.attribute(document, "#docs-sidebar [phx-hook='NooraCollapsible']", "id")

      assert length(ids) > 1
      assert Enum.uniq(ids) == ids
      refute "docs-nav-" in ids
    end

    test "English-only articles do not advertise fallback pages as translations", %{conn: conn} do
      page = %{Tuist.Docs.get_page("/en/guides/install-tuist") | slug: "/en/guides/english-only"}
      stub(CLI, :get_pages, fn -> [page] end)
      stub(CLI, :get_page, fn slug -> if slug == page.slug, do: page end)

      document =
        conn
        |> get("/en/docs/guides/english-only?utm_source=google")
        |> html_response(200)
        |> Floki.parse_document!()

      assert Floki.attribute(document, "html", "lang") == ["en"]

      for picker <- ["docs-language-selector", "docs-mobile-nav-language-selector"] do
        selector = "##{picker} a[data-value='zh_Hans']"
        assert Floki.attribute(document, selector, "data-glossia-language") == ["zh-Hans"]
        assert Floki.attribute(document, selector, "href") == ["/zh_Hans/docs/guides/english-only"]
      end

      alternates = Floki.find(document, "link[hreflang]")
      assert length(alternates) == 2

      for language <- ["en", "x-default"] do
        assert Floki.attribute(alternates, "[hreflang='#{language}']", "href") ==
                 [Tuist.Environment.app_url(path: "/en/docs/guides/english-only")]
      end
    end

    test "available translations have reciprocal language links without inventing English pages", %{conn: conn} do
      # Supply an exact inventory independent of repository translation coverage
      # through the runtime CLI page provider.
      page = Tuist.Docs.get_page("/en/guides/install-tuist")
      pages = for locale <- ["es", "zh_Hans"], do: %{page | slug: "/#{locale}/guides/language-metadata"}
      stub(CLI, :get_pages, fn -> pages end)
      stub(CLI, :get_page, fn slug -> Enum.find(pages, &(&1.slug == slug)) end)

      for {locale, language} <- [{"es", "es"}, {"zh_Hans", "zh-Hans"}] do
        path = "/#{locale}/docs/guides/language-metadata"
        document = conn |> get(path <> "?utm_source=google") |> html_response(200) |> Floki.parse_document!()

        assert Floki.attribute(document, "html", "lang") == [language]

        assert Floki.attribute(document, "link[rel='canonical']", "href") ==
                 [Tuist.Environment.app_url(path: path)]

        alternates = Floki.find(document, "link[hreflang]")
        assert length(alternates) == 2

        for {target_language, target_locale} <- [{"es", "es"}, {"zh-Hans", "zh_Hans"}] do
          assert Floki.attribute(alternates, "[hreflang='#{target_language}']", "href") ==
                   [Tuist.Environment.app_url(path: "/#{target_locale}/docs/guides/language-metadata")]
        end
      end
    end

    test "near-empty translations stay readable but defer indexing to the English page", %{conn: conn} do
      sitemap = conn |> get("/sitemap.xml") |> response(200)
      english_url = Tuist.Environment.app_url(path: "/en/docs/guides/features/agentic-coding/mcp")
      thin_url = Tuist.Environment.app_url(path: "/ar/docs/guides/features/agentic-coding/mcp")
      translated_url = Tuist.Environment.app_url(path: "/ar/docs/guides/features/projects/manifests")

      thin = conn |> get("/ar/docs/guides/features/agentic-coding/mcp") |> html_response(200) |> Floki.parse_document!()
      assert Floki.attribute(thin, "link[rel='canonical']", "href") == [english_url]
      assert Floki.attribute(thin, "meta[property='og:url']", "content") == [english_url]
      assert Floki.attribute(thin, "html", "lang") == ["ar"]

      english =
        conn |> get("/en/docs/guides/features/agentic-coding/mcp") |> html_response(200) |> Floki.parse_document!()

      assert Floki.attribute(english, "link[rel='canonical']", "href") == [english_url]
      assert Floki.find(english, "link[hreflang='ar']") == []
      assert Floki.attribute(english, "link[hreflang='es']", "href") != []

      translated =
        conn |> get("/ar/docs/guides/features/projects/manifests") |> html_response(200) |> Floki.parse_document!()

      assert Floki.attribute(translated, "link[rel='canonical']", "href") == [translated_url]

      refute sitemap =~ "<loc>#{thin_url}</loc>"
      assert sitemap =~ "<loc>#{english_url}</loc>"
      assert sitemap =~ "<loc>#{translated_url}</loc>"
    end

    test "overview alternates remain localized and use an English fallback", %{conn: conn} do
      for {locale, language} <- [{"en", "en"}, {"zh_Hans", "zh-Hans"}, {"zh_Hant", "zh-Hant"}] do
        document =
          conn |> get("/#{locale}/docs?utm_source=google") |> html_response(200) |> Floki.parse_document!()

        assert Floki.attribute(document, "html", "lang") == [language]
        assert length(Floki.find(document, "link[hreflang]")) == 12

        for picker <- ["docs-language-selector", "docs-mobile-nav-language-selector"],
            {target_locale, target_language} <- [{"en", "en"}, {"zh_Hans", "zh-Hans"}, {"yue_Hant", "yue-Hant"}] do
          selector = "##{picker} a[data-value='#{target_locale}']"
          assert Floki.attribute(document, selector, "data-glossia-language") == [target_language]
          assert Floki.attribute(document, selector, "href") == ["/#{target_locale}/docs"]
        end

        assert length(Floki.find(document, "a[data-glossia-language]")) == 22

        assert Floki.attribute(document, "link[hreflang='zh-Hans']", "href") ==
                 [Tuist.Environment.app_url(path: "/zh_Hans/docs")]

        assert Floki.attribute(document, "link[hreflang='x-default']", "href") ==
                 [Tuist.Environment.app_url(path: "/en/docs")]
      end
    end
  end

  defp structured_data(html) do
    {:ok, document} = Floki.parse_document(html)

    document
    |> Floki.find("script[type='application/ld+json']")
    # Floki.text/1 drops the contents of script tags unless told otherwise.
    |> Enum.map(&(&1 |> Floki.text(js: true) |> String.trim() |> JSON.decode!()))
  end

  defp structured_data_types(html), do: html |> structured_data() |> Enum.map(& &1["@type"])
end
