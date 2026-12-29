defmodule TuistWeb.Marketing.MarketingControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Plug.CSRFProtection.InvalidCSRFTokenError
  alias Tuist.Accounts
  alias Tuist.AppStore
  alias Tuist.Atlas.Email
  alias Tuist.GitHub.Releases
  alias Tuist.Marketing.Blog
  alias Tuist.Marketing.CacheGlobe
  alias Tuist.Marketing.Changelog
  alias Tuist.Marketing.Newsletter
  alias Tuist.Marketing.Stats
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.Marketing.Localization
  alias TuistWeb.RateLimit
  alias TuistWeb.Turnstile
  alias TuistWeb.Utilities.MarketingMarkdown

  @home_description "Tuist offers managed CI runners, coding agent sandboxes, build caching, and test insights for Xcode, Gradle, Bazel, and more."

  @iphone_user_agent "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"

  defp stub_latest_app_release do
    stub(Releases, :get_latest_app_release, fn ->
      %{
        published_at: Timex.format!(DateTime.utc_now(), "{ISO:Extended}"),
        name: "App 0.25.6",
        tag_name: "app@0.25.6",
        html_url: "https://github.com/tuist/tuist/releases/tag/app@0.25.6",
        assets: [
          %{
            name: "Tuist.dmg",
            browser_download_url: "https://github.com/tuist/tuist/releases/download/app@0.25.6/Tuist.dmg"
          }
        ]
      }
    end)
  end

  describe "GET /" do
    test "marketing responses do not advertise server software", %{conn: conn} do
      for method <- [:get, :head], path <- ["/", "/about", "/customers/delivery-hero"] do
        response = dispatch(conn, @endpoint, method, path)

        assert response.status == if(path == "/customers/delivery-hero", do: 302, else: 200)
        assert get_resp_header(response, "server") == []
        assert get_resp_header(response, "x-powered-by") == []
      end
    end

    test "includes agent discovery link headers on the homepage", %{conn: conn} do
      conn = get(conn, "/")

      assert html_response(conn, 200)
      assert [link_header] = get_resp_header(conn, "link")
      assert link_header =~ ~s(</.well-known/api-catalog>; rel="api-catalog")
      assert link_header =~ ~s(type="application/linkset+json")
      assert link_header =~ ~s(profile="https://www.rfc-editor.org/info/rfc9727")
      assert link_header =~ ~s(</api/spec>; rel="service-desc"; type="application/json")
      assert link_header =~ ~s(</api/docs>; rel="service-doc"; type="text/html")
    end

    test "shows today's cache download count linking to the globe page", %{conn: conn} do
      stub(Stats, :get_globe, fn ->
        Map.merge(CacheGlobe.empty(), %{
          downloads: 658_422,
          recent_downloads: 1_200,
          updated_at: "2026-10-13T12:00:00Z",
          observed_at: "2026-10-13T11:58:00Z",
          status: :available
        })
      end)

      html = conn |> get("/") |> html_response(200)

      assert [eyebrow] = html |> LazyHTML.from_document() |> LazyHTML.query("#home-hero-cache-count") |> Enum.to_list()
      assert LazyHTML.attribute(eyebrow, "href") == ["/globe"]
      assert LazyHTML.attribute(eyebrow, "data-recent-downloads") == ["1200"]
      assert LazyHTML.text(eyebrow) =~ "Cache download requests today:"
      assert LazyHTML.text(eyebrow) =~ "658,422"
    end

    test "renders the customer stories carousel with OpenAI's quote first", %{conn: conn} do
      html = conn |> get("/") |> html_response(200) |> LazyHTML.from_document()

      slides = html |> LazyHTML.query("#customers-carousel [data-part=slide]") |> Enum.to_list()

      assert Enum.flat_map(slides, &LazyHTML.attribute(&1, "data-company")) ==
               ["openai", "monzo", "toss", "trendyol", "monday", "delivery-hero"]

      assert [first | rest] = slides
      assert LazyHTML.attribute(first, "data-active") == ["true"]
      assert LazyHTML.attribute(first, "inert") == []
      assert Enum.all?(rest, &(LazyHTML.attribute(&1, "inert") != []))
      assert LazyHTML.text(first) =~ "Tuist has made a meaningful difference to developer productivity"
      assert LazyHTML.text(first) =~ "Eric Burke"
      assert first |> LazyHTML.query("a") |> Enum.count() == 0

      assert html |> LazyHTML.query("#customers-carousel a[href='/customers/monzo']") |> Enum.count() == 1

      assert html
             |> LazyHTML.query("#customers-carousel a[href^='https://deliveryhero.jobs/']")
             |> Enum.count() == 1

      tabs = html |> LazyHTML.query("#customers-carousel [role=tab]") |> Enum.to_list()

      assert Enum.flat_map(tabs, &LazyHTML.attribute(&1, "aria-label")) ==
               ["OpenAI", "Monzo", "Toss", "Trendyol", "monday.com", "Delivery Hero"]

      assert Enum.flat_map(tabs, &LazyHTML.attribute(&1, "aria-selected")) ==
               ["true", "false", "false", "false", "false", "false"]

      assert LazyHTML.attribute(first, "aria-labelledby") == ["customers-tab-openai"]
      assert first |> LazyHTML.query("[data-part=logo]") |> Enum.count() == 0

      # Only stories with a confirmed onboarding date show one; the rest show none.
      since =
        Map.new(slides, fn slide ->
          {hd(LazyHTML.attribute(slide, "data-company")), slide |> LazyHTML.query("[data-part=since]") |> LazyHTML.text()}
        end)

      assert since["monday"] =~ "Using Tuist since June 2022"
      assert since["trendyol"] =~ "Using Tuist since September 2023"
      refute since["monzo"] =~ "Using Tuist since"
      refute since["openai"] =~ "Using Tuist since"
    end

    test "omits the cache download count while the globe has no data", %{conn: conn} do
      stub(Stats, :get_globe, fn -> CacheGlobe.empty() end)

      html = conn |> get("/") |> html_response(200)

      refute html =~ "home-hero-cache-count"
    end

    test "describes the site and the product with structured data", %{conn: conn} do
      html = conn |> get("/") |> html_response(200)

      entries =
        ~r|<script[^>]*type="application/ld\+json"[^>]*>(.*?)</script>|s
        |> Regex.scan(html, capture: :all_but_first)
        |> Enum.map(fn [json] -> json |> String.trim() |> JSON.decode!() end)

      types = Enum.map(entries, &Map.get(&1, "@type"))
      assert "Organization" in types
      assert "WebSite" in types
      assert "SoftwareApplication" in types

      for entry <- Enum.filter(entries, &(&1["@type"] in ["Organization", "SoftwareApplication"])) do
        assert entry["description"] == @home_description
      end

      document = Floki.parse_document!(html)

      for selector <- [
            ~s(meta[name="description"]),
            ~s(meta[property="og:description"]),
            ~s(meta[name="twitter:description"])
          ] do
        assert Floki.attribute(document, selector, "content") == [@home_description]
      end
    end

    test "gives the homepage a descriptive title and a single h1", %{conn: conn} do
      html = conn |> get("/") |> html_response(200)

      assert html =~ "Tuist — Faster builds and reliable tests for every build system"
      assert length(Regex.scan(~r|<h1[\s>]|, html)) == 1
    end

    @tag :locale
    test "links the dismissible homepage banner title to the English-only Wrapped recap", %{conn: conn} do
      for path <- ["/", "/ko"] do
        document = conn |> get(path) |> html_response(200) |> Floki.parse_document!()
        banner = Floki.find(document, "#home-wrapped-banner")
        assert Floki.attribute(banner, ~s(a[data-part="title"]), "href") == ["/wrapped"]
        assert [_] = Floki.find(banner, "button.noora-dismiss-icon")
        assert [_] = Floki.find(document, "#home-wrapped-banner + #marketing-navbar-root")
      end
    end

    test "links to the runners guide followed by the sandboxes page", %{conn: conn} do
      document = conn |> get("/") |> html_response(200) |> Floki.parse_document!()
      link = Floki.find(document, ~s([data-part="compute"] a))

      assert Floki.attribute(link, "href") == ["/en/docs/guides/features/runners"]
      assert link |> Floki.text() |> String.trim() == "Learn more"

      sandboxes = Floki.find(document, ~s([data-part="compute"] + [data-part="sandboxes"]))
      assert Floki.attribute(sandboxes, "a", "href") == ["/sandboxes"]
      assert sandboxes |> Floki.find("a") |> Floki.text() |> String.trim() == "Learn more"
    end

    test "preserves signup and contact actions in the homepage hero", %{conn: conn} do
      document = conn |> get("/") |> html_response(200) |> Floki.parse_document!()
      actions = Floki.find(document, ~s([data-part="actions"][aria-labelledby="hero-title"]))

      assert Floki.attribute(actions, "a", "href") == [
               "/users/register",
               "https://cal.tuist.dev/team/tuist/tuist?overlayCalendar=true"
             ]

      assert actions |> Floki.find("a") |> Enum.map(&(&1 |> Floki.text() |> String.trim())) ==
               ["Get started", "Talk to us"]
    end

    test "links the get started CTA to the docs", %{conn: conn} do
      html = conn |> get("/") |> html_response(200)
      document = Floki.parse_document!(html)

      assert Floki.attribute(document, ~s([data-part="cta"] a[data-variant="primary"]), "href") ==
               ["https://tuist.dev/en/docs/"]
    end

    test "rejects requests that only accept JSON as not acceptable", %{conn: conn} do
      assert_error_sent 406, fn ->
        conn
        |> put_req_header("accept", "application/json")
        |> get("/")
      end
    end
  end

  describe "marketing languages" do
    @describetag :locale

    test "deep links select their language regardless of browser or session preferences", %{conn: conn} do
      for {path, language, direction} <- [
            {"/about", "en", "ltr"},
            {"/zh_Hans", "zh-Hans", "ltr"},
            {"/ja", "ja", "ltr"},
            {"/ar", "ar", "rtl"}
          ] do
        document =
          conn
          |> init_test_session(%{locale: "ko"})
          |> put_req_cookie("tuist_locale", "es")
          |> put_req_header("accept-language", "zh-TW,ja;q=0.9")
          |> get(path)
          |> html_response(200)
          |> Floki.parse_document!()

        assert Floki.attribute(document, "html", "lang") == [language]
        assert Floki.attribute(document, "html", "dir") == [direction]

        assert Floki.attribute(document, "link[rel='canonical']", "href") ==
                 [Tuist.Environment.app_url(path: path)]
      end
    end

    test "only the root temporarily redirects, preserving tracking and language preferences", %{conn: conn} do
      for method <- [:get, :head] do
        response =
          conn
          |> put_req_header("accept-language", "ja;q=0,zh-TW;q=0.9,zh-CN;q=1")
          |> dispatch(@endpoint, method, "/?utm_source=google")

        assert redirected_to(response, 302) == "/zh_Hans?utm_source=google"
        assert get_resp_header(response, "cache-control") == ["private, no-store"]
        refute Map.has_key?(response.resp_cookies, "tuist_locale")
      end
    end

    test "unsupported or absent browser languages render an uncached English root", %{conn: conn} do
      for header <- ["", "fr-FR", "ja;q=0,en;q=1"] do
        response = conn |> put_req_header("accept-language", header) |> get("/")
        assert html_response(response, 200) =~ ~s(lang="en")
        assert get_resp_header(response, "cache-control") == ["private, no-store"]
        assert get_resp_header(response, "x-tuist-marketing-cache") == []
      end
    end

    test "the switcher remembers explicit choices, including English, without redirect loops", %{conn: conn} do
      document = conn |> get("/?utm_source=google") |> html_response(200) |> Floki.parse_document!()

      for {locale, language} <- [{"en", "en"}, {"ja", "ja"}, {"zh_Hans", "zh-Hans"}, {"yue_Hant", "yue-Hant"}] do
        assert Floki.attribute(document, "#footer-locale-dropdown a[data-value='#{locale}']", "data-glossia-language") ==
                 [language]
      end

      assert length(Floki.find(document, "a[data-glossia-language]")) == length(Localization.languages())
      [japanese_link] = Floki.attribute(document, "#footer-locale-dropdown a[data-value='ja']", "href")
      assert japanese_link == "/ja?set_locale=ja"

      chosen =
        conn
        |> put_req_header("accept-language", "zh-CN")
        |> get(japanese_link <> "&utm_source=google&utm_content[]=first&utm_content[]=second")

      assert %URI{path: "/ja", query: query} = URI.parse(redirected_to(chosen, 302))

      assert query |> URI.query_decoder() |> Enum.to_list() == [
               {"utm_source", "google"},
               {"utm_content[]", "first"},
               {"utm_content[]", "second"}
             ]

      assert chosen.resp_cookies["tuist_locale"].value == "ja"
      assert chosen.resp_cookies["tuist_locale"].http_only
      assert get_resp_header(chosen, "cache-control") == ["private, no-store"]

      returning = chosen |> recycle() |> put_req_header("accept-language", "zh-CN") |> get("/")
      assert redirected_to(returning, 302) == "/ja"

      document = chosen |> recycle() |> get("/ja") |> html_response(200) |> Floki.parse_document!()
      [english_link] = Floki.attribute(document, "#footer-locale-dropdown a[data-value='en']", "href")
      english = chosen |> recycle() |> put_req_header("accept-language", "zh-CN") |> get(english_link)
      assert redirected_to(english, 302) == "/"
      assert english.resp_cookies["tuist_locale"].value == "en"

      returning = english |> recycle() |> put_req_header("accept-language", "zh-CN") |> get("/")
      assert html_response(returning, 200) =~ ~s(lang="en")
      assert get_resp_header(returning, "cache-control") == ["private, no-store"]
    end

    test "invalid preferences cannot select a redirect target or overwrite an explicit choice", %{conn: conn} do
      response =
        conn
        |> put_req_cookie("tuist_locale", "//evil.example")
        |> put_req_header("accept-language", "ja")
        |> get("/")

      assert redirected_to(response, 302) == "/ja"

      for query <- ["set_locale=//evil.example", "set_locale=ja", "set_locale[]=en"] do
        response = get(conn, "/es?#{query}")
        assert html_response(response, 200)
        refute Map.has_key?(response.resp_cookies, "tuist_locale")
      end
    end

    test "translated pages share query-free alternates and an English fallback", %{conn: conn} do
      languages = [
        {"ar", "/ar"},
        {"en", ""},
        {"es", "/es"},
        {"ja", "/ja"},
        {"ka", "/ka"},
        {"ko", "/ko"},
        {"ru", "/ru"},
        {"tr", "/tr"},
        {"yue-Hant", "/yue_Hant"},
        {"zh-Hans", "/zh_Hans"},
        {"zh-Hant", "/zh_Hant"}
      ]

      for page <- ["/", "/about"], {language, prefix} <- languages do
        path = if page == "/", do: if(prefix == "", do: "/", else: prefix), else: prefix <> page
        document = conn |> get(path <> "?utm_source=google") |> html_response(200) |> Floki.parse_document!()

        assert Floki.attribute(document, "html", "lang") == [language]

        assert Floki.attribute(document, "link[rel='canonical']", "href") ==
                 [Tuist.Environment.app_url(path: path)]

        alternates = Floki.find(document, "link[rel='alternate'][hreflang]")
        assert length(alternates) == length(languages) + 1

        for {target_language, target_prefix} <- languages do
          target_path =
            if page == "/",
              do: if(target_prefix == "", do: "/", else: target_prefix),
              else: target_prefix <> page

          assert Floki.attribute(alternates, "[hreflang='#{target_language}']", "href") ==
                   [Tuist.Environment.app_url(path: target_path)]
        end

        assert Floki.attribute(alternates, "[hreflang='x-default']", "href") ==
                 [Tuist.Environment.app_url(path: page)]

        assert Floki.find(document, "link[type='text/markdown'][hreflang]") == []

        if page == "/" do
          website =
            document
            |> Floki.find("script[type='application/ld+json']")
            |> Enum.map(&(&1 |> Floki.text(js: true) |> JSON.decode!()))
            |> Enum.find(&(&1["@type"] == "WebSite"))

          assert website["inLanguage"] == language
        end
      end
    end
  end

  describe "problem, comparison, and build-system guides" do
    test "render each guide as an English browser page", %{conn: conn} do
      for page <- MarketingMarkdown.decision_guides() do
        conn = get(conn, page.path)
        document = conn |> html_response(200) |> Floki.parse_document!()

        # Compared as rendered: the runners pages break the title over two lines.
        assert document |> Floki.find("h1") |> Floki.text() |> String.split() |> Enum.join(" ") == page.title
        content_links = document |> Floki.find("[data-part=content] a") |> Floki.attribute("href")
        refute Enum.any?(content_links, &String.contains?(&1, ["/marketing-markdown", "/docs-markdown/"])), page.path

        assert Floki.attribute(document, ~s(link[type="text/markdown"]), "href") == [
                 Tuist.Environment.app_url(path: "/marketing-markdown" <> page.path)
               ]

        assert Floki.find(document, "link[hreflang]") == []
        refute match?(%{type: :marketing}, Phoenix.Router.route_info(TuistWeb.Router, "GET", "/ko" <> page.path, ""))
      end
    end

    test "publish FAQPage structured data that matches the visible FAQ", %{conn: conn} do
      normalize = fn text -> text |> String.split() |> Enum.join(" ") end

      pages_with_faqs =
        for page <- MarketingMarkdown.decision_guides(), reduce: [] do
          acc ->
            document = conn |> get(page.path) |> html_response(200) |> Floki.parse_document!()

            # The runners pages show their FAQ as an accordion; the others as
            # `###` headings under the prose's FAQ heading.
            accordion =
              for question <- Floki.find(document, "main > [data-part=faq] details[data-part=question]") do
                {question |> Floki.find("[data-part=label]") |> Floki.text(),
                 question |> Floki.find("[data-part=answer]") |> Floki.text() |> normalize.()}
              end

            visible =
              document
              |> Floki.find("article > [data-part=content]")
              |> Enum.flat_map(&Floki.children/1)
              |> Enum.filter(&is_tuple/1)
              |> Enum.drop_while(&(not (elem(&1, 0) == "h2" and Floki.text(&1) == "Frequently asked questions")))
              |> Enum.drop(1)
              |> Enum.take_while(&(elem(&1, 0) != "h2"))
              |> Enum.drop_while(&(elem(&1, 0) != "h3"))
              |> Enum.reduce([], fn
                {"h3", _, _} = question, faqs -> [{Floki.text(question), []} | faqs]
                block, [{question, answer} | faqs] -> [{question, [Floki.text(block) | answer]} | faqs]
              end)
              |> Enum.reverse()
              |> Enum.map(fn {question, answer} ->
                {question, answer |> Enum.reverse() |> Enum.join(" ") |> normalize.()}
              end)
              |> Kernel.++(accordion)

            faq_page =
              document
              |> Floki.find("script[type='application/ld+json']")
              |> Enum.map(&(&1 |> Floki.text(js: true) |> JSON.decode!()))
              |> Enum.find(&(&1["@type"] == "FAQPage"))

            if visible == [] do
              assert is_nil(faq_page), page.path
              acc
            else
              structured =
                Enum.map(faq_page["mainEntity"], fn question ->
                  assert question["@type"] == "Question"
                  assert question["acceptedAnswer"]["@type"] == "Answer"
                  {question["name"], normalize.(question["acceptedAnswer"]["text"])}
                end)

              assert structured == visible, page.path
              assert Enum.all?(structured, fn {name, text} -> name != "" and text != "" end), page.path
              [page.path | acc]
            end
        end

      for path <- [
            "/compare/xcodegen",
            "/compare/nx",
            "/compare/swift-package-manager",
            "/compare/buildbuddy",
            "/compare/cachely",
            "/compare/engflow",
            "/build-systems/bazel-vs-gradle",
            "/solutions/bazel-github-actions",
            "/solutions/bazel-remote-cache",
            "/solutions/slow-builds",
            "/solutions/slow-tests",
            "/solutions/flaky-tests",
            "/solutions/ci-costs",
            "/solutions/self-hosted-mac-runners",
            "/solutions/speed-up-ios-ci",
            "/solutions/speed-up-gradle-ci",
            "/solutions/test-sharding",
            "/runners/github-actions",
            "/runners/buildkite"
          ] do
        assert path in pages_with_faqs
      end
    end

    test "point guide links at browser pages and show the review date", %{conn: conn} do
      document = conn |> get("/compare/develocity") |> html_response(200) |> Floki.parse_document!()
      links = document |> Floki.find("[data-part=content] a") |> Floki.attribute("href")

      assert "/compare" in links
      assert "/tests" in links
      assert "/en/docs/guides/features/agentic-coding/mcp" in links
      assert document |> Floki.find("[data-part=last-updated]") |> Floki.text() =~ "November 8, 2026"
    end

    test "send other languages to their homepage from an English-only guide", %{conn: conn} do
      links =
        conn
        |> get("/solutions/slow-builds")
        |> html_response(200)
        |> Floki.parse_document!()
        |> Floki.attribute("a", "href")

      # Tests compile only English unless TUIST_DEV_ALL_LOCALES is set, as in CI.
      for locale <- Localization.additional_locales() do
        assert "/#{locale}?set_locale=#{locale}" in links
        refute "/#{locale}/solutions/slow-builds?set_locale=#{locale}" in links
      end

      assert "/solutions/slow-builds?set_locale=en" in links
    end

    test "are linked from the footer and the related product pages", %{conn: conn} do
      expected_links = %{
        "/" => [
          "/solutions/slow-builds",
          "/solutions/slow-tests",
          "/solutions/flaky-tests",
          "/solutions/ci-costs",
          "/build-systems",
          "/compare"
        ],
        "/tests" => ["/solutions/slow-tests", "/solutions/flaky-tests"],
        "/cache" => ["/solutions/slow-builds", "/build-systems"],
        "/pricing" => ["/compare", "/solutions/ci-costs"]
      }

      for {path, guide_links} <- expected_links do
        links = conn |> get(path) |> html_response(200) |> Floki.parse_document!() |> Floki.attribute("a", "href")

        for guide_link <- guide_links do
          assert guide_link in links, "#{path} does not link #{guide_link}"
        end
      end
    end

    test "negotiate the authored Markdown on the browser URL", %{conn: conn} do
      conn = conn |> put_req_header("accept", "text/markdown") |> get("/compare/develocity")

      assert response(conn, 200) =~ "# Tuist vs Develocity:"
      assert response(conn, 200) =~ "](#{Tuist.Environment.app_url(path: "/marketing-markdown/compare")})"
    end

    test "legacy feature redirects remain intact", %{conn: conn} do
      assert conn |> get("/flaky-tests") |> redirected_to(301) == "/solutions/flaky-tests"
    end
  end

  describe "GET /blog/:year/:month/:day/:slug" do
    test "emits article metadata with a profile URL for the author", %{conn: conn} do
      post = List.first(Blog.get_posts())
      html = conn |> get(post.slug) |> html_response(200)

      assert html =~ ~s(<meta property="og:type" content="article">)
      # Open Graph types article:author as a profile, so a display name is not
      # a valid value here.
      assert [author] = Regex.run(~r|article:author" content="([^"]*)"|, html, capture: :all_but_first)
      assert author =~ ~r|\Ahttps://|
      assert html =~ ~s(<meta property="twitter:url" content="#{Tuist.Environment.app_url(path: post.slug)}">)
    end

    test "rejects requests that only accept JSON as not acceptable", %{conn: conn} do
      post = List.first(Blog.get_posts())

      assert_error_sent 406, fn ->
        conn
        |> put_req_header("accept", "application/json")
        |> get(post.slug)
      end
    end
  end

  describe "GET /sitemap.xml" do
    # The sitemap enumerates documentation slugs, which include command-line
    # pages fetched from the latest GitHub release. Stub them so the test does
    # not depend on the network.
    setup do
      stub(Tuist.Docs.CLI, :get_pages, fn -> [] end)
      :ok
    end

    test "includes the product pages", %{conn: conn} do
      xml = conn |> get("/sitemap.xml") |> response(200)

      for path <- ["/cache", "/tests", "/runners", "/previews", "/download"] do
        assert xml =~ "<loc>#{Tuist.Environment.app_url(path: path)}</loc>"
      end

      for path <- ["/about", "/brand", "/newsletter", "/wrapped", "/switch/develocity"] do
        assert xml =~ "<loc>#{Tuist.Environment.app_url(path: path)}</loc>"
      end

      # English-only.
      refute xml =~ "<loc>#{Tuist.Environment.app_url(path: "/ko/wrapped")}</loc>"
      refute xml =~ "<loc>#{Tuist.Environment.app_url(path: "/ko/switch/develocity")}</loc>"

      # Retired pages redirect and are not advertised.
      for path <- ["/flaky-tests", "/test-insights"] do
        refute xml =~ "<loc>#{Tuist.Environment.app_url(path: path)}</loc>"
      end
    end

    test "advertises the English guide pages with their review dates", %{conn: conn} do
      xml = conn |> get("/sitemap.xml") |> response(200)

      for page <- MarketingMarkdown.decision_guides() do
        assert xml =~ "<loc>#{Tuist.Environment.app_url(path: page.path)}</loc>"
        refute xml =~ "<loc>#{Tuist.Environment.app_url(path: "/ko" <> page.path)}</loc>"
        refute xml =~ "<loc>#{Tuist.Environment.app_url(path: MarketingMarkdown.alternate_path(page.path))}</loc>"
      end

      assert xml =~
               ~r|<loc>#{Regex.escape(Tuist.Environment.app_url(path: "/compare/develocity"))}</loc>\s*<lastmod>2026-11-08</lastmod>|
    end

    test "includes available articles without advertising untranslated locale URLs", %{conn: conn} do
      xml = conn |> get("/sitemap.xml") |> response(200)
      entry = List.first(Changelog.get_entries())

      assert xml =~ "<loc>#{Tuist.Environment.app_url(path: "/changelog/#{entry.id}")}</loc>"
      assert xml =~ "<loc>#{Tuist.Environment.app_url(path: "/blog/2025/11/26/opening-registry")}</loc>"

      for locale <- Localization.additional_locales() do
        path = Localization.localized_href("/changelog/#{entry.id}", locale)
        refute xml =~ "<loc>#{Tuist.Environment.app_url(path: path)}</loc>"
        refute xml =~ "<loc>#{Tuist.Environment.app_url(path: "/#{locale}/blog/2025/11/26/opening-registry")}</loc>"
      end
    end

    test "carries lastmod for dated content and omits it elsewhere", %{conn: conn} do
      xml = conn |> get("/sitemap.xml") |> response(200)

      post = List.first(Blog.get_posts())
      post_date = post.date |> DateTime.to_date() |> Date.to_iso8601()

      assert xml =~
               ~r|<loc>#{Regex.escape(Tuist.Environment.app_url(path: post.slug))}</loc>\s*<lastmod>#{post_date}</lastmod>|

      # A docs page has no trustworthy modification date, so it gets no lastmod
      # rather than one Google would later learn to distrust.
      refute xml =~
               ~r|<loc>#{Regex.escape(Tuist.Environment.app_url(path: "/en/docs"))}</loc>\s*<lastmod>|
    end

    test "no longer emits the directives search engines ignore", %{conn: conn} do
      xml = conn |> get("/sitemap.xml") |> response(200)

      refute xml =~ "<priority>"
      refute xml =~ "<changefreq>"
    end
  end

  describe "GET / (caching)" do
    test "links the marketing stylesheet", %{conn: conn} do
      conn = get(conn, "/")

      html = html_response(conn, 200)
      assert html =~ "/marketing/assets/bundle.css"
      assert html =~ "/marketing/assets/home.css"
      refute html =~ "/marketing/assets/pricing.css"
      refute html =~ "fonts.googleapis.com"
      refute html =~ "js.hcaptcha.com"
    end

    test "anonymous cache fills render without session state or database queries", %{conn: conn} do
      paths =
        ~w(/ /about /pricing /tests /previews /runners /sandboxes /brand /privacy /customers/monzo /compare /wrapped) ++
          [
            Enum.find(Blog.get_posts(), &(!&1.live)).slug,
            "/changelog/#{hd(Changelog.get_entries()).id}",
            "/newsletter/issues/#{hd(Newsletter.issues()).number}"
          ]

      ref =
        TuistTestSupport.TelemetryCapture.attach_event_handlers([
          [:tuist, :repo, :query],
          [:tuist, :click_house_repo, :query],
          [:tuist, :ops_click_house_repo, :query],
          [:tuist, :ingest_repo, :query]
        ])

      Tuist.Repo.query!("SELECT 1")
      assert_received {[:tuist, :repo, :query], ^ref, _, _}

      for path <- paths do
        response =
          conn
          |> put_req_header("x-tuist-marketing-template", "1")
          |> put_req_header("accept-language", "en")
          |> get(path)

        html = html_response(response, 200)
        assert get_resp_header(response, "x-tuist-marketing-cache") == ["v1"], path
        assert get_resp_header(response, "cache-control") == ["public, max-age=0, must-revalidate"], path
        assert get_resp_header(response, "set-cookie") == [], path
        refute html =~ "data-phx-session", path
        refute html =~ "csrf-token", path
        refute_received {_, ^ref, _, _}
      end

      for path <- ~w(/blog /changelog /customers /cache /globe) do
        response = get(conn, path)
        assert html_response(response, 200) =~ "data-phx-session", path
        assert get_resp_header(response, "x-tuist-marketing-cache") == []
        refute_received {_, ^ref, _, _}
      end
    end

    test "request-specific variants cannot seed the shared cache", %{conn: conn} do
      for response <- [
            get(conn, "/about?source=foo"),
            conn |> put_req_cookie("tuist_locale", "en") |> get("/about"),
            conn |> put_req_header("authorization", "Bearer example") |> get("/pricing")
          ] do
        assert get_resp_header(response, "cache-control") == ["private, no-store"]
        assert get_resp_header(response, "x-tuist-marketing-cache") == []
      end
    end

    test "authenticated responses are not cacheable by shared caches", %{conn: conn} do
      user = AccountsFixtures.user_fixture()

      conn = conn |> log_in_user(user) |> get("/")

      assert get_resp_header(conn, "cache-control") == ["private, no-store"]
    end
  end

  test "GET /previews renders the page with the marketing stylesheet", %{conn: conn} do
    html = conn |> get(~p"/previews") |> html_response(200)
    assert html =~ "/marketing/assets/bundle.css"
    assert html =~ "Every change, ready to try"
    assert html =~ "Everything you need to share what you build"
    assert html =~ ~s(<a href="/download" data-part="link">Tuist companion apps</a>)
  end

  describe "GET /about" do
    test "aligns company copy, sharing metadata, and Markdown around build infrastructure", %{conn: conn} do
      document = conn |> get("/about") |> html_response(200) |> Floki.parse_document!()
      title = "About Tuist: build infrastructure"

      description =
        "Learn why Tuist builds CI runners, agent sandboxes, shared caching, and build and test insights for engineering teams."

      assert document |> Floki.find("title") |> Floki.text() |> String.trim() == title
      assert Floki.attribute(document, ~s(meta[property="og:title"]), "content") == [title]
      assert Floki.attribute(document, ~s(meta[name="twitter:title"]), "content") == [title]

      for selector <- [
            ~s(meta[name="description"]),
            ~s(meta[property="og:description"]),
            ~s(meta[name="twitter:description"])
          ] do
        assert Floki.attribute(document, selector, "content") == [description]
      end

      copy = document |> Floki.find("#marketing-about") |> Floki.text()
      markdown = conn |> recycle() |> get("/marketing-markdown/about") |> response(200)

      for content <- [copy, markdown] do
        assert content =~ "Tuist is build infrastructure for engineering teams and coding agents."
        assert content =~ "agent sandboxes"
        assert content =~ "shared caching, build and test insights, and app previews"
        assert content =~ "open-source developer toolkit"
        refute content =~ "seconds instead of minutes"
      end
    end
  end

  describe "GET /wrapped" do
    test "is an English-only page whose title is in the document", %{conn: conn} do
      document = conn |> get("/wrapped") |> html_response(200) |> Floki.parse_document!()

      assert Floki.find(document, "#marketing-wrapped[data-dev]") == []
      assert Floki.attribute(document, "html", "data-theme") == ["dark"]
      assert Floki.find(document, "link[hreflang]") == []
      refute match?(%{type: :marketing}, Phoenix.Router.route_info(TuistWeb.Router, "GET", "/ko/wrapped", ""))

      # The canvas draws the title; without WebGL the heading is all there is.
      assert document |> Floki.find("#marketing-wrapped h1") |> Floki.text() == "Tuist Wrapped"
    end

    test "shares the whole story with the same bento preview as social cards", %{conn: conn} do
      document = conn |> get("/wrapped?utm_source=test") |> html_response(200) |> Floki.parse_document!()
      path = "/marketing/images/og/wrapped.png"
      image = Tuist.Environment.app_url(path: path, marketing: true)

      assert Floki.attribute(document, "meta[property='og:image']", "content") == [image]
      assert Floki.attribute(document, "meta[name='twitter:image']", "content") == [image]
      assert Floki.attribute(document, "meta[property='og:image:width']", "content") == ["1200"]
      assert Floki.attribute(document, "meta[property='og:image:height']", "content") == ["630"]
      assert Floki.attribute(document, "#wrapped-share img", "src") == [path]
      assert Floki.attribute(document, "#wrapped-share input[readonly]", "value") == ["https://tuist.dev/wrapped"]
    end

    test "has the cache's four figures in the document, in the order the world places them", %{conn: conn} do
      document = conn |> get("/wrapped") |> html_response(200) |> Floki.parse_document!()

      # The world stands them on the hourglass by their order (the cache's `markers` in presets.js).
      figures = document |> Floki.find(~s(#cache [data-part="marker"] dd)) |> Enum.map(&Floki.text/1)
      assert figures == ["453M", "38.8%", "50.3 TB", "29.2 TB"]
    end

    test "has Kura's regions in the document, in the order the world places them", %{conn: conn} do
      document = conn |> get("/wrapped") |> html_response(200) |> Floki.parse_document!()

      # The world stands each over its region's bars by their order (the globe's `markers` in presets.js).
      regions =
        document
        |> Floki.find(~s(#kura [data-part="marker"]))
        |> Enum.map(fn marker ->
          {marker |> Floki.find("dt") |> Floki.text(), marker |> Floki.find("dd") |> Floki.text()}
        end)

      assert regions == [
               {"US Central", "190.3 TB"},
               {"EU West", "124.0 TB"},
               {"US West", "67.3 TB"},
               {"EU East", "58.5 TB"},
               {"Asia Pacific Southeast", "1.4 TB"}
             ]
    end

    test "says how many tests were skipped in one heading, and tells the picture in words", %{conn: conn} do
      document = conn |> get("/wrapped") |> html_response(200) |> Floki.parse_document!()

      # The figure and what it counts are one heading, so it reads as a sentence without the picture.
      assert [heading] = Floki.find(document, "#selective-testing h2")
      assert heading |> Floki.text(sep: " ") |> String.split() |> Enum.join(" ") == "4.2B Tests didn't need to run"

      # The world draws the blinds: the page has a sentence that tells it instead.
      assert document |> Floki.find("#selective-testing p.sr-only") |> Floki.text() =~ "blind of fine horizontal lines"
    end

    test "shows recurring flaky tests immediately after selective testing", %{conn: conn} do
      document = conn |> get("/wrapped") |> html_response(200) |> Floki.parse_document!()

      assert [section] = Floki.find(document, "#selective-testing + #flaky-tests")
      assert [heading] = Floki.find(section, "h2")
      assert heading |> Floki.text(sep: " ") |> String.split() |> Enum.join(" ") == "105,745 Flaky tests flagged by Tuist"
      assert section |> Floki.find(~s([data-part="body"])) |> Floki.text() == "58% flaked on more than one day."
      assert section |> Floki.find(~s(a[href="/tests"])) |> Floki.text() =~ "Catch flaky tests early"
    end

    test "shows cumulative CI build time after flaky tests", %{conn: conn} do
      document = conn |> get("/wrapped") |> html_response(200) |> Floki.parse_document!()

      assert [section] = Floki.find(document, "#flaky-tests + #ci-build-time")
      assert [heading] = Floki.find(section, "h2")

      assert heading |> Floki.text(sep: " ") |> String.split() |> Enum.join(" ") ==
               "25 years of CI build time in just 11 months."
    end

    test "pairs each particle logo with its build system after CI build time", %{conn: conn} do
      document = conn |> get("/wrapped") |> html_response(200) |> Floki.parse_document!()

      assert document |> Floki.find("#build-systems h2") |> Floki.text() == "From one build system to six"
      logos = Floki.find(document, "#ci-build-time + #build-systems li")
      assert Enum.map(logos, &String.trim(Floki.text(&1))) == ~w(Xcode Gradle Bazel Mix Cargo Struo)
      assert Enum.all?(logos, &(Floki.find(&1, "svg path") != []))
    end

    test "recaps only the illustrated sections of the story", %{conn: conn} do
      document = conn |> get("/wrapped") |> html_response(200) |> Floki.parse_document!()

      assert [_] = Floki.find(document, ~s(html[data-theme="dark"]))
      assert [recap] = Floki.find(document, "#build-systems + #recap")
      assert recap |> Floki.find("h2 span") |> Floki.text(sep: " ") == "Tuist Wrapped 2026"

      assert recap |> Floki.find("[data-tile] strong") |> Enum.map(&Floki.text/1) ==
               ["6.5×", "3.05M", "995 TB", "453M", "105,745", "4.2B", "Six build systems", "25 years"]

      assert recap |> Floki.find(~s([data-tile="tools"] span)) |> Floki.text() ==
               "Xcode, Gradle, Bazel, Mix, Cargo and Struo"

      assert recap |> Floki.find(~s([data-tile="build-time"] span)) |> Floki.text() ==
               "of CI build time\nin just 11 months"

      assert Floki.attribute(recap, "[data-art]", "data-art") ==
               ~w(vortex rings mini globe cache signal blinds systems sand)
    end
  end

  describe "GET /runners" do
    test "renders the page", %{conn: conn} do
      conn = get(conn, "/runners")

      html = html_response(conn, 200)
      assert html =~ "marketing-compute"

      actions =
        html
        |> Floki.parse_document!()
        |> Floki.find("#marketing-compute > header nav[data-part=actions] a")

      assert Enum.map(actions, &Floki.text/1) == ["Get started", "Talk to us"]

      assert Floki.attribute(actions, "href") == [
               "/users/register",
               "https://cal.tuist.dev/team/tuist/tuist?overlayCalendar=true"
             ]

      # The hero's CI switch and the migration diffs it toggles between.
      assert html =~ ~s(data-part="ci-switch")
      diff = html |> Floki.parse_document!() |> Floki.find("[data-part=diff]") |> Floki.text()
      assert diff =~ "runs-on: tuist-macos"
      assert diff =~ ~s(queue: "tuist-macos")
      assert diff =~ "stack: agent-pool-"

      # Until a designed runners card ships, the page renders a title card
      # rather than reusing the retired "Compute" one.
      assert [og_image] =
               html |> Floki.parse_document!() |> Floki.attribute("meta[property='og:image']", "content")

      assert og_image =~ "/open-graph-images/"

      assert html =~ "/marketing/assets/bundle.css"

      # Runners are billed per minute, so the feature must not claim a free offer.
      assert %{"name" => "Tuist Runners"} = feature = software_application(html)
      refute Map.has_key?(feature, "offers")
    end

    test "links each CI provider page, which links back to the hub", %{conn: conn} do
      hub = conn |> get("/runners") |> html_response(200) |> Floki.parse_document!()
      links = Floki.attribute(hub, "a", "href")

      for provider <- ["github-actions", "gitlab-ci", "buildkite"] do
        path = "/runners/" <> provider
        assert path in links

        page = conn |> get(path) |> html_response(200) |> Floki.parse_document!()
        assert page |> Floki.find("h1") |> length() == 1
        # The runners page design, with only this provider's migration diff.
        assert [_] = Floki.find(page, "#marketing-compute [data-part=diff] [data-part=variant]")
        assert Floki.find(page, "[data-part=ci-switch]") == []
        assert "/runners" in Floki.attribute(page, "a", "href")
        # Sources and further reading stay in the Markdown guide only.
        assert Floki.find(page, "[data-part=content] #sources-and-review") == []
        assert Floki.find(page, "[data-part=content] #further-reading") == []
        # The FAQ is the pricing page's accordion, not prose headings.
        assert [_ | _] = Floki.find(page, "main > [data-part=faq] details[data-part=question]")
        assert Floki.find(page, "[data-part=content] #frequently-asked-questions") == []

        assert %{"itemListElement" => [_, %{"name" => "Tuist Runners"}, _]} =
                 page
                 |> Floki.find("script[type='application/ld+json']")
                 |> Enum.map(&(&1 |> Floki.text(js: true) |> JSON.decode!()))
                 |> Enum.find(&(&1["@type"] == "BreadcrumbList"))

        refute Floki.text(page) =~ "Last updated"
        assert [description] = Floki.attribute(page, "meta[name=description]", "content")
        assert String.length(description) <= 160

        assert [og_image] = Floki.attribute(page, "meta[property='og:image']", "content")
        assert String.starts_with?(og_image, Tuist.Environment.app_url(path: "/open-graph-images/"))
      end
    end

    test "permanently redirects the former compute URLs", %{conn: conn} do
      localized =
        for locale <- Localization.additional_locales(),
            do: {"/#{locale}/compute", "/#{locale}/runners"}

      for {from, to} <-
            [
              {"/compute", "/runners"},
              {"/compute?ref=nav", "/runners?ref=nav"},
              {"/marketing-markdown/compute", "/marketing-markdown/runners"}
            ] ++ localized do
        conn = get(conn, from)

        assert conn.status == 301, from
        assert redirected_to(conn, 301) == to
      end
    end
  end

  describe "GET /pricing" do
    test "both Markdown entry points publish the same compute prices as HTML", %{conn: conn} do
      document = conn |> get("/pricing") |> html_response(200) |> Floki.parse_document!()
      assert [_, _] = platforms = Floki.find(document, "#compute .sr-only > div")

      for {path, headers} <- [
            {"/pricing", [{"accept", "text/markdown"}]},
            {"/marketing-markdown/pricing", []}
          ] do
        request =
          Enum.reduce(headers, recycle(conn), fn {name, value}, request -> put_req_header(request, name, value) end)

        response_conn = get(request, path)
        markdown = response(response_conn, 200)

        assert get_resp_header(response_conn, "content-type") == ["text/markdown; charset=utf-8"]
        assert markdown =~ "| Cache egress | 100 GB | 100 GB; + $0.10 per additional GB | Custom |"

        for platform <- platforms do
          name = platform |> Floki.find("h4") |> Floki.text() |> String.trim()

          assert [_ | _] = machines = Floki.find(platform, "li")

          for machine <- machines do
            [_, vcpus, memory, rate] = Regex.run(~r/(\d+) vCPU · (\d+) GB: (\$[\d.]+)\/min/, Floki.text(machine))
            assert markdown =~ "| #{name} | #{vcpus} | #{memory} GB | #{rate} |"
          end
        end
      end
    end

    test "shares compute rates without rollout messaging or separate billing sections", %{conn: conn} do
      html = conn |> get("/pricing") |> html_response(200) |> Floki.parse_document!()
      compute = Floki.find(html, "#compute")

      rates = compute |> Floki.find(".sr-only li") |> Enum.map(&(&1 |> Floki.text() |> String.trim()))
      assert "2 vCPU · 4 GB: $0.002/min" in rates
      assert "4 vCPU · 8 GB: $0.004/min" in rates
      assert "8 vCPU · 16 GB: $0.008/min" in rates
      assert Floki.find(html, "[data-part=re-rate]") == []
      assert Floki.text(Floki.find(compute, "#pricing-compute-title")) =~ "Compute"

      assert compute |> Floki.find("[data-platform=macos] [data-part=machine]") |> Floki.text() =~
               "Runners only"

      assert compute |> Floki.find("[data-platform=linux] [data-part=machine]") |> Floki.text() =~
               "Runners and remote execution"

      assert Floki.find(compute, "#pricing-runners-title, #pricing-re-title") == []
      assert [_, _] = Floki.find(html, "a[href='#compute']")
      assert Floki.text(compute) =~ "macOS rates apply to runners only"
      refute Floki.text(html) =~ "early access"
      refute Floki.text(html) =~ "Early access"
      refute Floki.text(html) =~ "not billed yet"
      refute Floki.text(compute) =~ "require access"
    end

    test "sends the Pro plan's signed-in upgrade button to the billing page of the user's organization", %{conn: conn} do
      cta_hrefs = fn document, label ->
        document
        |> Floki.find("#marketing-pricing a")
        |> Enum.filter(&(&1 |> Floki.text() |> String.trim() == label))
        |> Floki.attribute("href")
        |> Enum.uniq()
      end

      signed_out = conn |> get("/pricing") |> html_response(200) |> Floki.parse_document!()
      assert cta_hrefs.(signed_out, "Upgrade on the go") == ["/users/register"]

      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: user)
      project = ProjectsFixtures.project_fixture(account_id: organization.account.id)
      user = Accounts.update_last_visited_project(user, project.id)

      signed_in = conn |> log_in_user(user) |> get("/pricing") |> html_response(200) |> Floki.parse_document!()

      assert cta_hrefs.(signed_in, "Upgrade now") == ["/#{organization.account.name}/billing"]
    end

    test "shows usage-based pricing", %{conn: conn} do
      html = conn |> get("/pricing") |> html_response(200)

      assert html =~ "Cache egress"
      assert html =~ "+ $0.10 per additional GB"
      assert html =~ "Cache requests"
      assert html =~ "+ $0.01 per additional 1,000"
      assert html =~ "Test Insights"
      assert html =~ "+ $2 per additional million"
      assert html =~ "What counts as cache egress and requests?"
      refute html =~ "+ $0.5 per additional unit"
    end

    test "shows shared Compute pricing", %{conn: conn} do
      html = conn |> get("/pricing") |> html_response(200)

      assert html =~ ~r/id="pricing-compute-title">\s*Compute\s*</
      assert html =~ "2 GB / vCPU"
      assert html =~ "4 GB / vCPU"
      # Every rate, as written, in the screen-reader list.
      assert html =~ "All compute machines and rates"
      assert html =~ "1 vCPU · 2 GB: $0.001/min"
      assert html =~ "16 vCPU · 48 GB: $0.10/min"
      assert html =~ "9 vCPU · 24 GB"
      assert html =~ "16 vCPU · 48 GB"
      assert html =~ "See every machine and rate"
      assert html =~ "+ from $0.05/min on macOS and $0.001/min on Linux"
      refute html =~ "$0.075"
      assert html =~ "16 vCPU · 64 GB"
      assert html =~ "$0.0192"
      assert html =~ "100 GB of cache volumes free"
      refute html =~ "Prepay and save 20%"
      assert html =~ "Yearly and volume discounts"
      assert html =~ "How are Tuist Runners billed?"
      refute html =~ "How Tuist Runners compare"

      compute = html |> Floki.parse_document!() |> Floki.find("#marketing-pricing #compute")
      assert [_] = compute
      pricing = Floki.raw_html(compute)

      for provider <- ["Namespace", "Blacksmith", "WarpBuild", "Depot", "Bitrise", ">GitHub<"] do
        refute pricing =~ provider
      end
    end
  end

  describe "GET /tests" do
    test "renders the page", %{conn: conn} do
      conn = get(conn, "/tests")

      html = html_response(conn, 200)
      assert html =~ "marketing-tests"
      assert html =~ "/marketing/assets/bundle.css"

      assert %{"name" => "Tuist Tests", "offers" => %{"price" => "0"}} = software_application(html)
    end
  end

  describe "GET /download" do
    test "renders the download page with the macOS hero by default", %{conn: conn} do
      stub_latest_app_release()
      stub(AppStore, :get_latest_ios_app_version, fn -> "1.2.3" end)

      conn = get(conn, ~p"/download")

      html = html_response(conn, 200)
      assert html =~ "Download Tuist"
      assert html =~ "Download for macOS"
      assert html =~ "Version 0.25.6"
      assert html =~ "https://github.com/tuist/tuist/releases/download/app@0.25.6/Tuist.dmg"
      assert [vary] = get_resp_header(conn, "vary")
      assert vary =~ "user-agent"
    end

    test "renders the iPhone hero with the iOS app version for iOS visitors", %{conn: conn} do
      stub_latest_app_release()
      stub(AppStore, :get_latest_ios_app_version, fn -> "1.2.3" end)

      conn =
        conn
        |> put_req_header("user-agent", @iphone_user_agent)
        |> get(~p"/download")

      html = html_response(conn, 200)
      assert html =~ "Download on iPhone"
      assert html =~ "Version 1.2.3"
      assert html =~ AppStore.ios_app_url()
    end

    test "omits the hero version when no release information is available", %{conn: conn} do
      stub(Releases, :get_latest_app_release, fn -> nil end)
      stub(AppStore, :get_latest_ios_app_version, fn -> nil end)

      conn = get(conn, ~p"/download")

      html = html_response(conn, 200)
      assert html =~ "Download for macOS"
      refute html =~ ~s(data-part="version")
      assert html =~ "https://github.com/tuist/tuist/releases"
    end
  end

  describe "GET /newsletter" do
    test "renders the challenge only while it is required", %{conn: conn} do
      stub(Turnstile, :site_key, fn -> "site-key" end)

      stub(Turnstile, :required?, fn -> true end)
      response = get(conn, ~p"/newsletter")
      assert get_resp_header(response, "cache-control") == ["private, no-store"]
      assert get_resp_header(response, "x-tuist-marketing-cache") == []
      html = html_response(response, 200)
      assert html =~ ~s(data-sitekey="site-key")
      assert html =~ ~s(data-action="newsletter_signup")

      stub(Turnstile, :required?, fn -> false end)
      refute conn |> get(~p"/newsletter") |> html_response(200) =~ "data-sitekey"
    end

    test "renders the newsletter page", %{conn: conn} do
      conn = get(conn, ~p"/newsletter")

      html = html_response(conn, 200)
      assert html =~ "Tuist Digest"
      assert html =~ ~s(id="marketing-newsletter-form")
      assert html =~ ~s(phx-hook="NewsletterForm")
      assert html =~ "Supercharge your development"
      assert html =~ "/marketing/assets/bundle.css"
    end

    test "lists every past issue newest first with the sort control", %{conn: conn} do
      conn = get(conn, ~p"/newsletter")

      html = html_response(conn, 200)
      assert html =~ "Past newsletter issues"
      assert html =~ ~s(phx-hook="NewsletterIssuesSort")

      numbers =
        ~r/data-part="row" data-number="(\d+)"/
        |> Regex.scan(html)
        |> Enum.map(fn [_, number] -> String.to_integer(number) end)

      expected = Newsletter.issues() |> Enum.map(& &1.number) |> Enum.sort(:desc)
      assert numbers == expected
      assert html =~ ~s(href="/newsletter/issues/#{List.first(expected)}")
    end
  end

  describe "GET /newsletter/issues/:issue_number" do
    test "renders the issue page", %{conn: conn} do
      issue = Enum.max_by(Newsletter.issues(), & &1.number)

      conn = get(conn, ~p"/newsletter/issues/#{issue.number}")

      html = html_response(conn, 200)
      assert html =~ ~s(id="newsletter-issue")
      assert html =~ issue.title
      assert html =~ "Worthy Five: #{issue.interview["interviewee"]}"
      assert html =~ "/newsletter/issues/#{issue.number - 1}"
      assert html =~ "This is the latest issue"
      assert html =~ "All issues"
      refute html =~ "View in web browser"
      refute html =~ "{unsubscribe_url}"
      refute html =~ "#622ed4"
    end

    test "renders the same page as the email export", %{conn: conn} do
      issue = Enum.max_by(Newsletter.issues(), & &1.number)

      conn = get(conn, ~p"/newsletter/issues/#{issue.number}?email")

      assert response_content_type(conn, :text) =~ "charset=utf-8"
      body = response(conn, 200)
      assert body =~ ~s(id="newsletter-issue")
      assert body =~ issue.title
      assert body =~ "View in web browser"
      assert body =~ "{unsubscribe_url}"
      refute body =~ "@font-face"
      assert body =~ "[data-ogsc] .button-primary"
    end
  end

  describe "POST /newsletter" do
    setup do
      stub(RateLimit.Newsletter, :hit_requester, fn _conn -> {:allow, 1} end)
      stub(RateLimit.Newsletter, :hit_recipient, fn _email -> {:allow, 1} end)
      :ok
    end

    test "sends the confirmation when the challenge was solved for this form", %{conn: conn} do
      expect(Turnstile, :verify, fn "token", [expected_action: "newsletter_signup"] -> :ok end)
      expect(Email, :send_newsletter_confirmation, fn "test@example.com", _verification_url -> :ok end)

      conn = post(conn, ~p"/newsletter", %{"email" => "test@example.com", "cf-turnstile-response" => "token"})

      assert %{"success" => true} = json_response(conn, 200)
    end

    test "asks for a reload, without charging the recipient, when the challenge was not solved", %{conn: conn} do
      # A page cached before the challenge existed posts no token.
      expect(Turnstile, :verify, fn nil, _opts -> {:error, :missing_token} end)
      reject(&RateLimit.Newsletter.hit_recipient/1)
      reject(&Email.send_newsletter_confirmation/2)

      conn = post(conn, ~p"/newsletter", %{"email" => "test@example.com"})

      assert json_response(conn, 400) == %{
               "success" => false,
               "message" => "The security check failed. Please reload the page and try again."
             }
    end

    test "sends nothing once the requester or the recipient is over the limit", %{conn: conn} do
      reject(&Email.send_newsletter_confirmation/2)

      for limit <- [:hit_requester, :hit_recipient] do
        stub(RateLimit.Newsletter, :hit_requester, fn _conn -> {:allow, 1} end)
        stub(RateLimit.Newsletter, limit, fn _subject -> {:deny, 1000} end)

        conn = post(conn, ~p"/newsletter", %{"email" => "test@example.com"})

        assert json_response(conn, 429) == %{
                 "success" => false,
                 "message" => "Too many sign-up attempts. Please try again later."
               }
      end
    end

    test "successfully sends confirmation email", %{conn: conn} do
      # Given
      email = "test@example.com"

      expect(Email, :send_newsletter_confirmation, fn ^email, verification_url ->
        uri = URI.parse(verification_url)
        assert uri.path == "/newsletter/verify"
        assert %{"token" => token} = URI.decode_query(uri.query)

        assert {:ok, ^email} =
                 Phoenix.Token.verify(TuistWeb.Endpoint, "newsletter_subscription", token, max_age: 2 * 24 * 60 * 60)

        :ok
      end)

      # When
      conn =
        conn
        |> put_req_header("accept", "application/json")
        |> post(~p"/newsletter", %{"email" => email})

      # Then
      assert json_response(conn, 200) == %{
               "success" => true,
               "message" => "Please check your email to confirm your subscription."
             }
    end

    test "returns error when the email API fails", %{conn: conn} do
      # Given
      email = "test@example.com"

      expect(Email, :send_newsletter_confirmation, fn ^email, _verification_url ->
        {:error, {:http_error, 400, %{"error" => "Invalid request"}}}
      end)

      # When
      conn = post(conn, ~p"/newsletter", %{"email" => email})

      # Then
      assert json_response(conn, 400) == %{
               "success" => false,
               "message" => "Something went wrong. Please try again."
             }
    end

    test "returns error when network request fails", %{conn: conn} do
      # Given
      email = "test@example.com"

      expect(Email, :send_newsletter_confirmation, fn ^email, _verification_url ->
        {:error, :timeout}
      end)

      # When
      conn = post(conn, ~p"/newsletter", %{"email" => email})

      # Then
      assert json_response(conn, 400) == %{
               "success" => false,
               "message" => "Something went wrong. Please try again."
             }
    end

    test "returns error without sending when the email is missing or not a string", %{conn: conn} do
      reject(&Email.send_newsletter_confirmation/2)

      for params <- [%{}, %{"email" => ["test@example.com"]}, %{"email" => %{"a" => "b"}}] do
        conn = post(conn, ~p"/newsletter", params)

        assert json_response(conn, 400) == %{
                 "success" => false,
                 "message" => "Something went wrong. Please try again."
               }
      end
    end

    test "rejects anything but one plain address", %{conn: conn} do
      reject(&Email.send_newsletter_confirmation/2)

      for email <- [
            "one@example.com,two@example.com",
            "one@example.com\r\nBcc: two@example.com",
            "One <one@example.com>",
            "one@example。com",
            "=?utf-8?q?one=40example.com=2Ctwo=40example.com?=@example.com"
          ] do
        conn = post(conn, ~p"/newsletter", %{"email" => email})

        assert json_response(conn, 400)["success"] == false
      end
    end

    test "accepts tagged, subdomain and apostrophe addresses", %{conn: conn} do
      stub(Email, :send_newsletter_confirmation, fn _email, _verification_url -> :ok end)

      for email <- ["one+news@example.com", "o'neil@mail.example.co.uk", " One.Two@EXAMPLE.com "] do
        conn = post(conn, ~p"/newsletter", %{"email" => email})

        assert json_response(conn, 200)["success"] == true
      end
    end

    test "accepts a same-origin submission whose cached page carried a stale CSRF token", %{conn: conn} do
      email = "test@example.com"
      expect(Email, :send_newsletter_confirmation, fn ^email, _verification_url -> :ok end)

      conn =
        conn
        |> enforce_csrf()
        |> put_req_header("sec-fetch-site", "same-origin")
        |> post(~p"/newsletter", %{"email" => email, "_csrf_token" => "token-from-a-cached-page"})

      assert %{"success" => true} = json_response(conn, 200)
    end

    test "accepts a submission whose origin matches the public origin without fetch metadata", %{conn: conn} do
      email = "test@example.com"
      expect(Email, :send_newsletter_confirmation, fn ^email, _verification_url -> :ok end)

      conn =
        conn
        |> enforce_csrf()
        |> put_req_header("x-forwarded-proto", "https")
        |> put_req_header("x-forwarded-host", "tuist.dev")
        |> put_req_header("origin", "https://tuist.dev")
        |> post(~p"/newsletter", %{"email" => email})

      assert %{"success" => true} = json_response(conn, 200)
    end

    test "rejects submissions that are not provably same-origin", %{conn: conn} do
      reject(&Email.send_newsletter_confirmation/2)

      for headers <- [
            [],
            [{"origin", "https://evil.example"}],
            [{"sec-fetch-site", "cross-site"}],
            [{"sec-fetch-site", "same-site"}, {"origin", "http://www.example.com"}]
          ] do
        conn = Enum.reduce(headers, enforce_csrf(conn), fn {name, value}, conn -> put_req_header(conn, name, value) end)

        assert_raise InvalidCSRFTokenError, fn ->
          post(conn, ~p"/newsletter", %{"email" => "test@example.com", "_csrf_token" => "token-from-a-cached-page"})
        end
      end
    end
  end

  describe "GET /page" do
    test "raises NotFoundError when page is not found", %{conn: conn} do
      assert_raise NotFoundError, fn ->
        conn
        |> Map.put(:request_path, "//terms")
        |> TuistWeb.Marketing.MarketingController.page(%{})
      end
    end
  end

  describe "GET /terms" do
    test "renders the page with the marketing stylesheet", %{conn: conn} do
      conn = get(conn, "/terms")

      html = html_response(conn, 200)
      assert html =~ "/marketing/assets/bundle.css"
    end
  end

  describe "GET /customers/:slug" do
    @tag :locale
    test "renders the localized Hyperconnect case study", %{conn: conn} do
      conn = get(conn, ~p"/ko/customers/hyperconnect")

      html = html_response(conn, 200)

      assert html =~ "Hyperconnect가 Tuist로 멀티 서비스 파이프라인을 최적화한 방법"
      assert html =~ "복수의 서비스 타깃을 동시에 운영"
    end

    test "redirects external case studies to their source article", %{conn: conn} do
      conn = get(conn, ~p"/customers/delivery-hero")

      assert redirected_to(conn) ==
               "https://deliveryhero.jobs/blog/scaling-ios-application-development-with-tuist/"
    end

    test "renders the customer's before and after figures and onboarding date", %{conn: conn} do
      html = conn |> get(~p"/customers/trendyol") |> html_response(200) |> LazyHTML.from_document()

      rows =
        html
        |> LazyHTML.query("[data-part=results] tbody tr")
        |> Enum.map(fn row -> row |> LazyHTML.query("th, td") |> Enum.map(&LazyHTML.text/1) end)

      assert rows == [
               ["CI build time", "30 min", "10 min"],
               ["Clean Xcode environment ready for UI tests", "15+ min", "~30 s"]
             ]

      assert html |> LazyHTML.query("[data-part=facts]") |> LazyHTML.text() =~
               ~r/Using Tuist since\s+September 2023/
    end

    test "omits the before and after table when a story reports no figures", %{conn: conn} do
      html = conn |> get(~p"/customers/hyperconnect") |> html_response(200)

      refute html =~ ~s(data-part="results")
    end

    test "renders a case study with its generated cover artwork on the social card", %{conn: conn} do
      conn = get(conn, ~p"/customers/monzo")

      html = html_response(conn, 200)
      assert html =~ "/marketing/assets/bundle.css"
      assert html =~ "/open-graph-images/"
    end
  end

  describe "GET /newsletter/verify (states)" do
    test "renders the confirm state", %{conn: conn} do
      email = "test@example.com"
      token = signed_newsletter_token(email)

      conn = get(conn, ~p"/newsletter/verify?token=#{token}")

      html = html_response(conn, 200)
      assert html =~ ~s(id="marketing-newsletter-verify")
      assert html =~ "Confirm Subscription"
      assert html =~ "Confirm subscription"
      assert html =~ ~s(name="token" value="#{token}")
      assert html =~ "/marketing/assets/bundle.css"
    end

    test "renders the failed state for an invalid token", %{conn: conn} do
      conn = get(conn, ~p"/newsletter/verify?token=invalid")

      html = html_response(conn, 200)
      assert html =~ ~s(id="marketing-newsletter-verify")
      assert html =~ "Newsletter Verification Failed"
      assert html =~ "Subscribe again"
    end

    test "renders the subscribed state after confirming", %{conn: conn} do
      email = "test@example.com"
      token = signed_newsletter_token(email)
      expect(Email, :add_to_newsletter_list, fn ^email -> :ok end)

      conn = post(conn, ~p"/newsletter/verify", %{"token" => token})

      html = html_response(conn, 200)
      assert html =~ ~s(id="marketing-newsletter-verify")
      assert html =~ "Successfully Subscribed!"
      assert html =~ "Back to home"
    end

    test "is not stored by shared caches", %{conn: conn} do
      token = signed_newsletter_token("test@example.com")

      conn = get(conn, ~p"/newsletter/verify?token=#{token}")

      assert get_resp_header(conn, "cache-control") == ["private, no-store"]
    end
  end

  describe "GET /newsletter/verify" do
    test "shows a confirmation page with a valid token", %{conn: conn} do
      # Given
      email = "test@example.com"
      token = signed_newsletter_token(email)

      # When
      conn = get(conn, ~p"/newsletter/verify?token=#{token}")

      # Then
      assert html_response(conn, 200)
      assert get_resp_header(conn, "cache-control") == ["private, no-store"]
      assert conn.assigns.email == email
      assert conn.assigns.verification_token == token
      assert conn.assigns.subscription_confirmed == false
      assert conn.assigns.error_message == nil
      assert conn.assigns.head_title == "Confirm Subscription"
    end

    test "does not accept legacy base64 email tokens", %{conn: conn} do
      # Given
      token = Base.encode64("test@example.com")

      # When
      conn = get(conn, ~p"/newsletter/verify?token=#{token}")

      # Then
      assert html_response(conn, 200)
      assert conn.assigns.email == nil

      assert conn.assigns.error_message ==
               "Invalid verification link. Please try signing up again."

      assert conn.assigns.head_title == "Newsletter Verification Failed"
    end

    test "shows error page when token is invalid", %{conn: conn} do
      # Given
      invalid_token = "invalid-token"

      # When
      conn = get(conn, ~p"/newsletter/verify?token=#{invalid_token}")

      # Then
      assert html_response(conn, 200)
      assert conn.assigns.email == nil

      assert conn.assigns.error_message ==
               "Invalid verification link. Please try signing up again."

      assert conn.assigns.head_title == "Newsletter Verification Failed"
    end

    test "shows error page when no token provided", %{conn: conn} do
      # When
      conn = get(conn, ~p"/newsletter/verify")

      # Then
      assert html_response(conn, 200)
      assert conn.assigns.email == nil

      assert conn.assigns.error_message ==
               "Verification link expired or invalid. Please try signing up again."

      assert conn.assigns.head_title == "Newsletter Verification Failed"
    end
  end

  describe "POST /newsletter/verify" do
    test "rejects requests that only accept JSON as not acceptable", %{conn: conn} do
      reject(&Email.add_to_newsletter_list/1)

      assert_error_sent 406, fn ->
        conn
        |> put_req_header("accept", "application/json")
        |> post(~p"/newsletter/verify", %{"token" => signed_newsletter_token("test@example.com")})
      end
    end

    test "subscribes email with a valid token", %{conn: conn} do
      # Given
      email = "test@example.com"
      token = signed_newsletter_token(email)

      expect(Email, :add_to_newsletter_list, fn ^email ->
        :ok
      end)

      # When
      conn = post(conn, ~p"/newsletter/verify", %{"token" => token})

      # Then
      assert html_response(conn, 200)
      assert conn.assigns.email == email
      assert conn.assigns.subscription_confirmed == true
      assert conn.assigns.error_message == nil
      assert conn.assigns.head_title == "Successfully Subscribed!"
    end

    test "shows error page when the email API fails during verification", %{conn: conn} do
      # Given
      email = "test@example.com"
      token = signed_newsletter_token(email)

      expect(Email, :add_to_newsletter_list, fn ^email ->
        {:error, {:http_error, 400}}
      end)

      # When
      conn = post(conn, ~p"/newsletter/verify", %{"token" => token})

      # Then
      assert html_response(conn, 200)
      assert conn.assigns.email == nil
      assert conn.assigns.error_message == "Verification failed. Please try signing up again."
      assert conn.assigns.head_title == "Newsletter Verification Failed"
    end

    test "shows error page when token is invalid", %{conn: conn} do
      # When
      conn = post(conn, ~p"/newsletter/verify", %{"token" => "invalid-token"})

      # Then
      assert html_response(conn, 200)
      assert conn.assigns.email == nil

      assert conn.assigns.error_message ==
               "Invalid verification link. Please try signing up again."

      assert conn.assigns.head_title == "Newsletter Verification Failed"
    end

    test "shows error page when no token provided", %{conn: conn} do
      # When
      conn = post(conn, ~p"/newsletter/verify", %{})

      # Then
      assert html_response(conn, 200)
      assert conn.assigns.email == nil

      assert conn.assigns.error_message ==
               "Verification link expired or invalid. Please try signing up again."

      assert conn.assigns.head_title == "Newsletter Verification Failed"
    end

    test "confirms from a same-origin form whose page carried a stale CSRF token", %{conn: conn} do
      email = "test@example.com"
      token = signed_newsletter_token(email)
      expect(Email, :add_to_newsletter_list, fn ^email -> :ok end)

      conn =
        conn
        |> enforce_csrf()
        |> put_req_header("sec-fetch-site", "same-origin")
        |> post(~p"/newsletter/verify", %{"token" => token, "_csrf_token" => "token-from-a-cached-page"})

      assert html_response(conn, 200) =~ "Successfully Subscribed!"
      assert conn.assigns.subscription_confirmed == true
      assert get_resp_header(conn, "cache-control") == ["private, no-store"]
    end

    test "rejects submissions that are not provably same-origin", %{conn: conn} do
      reject(&Email.add_to_newsletter_list/1)
      token = signed_newsletter_token("test@example.com")

      for headers <- [[], [{"origin", "https://evil.example"}], [{"sec-fetch-site", "cross-site"}]] do
        conn = Enum.reduce(headers, enforce_csrf(conn), fn {name, value}, conn -> put_req_header(conn, name, value) end)

        assert_raise InvalidCSRFTokenError, fn ->
          post(conn, ~p"/newsletter/verify", %{"token" => token})
        end
      end
    end
  end

  defp enforce_csrf(conn), do: Plug.Conn.put_private(conn, :plug_skip_csrf_protection, false)

  defp signed_newsletter_token(email) do
    Phoenix.Token.sign(TuistWeb.Endpoint, "newsletter_subscription", email)
  end

  defp software_application(html) do
    html
    |> Floki.parse_document!()
    |> Floki.find("script[type='application/ld+json']")
    |> Enum.map(&(&1 |> Floki.text(js: true) |> JSON.decode!()))
    |> Enum.find(&(&1["@type"] == "SoftwareApplication"))
  end
end
