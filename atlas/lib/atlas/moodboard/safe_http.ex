defmodule Atlas.Moodboard.SafeHTTP do
  @moduledoc "Bounded public HTTPS with pinned DNS: credential-free reads and non-redirecting webhook POSTs."

  alias Atlas.Moodboard.Resolver
  alias Atlas.URL
  alias Mint.HTTP

  @max_bytes 2_000_000
  @max_redirects 3
  @timeout 12_000

  @doc """
  GETs a public HTTPS URL, following up to three redirects. The response
  carries the final `:url` and the number of `:redirects` followed. Options:
  `:max_bytes` (default 2 MB), `:timeout` in milliseconds (default 12 s), and
  `:media_bodies`, which reads image and video bodies instead of stopping at
  their headers as previews do. `:headers_only` stops at the first response's
  headers without following redirects or reading a body.
  """
  def fetch(url, opts \\ []) do
    limits = %{
      max_bytes: Keyword.get(opts, :max_bytes, @max_bytes),
      media_bodies: Keyword.get(opts, :media_bodies, false),
      headers_only: Keyword.get(opts, :headers_only, false)
    }

    fetch(url, @max_redirects, System.monotonic_time(:millisecond) + Keyword.get(opts, :timeout, @timeout), limits)
  end

  # Reuse the address-pinned transport for signed webhooks rather than checking
  # DNS and then letting a hostname-based client resolve it again.
  def post(url, headers, body) do
    deadline = System.monotonic_time(:millisecond) + @timeout

    with {:ok, uri, address} <- destination(url, deadline),
         {:ok, response} <-
           request(uri, address, deadline, "POST", [{"accept-encoding", "identity"} | headers], body, default_limits()) do
      {:ok, response}
    else
      {:error, :unsafe_url} -> {:error, :unsafe_url}
      {:error, :dns_unavailable} -> {:error, :dns_unavailable}
      _ -> {:error, :fetch_failed}
    end
  rescue
    _ -> {:error, :fetch_failed}
  end

  def public_url?(url) when is_binary(url) and byte_size(url) <= 2048 do
    with {:ok, uri} <- URI.new(url),
         {:ok, %{scheme: "https"}} <- URL.validate_public(url) do
      uri.userinfo == nil and uri.port == 443
    else
      _ -> false
    end
  end

  def public_url?(_url), do: false

  def public_address?({a, b, c, d} = address) do
    match?({:ok, _}, URL.validate_public("https://#{:inet.ntoa(address)}")) and
      a < 224 and {a, b, c, d} not in [{255, 255, 255, 255}] and
      not (a == 192 and b == 88 and c == 99) and
      not (a == 198 and b in [18, 19])
  end

  # Only global-unicast IPv6; reject transition mechanisms that can encode private IPv4 destinations.
  def public_address?({a, b, _, _, _, _, _, _} = address) do
    a in 0x2000..0x3FFD and a != 0x2002 and not (a == 0x2001 and (b <= 0x1FF or b == 0xDB8)) and
      match?({:ok, _}, URL.validate_public("https://[#{:inet.ntoa(address)}]"))
  end

  def public_address?(_address), do: false

  defp default_limits, do: %{max_bytes: @max_bytes, media_bodies: false}

  defp fetch(url, redirects_left, deadline, limits) do
    with {:ok, uri, address} <- destination(url, deadline),
         {:ok, response} <- request(uri, address, deadline, limits) do
      if not limits.headers_only and response.status in [301, 302, 303, 307, 308] do
        with true <- redirects_left > 0,
             {_, location} <- List.keyfind(response.headers, "location", 0) do
          next_url = uri |> URI.merge(location) |> URI.to_string()
          fetch(next_url, redirects_left - 1, deadline, limits)
        else
          _ -> {:error, :redirect_rejected}
        end
      else
        {:ok, Map.merge(response, %{url: url, redirects: @max_redirects - redirects_left})}
      end
    else
      {:error, :unsafe_url} -> {:error, :unsafe_url}
      {:error, :dns_unavailable} -> {:error, :dns_unavailable}
      {:error, _reason} -> {:error, :fetch_failed}
      {:error, _conn, _reason} -> {:error, :fetch_failed}
      _ -> {:error, :unsafe_url}
    end
  rescue
    _ -> {:error, :fetch_failed}
  end

  defp destination(url, deadline) do
    with true <- public_url?(url),
         true <- System.monotonic_time(:millisecond) < deadline,
         uri = URI.parse(url),
         {:ok, [_ | _] = addresses} <- Resolver.resolve(uri.host),
         true <- System.monotonic_time(:millisecond) < deadline,
         true <- Enum.all?(addresses, &public_address?/1) do
      {:ok, uri, hd(addresses)}
    else
      {:error, :dns_unavailable} -> {:error, :dns_unavailable}
      _ -> {:error, :unsafe_url}
    end
  end

  defp request(uri, address, deadline, limits) do
    headers = [
      {"accept", "text/html, application/json, text/plain;q=0.8"},
      {"accept-encoding", "identity"},
      {"user-agent", "Atlas-Moodboard/1.0"}
    ]

    request(uri, address, deadline, "GET", headers, nil, limits)
  end

  defp request(uri, address, deadline, method, headers, body, limits) do
    opts = [
      hostname: uri.host,
      protocols: [:http1],
      mode: :passive,
      max_header_list_size: 32_768,
      transport_opts: [timeout: remaining(deadline), verify: :verify_peer]
    ]

    with {:ok, conn} <- HTTP.connect(:https, address, 443, opts) do
      try do
        path = URI.to_string(%URI{path: uri.path || "/", query: uri.query})

        with {:ok, conn, _ref} <- HTTP.request(conn, method, path, headers, body) do
          receive_response(conn, %{status: nil, headers: [], body: [], size: 0, done: false}, deadline, limits)
        end
      after
        HTTP.close(conn)
      end
    end
  end

  defp receive_response(conn, response, deadline, limits) do
    with {:ok, conn, events} <- HTTP.recv(conn, 0, remaining(deadline)),
         {:ok, response} <- consume(events, response, limits) do
      cond do
        response.done ->
          {:ok, response |> Map.drop([:done, :size]) |> Map.update!(:body, &IO.iodata_to_binary(Enum.reverse(&1)))}

        System.monotonic_time(:millisecond) >= deadline ->
          {:error, :timeout}

        true ->
          receive_response(conn, response, deadline, limits)
      end
    else
      _ -> {:error, :fetch_failed}
    end
  end

  defp consume(events, response, limits), do: Enum.reduce_while(events, {:ok, response}, &consume_event(&1, &2, limits))

  defp consume_event({:status, _ref, status}, {:ok, acc}, _limits), do: {:cont, {:ok, %{acc | status: status}}}

  defp consume_event({:headers, _ref, headers}, {:ok, acc}, %{headers_only: true}) do
    {:halt, {:ok, %{acc | headers: headers, done: true}}}
  end

  defp consume_event({:headers, _ref, headers}, {:ok, acc}, limits) do
    encoding = List.keyfind(headers, "content-encoding", 0)

    type =
      case List.keyfind(headers, "content-type", 0) do
        {_, value} -> String.downcase(String.trim(value))
        _ -> ""
      end

    cond do
      encoding not in [nil, {"content-encoding", "identity"}] ->
        {:halt, {:error, :compressed_response}}

      not limits.media_bodies and String.starts_with?(type, ["image/", "video/"]) ->
        {:halt, {:ok, %{acc | headers: headers, done: true}}}

      true ->
        {:cont, {:ok, %{acc | headers: acc.headers ++ headers}}}
    end
  end

  defp consume_event({:data, _ref, data}, {:ok, acc}, limits) do
    size = acc.size + byte_size(data)

    if size <= limits.max_bytes do
      {:cont, {:ok, %{acc | body: [data | acc.body], size: size}}}
    else
      {:halt, {:error, :response_too_large}}
    end
  end

  defp consume_event({:done, _ref}, {:ok, acc}, _limits), do: {:halt, {:ok, %{acc | done: true}}}
  defp consume_event(_event, _acc, _limits), do: {:halt, {:error, :fetch_failed}}

  defp remaining(deadline), do: max(deadline - System.monotonic_time(:millisecond), 1)
end
