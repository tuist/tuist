defmodule TuistWeb.TrustedProxies do
  @moduledoc """
  The peers allowed to speak for a client through forwarding headers
  (`X-Forwarded-For`, `X-Tuist-Edge-Address`, `CF-Connecting-IP`), from
  `TUIST_TRUSTED_PROXIES`: a comma-separated list of addresses, CIDRs and DNS
  names.

  A private address alone does not identify a proxy: in a cluster the ingress
  controller shares its Pod network with every other Pod, including ones that
  run customer code, and any of them can reach the server directly. Naming the
  proxies narrows the trust to them. A DNS name, such as a headless Service
  selecting the ingress controller Pods, is resolved every few seconds so the
  set follows the Pods as they are replaced.

  A name whose lookup fails (a timeout, an unreachable resolver) keeps its last
  answer for up to five minutes, so a resolver blip does not drop trust in a
  proxy that is still serving. A name the resolver says does not exist drops
  its answer at once: its Pods are gone, and their addresses can be handed to
  other Pods. A configured list that resolves to nothing trusts no proxy, so
  every request counts as coming from its peer; that is logged every minute
  while it lasts. Boot waits a few seconds at most for the names to resolve;
  past that the endpoint starts without trusting them, and they are resolved
  again on the next refresh.

  Unset, `ranges/0` returns `nil` and every private peer is trusted, which is
  what a deployment with a single reverse proxy in front of the server and no
  untrusted neighbours needs.
  """

  use GenServer

  require Logger

  @refresh_interval to_timeout(second: 5)
  @stale_answer_ttl to_timeout(minute: 5)
  @unresolved_log_interval to_timeout(minute: 1)
  @boot_resolve_timeout to_timeout(second: 3)

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc "The trusted `{address, prefix}` ranges, or `nil` when none are configured."
  def ranges, do: :persistent_term.get(__MODULE__, nil)

  @doc """
  Resolves configured entries to `{address, prefix}` ranges.

  `previous` maps a DNS name to its last answer, `{addresses, resolved_at}`,
  which stands in for a failed lookup until it is `#{@stale_answer_ttl}` ms
  old. `lookup` resolves a name to `{:ok, addresses}`, `:not_found` or
  `:error`, and `now` is a monotonic time in milliseconds. Returns the ranges,
  the answers to carry into the next resolution, and the entries that resolved
  to nothing.
  """
  def resolve(entries, previous \\ %{}, lookup \\ &lookup/1, now \\ now()) do
    {ranges, answers, unresolved} =
      Enum.reduce(entries, {[], %{}, []}, fn entry, {ranges, answers, unresolved} ->
        case parse_range(entry) do
          {:ok, range} ->
            {[range | ranges], answers, unresolved}

          :error ->
            case answer(lookup.(entry), Map.get(previous, entry), now) do
              nil ->
                {ranges, answers, [entry | unresolved]}

              {addresses, _at} = answer ->
                {Enum.reverse(Enum.map(addresses, &host_range/1), ranges), Map.put(answers, entry, answer), unresolved}
            end
        end
      end)

    {ranges |> Enum.reverse() |> Enum.uniq(), answers, Enum.reverse(unresolved)}
  end

  defp answer({:ok, [_ | _] = addresses}, _previous, now), do: {addresses, now}

  defp answer(:error, {_addresses, at} = previous, now) when now - at <= @stale_answer_ttl, do: previous

  defp answer(_result, _previous, _now), do: nil

  @impl true
  def init(opts) do
    case Keyword.get_lazy(opts, :entries, &Tuist.Environment.trusted_proxies/0) do
      nil ->
        :ignore

      entries ->
        state = %{
          entries: entries,
          answers: %{},
          lookup: Keyword.get(opts, :lookup, &lookup/1),
          unresolved: [],
          logged_at: nil
        }

        # Resolved before the endpoint starts, so the first requests are
        # already attributed through the proxies. A lookup has no timeout of
        # its own and an unreachable resolver can hold it through every retry
        # and search domain, so boot waits only so long for it.
        timeout = Keyword.get(opts, :boot_timeout, @boot_resolve_timeout)
        task = Task.async(fn -> resolve(entries, %{}, state.lookup, now()) end)

        case Task.yield(task, timeout) || Task.shutdown(task, :brutal_kill) do
          {:ok, resolution} ->
            {:ok, publish(state, resolution, now())}

          _timeout ->
            # Addresses and CIDRs need no lookup; the names are tried again on
            # the next refresh.
            now = now()
            {_ranges, _answers, names} = resolution = resolve(entries, %{}, fn _ -> :error end, now)

            Logger.error(
              "Trusted proxies #{inspect(names)} did not resolve within #{timeout} ms of boot; " <>
                "forwarding headers from them are not trusted until they do"
            )

            {:ok, publish(%{state | unresolved: names, logged_at: now}, resolution, now)}
        end
    end
  end

  @impl true
  def handle_info(:refresh, state), do: {:noreply, refresh(state)}

  defp refresh(%{entries: entries, answers: previous, lookup: lookup} = state) do
    now = now()
    publish(state, resolve(entries, previous, lookup, now), now)
  end

  defp publish(state, {ranges, answers, unresolved}, now) do
    # Writing a persistent term makes every process scan for references to the
    # old value, so only an actual change is written.
    if ranges != ranges(), do: :persistent_term.put(__MODULE__, ranges)

    Process.send_after(self(), :refresh, @refresh_interval)
    log_unresolved(%{state | answers: answers}, unresolved, ranges, now)
  end

  defp log_unresolved(%{unresolved: [], logged_at: nil} = state, [], _ranges, _now), do: state

  defp log_unresolved(state, [], _ranges, _now) do
    Logger.warning("All trusted proxies resolve again: #{inspect(state.entries)}")
    %{state | unresolved: [], logged_at: nil}
  end

  defp log_unresolved(state, unresolved, ranges, now) do
    if unresolved != state.unresolved or is_nil(state.logged_at) or now - state.logged_at >= @unresolved_log_interval do
      consequence =
        if ranges == [],
          do: "no proxy is trusted, so every request counts as coming from its peer and clients share rate limits",
          else: "forwarding headers from them are not trusted"

      Logger.error("Trusted proxies #{inspect(unresolved)} resolve to no address; #{consequence}")
      %{state | unresolved: unresolved, logged_at: now}
    else
      state
    end
  end

  defp now, do: System.monotonic_time(:millisecond)

  defp parse_range(entry) do
    with [address | prefix] <- String.split(entry, "/", parts: 2),
         {:ok, address} <- :inet.parse_address(String.to_charlist(address)),
         {:ok, prefix} <- parse_prefix(prefix, tuple_size(address)) do
      {:ok, {address, prefix}}
    else
      _ -> :error
    end
  end

  defp parse_prefix([], size), do: {:ok, prefix_bits(size)}

  defp parse_prefix([prefix], size) do
    max_bits = prefix_bits(size)

    case Integer.parse(prefix) do
      {bits, ""} when bits >= 0 and bits <= max_bits -> {:ok, bits}
      _ -> :error
    end
  end

  defp prefix_bits(4), do: 32
  defp prefix_bits(8), do: 128

  defp host_range(address), do: {address, prefix_bits(tuple_size(address))}

  # The native resolver answers `:nxdomain` for an unreachable nameserver as
  # well as for a missing name, so a failed lookup is asked again of the DNS
  # client, which tells the two apart (`:timeout` for the former). It does not
  # read the hosts file, which is why it is not used for the addresses.
  defp lookup(name) do
    host = String.to_charlist(name)

    case Enum.flat_map([:inet, :inet6], &addresses(host, &1)) do
      [] -> if :inet_res.getbyname(host, :a, 2_000) == {:error, :nxdomain}, do: :not_found, else: :error
      addresses -> {:ok, Enum.sort(addresses)}
    end
  end

  defp addresses(host, family) do
    case :inet.getaddrs(host, family) do
      {:ok, addresses} -> addresses
      {:error, _reason} -> []
    end
  end
end
