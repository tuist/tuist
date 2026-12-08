defmodule TuistWeb.ZeroToBazelTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use TuistTestSupport.Cases.LiveCase, async: true
  use Mimic

  import Phoenix.LiveViewTest

  alias Tuist.BazelMigrations

  setup do
    stub(BazelMigrations, :enabled?, fn _user -> true end)
    stub(BazelMigrations, :launched?, fn -> true end)
    :ok
  end

  describe "the landing page" do
    test "is a standalone, indexable page with its canonical URL and FAQ markup", %{conn: conn} do
      html = conn |> get(~p"/zero-to-bazel") |> html_response(200)
      document = Floki.parse_document!(html)

      assert [canonical] = Floki.attribute(document, "link[rel=canonical]", "href")
      assert URI.parse(canonical).path == "/zero-to-bazel"
      assert Floki.find(document, "meta[name=robots]") == []
      assert html =~ ~s("@type":"FAQPage")
      # Nothing from the dashboard or marketing site: no scripts or stylesheets.
      assert Floki.attribute(document, "script[src]", "src") == []
      assert Floki.find(document, "link[rel=stylesheet]") == []
    end

    test "doesn't exist for visitors the flag doesn't name", %{conn: conn} do
      stub(BazelMigrations, :enabled?, fn _user -> false end)

      assert_error_sent 404, fn -> get(conn, ~p"/zero-to-bazel") end
      assert_error_sent 404, fn -> live(conn, ~p"/zero-to-bazel/start") end
    end

    test "before launch, tells crawlers to stay away even when it renders", %{conn: conn} do
      stub(BazelMigrations, :launched?, fn -> false end)

      conn = get(conn, ~p"/zero-to-bazel")
      document = conn |> html_response(200) |> Floki.parse_document!()

      assert get_resp_header(conn, "x-robots-tag") == ["noindex, nofollow"]
      assert Floki.attribute(document, "meta[name=robots]", "content") == ["noindex, nofollow"]
      assert Floki.find(document, "link[rel=canonical]") == []
    end
  end

  test "the start page asks a signed-out visitor to sign in with GitHub and come back", %{conn: conn} do
    {:ok, _lv, html} = live(conn, ~p"/zero-to-bazel/start")

    assert ["/users/auth/github?return_to=%2Fzero-to-bazel%2Fstart"] =
             html |> Floki.parse_document!() |> Floki.attribute("#zero-to-bazel-github", "href")
  end
end
