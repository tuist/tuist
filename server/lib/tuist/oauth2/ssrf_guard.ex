defmodule Tuist.OAuth2.SSRFGuard do
  @moduledoc ~S"""
  Resolves a URL's hostname to an IP, rejects it if any resolved address is
  non-public, and returns a "pinned" URL that uses the validated IP directly —
  along with the HTTPS options needed to keep TLS working against the
  original hostname.

  Why a separate pin-at-request-time step instead of just a preflight check:
  a one-off preflight validates a hostname's current DNS result but the
  actual HTTP client (`:httpc`) will resolve DNS again when it connects. An
  attacker-controlled IdP can answer with a public IP during validation and
  rebind to loopback (`127.0.0.0/8`), RFC1918 space (`10/8`, `172.16/12`,
  `192.168/16`), link-local (`169.254/16` — AWS/GCP metadata), carrier-grade
  NAT, etc. by the time the request fires. Connect-time enforcement requires
  that the HTTP client connects to the exact address we validated.

  The trick: resolve once, rewrite the URL so the `host` component is the
  literal IP, add a `Host:` header with the original hostname so the
  upstream load balancer still routes correctly, and configure SSL options
  with `server_name_indication` + a hostname match function so SNI and
  certificate validation continue to use the original hostname. No second
  DNS lookup happens — the URL already contains the IP.

  IPv6: handled via `:inet.getaddrs/2` with `:inet6`. IPv6 hosts are wrapped
  in brackets when rewritten to match `https://[::1]/path` URI syntax.
  """

  alias Tuist.URL

  @doc """
  Resolves `url`'s hostname, validates every resolved address is public, and
  returns `{:ok, pinned_url, original_hostname}` on success or
  `{:error, reason}` on failure.
  """
  def pin(url) do
    with %URI{scheme: scheme, host: host} = uri when scheme in ["http", "https"] and is_binary(host) and host != "" <-
           URI.parse(url),
         {:ok, ip} <- resolve_to_public_ip(host) do
      {:ok, URI.to_string(%{uri | host: encode_ip(ip)}), host}
    else
      %URI{} -> {:error, :invalid_url}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Returns Req/Finch/Mint `connect_options` that keep TLS working when the
  URL's host component is a raw IP (from `pin/1`) instead of the original
  hostname.

  The `:hostname` key tells Mint to use the original hostname for SNI and
  the `Host:` header. The `:transport_opts` configure peer verification
  against the original hostname's certificate chain.

  `:max_handshake_size` caps each handshake message the server sends. The
  host is tenant-controlled, and `ssl` works through the certificate chain
  before any trust decision, in the connection process, where neither the
  connect timeout nor killing the caller interrupts it. On OTP before 29.2,
  28.5.0.10 and 27.3.4.21 (CVE-2026-123639) that work grows with the square
  of the certificate count: one unordered chain at the default 256 KiB limit
  kept a scheduler busy for over two minutes, and at 64 KiB for about eight
  seconds. Real chains are a few KiB.
  """
  def connect_options(hostname) do
    [
      hostname: hostname,
      transport_opts: [
        verify: :verify_peer,
        cacerts: :public_key.cacerts_get(),
        server_name_indication: String.to_charlist(hostname),
        depth: 3,
        max_handshake_size: 65_536,
        customize_hostname_check: [
          match_fun: :public_key.pkix_verify_hostname_match_fun(:https)
        ]
      ]
    ]
  end

  defp resolve_to_public_ip(host) do
    host_chars = String.to_charlist(host)

    ipv4 = getaddrs(host_chars, :inet)
    ipv6 = getaddrs(host_chars, :inet6)
    all = ipv4 ++ ipv6

    cond do
      all == [] ->
        {:error, :dns_failure}

      not Enum.all?(all, &URL.public_ip?/1) ->
        {:error, :private_ip_resolved}

      true ->
        {:ok, List.first(all)}
    end
  end

  defp getaddrs(host_chars, family) do
    case :inet.getaddrs(host_chars, family) do
      {:ok, ips} -> ips
      {:error, _} -> []
    end
  end

  # `URI.to_string/1` encloses IPv6 hosts in brackets itself (RFC 3986
  # §3.2.2), so the host is the bare address for both families.
  defp encode_ip(ip), do: ip |> :inet.ntoa() |> to_string()
end
