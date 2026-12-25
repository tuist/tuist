defmodule TuistWeb.Marketing.MarketingBlogPostLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use TuistTestSupport.Cases.LiveCase, async: true

  import Phoenix.LiveViewTest

  alias Tuist.Marketing.Blog
  alias Tuist.Marketing.Blog.CoverArtwork
  alias TuistWeb.Marketing.StructuredMarkup

  describe "GET /blog/:year/:month/:day/:slug" do
    @tag :locale
    test "unavailable article locales temporarily redirect to the exact English source", %{conn: conn} do
      for locale <- ~w(zh_Hant zh_Hans yue_Hant ka) do
        response = get(conn, "/#{locale}/blog/2025/11/26/opening-registry?utm_source=audit&x=a%2Fb")

        assert redirected_to(response, 302) == "/blog/2025/11/26/opening-registry?utm_source=audit&x=a%2Fb"
      end
    end

    test "English articles have query-free self-canonicals and only available alternates", %{conn: conn} do
      path = "/blog/2025/11/26/opening-registry"
      document = conn |> get(path <> "?utm_source=audit") |> html_response(200) |> Floki.parse_document!()

      assert Floki.attribute(Floki.find(document, ~s(link[rel="canonical"])), "href") == [
               Tuist.Environment.app_url(path: path)
             ]

      assert Floki.attribute(Floki.find(document, "link[hreflang]"), "hreflang") == ["en", "x-default"]
      assert document |> Floki.find("#blog-post-content") |> Floki.text() =~ "released"
    end

    @tag :locale
    test "a nonexistent source stays a real 404 in every locale", %{conn: conn} do
      for prefix <- ["", "/ko"],
          path <- ["/blog/2025/11/25/opening-registry", "/blog/2025/11/26/unknown-post"] do
        assert_error_sent 404, fn -> get(conn, prefix <> path) end
      end
    end

    test "plain posts are cacheable without a session", %{conn: conn} do
      response = get(conn, ~p"/blog/2025/11/17/smart-before-fast")
      html = html_response(response, 200)

      assert html =~ "Build Smart Before You Build Fast"
      assert ["public" <> _] = get_resp_header(response, "cache-control")
      assert get_resp_header(response, "set-cookie") == []
      refute html =~ "data-phx-session"
    end

    test "plain posts still mount LiveView with a cookie or query", %{conn: conn} do
      path = ~p"/blog/2025/11/17/smart-before-fast"
      assert {:ok, _, _} = live(put_req_cookie(conn, "tuist_blog_view", "list"), path)
      assert {:ok, _, _} = live(conn, path <> "?utm_source=audit")
    end

    test "renders the post with the marketing stylesheet", %{conn: conn} do
      html = conn |> get(~p"/blog/2025/11/17/smart-before-fast") |> html_response(200)

      assert html =~ "/marketing/assets/bundle.css"
      assert html =~ "Build Smart Before You Build Fast"
    end

    test "renders the post's cover artwork inline and on the social card", %{conn: conn} do
      stub(CoverArtwork, :available?, fn basename -> basename == "smart-before-fast" end)
      stub(CoverArtwork, :svg, fn "smart-before-fast", _theme -> ~s(<svg data-part="artwork">cover</svg>) end)

      html = conn |> get(~p"/blog/2025/11/17/smart-before-fast") |> html_response(200)

      document = Floki.parse_document!(html)
      assert [_] = Floki.find(document, ~s([data-part="image"] > svg[data-part="artwork"]))
      assert [url] = document |> Floki.find(~s(meta[property="og:image"])) |> Floki.attribute("content")
      assert String.starts_with?(url, Tuist.Environment.app_url(path: "/open-graph-images/"))
    end

    test "closes with the three most recent other posts", %{conn: conn} do
      html = conn |> get(~p"/blog/2025/11/17/smart-before-fast") |> html_response(200)

      expected_titles =
        Blog.get_posts()
        |> Enum.reject(&(&1.slug == "/blog/2025/11/17/smart-before-fast"))
        |> Enum.take(3)
        |> Enum.map(& &1.title)

      read_next =
        html
        |> String.split(~s(data-part="read-next"))
        |> List.last()

      for title <- expected_titles do
        assert read_next =~ title |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
      end
    end

    test "the Bazel announcement renders its live dashboard", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/blog/2026/09/09/bazel")

      assert html =~ ~s(data-part="bazel-dashboard-lab")
      assert html =~ "Live from tuist/kura"
      assert html =~ "No Bazel invocations in the last 30 days yet."
      assert html =~ ~s(data-part="bazel-timeline-showcase")
    end

    test "the new Tuist post renders the anonymized rack model", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/blog/2026/09/12/the-new-tuist")

      # The navbar and footer carry their own data-part="brand", so the
      # anonymisation check is scoped to the rack scene itself.
      rack_scene =
        html
        |> Floki.parse_document!()
        |> Floki.find(~s([data-part="rack-scene"]))
        |> Floki.raw_html()

      assert rack_scene =~ ~s(data-logo-src="/marketing/images/brand/tuist-logo.svg")
      refute rack_scene =~ ~s(data-part="brand")
      refute html =~ "RACK MODEL"
      refute html =~ "Panels removed"
      refute html =~ "PILOT CONFIGURATION"
      refute html =~ "RACK ELEVATION"
    end

    test "the new Tuist post exposes complete search metadata", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/blog/2026/09/12/the-new-tuist")

      assert html =~ "The new Tuist, from build toolchains to bare metal"
      assert html =~ "Tuist is becoming vertically integrated build infrastructure"

      post = Enum.find(Blog.get_posts(), &(&1.slug == "/blog/2026/09/12/the-new-tuist"))
      structured_data = StructuredMarkup.get_blog_post_structured_markup_data(post)

      assert [image_url] = structured_data["image"]
      assert image_url =~ "/marketing/images/blog/2026/09/12/og.png"
      refute Map.has_key?(structured_data, "articleBody")
    end
  end
end
