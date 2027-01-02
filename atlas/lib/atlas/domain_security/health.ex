defmodule Atlas.DomainSecurity.Health do
  @moduledoc "Public DNS policy and HTTPS observations, without retaining raw records or response headers."

  alias Atlas.Moodboard.SafeHTTP

  @resolver "https://dns.google/resolve"
  @dmarc ~r/^v=DMARC1\s*(?:;|$)/i
  @max_destinations 5
  @max_selectors 10

  def check(name, profile, selectors, target) do
    results =
      List.flatten([
        spf(name, profile),
        dmarc(name, profile),
        dnssec(name),
        mx(name, profile),
        dkim(name, profile, selectors),
        https(name, profile, target)
      ])

    %{
      "checks" => Map.new(results, fn {label, status, _, _} -> {label, status} end),
      "alerts" => for({label, _, message, _} <- results, message, do: "#{label}: #{message}"),
      "evidence" => Map.new(results, fn {label, _, _, evidence} -> {label, evidence} end)
    }
  end

  defp pass(label, evidence), do: {label, "pass", nil, evidence}
  defp unavailable(label), do: {label, "unavailable", "DNS lookup failed", %{}}

  defp spf(name, profile) do
    policy("SPF", name, ~r/^v=spf1(?:\s|$)/i, fn record ->
      terms = record |> String.downcase() |> String.split()
      all = Enum.filter(terms, &(&1 in ~w(all +all -all ~all ?all)))

      cond do
        profile == "parked" and terms != ["v=spf1", "-all"] ->
          {"SPF", "weak", "parked domains must publish v=spf1 -all", %{}}

        all != ["-all"] or List.last(terms) != "-all" or Enum.any?(terms, &(&1 in ~w(ip4:0.0.0.0/0 ip6:::/0))) ->
          {"SPF", "weak", "reject unauthorized senders with a final -all", %{}}

        true ->
          pass("SPF", %{"all" => "-all"})
      end
    end)
  end

  defp dmarc(name, profile) do
    policy("DMARC", "_dmarc.#{name}", @dmarc, fn record ->
      tags = tags(String.downcase(record))
      policies = if profile == "parked", do: ["reject"], else: ["quarantine", "reject"]

      enforcement =
        if tags["p"] in policies and Map.get(tags, "sp", tags["p"]) in policies and Map.get(tags, "pct", "100") == "100" do
          pass("DMARC", %{"policy" => tags["p"]})
        else
          {"DMARC", "weak", "enforce #{Enum.join(policies, " or ")} for all mail and subdomains", %{}}
        end

      [enforcement, reporting(name, tags)]
    end)
  end

  defp reporting(name, tags) do
    destinations =
      for tag <- ["rua", "ruf"],
          uri <- String.split(Map.get(tags, tag, ""), ",", trim: true),
          host = report_host(String.trim(uri)),
          host != name,
          not String.ends_with?(host, "." <> name),
          uniq: true,
          do: host

    cond do
      destinations == [] ->
        []

      "" in destinations or length(destinations) > @max_destinations ->
        {"DMARC reporting", "invalid", "invalid or too many report destinations", %{}}

      true ->
        Enum.map(destinations, fn host ->
          label = "DMARC reporting #{host}"
          policy(label, "#{name}._report._dmarc.#{host}", @dmarc, fn _ -> pass(label, %{"authorized" => true}) end)
        end)
    end
  end

  defp report_host(uri) do
    case Regex.run(~r/^mailto:[^@\s]+@([a-z0-9.-]+)(?:!\d+[kmgt]?)?\z/, uri) do
      [_, host] when byte_size(host) <= 253 -> host
      _ -> ""
    end
  end

  defp dnssec(name) do
    case lookup(name, 48) do
      :error -> unavailable("DNSSEC")
      {[_ | _] = records, true} -> pass("DNSSEC", %{"authenticated" => true, "digest" => digest(records)})
      _ -> {"DNSSEC", "unvalidated", "resolver did not authenticate a DNSKEY", %{"authenticated" => false}}
    end
  end

  defp mx(_name, "web"), do: []

  defp mx(name, profile) do
    case lookup(name, 15) do
      :error ->
        unavailable("MX")

      {["0 ."], _} when profile == "parked" ->
        pass("MX", %{"null" => true})

      {records, _} when profile == "parked" ->
        {"MX", "invalid", "publish only the null MX (0 .)", %{"count" => length(records)}}

      {[], _} ->
        {"MX", "missing", "no mail exchanger", %{}}

      {records, _} ->
        if Enum.all?(records, &Regex.match?(~r/^\d+\s+[a-z0-9_-]/i, &1)),
          do: pass("MX", %{"count" => length(records), "digest" => digest(records)}),
          else: {"MX", "invalid", "expected a receiving mail exchanger", %{}}
    end
  end

  defp dkim(_name, "mail", []), do: {"DKIM", "missing", "configure a selector to check signing keys", %{}}

  defp dkim(_name, _profile, selectors) when length(selectors) > @max_selectors,
    do: {"DKIM", "invalid", "too many selectors", %{}}

  defp dkim(name, _profile, selectors) do
    Enum.map(selectors, fn selector ->
      label = "DKIM #{selector}"

      policy(label, "#{selector}._domainkey.#{name}", ~r/(?:^v=DKIM1\b|(?:^|;)\s*p\s*=)/i, fn record ->
        tags = tags(record)
        algorithm = Map.get(tags, "k", "rsa")

        if Map.get(tags, "v", "DKIM1") == "DKIM1" and valid_key?(algorithm, tags["p"]) and
             "y" not in String.split(Map.get(tags, "t", ""), ":") do
          pass(label, %{"algorithm" => algorithm})
        else
          {label, "weak", "invalid, revoked, weak or testing key", %{}}
        end
      end)
    end)
  end

  defp valid_key?(algorithm, key) when is_binary(key) do
    case {algorithm, Base.decode64(key, ignore: :whitespace)} do
      {"ed25519", {:ok, <<_::256>>}} ->
        true

      {"rsa", {:ok, der}} ->
        {:RSAPublicKey, modulus, _} = :public_key.pem_entry_decode({:SubjectPublicKeyInfo, der, :not_encrypted})
        modulus >= Integer.pow(2, 2047)

      _ ->
        false
    end
  rescue
    _ -> false
  end

  defp valid_key?(_, _), do: false

  defp tags(record) do
    record
    |> String.split(";", trim: true)
    |> Enum.reduce_while(%{}, fn field, acc ->
      case String.split(String.trim(field), ~r/\s*=\s*/, parts: 2) do
        [key, value] when not is_map_key(acc, key) -> {:cont, Map.put(acc, key, value)}
        _ -> {:halt, %{}}
      end
    end)
  end

  defp policy(label, name, pattern, validate) do
    case lookup(name, 16) do
      :error ->
        unavailable(label)

      {records, _} ->
        case Enum.filter(records, &Regex.match?(pattern, &1)) do
          [] ->
            {label, "missing", "missing TXT policy", %{"count" => 0}}

          [record] ->
            [{key, status, message, evidence} | rest] = List.wrap(validate.(record))
            [{key, status, message, Map.put(evidence, "digest", digest([record]))} | rest]

          matches ->
            {label, "duplicate", "multiple TXT policies", %{"count" => length(matches), "digest" => digest(matches)}}
        end
    end
  end

  defp digest(records), do: :sha256 |> :crypto.hash(JSON.encode!(Enum.sort(records))) |> Base.encode16(case: :lower)

  defp lookup(name, type) do
    opts = [
      params: [name: name, type: type, do: true, cd: false],
      retry: false,
      redirect: false,
      receive_timeout: 4000,
      request_timeout: 5000,
      compressed: false,
      decode_body: false
    ]

    with {:ok, %{status: 200, body: body}} when byte_size(body) <= 262_144 <- Req.get(@resolver, opts),
         {:ok, %{"Status" => status} = response} when status in [0, 3] <- JSON.decode(body),
         false <- Map.get(response, "TC", false),
         answers when is_list(answers) <- Map.get(response, "Answer", []),
         true <- Enum.all?(answers, &match?(%{"type" => t, "data" => d} when is_integer(t) and is_binary(d), &1)) do
      records = for %{"type" => ^type, "data" => data} <- answers, status == 0, do: normalize(data)
      {records, response["AD"] == true}
    else
      _ -> :error
    end
  end

  # TXT RDATA may be split into quoted character strings within a single RR.
  defp normalize(data) do
    data |> String.replace(~r/"\s*"/, "") |> String.trim("\"") |> String.trim()
  end

  defp https(_name, "parked", nil), do: []
  defp https(name, _profile, nil), do: probe(name, "HTTPS", nil)
  defp https(name, _profile, target), do: [probe(name, "HTTPS", target), probe("www." <> name, "HTTPS www", target)]

  defp probe(host, label, target) do
    case SafeHTTP.fetch("https://#{host}/", headers_only: true, timeout: 5000) do
      {:ok, %{status: status, headers: headers}} ->
        evidence = %{"status" => status}

        cond do
          target && not redirect?(status, headers, target) ->
            {label, "mismatch", "expected HTTPS redirect to #{target}", evidence}

          status in 200..399 ->
            pass(label, evidence)

          true ->
            {label, "error", "HTTP status #{status}", evidence}
        end

      {:error, _} ->
        {label, "unavailable", "could not verify a public HTTPS response", %{}}
    end
  end

  defp redirect?(status, headers, target) do
    with true <- status in [301, 302, 303, 307, 308],
         [location] <- for({"location", value} <- headers, do: value),
         {:ok, %URI{scheme: "https", host: host, port: 443, userinfo: nil}} when is_binary(host) <- URI.new(location) do
      String.downcase(host) == target
    else
      _ -> false
    end
  end
end
