defmodule TuistWeb.Marketing.MarketingBlogLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use TuistTestSupport.Cases.LiveCase, async: true

  import Phoenix.LiveViewTest

  alias Tuist.Marketing.Blog.CoverArtwork
  alias Tuist.Marketing.Content

  describe "GET /blog" do
    test "archived posts remain crawlable at their original URLs outside the current feeds", %{conn: conn} do
      stub(Tuist.Environment, :prod?, fn -> true end)
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)

      path = "/blog/2024/02/07/unveiling-tuist-4-and-tuist-cloud"
      index = conn |> get("/blog?search=Codemagic") |> html_response(200)
      assert index |> find(~s(a[href="/blog/archive"])) |> Floki.text() |> String.trim() == "Archive"
      refute index =~ path

      refute conn |> get("/blog/rss.xml") |> response(200) =~ "#{path}</guid>"
      refute conn |> get("/blog/atom.xml") |> response(200) =~ "#{path}</id>"

      archive_conn = get(conn, "/blog/archive")
      assert get_resp_header(archive_conn, "x-robots-tag") == ["index, follow"]
      archive = html_response(archive_conn, 200)
      assert archive =~ ~s(href="#{path}")
      refute archive =~ "/blog/2025/11/26/opening-registry"

      article = get(conn, path)
      assert get_resp_header(article, "x-robots-tag") == ["index, follow"]
      document = article |> html_response(200) |> Floki.parse_document!()
      assert [_] = Floki.find(document, ~s([data-part="archive-notice"]))
      assert Floki.attribute(document, ~s(link[rel="canonical"]), "href") == [Tuist.Environment.app_url(path: path)]
      assert [] == Floki.find(document, ~s(meta[name="robots"][content*="noindex"]))
      assert conn |> get("/sitemap.xml") |> response(200) =~ "<loc>#{Tuist.Environment.app_url(path: path)}</loc>"
    end

    test "renders the blog with the marketing stylesheet", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/blog")

      assert html =~ "/marketing/assets/bundle.css"
    end

    test "describes the engineering topics in page metadata and Markdown", %{conn: conn} do
      title = "Tuist Blog: engineering and build infrastructure"

      description =
        "Engineering articles from Tuist on build infrastructure, developer workflows, and coding agents, with product updates and technical decisions."

      for path <- ["/blog", "/blog?category=learn&view=list"] do
        document = conn |> get(path) |> html_response(200) |> Floki.parse_document!()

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
      end

      markdown = conn |> get("/marketing-markdown/blog") |> response(200)
      assert markdown =~ description
    end

    test "keeps the most recent post in the grid", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/blog")

      latest_post_title =
        "en" |> Content.get_entries() |> List.first() |> Content.get_entry_title()

      assert html |> posts_section() |> String.contains?(latest_post_title)
    end
  end

  describe "GET /blog (cover artwork)" do
    test "cards render the inline SVG cover for posts with artwork and the image otherwise", %{conn: conn} do
      stub(CoverArtwork, :available?, fn basename -> basename == "smart-before-fast" end)
      stub(CoverArtwork, :svg, fn "smart-before-fast", :page -> ~s(<svg data-part="artwork">cover</svg>) end)

      {:ok, _lv, html} = live(conn, ~p"/blog?category=learn")

      assert html =~ ~s(<svg data-part="artwork">cover</svg>)
      assert html =~ ~s(data-part="image")
    end

    test "case study cards render the customers page's cover artwork", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/blog?category=case-studies")

      # Monzo has a logo under priv/marketing/customers/logos, so its card
      # carries the generated dot-field artwork rather than the OG photo.
      assert html =~ ~s(<svg data-part="artwork")
      assert html =~ "Monzo"
    end
  end

  describe "GET /blog (view switcher)" do
    test "defaults to the card grid", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/blog")

      assert [_] = find(html, ~s(#marketing-blog > [data-part="posts"]))
      assert [] == find(html, ~s(#marketing-blog > [data-part="list"]))

      assert length(find(html, ~s(#marketing-blog > [data-part="posts"] > [data-part="post-item"] > [data-part="post"]))) ==
               9
    end

    test "?view=list renders rows of title, category and date cells", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/blog?view=list")

      assert [] == find(html, ~s(#marketing-blog > [data-part="posts"]))

      rows = find(html, ~s(#marketing-blog > [data-part="list"] > [data-part="row-item"] > [data-part="row"]))

      # The list fits more per page than the card grid's 9.
      assert length(rows) == 20

      first_row = List.first(rows)
      assert [_] = Floki.find(first_row, ~s([data-column="title"]))
      assert [_] = Floki.find(first_row, ~s([data-column="category"]))
      assert [_] = Floki.find(first_row, ~s([data-column="date"]))
    end

    test "a remembered view cookie decides the first render", %{conn: conn} do
      {:ok, _lv, html} =
        conn
        |> put_req_cookie("tuist_blog_view", "list")
        |> live(~p"/blog")

      assert [_] = find(html, ~s(#marketing-blog > [data-part="list"]))
    end

    test "an explicit view in the URL beats the remembered one", %{conn: conn} do
      {:ok, lv, html} =
        conn
        |> put_req_cookie("tuist_blog_view", "list")
        |> live(~p"/blog?view=grid")

      assert [_] = find(html, ~s(#marketing-blog > [data-part="posts"]))

      # Toggling back to the grid drops the param, which must not hand the
      # decision back to the cookie.
      html = lv |> element(~s([aria-label="Grid view"])) |> render_click()

      assert [_] = find(html, ~s(#marketing-blog > [data-part="posts"]))
    end

    test "the view survives filtering and pagination links", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/blog?view=list")

      html =
        lv
        |> element(~s([data-part="category"]), "Learn")
        |> render_click()

      assert [_] = find(html, ~s(#marketing-blog > [data-part="list"]))
      assert_patched(lv, "/blog?category=learn&view=list")
    end
  end

  describe "GET /blog (compact filters)" do
    test "the category dropdown lists every category plus All", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/blog")

      items = find(html, ~s([data-part="item"]))
      labels = Enum.map(items, &Floki.attribute(&1, "data-label"))

      assert ["All"] in labels
      assert ["Product"] in labels
    end

    test "the search field stays closed until the toggle is clicked", %{conn: conn} do
      {:ok, lv, html} = live(conn, ~p"/blog")

      assert [] == find(html, ~s([data-part="filters-bar"][data-search-open]))

      html = lv |> element(~s([data-part="search-toggle"])) |> render_click()

      assert [_] = find(html, ~s([data-part="filters-bar"][data-search-open]))
      assert [_] = find(html, ~s([data-part="clear-search"]))
    end

    test "an active query opens the field on load", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/blog?search=cache")

      assert [_] = find(html, ~s([data-part="filters-bar"][data-search-open]))
    end

    test "emptying the query keeps the field open, the X closes and clears it", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/blog?search=cache")

      html = lv |> form(~s(#marketing-blog form), %{"search" => ""}) |> render_change()
      assert [_] = find(html, ~s([data-part="filters-bar"][data-search-open]))

      html = lv |> element(~s([data-part="clear-search"])) |> render_click()
      assert [] == find(html, ~s([data-part="filters-bar"][data-search-open]))
      assert_patched(lv, "/blog")
    end
  end

  defp find(html, selector) do
    html |> Floki.parse_document!() |> Floki.find(selector)
  end

  defp posts_section(html) do
    html
    |> Floki.parse_document!()
    |> Floki.find(~s([data-part="posts"]))
    |> Floki.raw_html()
  end
end
