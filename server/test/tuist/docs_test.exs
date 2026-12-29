defmodule Tuist.DocsTest do
  use ExUnit.Case, async: true
  use Mimic

  import TuistWeb.Docs.MarkdownComponents, warn: false

  alias Phoenix.HTML.Safe
  alias Tuist.ClickHouseVersions
  alias Tuist.Docs
  alias Tuist.Docs.CLI
  alias Tuist.Docs.Loader
  alias Tuist.Docs.NimblePublisher.Cache
  alias Tuist.Docs.Page

  describe "get_page/1" do
    test "loads an English documentation page" do
      page = Docs.get_page("/en/guides/install-tuist")

      assert page.slug == "/en/guides/install-tuist"
      assert page.title == "Install Tuist"
      assert page.body =~ "Install Tuist"
    end

    test "exported onboarding links point at public documentation routes" do
      page = Docs.get_page("/en/guides/get-started")

      assert page.markdown =~ "](/en/docs/guides/install-tuist)"
      refute page.markdown =~ "<.localized_link"
    end

    test "existing setup pages expose MCP provisioning and distinguish local build authentication" do
      starting = Docs.get_page("/en/guides/get-started").markdown

      for tool <- ~w(list_accounts create_organization list_projects create_project get_project connect_amp_workspace) do
        assert starting =~ "`#{tool}`"
      end

      assert starting =~ "can_create_projects: true"
      assert starting =~ "all current and future Tuist projects"
      assert starting =~ "An MCP credential does not sign in local build tools"

      for slug <- ["get-started/elixir-project", "install-hex-package"] do
        markdown = Docs.get_page("/en/guides/" <> slug).markdown
        assert markdown =~ ~s({:tuist_ex, "~> 1.1", runtime: false})
        assert markdown =~ ~s(build_system: "mix")
        assert markdown =~ "`create_project`"
        refute markdown =~ "agentic-coding/onboarding"
        refute markdown =~ ~s({:tuist_ex, "~> 0.)
      end

      mix_setup = Docs.get_page("/en/guides/get-started/elixir-project").markdown
      assert mix_setup =~ "`list_mix_builds`"
      assert mix_setup =~ "`get_mix_build`"
      assert mix_setup =~ "`list_test_runs`"
      assert mix_setup =~ "successful `mix test` proves the tests passed, not that Tuist accepted"

      for {slug, build_system} <- [
            {"existing-xcode-project", "xcode"},
            {"generated-xcode-project", "xcode"},
            {"gradle-project", "gradle"},
            {"bazel-project", "bazel"},
            {"rust-project", "cargo"},
            {"struo-project", "once"}
          ] do
        markdown = Docs.get_page("/en/guides/get-started/" <> slug).markdown
        assert markdown =~ ~s(build_system: "#{build_system}")
        assert markdown =~ "/en/docs/guides/get-started#account-and-project"
        assert markdown =~ "TUIST_TOKEN"
      end

      gradle = Docs.get_page("/en/guides/get-started/gradle-project").markdown
      assert gradle =~ "neither browser login nor the Tuist CLI"
      bazel = Docs.get_page("/en/guides/get-started/bazel-project").markdown
      assert bazel =~ "Tuist CLI is still needed for setup and its credential helper"
      generated = Docs.get_page("/en/guides/get-started/generated-xcode-project").markdown
      assert generated =~ "--platform ios --no-server"
      assert generated =~ "CLI scaffolding choice, not an MCP build-system value"
    end

    @tag :tmp_dir
    test "exported component links preserve explicit locales, external URLs and code", %{tmp_dir: tmp_dir} do
      source_path = Path.join(tmp_dir, "links.md")

      File.write!(source_path, """
      # Links

      Español: <.localized_link locale="es" href="/guides/install-tuist">Install</.localized_link>.
      <LocalizedLink to="https://example.com/docs">External</LocalizedLink>
      `<.localized_link href="/example">Inline example</.localized_link>`

      ~~~~html
      <.localized_link href="/example">Fenced example</.localized_link>
      ~~~~

          <.localized_link href="/example">Indented example</.localized_link>
      """)

      page = Loader.load_page_source!({:page, source_path})

      assert page.markdown =~ "Español: [Install](/es/docs/guides/install-tuist)"
      assert page.markdown =~ "[External](https://example.com/docs)"

      for label <- ["Inline", "Fenced", "Indented"] do
        assert page.markdown =~ ~s(<.localized_link href="/example">#{label} example</.localized_link>)
      end
    end

    @tag :tmp_dir
    test "lists the pre-booted simulators of the deployed runner images", %{tmp_dir: tmp_dir} do
      source_path = Path.join(tmp_dir, "prebooted.md")
      File.write!(source_path, "# Images\n\n{{runner_macos_prebooted_simulators}}\n")

      stub(Tuist.Environment, :runner_macos_bundles, fn ->
        [
          %{name: "bundle-27", os_version: "macos-26", xcode_versions: ["27.0", "27.2"], flagged: false},
          %{name: "bundle-27-macos-27", os_version: "macos-27", xcode_versions: ["27.0", "27.2"], flagged: false},
          %{
            name: "bundle-26",
            os_version: "macos-26",
            xcode_versions: ["26.0.1", "26.3", "26.5", "26.6"],
            flagged: false
          }
        ]
      end)

      stub(Tuist.Environment, :runner_macos_prebooted_simulators, fn ->
        %{
          "bundle-27" => [
            %{runtime: "iOS 27.0", name: "iPhone 18 Pro"},
            %{runtime: "iOS 27.2", name: "iPhone 18 Pro"},
            %{runtime: "iOS 27.2", name: "iPhone Duo"}
          ],
          "bundle-27-macos-27" => [%{runtime: "iOS 27.2", name: "iPhone 17"}],
          # Each job sees only its Xcode's runtimes, so a device appears on the
          # rows of the Xcodes that see it, not on the whole bundle's.
          "bundle-26" => [
            %{runtime: "iOS 26.3", name: "iPhone 17 Pro", xcodes: ["26.3"]},
            %{runtime: "iOS 26.5", name: "iPhone 17", xcodes: ["26.5", "26.6"]},
            %{runtime: "iOS 26.5", name: "iPhone 17 Pro", xcodes: ["26.5", "26.6"]}
          ],
          "26.4.1" => []
        }
      end)

      page = Loader.load_page_source!({:page, source_path})

      assert page.markdown =~ "| Tahoe | 27.0, 27.2 | iPhone 18 Pro (iOS 27.0, iOS 27.2); iPhone Duo (iOS 27.2) |"
      assert page.markdown =~ "| Golden Gate | 27.0, 27.2 | iPhone 17 (iOS 27.2) |"
      assert page.markdown =~ "| Tahoe | 26.5, 26.6 | iPhone 17 (iOS 26.5); iPhone 17 Pro (iOS 26.5) |"
      assert page.markdown =~ "| Tahoe | 26.3 | iPhone 17 Pro (iOS 26.3) |"
      refute page.markdown =~ "26.0.1"
      refute page.markdown =~ "26.4.1"
      assert page.body |> Floki.parse_fragment!() |> Floki.find("table tbody tr") |> length() == 4

      stub(Tuist.Environment, :runner_macos_prebooted_simulators, fn -> %{} end)

      assert Loader.load_page_source!({:page, source_path}).markdown =~
               "No runner image ships pre-booted simulators yet."
    end

    test "Struo guides retain legacy fragments while using the renamed commands and configuration" do
      for {path, fragment} <- [
            {"get-started/struo-project", "project"},
            {"features/cache/struo", "cache"},
            {"features/build-insights/struo", "build-insights"},
            {"features/test-insights/struo", "test-insights"},
            {"features/test-insights/flaky-tests/struo", "flaky-tests"},
            {"features/test-sharding/struo", "test-sharding"},
            {"features/previews/struo", "previews"},
            {"features/runners/struo", "remote-execution"}
          ] do
        page = Docs.get_page("/en/guides/" <> path)
        assert page.title =~ "Struo"
        assert page.body =~ ~s(id="once-#{fragment}")
        assert page.body =~ ~s(id="struo-#{fragment}")
        refute page.markdown =~ "https://buildonce.dev"
      end

      onboarding = Docs.get_page("/en/guides/get-started/struo-project").markdown
      assert onboarding =~ "github:tuist/struo@4.4.0"
      assert onboarding =~ "struo connect --provider tuist --create"
      assert onboarding =~ "`struo.toml`"
      assert onboarding =~ "`STRUO_CACHE_PROVIDER`"
      assert onboarding =~ "`~/.cache/struo/cas`"
      assert onboarding =~ "cold local cache"
      assert onboarding =~ "`once.events.v1`"
      assert onboarding =~ "`/api/.../once`"

      previews = Docs.get_page("/en/guides/features/previews/struo").markdown
      assert previews =~ "dev.struo.apple-install.v2"
      assert previews =~ "dev.struo.android-install.v1"

      tools = Docs.get_page("/en/guides/features/agentic-coding/mcp").markdown
      assert tools =~ "`list_once_runs`"
      assert tools =~ "`get_once_run`"
      assert tools =~ "`once_version`"
      assert tools =~ "`once_actions`"
      assert tools =~ "`.../once/runs`"
    end

    @tag :tmp_dir
    test "localized headings retain explicit IDs with or without a separating space", %{tmp_dir: tmp_dir} do
      source_path = Path.join(tmp_dir, "localized-headings.md")

      File.write!(source_path, """
      # 本地化标题{#localized-title}

      ## 拉取/合并请求注释{#pullmerge-request-comments}

      ## 测试覆盖率 {#test-coverage}

      ## 普通标题
      """)

      page = Loader.load_page_source!({:page, source_path})
      document = Floki.parse_fragment!(page.body)

      assert page.title == "本地化标题"

      assert page.headings == [
               %{level: 2, text: "拉取/合并请求注释", id: "pullmerge-request-comments"},
               %{level: 2, text: "测试覆盖率", id: "test-coverage"},
               %{level: 2, text: "普通标题", id: "普通标题"}
             ]

      assert Floki.text(Floki.find(document, "h1")) == "本地化标题"

      for heading <- Enum.take(page.headings, 2) do
        anchor = Floki.find(document, ~s(h2 a[id="#{heading.id}"][href="##{heading.id}"]))
        assert anchor |> Floki.find("[data-part=heading-text]") |> Floki.text() == heading.text
      end

      refute page.body =~ "{#"
    end

    @tag :tmp_dir
    test "component links in markdown keep the rendered page's locale and code stays literal", %{tmp_dir: tmp_dir} do
      source_path = Path.join(tmp_dir, "cards.md")

      File.write!(source_path, """
      # Cards

      See <.localized_link href="/guides/features/test-code-coverage">Coverage</.localized_link>.

      Code stays literal: `{@locale}` and `<%= @locale %>`.

      <.home_cards>
        <.home_card
          title="Xcode"
          details="Track Xcode tests."
          link="/guides/features/test-insights/xcode"
      />
        <.home_card title="Pinned" details="Explicit locale." link="/guides/install-tuist" locale="ja" />
      </.home_cards>
      """)

      page = Loader.load_page_source!({:page, source_path})

      {rendered, _} =
        Code.eval_quoted(page.body_template, [assigns: %{locale: "es"}], __ENV__)

      document =
        rendered
        |> Safe.to_iodata()
        |> IO.iodata_to_binary()
        |> Floki.parse_fragment!()

      hrefs = Floki.attribute(document, "a", "href")

      assert document |> Floki.find("code") |> Enum.map(&Floki.text/1) == ["{@locale}", "<%= @locale %>"]
      assert "/es/docs/guides/features/test-code-coverage" in hrefs
      assert "/es/docs/guides/features/test-insights/xcode" in hrefs
      assert "/ja/docs/guides/install-tuist" in hrefs
    end

    test "translated docs keep raw HTML inert in both the template and fallback body" do
      source_path = "test/fixtures/docs/es/markup.md"
      page = Loader.build_page!(source_path, "test/fixtures/docs")
      assert page.slug == "/es/markup"
      {rendered, _} = Code.eval_quoted(page.body_template, [assigns: %{locale: "es"}], __ENV__)
      rendered = IO.iodata_to_binary(Safe.to_iodata(rendered))

      assert "/es/docs/guides/install-tuist" in Floki.attribute(Floki.parse_fragment!(rendered), "a", "href")

      for html <- [page.body, rendered] do
        document = Floki.parse_fragment!(html)
        assert Floki.find(document, "script, img[onerror], iframe") == []
        assert Floki.text(document) =~ "<script src="
        assert Floki.text(document) =~ "<img src="
        assert document |> Floki.find("strong") |> Floki.text() == "Guía"
        assert document |> Floki.find("template[data-part=copy-source]") |> Floki.text() == "tuist version"
      end
    end

    @tag :tmp_dir
    test "markdown cannot call other modules or run code when the page renders", %{tmp_dir: tmp_dir} do
      source_path = Path.join(tmp_dir, "hostile.md")

      File.write!(source_path, """
      # Hostile

      Inline <IO.inspect label="visitor"/> call and <%= 6 * 7 %>.

      <Tuist.Docs.get_page slug="block"/>

      > [!NOTE]
      > **Kept**
      >
      > Alerts still render.
      """)

      page = Loader.load_page_source!({:page, source_path})
      {rendered, _} = Code.eval_quoted(page.body_template, [assigns: %{locale: "es"}], __ENV__)
      document = rendered |> Safe.to_iodata() |> IO.iodata_to_binary() |> Floki.parse_fragment!()

      assert Floki.text(document) =~ ~s(Inline <IO.inspect label="visitor"/> call and <%= 6 * 7 %>.)
      assert Floki.text(document) =~ ~s(<Tuist.Docs.get_page slug="block"/>)
      assert document |> Floki.find(".noora-alert") |> Floki.text() =~ "Alerts still render."
    end

    @tag :tmp_dir
    test "heading examples remain literal code and do not enter page metadata", %{tmp_dir: tmp_dir} do
      source_path = Path.join(tmp_dir, "heading-examples.md")

      File.write!(source_path, """
      ```markdown
      # 示例标题{#example-title}
      ## 示例章节{#example-section}
      ```

      # 真实标题{#real-title}

      ~~~~markdown
      ## 围栏示例 {#fenced-example}
      ~~~
      ~~~~

      ## 真实章节{#real-section}
      """)

      page = Loader.load_page_source!({:page, source_path})

      assert page.headings == [%{level: 2, text: "真实章节", id: "real-section"}]
      assert page.title == "真实标题"

      document = Floki.parse_fragment!(page.body)

      assert Enum.map(Floki.find(document, "[data-part=code] code"), &Floki.text/1) == [
               "# 示例标题{#example-title}\n## 示例章节{#example-section}\n",
               "## 围栏示例 {#fenced-example}\n~~~\n"
             ]

      assert Floki.find(document, "h2 a[id=real-section]") != []
    end

    test "preview overview owns shared guidance separately from publication workflows" do
      overview = Docs.get_page("/en/guides/features/previews")

      for anchor <- ["what-you-can-preview", "publish-a-preview", "run-a-preview", "visibility", "tracks", "readme-badge"] do
        assert Enum.any?(overview.headings, &(&1.id == anchor))
      end

      assert overview.markdown =~ "Private previews require authentication and project access"
      assert overview.markdown =~ "bundle-id=com.example.app"
      assert overview.markdown =~ "/guides/features/previews/run/cli"

      for system <- ["xcode", "gradle", "bazel", "struo"] do
        page = Docs.get_page("/en/guides/features/previews/" <> system)

        for anchor <- ["run-a-preview", "visibility", "tracks", "readme-badge"] do
          refute Enum.any?(page.headings, &(&1.id == anchor))
        end

        assert page.markdown =~ "](/en/docs/guides/features/previews#run-a-preview)"
        refute page.markdown =~ "<!-- @snippet:"

        if system in ["bazel", "struo"] do
          refute page.markdown =~ "--release-notes"
          refute page.markdown =~ "tuist share --json"
          refute page.markdown =~ "monitorPreviewUpdates"
          refute Enum.any?(page.headings, &(&1.id == "pullmerge-request-comments"))
        end
      end

      for snippet <- ["_shared", "_tuist-share"] do
        assert is_nil(Docs.get_page("/en/guides/features/previews/" <> snippet))
      end
    end

    test "supported types preserve packaging, compatibility, and safety guidance separately from running" do
      page = Docs.get_page("/en/guides/features/previews/types")

      for text <- [
            "tuist share path/to/MyApp.app",
            "--executable bin/my-tool",
            "macOS arm64, macOS x86_64, and Linux x86_64",
            "not in a sandbox",
            "Only run builds from authors and pull requests you trust"
          ] do
        assert page.markdown =~ text
      end

      for anchor <- [
            "mobile-apps",
            "desktop-apps",
            "command-line-tools",
            "multiple-cli-targets",
            "client-and-server-compatibility"
          ] do
        assert Enum.any?(page.headings, &(&1.id == anchor))
      end

      refute page.markdown =~ "monitorPreviewUpdates"
      refute page.markdown =~ "tuist run {url} -- --help"
      refute page.markdown =~ "x-tuist-preview-capabilities"
      refute page.markdown =~ "cli_previews"

      cli = Docs.get_page("/en/guides/features/previews/run/cli")
      assert cli.markdown =~ "tuist run {url} -- --help"
      assert cli.markdown =~ "Child arguments are excluded from Tuist command analytics"
      assert cli.markdown =~ "CLI distributions remain in Tuist's local `previews` cache"
      assert cli.markdown =~ "returns the executable's exit status"
    end

    test "Gradle previews document explicit native publication separately from CLI sharing" do
      page = Docs.get_page("/en/guides/features/previews/gradle")

      assert page.markdown =~ "./gradlew :app:tuistShareDebug --track nightly"
      assert page.markdown =~ "Ordinary `assemble`, `build`, and test tasks never publish"
      assert page.markdown =~ "./gradlew :app:tuistShareMainDebug"
      assert page.markdown =~ "`cpp-application` or `swift-application`"
      assert page.markdown =~ "requires authentication"
      assert page.markdown =~ "split APKs are rejected"
      assert page.markdown =~ "## Share an existing APK"
      assert page.markdown =~ "tuist share app/build/outputs/apk/debug/app-debug.apk"
      refute page.markdown =~ "monitorPreviewUpdates"
    end

    test "Xcode publication links to independent companion guides with complete Swift SDK instructions" do
      page = Docs.get_page("/en/guides/features/previews/xcode")

      for anchor <- [
            "release-notes",
            "preview-metadata-compatibility",
            "pullmerge-request-comments",
            "automations"
          ] do
        assert Enum.any?(page.headings, &(&1.id == anchor))
      end

      assert page.markdown =~ "--release-notes"
      assert page.markdown =~ "10,000 characters"
      assert page.markdown =~ "can't overwrite or clear existing ones"
      assert page.markdown =~ "tuist share --json"
      assert page.markdown =~ "qrCodeURL"
      assert page.markdown =~ "/guides/features/previews/run/macos"
      assert page.markdown =~ "/guides/features/previews/run/ios"
      refute page.markdown =~ "monitorPreviewUpdates"

      macos = Docs.get_page("/en/guides/features/previews/run/macos")
      assert macos.markdown =~ "brew install --cask tuist/tuist/tuist"
      assert macos.markdown =~ "falls back to paginated history"

      ios = Docs.get_page("/en/guides/features/previews/run/ios")

      for anchor <- [
            "in-app-update-notifications",
            "sdk-installation",
            "sdk-monitor-updates",
            "sdk-single-check",
            "sdk-stop-monitoring"
          ] do
        assert Enum.any?(ios.headings, &(&1.id == anchor))
      end

      assert ios.markdown =~ "monitorPreviewUpdates"
      assert ios.markdown =~ "sdk.checkForUpdate()"
      assert ios.markdown =~ "task.cancel()"
      assert ios.markdown =~ "disabled on simulators and App Store builds"
      assert ios.markdown =~ "browse previews without filtering on older servers"
      refute ios.markdown =~ "/api/projects/"
    end

    test "workload authentication documents account-wide access and shared-provider trust boundaries" do
      guide = Docs.get_page("/en/guides/server/authentication").markdown
      assert guide =~ "only the `ci` scope group and covers all current and future projects"
      assert guide =~ "without granting project creation, project administration, runner administration"
      assert guide =~ "bind the policy to your organization or tenant"
      assert guide =~ "not only `ref`"
      assert guide =~ "cache poisoning"
      assert guide =~ "upgrade every serving Tuist server replica before configuring workload identities"
      assert guide =~ "Deleting a policy does not immediately revoke those tokens"
      assert guide =~ "access tokens that were already issued remain valid until they expire"
      refute guide =~ "projects explicitly selected"
    end

    test "cache documentation exposes Rust with its experimental qualification" do
      index = Docs.get_page("/en/index").markdown
      assert index =~ "supported_for=\"apple,gradle,bazel,elixir,rust,struo\""
      assert index =~ "Rust's experimental compilation cache"

      cache = Docs.get_page("/en/guides/features/cache").markdown
      assert cache =~ "Rust cache (experimental)"
      assert cache =~ "supported_for=\"rust\""
      assert cache =~ "/guides/features/cache/rust"

      assert Docs.get_page("/en/guides/features/cache/rust").markdown =~
               "/guides/features/build-insights/rust#cache-measurements"

      rust_cache = Docs.get_page("/en/guides/features/cache/rust")
      assert rust_cache.description =~ "Experimental"
      assert rust_cache.description =~ "same-machine"
      assert rust_cache.description =~ "Cross-machine reuse is not supported"

      guide = Docs.get_page("/en/guides/features/build-insights/rust").markdown
      assert guide =~ "{#cache-measurements}"
      assert guide =~ "qualified on Apple silicon Macs"
      assert guide =~ "checkouts at different paths on the same machine"
      refute guide =~ "compatible cache runtime"
      refute guide =~ "verification detects"
    end

    test "loads the per-build-system Get Started pages with the agent prompt and prerequisites" do
      pages = [
        "/en/guides/get-started/existing-xcode-project",
        "/en/guides/get-started/generated-xcode-project",
        "/en/guides/get-started/gradle-project",
        "/en/guides/get-started/elixir-project",
        "/en/guides/get-started/rust-project",
        "/en/guides/get-started/bazel-project"
      ]

      for slug <- pages do
        page = Docs.get_page(slug)

        refute is_nil(page), "missing page: #{slug}"
        assert page.markdown =~ "[Agent prompt]"
        assert page.markdown =~ "## Prerequisites"
      end

      for slug <- ["/en/guides/get-started/elixir-project", "/en/guides/install-hex-package"] do
        assert Docs.get_page(slug).markdown =~ ~s({:tuist_ex, "~> 1.1", runtime: false})
      end
    end

    test "Rust guides document plain Cargo reporting and supported boundaries" do
      for path <- ["build-insights", "test-insights", "test-insights/flaky-tests"] do
        page = Docs.get_page("/en/guides/features/" <> path <> "/rust")
        assert page
        assert page.title =~ "Rust"
        assert page.markdown =~ "tuist cargo"
        assert page.markdown =~ "> [!IMPORTANT]\n> **Requirements**"
        refute Regex.match?(~r/^> \[![A-Z]+\] [A-Z][A-Z ]+\??$/m, page.markdown)
        assert Docs.get_page("/en/guides/features/" <> path).markdown =~ path <> "/rust"
      end

      getting_started = Docs.get_page("/en/guides/get-started/rust-project").markdown
      assert getting_started =~ "[!TIP] Coding agents"
      assert getting_started =~ "tuist cargo test --workspace"
      assert getting_started =~ "tuist cargo test --doc"
      refute getting_started =~ "## Test sharding"
      refute getting_started =~ "test-build"
      refute getting_started =~ "## Coverage and selective testing"
      refute getting_started =~ "compiler-invocation timings"
      sharding = Docs.get_page("/en/guides/features/test-sharding/rust").markdown
      assert sharding =~ "tuist cargo test -p store --no-run --shard-max 4"
      assert sharding =~ "TUIST_SHARD_PLAN_ID=<plan-id> TUIST_SHARD_INDEX=0 tuist cargo test -p store"
      assert sharding =~ "Multi-package sharding is not supported"
      assert sharding =~ "target-level sharding, not build-once distribution"
      refute sharding =~ "test-build"
      assert Docs.get_page("/en/guides/features/test-sharding").markdown =~ "test-sharding/rust"
      tests = Docs.get_page("/en/guides/features/test-insights/rust").markdown
      assert tests =~ "unit tests, integration tests, and doctests"
      assert tests =~ "tuist cargo test --doc"
      assert tests =~ "excluded from per-case duration histories"
      refute tests =~ "stale, or oversized report"
      flaky = Docs.get_page("/en/guides/features/test-insights/flaky-tests/rust").markdown

      for heading <- [
            "How flaky detection works",
            "Managing flaky tests",
            "Quarantining flaky tests",
            "Stress-testing new tests",
            "Slack notifications"
          ] do
        assert flaky =~ "## #{heading}"
      end

      assert flaky =~ "Cargo does not automatically retry failed tests"
      assert flaky =~ "CI runs on the same commit"
      assert flaky =~ "**Muted** tests still run and report their actual results"
      assert flaky =~ "**Skipped** tests are excluded from execution and reported as quarantined skips"
      assert flaky =~ "Skip quarantine requires one selected package"
      assert flaky =~ "TUIST_TEST_SKIP_QUARANTINE=1 tuist cargo test --workspace"
      refute flaky =~ "Quarantine boundaries"
    end

    test "English documentation does not mention alternative Rust test runners" do
      paths = :tuist |> Application.app_dir("priv/docs/en/**/*.md") |> Path.wildcard()
      refute paths == []

      for path <- paths do
        refute Regex.match?(~r/nextest|nexttest|nexte\.st/i, File.read!(path)),
               "unexpected test-runner mention in #{path}"
      end
    end

    test "supports index aliases" do
      root_page = Docs.get_page("/en/index")
      selective_testing_page = Docs.get_page("/en/guides/features/selective-testing/index")

      assert root_page.slug == "/en"
      assert selective_testing_page.slug == "/en/guides/features/selective-testing"
      assert selective_testing_page.source_path == "en/guides/features/selective-testing/index.md"
    end

    @tag :locale
    test "current translations take precedence over obsolete pages at the same URL" do
      for locale <- ~w(es ja ko ru yue_Hant zh_Hans zh_Hant) do
        page = Docs.get_page("/#{locale}/guides/features/selective-testing")

        assert page.source_path == "#{locale}/guides/features/selective-testing/index.md"
      end
    end

    test "loads static CLI documentation pages" do
      stub(CLI, :get_page, fn
        "/en/cli/debugging" ->
          %Page{
            slug: "/en/cli/debugging",
            title: "Debugging",
            body: "Debugging",
            source_path: "test://cli/debugging"
          }

        _slug ->
          nil
      end)

      page = Docs.get_page("/en/cli/debugging")
      assert page.slug == "/en/cli/debugging"
      assert page.title == "Debugging"
    end

    test "excludes manifest reference generated docs" do
      assert is_nil(Docs.get_page("/en/references/project-description/structs/project"))
    end

    test "extracts headings from documentation pages" do
      page = Docs.get_page("/en/guides/install-tuist")

      assert is_list(page.headings)
      assert [_ | _] = page.headings

      assert Enum.all?(page.headings, fn h ->
               Map.has_key?(h, :level) and Map.has_key?(h, :text) and Map.has_key?(h, :id)
             end)

      assert Enum.all?(page.headings, fn h -> h.level in [2, 3, 4] end)
    end

    test "compiles localized_link components into body template" do
      migration_page = Docs.get_page("/en/references/migrations/from-v3-to-v4")

      assert migration_page.body_template
      assert migration_page.body =~ "localized_link"
    end

    test "self-hosting documents independent insights and cache access with shared setup" do
      page = Docs.get_page("/en/guides/server/self-host/server")

      assert page.markdown =~ "TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS=true"
      assert page.markdown =~ "TUIST_NETWORK_TRUSTED_CACHE_ACCESS=true"
      assert page.markdown =~ "no client opt-in is needed"
      assert page.markdown =~ "does not follow redirects"
      assert page.markdown =~ "Upgrade every server and Kura replica before upgrading clients"
      assert page.markdown =~ "Older tools can delete credentials"
      assert page.markdown =~ "omit Git origins from unsigned reports"
      assert page.markdown =~ "Keep Kura authentication enabled"
      assert page.markdown =~ "across all accounts and projects, including private projects"
      assert page.markdown =~ "restart **every relevant server replica**"
      assert page.markdown =~ "within 60 seconds"
      assert page.markdown =~ "dashboard and administration still require authentication"
      refute page.markdown =~ "TUIST_NETWORK_TRUSTED_PUBLISHING=true"

      assert Enum.any?(page.headings, &(&1.id == "network-trusted-access"))
      assert page.body =~ ~s(id="network-trusted-report-publishing")
      assert page.body =~ ~s(id="network-trusted-cache-access")
    end

    test "wraps Markdown tables in a scroll container" do
      page = Docs.get_page("/en/guides/server/self-host/server")

      assert page.body =~ ~s(<div id="docs-markdown-table-0" class="noora-table" phx-hook="NooraTable">)
      assert page.body =~ ~s(<div data-part="scroll-container"><table>)

      assert page.body =~
               ~s(<div data-part="scrollbar" aria-hidden="true"><div data-part="scrollbar-content"></div></div>)

      assert page.body =~
               ~s(<div data-part="overlay-scrollbar" aria-hidden="true"><div data-part="overlay-thumb"></div></div>)
    end

    test "renders the compatibility matrix from the canonical ClickHouse version" do
      page = Docs.get_page("/en/guides/server/self-host/server")

      version = Regex.escape(ClickHouseVersions.minimum_supported_version())

      assert page.body =~ ~r/<td>ClickHouse<\/td>\s*<td>#{version}<\/td>/
    end

    test "does not cache missing pages" do
      slug = "/en/guides/does-not-exist-#{System.unique_integer([:positive])}"

      assert Docs.get_page(slug) == nil

      cache_state = :sys.get_state(Cache)
      refute Map.has_key?(cache_state.values, {:page, slug})
    end
  end

  describe "get_page/2" do
    test "loads an English documentation page from locale and path segments" do
      page = Docs.get_page("en", ["guides", "install-tuist"])

      assert page.slug == "/en/guides/install-tuist"
      assert page.title == "Install Tuist"
      assert page.markdown =~ "# Install Tuist"
    end

    test "returns nil when the docs page does not exist" do
      assert Docs.get_page("en", ["guides", "does-not-exist"]) == nil
    end
  end
end
