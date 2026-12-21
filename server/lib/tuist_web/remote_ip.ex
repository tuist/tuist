defmodule TuistWeb.RemoteIp do
  @moduledoc """
  A module that provides functions for getting the remote IP address.

  Originally taken from: https://websymphony.net/blog/how-to-get-remote-ip-from-x-forwarded-for-in-phoenix/

  Cloudflare ranges mirror https://www.cloudflare.com/ips/ so the connecting header is only
  accepted from Cloudflare or from the trusted private ingress directly behind it.
  """

  import Bitwise

  alias TuistWeb.TrustedProxies

  # One CIDR per line: .github/workflows/cloudflare-ip-ranges.yml reads this
  # list and fails when it drifts from Cloudflare's published ranges.
  @cloudflare_cidrs ~w(
    173.245.48.0/20
    103.21.244.0/22
    103.22.200.0/22
    103.31.4.0/22
    141.101.64.0/18
    108.162.192.0/18
    190.93.240.0/20
    188.114.96.0/20
    197.234.240.0/22
    198.41.128.0/17
    162.158.0.0/15
    104.16.0.0/13
    104.24.0.0/14
    172.64.0.0/13
    131.0.72.0/22
    2400:cb00::/32
    2606:4700::/32
    2803:f800::/32
    2405:b500::/32
    2405:8100::/32
    2a06:98c0::/29
    2c0f:f248::/32
  )

  @cloudflare_ranges Enum.map(@cloudflare_cidrs, fn cidr ->
                       [address, prefix] = String.split(cidr, "/")
                       {:ok, network} = :inet.parse_address(String.to_charlist(address))
                       {network, String.to_integer(prefix)}
                     end)

  # The countries that host more than one candidate cache region, and so are
  # the only ones a subdivision tells us anything extra about.
  @subdivided_countries ["US", "CA"]

  def get(conn) do
    forwarded_for = header(conn, "x-forwarded-for")

    cloudflare_ip(conn, forwarded_for) || forwarded_client_ip(conn.remote_ip, forwarded_for) ||
      format_ip(conn.remote_ip)
  end

  @doc "Cloudflare request identifier, accepted only over the trusted edge/ingress path."
  def cloudflare_ray_id(conn) do
    with true <- trusted_cloudflare_hop?(conn.remote_ip, header(conn, "x-forwarded-for"), edge_address(conn)),
         ray when is_binary(ray) <- header(conn, "cf-ray"),
         true <- Regex.match?(~r/\A[0-9a-f]{16}(?:-[A-Z]{3})?\z/, ray) do
      ray
    else
      _ -> nil
    end
  end

  @doc """
  The verified bot category Cloudflare gave the request, such as
  "AI Assistant" or "Search Engine Crawler", or "Other" for a known bot
  without one; nil for everything else. A zone Transform Rule
  (`infra/flux/cloudflare-config/bot-classification-headers.yaml`) sets
  `x-tuist-known-bot` to `cf.client.bot` and `x-tuist-bot-category` to
  `cf.verified_bot_category` on every request, overwriting what the client
  sent. The category is believed only when the known-bot flag Cloudflare
  always sets says "true" and the request came through the trusted edge,
  so neither a client nor a request that skipped the edge can claim one.
  Only Cloudflare-verified bots and agents get a category: one that
  presents as an ordinary browser gets nil.
  """
  def cloudflare_bot_category(conn) do
    with true <- trusted_cloudflare_hop?(conn.remote_ip, header(conn, "x-forwarded-for"), edge_address(conn)),
         "true" <- header(conn, "x-tuist-known-bot") do
      category = header(conn, "x-tuist-bot-category") || ""
      if Regex.match?(~r/\A[A-Za-z][A-Za-z &\/-]{0,63}\z/, category), do: category, else: "Other"
    else
      _ -> nil
    end
  end

  @doc """
  The coarsest label for where a request came from that still tells the
  candidate cache regions apart: an ISO 3166-1 country, narrowed to an
  ISO 3166-2 subdivision in the countries holding more than one region.
  `nil` when the edge reported no location or the hop reporting it is not
  trusted.

  Read from what the edge already resolved rather than from an address
  database carried in the process. A database is resident memory on every
  node for the whole fleet's lifetime, which is what took geographic lookup
  out of the cache nodes; the label here costs a header read.

  The address itself is never returned, so a caller cannot persist one by
  reaching through this.
  """
  def origin(conn) do
    case attributed_origin(conn) do
      {:ok, origin} -> origin
      {:error, _reason} -> nil
    end
  end

  @doc """
  `origin/1` as LiveView session data, for a `live_session` whose views act on
  where the person using them is. The page's HTTP request is the one the edge
  located, so the origin is read there and carried over to the socket.
  """
  def live_session(conn), do: %{"origin" => origin(conn)}

  @doc """
  `get/1` as LiveView session data, for views that compare the address of the
  person using them with one recorded earlier. Read from the page's HTTP
  request, as `live_session/1` reads the origin.
  """
  def ip_live_session(conn), do: %{"remote_ip" => get(conn)}

  @doc """
  `origin/1`, with the reason when there is no origin to give.

  `:no_location` means the request arrived through a trusted hop and the edge
  sent no location, which on a Cloudflare zone means the visitor location
  headers are not turned on for it. `:untrusted_hop` and
  `:location_from_untrusted_hop` both mean the hop was not one allowed to
  speak for the client, and differ by whether a location was present anyway —
  which is what says whether the zone is configured, without having to go and
  look.
  """
  def attributed_origin(conn) do
    country = country_code(conn)

    cond do
      not trusted_cloudflare_hop?(conn.remote_ip, header(conn, "x-forwarded-for"), edge_address(conn)) ->
        # Whether a location was there at all separates "the edge is not
        # sending one" from "it is, and we are declining to believe this hop",
        # which are opposite investigations: one is the zone's configuration,
        # the other is the list of hops allowed to speak for a client. Reading
        # the header to say which does not trust it — the value is discarded.
        if country, do: {:error, :location_from_untrusted_hop}, else: {:error, :untrusted_hop}

      country ->
        {:ok, subdivide(conn, country)}

      true ->
        {:error, :no_location}
    end
  end

  defp country_code(conn) do
    with value when not is_nil(value) <- header(conn, "cf-ipcountry"),
         code when code not in ["XX", "T1"] <- String.upcase(value),
         true <- code =~ ~r/\A[A-Z]{2}\z/ do
      code
    else
      _ -> nil
    end
  end

  # The subdivision header rides a Cloudflare managed transform rather than the
  # default header set, so an unconfigured zone degrades to the country. That
  # answers a coarser question rather than a wrong one: it still separates
  # Europe from the United States, only not the two United States regions.
  defp subdivide(conn, country) when country in @subdivided_countries do
    with value when not is_nil(value) <- header(conn, "cf-region-code"),
         code = String.upcase(value),
         true <- code =~ ~r/\A[A-Z0-9]{1,3}\z/ do
      country <> "-" <> code
    else
      _ -> country
    end
  end

  defp subdivide(_conn, country), do: country

  defp cloudflare_ip(conn, forwarded_for) do
    with value when not is_nil(value) <- header(conn, "cf-connecting-ip"),
         {:ok, address} <- parse_address(value),
         true <- trusted_cloudflare_hop?(conn.remote_ip, forwarded_for, edge_address(conn)) do
      format_ip(address)
    else
      _ -> nil
    end
  end

  defp edge_address(conn), do: header(conn, "x-tuist-edge-address")

  defp header(conn, name) do
    conn
    |> Plug.Conn.get_req_header(name)
    |> Enum.find_value(fn value ->
      case String.trim(value) do
        "" -> nil
        value -> value
      end
    end)
  end

  # The client as the proxies in front of us recorded it, for requests that
  # did not come through Cloudflare. Each proxy appends the address it
  # accepted the connection from, so only the entries a trusted (private) hop
  # appended are facts; everything to their left is whatever the client
  # wrote. Walk from the right, past the private hops, to the first public
  # address. A public peer is not a proxy we run, so its header is ignored.
  # When every entry is private, the request never left private networks and
  # the leftmost entry is the furthest one recorded.
  defp forwarded_client_ip(_peer_address, nil), do: nil

  defp forwarded_client_ip(peer_address, forwarded_for) do
    if trusted_proxy?(peer_address) do
      forwarded_for
      |> forwarded_ips()
      |> Enum.reverse()
      |> rightmost_untrusted_ip()
    end
  end

  defp rightmost_untrusted_ip([]), do: nil

  defp rightmost_untrusted_ip([entry | rest]) do
    case parse_forwarded_entry(entry) do
      {:ok, address} ->
        cond do
          not private_address?(address) -> format_ip(address)
          rest == [] -> format_ip(address)
          true -> rightmost_untrusted_ip(rest)
        end

      # An entry no proxy of ours would write: nothing to its left can be
      # attributed either.
      {:error, _reason} ->
        nil
    end
  end

  # Some proxies append the client's port: `203.0.113.7:51234` or
  # `[2001:db8::7]:51234` (Azure Application Gateway does by default). A bare
  # IPv6 address holds colons too, so it is tried as written first.
  defp parse_forwarded_entry(entry) do
    with {:error, _reason} <- parse_address(entry) do
      case Regex.run(~r/\A(?:\[([0-9A-Fa-f:.]+)\]|(\d{1,3}(?:\.\d{1,3}){3}))(?::\d{1,5})?\z/, entry) do
        [_, "", v4] -> parse_address(v4)
        [_, v6] -> parse_address(v6)
        _ -> {:error, :einval}
      end
    end
  end

  # `edge_address` is the address of the edge that opened the connection, set
  # by the ingress from what the load balancer declared. It is needed because
  # the forwarded-for chain the ingress builds ends at the load balancer
  # rather than at the edge, so the edge address reaches the application
  # nowhere else.
  #
  # Believed only from a trusted proxy, which is the whole of its security. The
  # ingress overwrites any inbound value of this header, so it cannot be
  # asserted by a client that comes through the ingress, and a client that
  # reaches the origin directly fails the peer check before the header is read
  # at all.
  defp trusted_cloudflare_hop?(peer_address, forwarded_for, edge_address) do
    cloudflare_address?(peer_address) or
      (trusted_proxy?(peer_address) and
         (cloudflare_address?(edge_address) or cloudflare_address?(last_forwarded_ip(forwarded_for))))
  end

  # A private peer is a proxy only where nothing untrusted shares its network.
  # In a cluster every Pod is private, including the runners that execute
  # customer CI and can call the server's Service directly, so there the
  # ingress Pods are named (`TuistWeb.TrustedProxies`) and only they count.
  defp trusted_proxy?(peer_address) do
    case TrustedProxies.ranges() do
      nil -> private_address?(peer_address)
      ranges -> Enum.any?(ranges, &address_in_range?(unmap_v4(peer_address), &1))
    end
  end

  defp last_forwarded_ip(nil), do: nil
  defp last_forwarded_ip(forwarded_for), do: forwarded_for |> forwarded_ips() |> List.last()

  defp forwarded_ips(forwarded_for) do
    forwarded_for
    |> String.split(",")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp parse_address(value), do: :inet.parse_address(String.to_charlist(value))

  defp cloudflare_address?(nil), do: false

  defp cloudflare_address?(address) when is_binary(address) do
    case parse_address(address) do
      {:ok, parsed_address} -> cloudflare_address?(parsed_address)
      {:error, _reason} -> false
    end
  end

  defp cloudflare_address?(address) do
    unmapped = unmap_v4(address)
    Enum.any?(@cloudflare_ranges, &address_in_range?(unmapped, &1))
  end

  defp address_in_range?(address, {network, prefix}) do
    with {address_integer, bits} <- address_to_integer(address),
         {network_integer, ^bits} <- address_to_integer(network) do
      address_integer >>> (bits - prefix) == network_integer >>> (bits - prefix)
    else
      _ -> false
    end
  end

  defp address_to_integer(address) when tuple_size(address) == 4 do
    integer = Enum.reduce(Tuple.to_list(address), 0, fn octet, acc -> acc <<< 8 ||| octet end)
    {integer, 32}
  end

  defp address_to_integer(address) when tuple_size(address) == 8 do
    integer = Enum.reduce(Tuple.to_list(address), 0, fn segment, acc -> acc <<< 16 ||| segment end)
    {integer, 128}
  end

  defp address_to_integer(_address), do: :error

  # Bandit listening on `::` reports an IPv4 peer as IPv4-mapped IPv6, so the
  # ingress hop arrives as `::ffff:192.168.x.x` rather than `192.168.x.x`.
  # Classifying that shape as written reads a private peer as public and
  # refuses every request. Only the mapped range is unwrapped, so a mapped
  # public address stays public.
  defp unmap_v4({0, 0, 0, 0, 0, 0xFFFF, high, low}) do
    {high >>> 8, high &&& 0xFF, low >>> 8, low &&& 0xFF}
  end

  defp unmap_v4(address), do: address

  defp private_address?(address), do: address |> unmap_v4() |> unmapped_private_address?()

  defp unmapped_private_address?({10, _, _, _}), do: true
  defp unmapped_private_address?({127, _, _, _}), do: true
  defp unmapped_private_address?({169, 254, _, _}), do: true
  defp unmapped_private_address?({172, second, _, _}) when second in 16..31, do: true
  defp unmapped_private_address?({192, 168, _, _}), do: true
  defp unmapped_private_address?({100, second, _, _}) when second in 64..127, do: true
  defp unmapped_private_address?({0, 0, 0, 0, 0, 0, 0, 1}), do: true
  defp unmapped_private_address?({first, _, _, _, _, _, _, _}) when first in 0xFC00..0xFDFF, do: true
  defp unmapped_private_address?({first, _, _, _, _, _, _, _}) when first in 0xFE80..0xFEBF, do: true
  defp unmapped_private_address?(_address), do: false

  defp format_ip(ip), do: ip |> :inet_parse.ntoa() |> to_string()
end
