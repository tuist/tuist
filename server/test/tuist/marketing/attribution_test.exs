defmodule Tuist.Marketing.AttributionTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Tuist.Marketing.Attribution

  @browser "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 Safari/605.1.15"

  # Stands in for shared Redis: one store every caller, whichever server
  # instance it plays, writes to with SET NX semantics.
  defp shared_redis do
    {:ok, store} = Agent.start_link(fn -> %{} end)
    test_pid = self()
    stub(Tuist.Environment, :redis_url, fn -> "redis://localhost:6379" end)

    stub(Redix, :transaction_pipeline, fn _conn, [["SET", key, value, "NX", "EX", ttl], ["GET", key]], _opts ->
      send(test_pid, {:salt_ttl, key, ttl})

      Agent.get_and_update(store, fn salts ->
        salts = Map.put_new(salts, key, value)
        {{:ok, [if(salts[key] == value, do: "OK"), salts[key]]}, salts}
      end)
    end)

    store
  end

  describe "visitor_hash/4" do
    test "is the same for one browser and address within a day, and differs by day, site, address and browser" do
      shared_redis()
      day = ~D[2026-12-02]
      hash = Attribution.visitor_hash("tuist.dev", "203.0.113.7", @browser, day)

      assert hash =~ ~r/\A[0-9a-f]{32}\z/
      assert Attribution.visitor_hash("tuist.dev", "203.0.113.7", @browser, day) == hash
      refute Attribution.visitor_hash("tuist.dev", "203.0.113.7", @browser, Date.add(day, 1)) == hash
      refute Attribution.visitor_hash("struo.run", "203.0.113.7", @browser, day) == hash
      refute Attribution.visitor_hash("tuist.dev", "203.0.113.8", @browser, day) == hash
      refute Attribution.visitor_hash("tuist.dev", "203.0.113.7", @browser <> " Edg/1", day) == hash
    end

    test "every server instance racing to create the day's salt uses the one that won" do
      store = shared_redis()
      day = ~D[2026-12-03]

      hashes =
        1..20
        |> Task.async_stream(fn _ -> Attribution.visitor_hash("tuist.dev", "198.51.100.1", @browser, day) end,
          max_concurrency: 20
        )
        |> Enum.map(fn {:ok, hash} -> hash end)

      assert [hash] = Enum.uniq(hashes)
      assert is_binary(hash)
      assert map_size(Agent.get(store, & &1)) == 1
    end

    test "the salt expires shortly after its UTC day ends" do
      shared_redis()
      today = Date.utc_today()
      Attribution.visitor_hash("tuist.dev", "203.0.113.7", @browser, today)

      key = "marketing_pageview_salt-#{Date.to_iso8601(today)}"
      assert_received {:salt_ttl, ^key, ttl}

      until_midnight =
        DateTime.diff(DateTime.new!(Date.add(today, 1), ~T[00:00:00], "Etc/UTC"), DateTime.utc_now())

      assert ttl > until_midnight
      assert ttl <= until_midnight + 600
    end

    test "is nil, never a salt of one instance, when shared Redis is unavailable or not configured" do
      stub(Tuist.Environment, :redis_url, fn -> "redis://localhost:6379" end)

      stub(Redix, :transaction_pipeline, fn _conn, _commands, _opts ->
        {:error, %Redix.ConnectionError{reason: :closed}}
      end)

      assert Attribution.visitor_hash("tuist.dev", "203.0.113.7", @browser) == nil

      stub(Tuist.Environment, :redis_url, fn -> nil end)
      reject(&Redix.transaction_pipeline/3)
      assert Attribution.visitor_hash("tuist.dev", "203.0.113.7", @browser) == nil
    end
  end

  test "agent_name/1 keeps only a bot's product name from its user agent" do
    assert Attribution.agent_name(
             "Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko); compatible; ChatGPT-User/1.0; +https://openai.com/bot"
           ) ==
             "ChatGPT-User"

    assert Attribution.agent_name("Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)") ==
             "Googlebot"

    assert Attribution.agent_name(
             "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36 (compatible; meta-externalagent/1.1 (+https://developers.facebook.com/docs/sharing/webmasters/crawler))"
           ) == "meta-externalagent"

    assert Attribution.agent_name(
             "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 Chrome/142.0 Safari/537.36"
           ) == ""

    assert Attribution.agent_name(nil) == ""
  end
end
