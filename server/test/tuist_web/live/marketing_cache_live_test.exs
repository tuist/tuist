defmodule TuistWeb.Marketing.MarketingCacheLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use TuistTestSupport.Cases.LiveCase, async: true

  import Phoenix.LiveViewTest

  describe "GET /cache" do
    test "renders the page with the marketing stylesheet", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/cache")

      assert html =~ "/marketing/assets/bundle.css"
      assert html =~ "Reuse what you&#39;ve"
      assert html =~ "Everything you&#39;d want from a cache"

      document = Floki.parse_document!(html)

      assert Floki.attribute(
               document,
               ~s(#marketing-cache > header [data-part="actions"] a[data-variant="primary"]),
               "href"
             ) ==
               ["https://tuist.dev/en/docs/guides/features/cache"]

      assert Floki.attribute(
               document,
               ~s(#marketing-cache > header [data-part="actions"] a[data-variant="secondary"]),
               "href"
             ) ==
               ["https://cal.tuist.dev/team/tuist/tuist?overlayCalendar=true"]

      assert document
             |> Floki.find(~s(#marketing-cache > header [data-part="actions"] a))
             |> Enum.map(&(&1 |> Floki.text() |> String.trim())) ==
               ["Get started", "Talk to us"]

      assert Floki.attribute(document, ~s([data-part="cta"] a[data-variant="primary"]), "href") ==
               ["/runners"]
    end
  end
end
