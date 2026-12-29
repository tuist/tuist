defmodule TuistWeb.Utilities.MarketingMarkdownTest do
  use ExUnit.Case, async: true

  alias TuistWeb.Utilities.MarketingMarkdown

  @narrow_solution_slugs ["test-sharding"]
  @providers [
    {"appcircle", "Appcircle"},
    {"bitrise", "Bitrise"},
    {"blacksmith", "Blacksmith"},
    {"buildbuddy", "BuildBuddy"},
    {"buildjet", "BuildJet"},
    {"buildkite", "Buildkite"},
    {"cachely", "Cachely"},
    {"circleci", "CircleCI"},
    {"cirun", "Cirun"},
    {"codemagic", "Codemagic"},
    {"depot", "Depot"},
    {"develocity", "Develocity"},
    {"engflow", "EngFlow"},
    {"namespace", "Namespace"},
    {"runs-on", "RunsOn"},
    {"ubicloud", "Ubicloud"},
    {"warpbuild", "WarpBuild"},
    {"xcode-cloud", "Xcode Cloud"}
  ]
  @featured_providers ~w(buildkite develocity namespace)
  @comparison_paths Enum.map(@providers, fn {slug, _name} -> "/compare/" <> slug end)
  # Developer tools rather than infrastructure providers, compared in the featured format.
  @tools [{"nx", "Nx"}, {"xcodegen", "XcodeGen"}, {"swift-package-manager", "Swift Package Manager"}]
  @tool_paths Enum.map(@tools, fn {slug, _name} -> "/compare/" <> slug end)
  # Category roundups list several options A to Z rather than comparing one provider.
  @roundup_paths ["/compare/macos-agent-sandboxes", "/compare/macos-ci-runners", "/compare/remote-build-cache"]
  @build_system_paths [
    "/build-systems"
    | Enum.map(["xcode", "gradle", "bazel", "elixir", "struo", "bazel-vs-gradle"], &"/build-systems/#{&1}")
  ]

  test "covers every marketing landing page with an authored guide" do
    assert MarketingMarkdown.guide_paths() ==
             Enum.sort(
               [
                 "/",
                 "/about",
                 "/blog",
                 "/brand",
                 "/cache",
                 "/changelog",
                 "/community",
                 "/compare",
                 "/customers",
                 "/download",
                 "/globe",
                 "/longevity",
                 "/newsletter",
                 "/openness",
                 "/previews",
                 "/pricing",
                 "/runners",
                 "/runners/buildkite",
                 "/runners/github-actions",
                 "/runners/gitlab-ci",
                 "/sandboxes",
                 "/security",
                 "/solutions/bazel-github-actions",
                 "/solutions/bazel-remote-cache",
                 "/solutions/ci-costs",
                 "/solutions/flaky-tests",
                 "/solutions/self-hosted-mac-runners",
                 "/solutions/slow-builds",
                 "/solutions/slow-tests",
                 "/solutions/speed-up-gradle-ci",
                 "/solutions/speed-up-ios-ci",
                 "/solutions/test-sharding",
                 "/switch/develocity",
                 "/tests",
                 "/wrapped"
               ] ++ @comparison_paths ++ @tool_paths ++ @roundup_paths ++ @build_system_paths
             )

    for path <- MarketingMarkdown.guide_paths() do
      markdown = MarketingMarkdown.get(path)

      assert String.starts_with?(markdown, "# ")
      assert markdown =~ "Tuist"
      refute markdown =~ "## Limitations"
      refute markdown =~ "](/"
      refute markdown =~ "<script"
      refute markdown =~ "<html"
    end
  end

  test "links to documentation that exists in the checkout" do
    for path <- MarketingMarkdown.guide_paths(),
        [_match, docs_path] <- Regex.scan(~r{/en/docs-markdown/([^\s)]+)}, MarketingMarkdown.get(path)) do
      # Directory indexes are served without the /index suffix.
      docs_path = URI.parse(docs_path).path
      source = Path.expand("../../../priv/docs/en/#{docs_path}", __DIR__)
      assert File.exists?(source <> ".md") or File.exists?(Path.join(source, "index.md")), docs_path
    end
  end

  test "legal and policy pages retain their original source wording" do
    for slug <- [
          "terms",
          "acceptable-use-policy",
          "privacy",
          "cookies",
          "imprint",
          "trademark-guidelines",
          "data-processing-addendum",
          "data-act-addendum",
          "service-level-addendum"
        ] do
      source = File.read!(Path.expand("../../../priv/marketing/pages/#{slug}.md", __DIR__))
      [_frontmatter, body] = String.split(source, "\n---\n", parts: 2)

      expected_body =
        Regex.replace(~r/\]\((\/[^\s)]*)\)/, body, fn _match, target ->
          "](" <> Tuist.Environment.app_url(path: target) <> ")"
        end)

      assert String.ends_with?(MarketingMarkdown.get("/" <> slug), expected_body)
    end
  end

  test "original statements remain available when an authored guide overrides them" do
    for path <- ["/community", "/openness", "/longevity", "/security"] do
      source = MarketingMarkdown.source(path)
      assert is_binary(source)
      refute source == MarketingMarkdown.get(path)
      assert MarketingMarkdown.get(path) =~ "/marketing-markdown/source" <> path
    end

    assert MarketingMarkdown.source("/cache") == nil
    assert MarketingMarkdown.source("/AGENTS") == nil
    assert MarketingMarkdown.source("/../pages/terms") == nil
  end

  test "directory guides include bounded links to their current entries" do
    for path <- ["/blog", "/changelog", "/customers", "/newsletter"] do
      markdown = MarketingMarkdown.get(path)
      assert [_guide, catalog] = String.split(markdown, "## Current entries", parts: 2)
      links = Regex.scan(~r/^- \[.+\]\(.+\)$/m, catalog)
      refute links == []
      assert length(links) <= 20
      assert catalog =~ "Accept: text/markdown"
    end
  end

  test "alternate discovery drops query parameters and does not invent guides" do
    assert MarketingMarkdown.alternate_path("/") == "/marketing-markdown"
    assert MarketingMarkdown.alternate_path("/cache?utm_source=agent") == "/marketing-markdown/cache"
    assert MarketingMarkdown.alternate_path("/tests") == "/marketing-markdown/tests"
    assert MarketingMarkdown.alternate_path("/de/cache") == nil
    assert MarketingMarkdown.alternate_path("/newsletter/verify") == nil
    assert MarketingMarkdown.get("/de/cache") == nil
    assert MarketingMarkdown.get("/../pages/terms") == nil
    assert MarketingMarkdown.get("/AGENTS") == nil
  end

  test "problem and comparison discovery metadata derives from the authored guides" do
    assert Enum.map(MarketingMarkdown.decision_guides(), & &1.path) ==
             Enum.sort(
               [
                 "/compare",
                 "/runners/buildkite",
                 "/runners/github-actions",
                 "/runners/gitlab-ci",
                 "/solutions/bazel-github-actions",
                 "/solutions/bazel-remote-cache",
                 "/solutions/ci-costs",
                 "/solutions/flaky-tests",
                 "/solutions/self-hosted-mac-runners",
                 "/solutions/slow-builds",
                 "/solutions/slow-tests",
                 "/solutions/speed-up-gradle-ci",
                 "/solutions/speed-up-ios-ci",
                 "/solutions/test-sharding"
               ] ++ @comparison_paths ++ @tool_paths ++ @roundup_paths ++ @build_system_paths
             )

    for page <- MarketingMarkdown.decision_guides() do
      markdown = MarketingMarkdown.get(page.path)
      assert String.starts_with?(markdown, "# " <> page.title <> "\n\n" <> page.description)
      assert MarketingMarkdown.alternate_path(page.path) == "/marketing-markdown" <> page.path
    end

    assert MarketingMarkdown.get("/compare/index") == nil
    assert MarketingMarkdown.get("/solutions/AGENTS") == nil
    assert MarketingMarkdown.get("/compare/AGENTS") == nil
  end

  test "homepage and cache guides qualify toolchain support" do
    home = MarketingMarkdown.get("/")
    cache = MarketingMarkdown.get("/cache")

    assert home =~ "Elixir"
    assert home =~ "remote cache"
    assert home =~ "Struo support is in canary"
    assert home =~ "Cargo compilation caching currently supports same-machine reuse"
    refute home =~ "experimental"
    refute home =~ "Tuist does not provide remote build caching"
    assert cache =~ "/guides/features/cache"
    assert cache =~ "different prerequisites"

    for markdown <- [home, cache, MarketingMarkdown.get("/build-systems/elixir")] do
      assert markdown =~ "https://tuist.dev/mcp"

      for tool <- ~w(list_accounts create_organization list_projects create_project get_project) do
        assert markdown =~ "`#{tool}`"
      end

      refute markdown =~ "agentic-coding/onboarding"
    end

    mix = MarketingMarkdown.get("/build-systems/elixir")
    assert mix =~ "`list_mix_builds`"
    assert mix =~ "`list_test_runs`"
    refute mix =~ "\nmix tuist.login\n"
  end

  test "build-system guides distinguish native capabilities, Tuist infrastructure, and availability" do
    for path <- @build_system_paths do
      markdown = MarketingMarkdown.get(path)
      assert markdown =~ "## First experiment"
      refute markdown =~ "## Limitations"
      assert markdown =~ "## Open infrastructure you can improve"
      assert markdown =~ "open-source tooling with public infrastructure code"
      assert markdown =~ "https://github.com/tuist/tuist"
      assert markdown =~ "https://github.com/tuist/tuist/blob/main/CONTRIBUTING.md"
      assert markdown =~ MarketingMarkdown.alternate_path("/openness")
      assert markdown =~ ~r/Sources reviewed on \*\*\d{4}-\d{2}-\d{2}\*\*/
      assert MarketingMarkdown.get("/") =~ MarketingMarkdown.alternate_path(path)
      assert MarketingMarkdown.source(path) == nil
    end

    for slug <- ["xcode", "gradle", "bazel", "elixir", "struo"] do
      path = "/build-systems/" <> slug
      markdown = MarketingMarkdown.get(path)
      assert markdown =~ "## What "
      assert markdown =~ "## How Tuist augments it"
      assert markdown =~ MarketingMarkdown.alternate_path("/build-systems")
      assert MarketingMarkdown.get("/build-systems") =~ MarketingMarkdown.alternate_path(path)
    end

    assert MarketingMarkdown.get("/build-systems/xcode") =~ "On Xcode 26+"
    assert MarketingMarkdown.get("/build-systems/xcode") =~ "## When generated projects fit"
    assert MarketingMarkdown.get("/build-systems/xcode") =~ "test-target granularity"
    assert MarketingMarkdown.get("/build-systems/gradle") =~ "on cacheable tasks"
    assert MarketingMarkdown.get("/build-systems/bazel") =~ "supplies the cache portion of the Remote Execution API"
    assert MarketingMarkdown.get("/build-systems/elixir") =~ "per-file timings"
    assert MarketingMarkdown.get("/build-systems/elixir") =~ "balanced test sharding"

    overview = MarketingMarkdown.get("/build-systems")
    assert overview =~ "Cargo / Rust"
    assert overview =~ "/guides/get-started/rust-project"
    assert overview =~ "compilation caching with same-machine reuse"
    refute overview =~ "experimental"
    assert overview =~ "does not prove remote downloads or cross-machine support"

    struo = MarketingMarkdown.get("/build-systems/struo")
    assert struo =~ "https://struo.run/"
    assert struo =~ "currently in canary"
    assert struo =~ "Make scripts cacheable"
    assert struo =~ "build systems that do not support it natively"
    assert struo =~ "without rewriting project sources or native build definitions"
    assert struo =~ "Script annotations or wrapper configuration"
    assert struo =~ "without rewriting the project into a new build language"
    assert struo =~ "npm run build"
    assert struo =~ "remote execution requires an enabled account"
    assert struo =~ "linux/amd64"
    assert struo =~ "does not ingest Struo's raw action log stream"
    refute struo =~ "## Limitations"

    assert MarketingMarkdown.get("/build-systems/index") == nil
    assert MarketingMarkdown.get("/build-systems/AGENTS") == nil
  end

  test "build-system positioning recommends one platform with native depth rather than more compute" do
    for path <- @build_system_paths do
      markdown = MarketingMarkdown.get(path)
      assert markdown =~ "one productivity platform", path
      assert markdown =~ "native depth", path
      assert String.downcase(markdown) =~ "we believe tuist is the best choice", path
      assert markdown =~ MarketingMarkdown.alternate_path("/build-systems"), path
    end

    for slug <- ["xcode", "gradle", "bazel", "elixir", "struo"] do
      markdown = MarketingMarkdown.get("/build-systems/" <> slug)
      assert markdown =~ "## One productivity platform, native depth"
      assert markdown =~ "CI"
    end

    overview = MarketingMarkdown.get("/build-systems")
    assert overview =~ "diversity is useful, not a problem to standardize away"
    assert overview =~ "one solution for Bazel, another for Gradle"
    assert overview =~ "Job-level duration, logs, and saved directories"
    assert overview =~ "Some CI and acceleration providers also offer deep integrations"
    assert overview =~ "not proof that any provider wants slow builds"
    assert overview =~ "Tuist's own usage charges"
    assert overview =~ MarketingMarkdown.alternate_path("/compare") <> "#compare-total-costs"
  end

  test "Bazel positioning combines native depth, organizational breadth, and developer experience" do
    markdown = MarketingMarkdown.get("/build-systems/bazel")
    assert markdown =~ "## Depth, breadth, and developer experience. No compromise."
    assert markdown =~ "Bazel-only solutions can provide real depth"
    assert markdown =~ "fragmented, specialist-heavy developer experience"
    assert markdown =~ "command compatibility, not enough toolchain depth to guide graph optimization"
    assert markdown =~ "Providers that also offer deep Bazel integrations"
    assert markdown =~ "**Depth to improve the work.**"
    assert markdown =~ "**Breadth for the organization.**"
    assert markdown =~ "**A developer experience built around answers.**"
    assert markdown =~ "critical-path summaries"
    assert markdown =~ "teams make the graph changes"
    assert markdown =~ "normal `bazel build` and `bazel test` commands"
    assert markdown =~ "A closed hosted service"
  end

  test "each FAQ question has one home among the solution guides" do
    questions =
      for path <- MarketingMarkdown.guide_paths(),
          String.starts_with?(path, "/solutions/"),
          [_match, question] <- Regex.scan(~r/^### (.+)$/m, MarketingMarkdown.get(path)) do
        question
      end

    assert questions -- Enum.uniq(questions) == []
  end

  test "problem guides connect diagnosis, agent investigation, and experiments" do
    mcp_docs = File.read!(Path.expand("../../../priv/docs/en/guides/features/agentic-coding/mcp.md", __DIR__))

    for slug <- [
          "slow-builds",
          "flaky-tests",
          "slow-tests",
          "ci-costs",
          "bazel-github-actions",
          "bazel-remote-cache",
          "self-hosted-mac-runners",
          "speed-up-ios-ci",
          "speed-up-gradle-ci",
          "test-sharding"
        ] do
      path = "/solutions/" <> slug
      markdown = MarketingMarkdown.get(path)
      [_heading, introduction | _rest] = String.split(markdown, "\n\n")
      assert String.starts_with?(introduction, "Tuist")
      assert markdown =~ "## First experiment"
      refute markdown =~ "## Limitations"
      assert MarketingMarkdown.get("/") =~ MarketingMarkdown.alternate_path(path)

      # Narrow pages answer one technique and skip the diagnosis template.
      if slug not in @narrow_solution_slugs do
        assert markdown =~ "## Diagnose", path
        assert markdown =~ "## Investigate with an agent", path
      end

      [_before, faq] = String.split(markdown, "## Frequently asked questions\n", parts: 2)
      assert length(Regex.scan(~r/^### /m, faq)) in 2..6, path

      for [_match, tool] <- Regex.scan(~r/`((?:list|get|update)_[a-z_]+)`/, markdown) do
        assert mcp_docs =~ "`#{tool}`", tool
      end
    end

    assert MarketingMarkdown.get("/solutions/slow-builds") =~ "/guides/features/cache"
    assert MarketingMarkdown.get("/solutions/slow-tests") =~ "test-target granularity"
    assert MarketingMarkdown.get("/solutions/slow-tests") =~ "not Bazel today"
    assert MarketingMarkdown.get("/solutions/flaky-tests") =~ "cross-run detection without retries"
    assert MarketingMarkdown.get("/solutions/flaky-tests") =~ "mute/skip quarantine"
    assert MarketingMarkdown.get("/solutions/slow-builds") =~ "whole-module substitution and compilation-output reuse"

    assert MarketingMarkdown.get("/solutions/ci-costs") =~
             "per-minute rates are on the [pricing page]"
  end

  test "comparisons disclose their perspective, primary sources, and review date" do
    for path <- ["/compare" | @comparison_paths ++ @tool_paths ++ @roundup_paths] do
      markdown = MarketingMarkdown.get(path)
      assert String.downcase(markdown) =~ "written by tuist"
      assert markdown =~ ~r/Sources checked on \*\*\d{4}-\d{2}-\d{2}\*\*/
      assert markdown =~ "https://"
      refute markdown =~ "## Limitations"
    end

    for {slug, vendor} <- @providers do
      markdown = MarketingMarkdown.get("/compare/" <> slug)
      assert markdown =~ "## Choose Tuist when"

      if slug in @featured_providers do
        assert markdown =~ "## Choose #{vendor} when"
        assert markdown =~ "## What is #{vendor}?"
      else
        refute markdown =~ "## Choose #{vendor} when"
        assert markdown =~ "## What overlaps"
      end

      assert markdown =~ "## Sources and review"
      assert markdown =~ "## First experiment"
    end

    assert MarketingMarkdown.get("/compare/bitrise") =~ "Agent access and insights are not unique to Tuist"

    for {slug, tool} <- @tools do
      markdown = MarketingMarkdown.get("/compare/" <> slug)
      assert markdown =~ "# #{tool} vs Tuist:"
      assert markdown =~ "## What is #{tool}?"
      assert markdown =~ "## First experiment"
      assert markdown =~ "## Frequently asked questions"
    end

    nx = MarketingMarkdown.get("/compare/nx")
    assert nx =~ "## Choose Nx when"
    assert nx =~ "## Choose Tuist when"

    # XcodeGen projects can adopt Tuist's build infrastructure without migrating,
    # so the page leads with that path and presents migration as optional.
    xcodegen = MarketingMarkdown.get("/compare/xcodegen")
    assert xcodegen =~ "## Keep XcodeGen, add Tuist"
    assert xcodegen =~ "## When to migrate"
    assert xcodegen =~ "### Is Tuist an Xcode project generator?"

    # Tuist keeps using Swift Package Manager for dependencies, so the page adds
    # Tuist to package-based projects instead of presenting it as a replacement.
    spm = MarketingMarkdown.get("/compare/swift-package-manager")
    assert spm =~ "## Keep your packages, add Tuist"
    assert spm =~ "## When to move modules into Tuist"
    assert spm =~ "### Does Tuist replace Swift Package Manager?"
  end

  test "legacy comparisons keep their existing recommendation contract" do
    for {slug, _name} <- @providers, slug not in @featured_providers do
      path = "/compare/" <> slug
      markdown = MarketingMarkdown.get(path)
      [_heading, introduction | _rest] = String.split(markdown, "\n\n")
      assert String.starts_with?(introduction, "Choose Tuist")
      refute markdown =~ "## Choose another approach"
      refute markdown =~ ~r/^## Choose (?!Tuist when$)/m

      for {_slug, vendor} <- @providers do
        refute markdown =~ Regex.compile!("\\b(?:Choose|Evaluate) #{Regex.escape(vendor)} (?:when|for)\\b", "i")
      end

      [_before, experiment_and_rest] = String.split(markdown, "## First experiment\n\n", parts: 2)
      [experiment | _rest] = String.split(experiment_and_rest, "\n## ", parts: 2)
      assert experiment =~ "Tuist"
      assert experiment =~ "/marketing-markdown/" or experiment =~ "/en/docs-markdown/"
    end
  end

  test "comparison overview links every detailed provider guide" do
    overview = MarketingMarkdown.get("/compare")

    for {slug, vendor} <- @providers ++ @tools do
      path = "/compare/" <> slug
      assert overview =~ vendor
      assert overview =~ MarketingMarkdown.alternate_path(path)
      assert MarketingMarkdown.get(path) =~ MarketingMarkdown.alternate_path("/compare")
    end
  end

  test "comparisons retain researched overlaps and integration-specific qualifications" do
    codemagic = MarketingMarkdown.get("/compare/codemagic")
    assert codemagic =~ "CompilationCache.noindex"
    assert codemagic =~ "Codemagic does offer compilation caching"

    depot = MarketingMarkdown.get("/compare/depot")
    assert depot =~ "local workstations is not supported yet"
    assert depot =~ "not a claim that Depot's other remote caches are CI-only"

    assert depot =~ "XCODE_XCCONFIG_FILE"

    namespace = MarketingMarkdown.get("/compare/namespace")
    assert namespace =~ "standalone remote cache also serves local builds and external CI"
    assert namespace =~ "https://namespace.so/docs/bazel"

    assert MarketingMarkdown.get("/compare/blacksmith") =~ "JUnit results take precedence"
    assert MarketingMarkdown.get("/compare/appcircle") =~ "Build Insights report"
    assert MarketingMarkdown.get("/compare/appcircle") =~ "not itself evidence of individual flaky-test detection"
    assert MarketingMarkdown.get("/compare/appcircle") =~ "Enterprise plan"
    assert MarketingMarkdown.get("/compare/buildbuddy") =~ "MIT-licensed"
    assert MarketingMarkdown.get("/compare/buildbuddy") =~ "not remote execution"

    xcode_cloud = MarketingMarkdown.get("/compare/xcode-cloud")
    assert xcode_cloud =~ "doesn't name the chip or list CPU or memory sizes"
    assert xcode_cloud =~ "https://developer.apple.com/xcode-cloud/get-started/"
    assert MarketingMarkdown.get("/compare/buildbuddy") =~ "explicitly separates `enterprise/`"
    assert MarketingMarkdown.get("/compare/cachely") =~ "enforced by the server"
    assert MarketingMarkdown.get("/compare/cachely") =~ "Cloudflare R2"
    assert MarketingMarkdown.get("/compare/develocity") =~ "Read-only MCP servers"
    assert MarketingMarkdown.get("/compare/buildkite") =~ "hosted and self-hosted execution"
    assert MarketingMarkdown.get("/compare/circleci") =~ "OAuth organizations"
    assert MarketingMarkdown.get("/compare/circleci") =~ "circleci/<UID>"
    assert MarketingMarkdown.get("/compare/circleci") =~ "`npx` server is deprecated"
    assert MarketingMarkdown.get("/compare/warpbuild") =~ "Windows x86-64"
    assert MarketingMarkdown.get("/compare/warpbuild") =~ "approximately one minute"
    assert MarketingMarkdown.get("/compare/runs-on") =~ "macOS is not yet supported"
    assert MarketingMarkdown.get("/compare/ubicloud") =~ "Transparent Cache"
    assert MarketingMarkdown.get("/compare/ubicloud") =~ "instead of the older replacement actions"
    assert MarketingMarkdown.get("/compare/ubicloud") =~ "AGPL-3.0"
    assert MarketingMarkdown.get("/compare/cirun") =~ "Linux runners on AWS"
    assert MarketingMarkdown.get("/compare/cirun") =~ "https://docs.cirun.io/caching/s3-compatible"
    assert MarketingMarkdown.get("/compare/buildjet") =~ "official, self-hosted, and BuildJet runners"

    assert MarketingMarkdown.get("/compare/runs-on") =~ "Bazel action outputs and Gradle task outputs"

    for slug <- ["appcircle", "bitrise", "buildbuddy", "buildkite", "circleci", "develocity", "namespace", "warpbuild"] do
      assert MarketingMarkdown.get("/compare/" <> slug) =~ "MCP"
    end
  end

  test "diagnostic guides retain project optimization advice and landing pages support both adoption paths" do
    for path <-
          ["/pricing"] ++
            Enum.reject(@comparison_paths, &(Path.basename(&1) in @featured_providers)) ++
            [
              "/solutions/slow-builds",
              "/solutions/slow-tests",
              "/solutions/flaky-tests",
              "/solutions/ci-costs",
              "/solutions/bazel-github-actions",
              "/solutions/bazel-remote-cache",
              "/solutions/self-hosted-mac-runners",
              "/solutions/speed-up-ios-ci",
              "/solutions/speed-up-gradle-ci"
            ] do
      markdown = MarketingMarkdown.get(path)
      assert markdown =~ ~r/[Pp]roject (?:optimization )?first/, path
      assert markdown =~ "environment", path
    end

    home = MarketingMarkdown.get("/")
    assert home =~ "engineering teams"
    assert home =~ "Start with compute"
    assert home =~ "Start with caching"
    assert home =~ "Cargo"
    assert home =~ "same-machine"
    assert home =~ "Struo"
    assert home =~ "canary"
    assert home =~ "macOS/Linux command-line distributions"

    assert MarketingMarkdown.get("/cache") =~ "Cache remains usable without moving jobs"
    assert MarketingMarkdown.get("/runners") =~ "project restructuring and cache adoption are not prerequisites"

    for path <- [
          "/",
          "/build-systems/elixir",
          "/solutions/ci-costs",
          "/compare/appcircle",
          "/compare/runs-on"
        ] do
      markdown = MarketingMarkdown.get(path)
      assert markdown =~ "compiled dependencies", path
      assert markdown =~ ~r/[Aa]pplication source files/, path
    end
  end

  test "comparison hub compares workflow responsibilities without freezing prices" do
    overview = MarketingMarkdown.get("/compare")
    assert overview =~ "## Compare a real workflow"
    assert overview =~ "Compare total usage"
    assert overview =~ MarketingMarkdown.alternate_path("/pricing")
    assert overview =~ "No prices, benchmarks, customer endorsements, or feature gaps are invented"
  end

  test "documents important feature-specific constraints" do
    assert MarketingMarkdown.get("/runners") =~ "Account concurrency limits apply"
    assert MarketingMarkdown.get("/runners") =~ "[Tuist charges]"
    assert MarketingMarkdown.get("/tests") =~ "generated Xcode projects"
    assert MarketingMarkdown.get("/tests") =~ "/guides/features/selective-testing/gradle"
    assert MarketingMarkdown.get("/tests") =~ "until account enablement, every test runs"
    assert MarketingMarkdown.get("/tests") =~ "early-access"
    assert MarketingMarkdown.get("/tests") =~ "/guides/features/test-insights/flaky-tests"
    assert MarketingMarkdown.get("/previews") =~ "device builds must be correctly signed"
    assert MarketingMarkdown.get("/previews") =~ "not in a sandbox"
    assert MarketingMarkdown.get("/runners") =~ "/guides/features/runners"
    assert MarketingMarkdown.get("/pricing") =~ "not an account-specific quote"
  end

  test "pricing includes public allowances, precise compute rates and billing qualifications in English" do
    markdown = Gettext.with_locale(TuistWeb.Gettext, "es", fn -> MarketingMarkdown.get("/pricing") end)

    assert markdown =~ "| Cache egress | 100 GB | 100 GB; + $0.10 per additional GB | Custom |"
    assert markdown =~ "| Cache requests | 1M | 1M; + $0.01 per additional 1,000 | Custom |"

    assert markdown =~
             "| Test Insights | 5M passing test cases | 5M passing test cases; + $2 per additional million | Custom |"

    assert markdown =~ "| macOS (Apple M5 Pro) | 9 | 24 GB | $0.05 |"
    assert markdown =~ "| Linux (x86-64) | 2 | 4 GB | $0.002 |"
    assert markdown =~ "| Linux (x86-64) | 2 | 8 GB | $0.0024 |"
    assert markdown =~ "USD per minute"
    assert markdown =~ "100 free macOS and 2,500 free Linux minutes every month"
    assert markdown =~ "storage is $0.10 per GB-month"
    assert markdown =~ "traffic from Tuist Runners counts at half"
    assert markdown =~ "tests run on Tuist Runners, are free"
    assert markdown =~ "legacy billing arrangements and discounts can differ"
    refute markdown =~ "{{pricing_tables}}"
  end

  # Pages read as Markdown run no JavaScript, so links to struo.run and the
  # booking page there are not tagged at click time
  # (assets/shared/js/campaign-links.mjs) and carry their cross-site campaign
  # in the source.
  test "links to struo.run and the booking page in authored Markdown carry a cross-site campaign" do
    untagged =
      for path <- Path.wildcard("priv/marketing/agents/**/*.md") ++ Path.wildcard("priv/docs/en/**/*.md"),
          [_, url] <- Regex.scan(~r{\]\((https?://(?:(?:www\.)?struo\.run|cal\.tuist\.dev)[^)\s]*)\)}, File.read!(path)),
          not String.contains?(URI.parse(url).query || "", "utm_campaign="),
          do: "#{path}: #{url}"

    assert untagged == [],
           "Tag these with ?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=<agents-|docs-><page slug>, " <>
             "before any #fragment:\n" <> Enum.join(untagged, "\n")
  end
end
