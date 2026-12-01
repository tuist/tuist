defmodule TuistWeb.Marketing.PageviewControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: false

  import Ecto.Query

  alias Tuist.ClickHouseRepo
  alias Tuist.Marketing.Attribution.Landing
  alias Tuist.Marketing.Attribution.Pageview

  @browser "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 Safari/605.1.15"

  # Each test sends from its own address, so other tests' views do not spend
  # its rate-limit budget.
  setup %{conn: conn} do
    host = URI.parse(Tuist.Environment.app_url()).host
    %{conn: %{conn | remote_ip: {10, 77, 0, rem(System.unique_integer([:positive]), 250)}}, host: host}
  end

  defp beacon(conn, url, referrer, opts \\ []) do
    origin = Keyword.get(opts, :origin, url |> URI.parse() |> Map.merge(%{path: nil, query: nil}) |> URI.to_string())

    conn
    |> put_req_header("user-agent", Keyword.get(opts, :user_agent, @browser))
    |> put_req_header("content-type", "text/plain;charset=UTF-8")
    |> then(&if(origin, do: put_req_header(&1, "origin", origin), else: &1))
    |> post("/api/marketing/pageviews", JSON.encode!(%{u: url, r: referrer}))
  end

  defp views(path) do
    Pageview.Buffer.flush()
    ClickHouseRepo.all(from(p in Pageview, where: p.path == ^path))
  end

  defp landings(campaign) do
    Landing.Buffer.flush()
    ClickHouseRepo.all(from(l in Landing, where: l.campaign == ^campaign))
  end

  test "counts an entrance from another site with its campaign, under the page's English path", %{conn: conn, host: host} do
    path = "/docs/pv-#{System.unique_integer([:positive])}"

    conn =
      beacon(
        conn,
        "https://#{host}/en#{path}/?utm_source=News.ycombinator.com&utm_campaign=launch",
        "https://news.ycombinator.com/item?id=1"
      )

    assert response(conn, 204)

    assert [
             %{
               site: ^host,
               locale: "en",
               entrance: true,
               referrer_host: "news.ycombinator.com",
               source: "news.ycombinator.com",
               campaign: "launch"
             }
           ] = views(path)
  end

  test "counts a link followed within the site as a view but not an entrance", %{conn: conn, host: host} do
    path = "/pv-internal-#{System.unique_integer([:positive])}"

    beacon(conn, "https://#{host}#{path}", "https://#{host}/pricing")

    assert [%{entrance: false, referrer_host: "", locale: ""}] = views(path)
  end

  test "counts struo.run pages without touching their paths", %{conn: conn} do
    path = "/ko-#{System.unique_integer([:positive])}"

    beacon(conn, "https://struo.run#{path}", "")

    assert [%{site: "struo.run", entrance: true, locale: ""}] = views(path)
  end

  test "records a struo.run campaign entrance as a struo.run landing", %{conn: conn} do
    campaign = "struo-entrance-#{System.unique_integer([:positive])}"

    beacon(conn, "https://struo.run/docs/?utm_source=x&utm_campaign=#{campaign}", "https://t.co/abc")
    beacon(conn, "https://struo.run/pricing?utm_source=x&utm_campaign=#{campaign}", "https://struo.run/docs")

    assert [%{site: "struo.run", source: "x", path: "/docs", referrer_host: "t.co"}] = landings(campaign)
  end

  test "never records a landing for a tuist.dev pageview, which AttributionPlug already counts", %{conn: conn, host: host} do
    campaign = "tuist-entrance-#{System.unique_integer([:positive])}"

    beacon(conn, "https://#{host}/about?utm_source=x&utm_campaign=#{campaign}", "https://t.co/abc")

    assert [%{entrance: true, campaign: ^campaign}] = "/about" |> views() |> Enum.filter(&(&1.campaign == campaign))
    assert landings(campaign) == []
  end

  test "ignores other sites, foreign origins, missing origins and crawlers", %{conn: conn, host: host} do
    path = "/pv-ignored-#{System.unique_integer([:positive])}"

    assert conn |> beacon("https://example.org#{path}", "") |> response(204)
    beacon(build_conn(), "https://#{host}#{path}", "", origin: "https://example.org")
    beacon(build_conn(), "https://#{host}#{path}", "", origin: nil)
    beacon(build_conn(), "https://#{host}#{path}", "", user_agent: "GPTBot/1.1")

    assert build_conn()
           |> put_req_header("content-type", "text/plain")
           |> post("/api/marketing/pageviews", "not json")
           |> response(204)

    assert views(path) == []
  end
end
