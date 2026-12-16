defmodule TuistWeb.TrustedProxiesTest do
  # The process registers a global name and publishes a persistent term that
  # RemoteIp reads, so these tests run apart from the async ones.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias TuistWeb.TrustedProxies

  @ingress {192, 168, 8, 90}

  describe "resolve/4" do
    test "reads addresses and CIDRs as ranges and resolves names to host ranges" do
      # Given
      lookup = fn "ingress.svc" -> {:ok, [@ingress, {0x2001, 0xDB8, 0, 0, 0, 0, 0, 7}]} end

      # When
      got = TrustedProxies.resolve(["10.0.0.0/8", "2001:db8::/32", "ingress.svc"], %{}, lookup, 1_000)

      # Then
      assert got ==
               {[
                  {{10, 0, 0, 0}, 8},
                  {{0x2001, 0xDB8, 0, 0, 0, 0, 0, 0}, 32},
                  {@ingress, 32},
                  {{0x2001, 0xDB8, 0, 0, 0, 0, 0, 7}, 128}
                ], %{"ingress.svc" => {[@ingress, {0x2001, 0xDB8, 0, 0, 0, 0, 0, 7}], 1_000}}, []}
    end

    test "keeps a recent answer when the lookup fails" do
      # Given: resolved four minutes ago, and the resolver is unreachable now.
      previous = %{"ingress.svc" => {[@ingress], 0}}

      # When
      got = TrustedProxies.resolve(["ingress.svc"], previous, fn _ -> :error end, to_timeout(minute: 4))

      # Then
      assert got == {[{@ingress, 32}], previous, []}
    end

    test "drops an answer older than five minutes when the lookup fails" do
      # Given
      previous = %{"ingress.svc" => {[@ingress], 0}}

      # When
      got = TrustedProxies.resolve(["ingress.svc"], previous, fn _ -> :error end, to_timeout(minute: 5) + 1)

      # Then
      assert got == {[], %{}, ["ingress.svc"]}
    end

    test "drops an answer at once when the name no longer exists" do
      # Given: the ingress Pods are gone, and their addresses can go to other Pods.
      previous = %{"ingress.svc" => {[@ingress], 0}}

      # When
      got = TrustedProxies.resolve(["ingress.svc"], previous, fn _ -> :not_found end, 1)

      # Then
      assert got == {[], %{}, ["ingress.svc"]}
    end

    test "reports a malformed range as unresolved rather than widening it" do
      # When
      got = TrustedProxies.resolve(["10.0.0.0/33"], %{}, fn _ -> :not_found end, 0)

      # Then
      assert got == {[], %{}, ["10.0.0.0/33"]}
    end

    test "resolves names through the hosts file" do
      # When
      {ranges, _answers, unresolved} = TrustedProxies.resolve(["localhost"])

      # Then
      assert {{127, 0, 0, 1}, 32} in ranges
      assert unresolved == []
    end
  end

  describe "the process" do
    setup do
      on_exit(fn -> :persistent_term.erase(TrustedProxies) end)
      {:ok, answers} = Agent.start_link(fn -> %{"ingress.svc" => {:ok, [@ingress]}} end)
      %{answers: answers, lookup: fn name -> Agent.get(answers, &Map.get(&1, name, :not_found)) end}
    end

    test "starts nothing when no proxies are configured" do
      assert TrustedProxies.init(entries: nil) == :ignore
      assert TrustedProxies.ranges() == nil
    end

    test "publishes the resolved ranges before the endpoint starts", %{lookup: lookup} do
      # When
      start_supervised!({TrustedProxies, entries: ["ingress.svc", "10.1.2.3"], lookup: lookup})

      # Then
      assert TrustedProxies.ranges() == [{@ingress, 32}, {{10, 1, 2, 3}, 32}]
    end

    test "logs while a name resolves to nothing, and once it recovers", %{answers: answers, lookup: lookup} do
      # Given
      Agent.update(answers, &Map.delete(&1, "ingress.svc"))

      # When
      started =
        capture_log(fn ->
          start_supervised!({TrustedProxies, entries: ["ingress.svc"], lookup: lookup})
        end)

      repeated = capture_log(fn -> refresh() end)

      Agent.update(answers, &Map.put(&1, "ingress.svc", {:ok, [@ingress]}))
      recovered = capture_log(fn -> refresh() end)

      # Then
      assert started =~ ~s(Trusted proxies ["ingress.svc"] resolve to no address; no proxy is trusted)
      assert TrustedProxies.ranges() == [{@ingress, 32}]
      assert repeated == "", "the same failure is logged at most once a minute"
      assert recovered =~ "All trusted proxies resolve again"
    end

    test "starts without the names when the resolver does not answer at boot", %{answers: answers, lookup: lookup} do
      # Given: the resolver hangs, as an unreachable one does through its retries.
      Agent.update(answers, &Map.put(&1, "ingress.svc", :hang))

      hanging_lookup = fn name ->
        with :hang <- lookup.(name), do: Process.sleep(:infinity)
      end

      # When
      {elapsed, started} =
        :timer.tc(fn ->
          capture_log(fn ->
            start_supervised!(
              {TrustedProxies, entries: ["ingress.svc", "10.1.2.3"], lookup: hanging_lookup, boot_timeout: 50}
            )
          end)
        end)

      booted_ranges = TrustedProxies.ranges()
      Agent.update(answers, &Map.put(&1, "ingress.svc", {:ok, [@ingress]}))
      recovered = capture_log(fn -> refresh() end)

      # Then
      assert elapsed < to_timeout(second: 1) * 1_000
      assert started =~ ~s(Trusted proxies ["ingress.svc"] did not resolve within 50 ms of boot)
      assert booted_ranges == [{{10, 1, 2, 3}, 32}]
      assert TrustedProxies.ranges() == [{@ingress, 32}, {{10, 1, 2, 3}, 32}]
      assert recovered =~ "All trusted proxies resolve again"
    end

    test "trusts no proxy, rather than every private peer, when nothing resolves", %{answers: answers, lookup: lookup} do
      # Given
      Agent.update(answers, &Map.delete(&1, "ingress.svc"))

      # When
      capture_log(fn -> start_supervised!({TrustedProxies, entries: ["ingress.svc"], lookup: lookup}) end)

      # Then
      assert TrustedProxies.ranges() == []
    end
  end

  defp refresh do
    send(TrustedProxies, :refresh)
    :sys.get_state(TrustedProxies)
  end
end
