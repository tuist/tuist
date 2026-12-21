defmodule TuistWeb.Plugs.AttributionPlugTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use Mimic

  import Ecto.Query

  alias Tuist.ClickHouseRepo
  alias Tuist.Marketing.Attribution.AgentRead
  alias Tuist.Marketing.Attribution.Landing
  alias Ueberauth.Strategy.Github.OAuth

  @browser "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 Safari/605.1.15"

  # Each test sends from its own address, so other tests' campaign links do
  # not spend its attribution budget.
  setup %{conn: conn} do
    %{conn: %{conn | remote_ip: {10, 76, 0, rem(System.unique_integer([:positive]), 250)}}}
  end

  defp visit(conn, path, referer, user_agent \\ @browser) do
    conn
    |> put_req_header("user-agent", user_agent)
    |> then(&if(referer, do: put_req_header(&1, "referer", referer), else: &1))
    |> get(path)
  end

  defp landings(campaign) do
    Landing.Buffer.flush()
    ClickHouseRepo.all(from(l in Landing, where: l.campaign == ^campaign))
  end

  test "counts a campaign landing from another site and keeps it out of shared caches", %{conn: conn} do
    conn = visit(conn, "/about?utm_source=ChatGPT.com&utm_medium=AI&utm_campaign=landing-test", "https://chatgpt.com/c/1")

    assert html_response(conn, 200)
    assert get_resp_header(conn, "cache-control") == ["private, no-store"]

    assert [%{source: "chatgpt.com", medium: "ai", referrer_host: "chatgpt.com", path: "/about", site: "tuist.dev"}] =
             landings("landing-test")
  end

  test "records a landing reported for another site under that site" do
    Tuist.Marketing.Attribution.record_landing(
      %{source: "x", campaign: "struo-site-test"},
      "/changelog",
      "t.co",
      "struo.run"
    )

    assert [%{site: "struo.run", source: "x", path: "/changelog"}] = landings("struo-site-test")
  end

  test "does not count a campaign page reached from within the site", %{conn: conn} do
    conn = visit(conn, "/pricing?utm_source=chatgpt.com&utm_campaign=internal-test", "http://www.example.com/about")

    assert get_resp_header(conn, "cache-control") == ["private, no-store"]
    assert landings("internal-test") == []
  end

  test "counts a visit that arrives without a Referer", %{conn: conn} do
    visit(conn, "/about?utm_source=chatgpt.com&utm_campaign=no-referer-test", nil)

    assert [%{source: "chatgpt.com", referrer_host: "", path: "/about"}] = landings("no-referer-test")
  end

  test "counts a visit once on the page a redirect sends it to", %{conn: conn} do
    conn = visit(conn, "/case-studies?utm_source=chatgpt.com&utm_campaign=redirect-test", "https://chatgpt.com/")
    assert redirected_to(conn, 301) =~ "/customers?"

    conn
    |> redirected_to(301)
    |> then(&visit(%{build_conn() | remote_ip: conn.remote_ip}, &1, "https://chatgpt.com/"))
    |> html_response(200)

    assert [%{path: "/customers"}] = landings("redirect-test")
  end

  test "does not count crawlers", %{conn: conn} do
    visit(conn, "/about?utm_source=chatgpt.com&utm_campaign=crawler-test", "https://chatgpt.com/", "GPTBot/1.1")

    assert landings("crawler-test") == []
  end

  test "leaves pages without a campaign cacheable", %{conn: conn} do
    conn = visit(conn, "/about", "https://chatgpt.com/")

    assert get_resp_header(conn, "cache-control") == ["public, max-age=60, stale-while-revalidate=86400"]
  end

  test "puts the referring site of a sign-up page visit into its URL instead of the session", %{conn: conn} do
    conn = visit(conn, "/users/register?return_to=/x", "https://news.ycombinator.com/item?id=1")

    assert redirected_to(conn) =~ "/users/register?"

    assert %{"utm_source" => "news.ycombinator.com", "utm_medium" => "referral", "return_to" => "/x"} =
             conn |> redirected_to() |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()

    assert conn |> get_resp_header("set-cookie") |> Enum.join() |> String.contains?("utm") == false
  end

  test "keeps the sign-up page's own query exactly when adding the referring site", %{conn: conn} do
    conn = visit(conn, "/users/register?a[b]=1&x=1&x=2", "https://news.ycombinator.com/")

    assert redirected_to(conn) ==
             "/users/register?a[b]=1&x=1&x=2&utm_medium=referral&utm_source=news.ycombinator.com"
  end

  describe "one client sending campaign links in a loop" do
    @long_campaign String.duplicate("c", 200)

    # A client address no earlier test or repeat has sent from, so the whole
    # per-address budget is this test's. Other tests spend the same budget
    # (PageviewController's struo.run landings, from 10.77.0.x), so the
    # fd00:77::/32 block is this module's alone. All 64 bits of the unique
    # integer go into the address: it advances in strides, so folding it into
    # a few bits repeats addresses.
    defp new_client do
      <<a::16, b::16, c::16, d::16>> = <<System.unique_integer([:positive])::64>>
      %{build_conn() | remote_ip: {0xFD00, 0x77, 0, 0, a, b, c, d}}
    end

    defp held_oauth_states(cache) do
      # The cache is shared with other modules, whose keys need not be strings.
      cache
      |> Cachex.keys()
      |> Enum.count(&(is_binary(&1) and String.starts_with?(&1, "signup_attribution-oauth_state-")))
    end

    test "holds a bounded number of OAuth sign-up campaigns on the server" do
      # The test configuration has no GitHub app to build the redirect from.
      stub(OAuth, :authorize_url!, fn params ->
        "https://github.com/login/oauth/authorize?" <> URI.encode_query(params)
      end)

      before = held_oauth_states(:tuist)

      client = new_client()

      for i <- 1..1_000 do
        conn = visit(client, "/users/auth/github?utm_source=s#{i}&utm_campaign=#{@long_campaign}", nil)

        assert conn.status == 302
      end

      assert held_oauth_states(:tuist) - before == 20
    end

    test "counts a bounded number of landings" do
      tag = "flood-#{System.unique_integer([:positive])}"

      client = new_client()

      for i <- 1..1_000 do
        visit(client, "/about?utm_source=#{tag}-#{i}&utm_campaign=#{tag}", nil)
      end

      assert length(landings(tag)) == 20
    end

    test "keeps counting other clients after one is limited" do
      tag = "other-#{System.unique_integer([:positive])}"

      limited = new_client()
      for i <- 1..200, do: visit(limited, "/about?utm_source=x#{i}&utm_campaign=#{tag}", nil)
      visit(new_client(), "/about?utm_source=real&utm_campaign=#{tag}", nil)

      assert Enum.any?(landings(tag), &(&1.source == "real"))
    end
  end

  test "leaves sign-up pages with a campaign and their page, or reached from outside the public site, alone", %{
    conn: conn
  } do
    assert conn |> visit("/users/register?utm_source=newsletter", "https://news.ycombinator.com/") |> html_response(200)
    assert build_conn() |> visit("/users/register?from_page=/pricing", "http://www.example.com/") |> html_response(200)
    assert build_conn() |> visit("/users/register", "http://www.example.com/users/log_in") |> html_response(200)
  end

  test "puts the marketing or documentation page a sign-up started from into its URL, without a trailing slash" do
    assert build_conn() |> visit("/users/register?x=1", "http://www.example.com/pricing/") |> redirected_to() ==
             "/users/register?x=1&from_page=%2Fpricing"

    assert build_conn() |> visit("/users/log_in", "http://www.example.com/") |> redirected_to() ==
             "/users/log_in?from_page=%2F"

    # A page from another site is a referral, never a page of this one.
    query =
      build_conn()
      |> visit("/users/register", "https://example.org/pricing")
      |> redirected_to()
      |> URI.parse()
      |> Map.fetch!(:query)
      |> URI.decode_query()

    assert query == %{"utm_source" => "example.org", "utm_medium" => "referral"}
  end

  describe "agent reads" do
    # A Cloudflare edge address, which `TuistWeb.RemoteIp` trusts to speak
    # for the client.
    @edge {104, 22, 160, 71}

    defp agent_fetch(path, agent, opts \\ []) do
      %{build_conn() | remote_ip: Keyword.get(opts, :peer, @edge), host: URI.parse(Tuist.Environment.app_url()).host}
      |> put_req_header("user-agent", "Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko); compatible; #{agent}/1.0")
      |> put_req_header("x-tuist-known-bot", Keyword.get(opts, :known_bot, "true"))
      |> put_req_header("x-tuist-bot-category", Keyword.get(opts, :category, "AI Assistant"))
      |> put_req_header("accept", Keyword.get(opts, :accept, "text/html"))
      |> get(path)
    end

    defp agent_reads(agent) do
      AgentRead.Buffer.flush()
      ClickHouseRepo.all(from(r in AgentRead, where: r.agent == ^agent))
    end

    test "counts a page a verified agent fetched, and its Markdown as the same page, with its category" do
      agent = "Probe#{System.unique_integer([:positive])}-User"
      site = URI.parse(Tuist.Environment.app_url()).host

      assert agent |> then(&agent_fetch("/about", &1)) |> html_response(200)

      assert agent
             |> then(&agent_fetch("/marketing-markdown/about", &1, category: "Search Engine Crawler"))
             |> response(200)

      assert [
               %{site: ^site, path: "/about", locale: "", category: "AI Assistant"},
               %{site: ^site, path: "/about", locale: "", category: "Search Engine Crawler"}
             ] = agent |> agent_reads() |> Enum.sort_by(& &1.category)
    end

    test "counts Markdown asked for by Accept or by URL as its page, and the llms.txt indexes" do
      agent = "Probe#{System.unique_integer([:positive])}-User"

      negotiated = agent_fetch("/pricing", agent, accept: "text/markdown")
      assert response_content_type(negotiated, :markdown) =~ "text/markdown"
      assert agent |> then(&agent_fetch("/en/docs-markdown/guides/install-tuist", &1)) |> response(200)
      assert agent |> then(&agent_fetch("/llms.txt", &1)) |> response(200)

      assert [
               %{path: "/docs/guides/install-tuist", locale: "en"},
               %{path: "/llms.txt", locale: ""},
               %{path: "/pricing", locale: ""}
             ] = agent |> agent_reads() |> Enum.sort_by(& &1.path)
    end

    test "ignores bots Cloudflare did not verify, claims that skipped the edge, and failed pages" do
      agent = "Probe#{System.unique_integer([:positive])}-User"

      agent_fetch("/about", agent, known_bot: "false")
      agent_fetch("/about", agent, peer: {203, 0, 113, 7})
      assert agent_fetch("/marketing-markdown/no-such-page-#{agent}", agent).status == 404

      assert agent_reads(agent) == []
    end
  end
end
