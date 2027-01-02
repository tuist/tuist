defmodule Atlas.DomainSecurity.Watch do
  @moduledoc "Passive observations for a watched public domain, not a verdict on its owner."

  alias Atlas.Moodboard.SafeHTTP

  # Fixed subset of https://data.iana.org/rdap/dns.json. Do not follow referrals.
  @registries %{
    "ai" => "https://rdap.identitydigital.services/rdap/",
    "app" => "https://pubapi.registry.google/rdap/",
    "com" => "https://rdap.verisign.com/com/v1/",
    "dev" => "https://pubapi.registry.google/rdap/",
    "net" => "https://rdap.verisign.com/net/v1/",
    "org" => "https://rdap.publicinterestregistry.org/rdap/",
    "work" => "https://rdap.nic.work/"
  }
  @label ~r/\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\z/
  @unknown %{"status" => "unknown"}
  @max_bytes 512_000
  @timeout 6_000

  def candidates(brand) do
    if is_binary(brand) and Regex.match?(@label, brand) do
      alternatives = Enum.map(~w(com org net dev app ai io co work), &(brand <> "." <> &1))

      typos =
        for i <- 0..(byte_size(brand) - 1),
            <<left::binary-size(^i), char, right::binary>> = brand,
            variant <- [left <> right, left <> <<char, char>> <> right, transpose(left, char, right)],
            variant != brand,
            Regex.match?(@label, variant),
            suffix <- ~w(dev com),
            do: variant <> "." <> suffix

      (alternatives ++ typos) |> Enum.uniq() |> Enum.take(32)
    else
      []
    end
  end

  defp transpose(left, char, <<next, rest::binary>>), do: left <> <<next, char>> <> rest
  defp transpose(left, char, ""), do: left <> <<char>>

  def check(name) do
    registry = registration(name)

    {certificate, site} =
      cond do
        not domain?(name) -> {@unknown, @unknown}
        registry["status"] == "not found" -> {certificate(name), %{"status" => "not registered"}}
        true -> {certificate(name), website(name)}
      end

    alerts = [
      if(registry["status"] == "registered", do: "The watched domain is registered."),
      if(certificate["status"] == "logged", do: "A certificate for the watched domain appears in public logs."),
      if(site["status"] == "reachable", do: "The watched domain serves a public HTTPS page.")
    ]

    %{
      "checks" => %{
        "Registration" => registry["status"],
        "Certificates" => certificate["status"],
        "Website" => site["status"]
      },
      "alerts" => Enum.reject(alerts, &is_nil/1),
      "evidence" => %{
        "captured_at" => DateTime.to_iso8601(DateTime.utc_now(:second)),
        "registration" => registry,
        "certificate" => certificate,
        "website" => site
      }
    }
  end

  defp domain?(name) when is_binary(name) and byte_size(name) <= 253 do
    labels = String.split(name, ".")

    length(labels) >= 2 and Regex.match?(~r/\A[a-z]{2,63}\z/, List.last(labels)) and
      Enum.all?(labels, &Regex.match?(@label, &1))
  end

  defp domain?(_), do: false

  def registration(name) do
    with true <- domain?(name),
         [_, tld] <- String.split(name, "."),
         {:ok, base} <- Map.fetch(@registries, tld),
         {200, %{"objectClassName" => "domain", "ldhName" => ldh} = data} when is_binary(ldh) <-
           json(base <> "domain/" <> name),
         true <- String.downcase(ldh, :ascii) == name do
      %{
        "status" => "registered",
        "registered" => event(data, "registration"),
        "updated" => event(data, "last changed"),
        "expires" => event(data, "expiration"),
        "registrar" => registrar(data["entities"])
      }
    else
      {404, %{"errorCode" => 404}} -> %{"status" => "not found", "expires" => nil}
      _ -> %{"status" => "unknown", "expires" => nil}
    end
  end

  defp event(%{"events" => events}, action) when is_list(events) do
    Enum.find_value(events, fn
      %{"eventAction" => ^action, "eventDate" => date} -> iso_date(date)
      _ -> nil
    end)
  end

  defp event(_, _), do: nil

  defp registrar(entities) when is_list(entities) do
    names =
      for %{"roles" => roles, "vcardArray" => ["vcard", fields]} <- entities,
          is_list(roles) and "registrar" in roles and is_list(fields),
          ["fn", _, "text", name] when is_binary(name) <- fields,
          do: compact(name, 160)

    List.first(names)
  end

  defp registrar(_), do: nil

  defp certificate(name) do
    case json("https://crt.sh/?q=#{name}&output=json") do
      {200, []} -> %{"status" => "none logged"}
      {200, rows} when is_list(rows) -> latest_certificate(rows, name)
      _ -> @unknown
    end
  end

  defp latest_certificate(rows, name) do
    matches =
      for %{"name_value" => names, "not_before" => date, "issuer_name" => issuer, "id" => id} <- rows,
          is_binary(names) and is_binary(issuer) and is_integer(id) and id > 0,
          name in String.split(String.downcase(names, :ascii), "\n"),
          day = iso_date(date),
          do: %{"status" => "logged", "name" => name, "id" => id, "issuer" => compact(issuer, 256), "not_before" => day}

    Enum.max_by(matches, &{&1["not_before"], &1["id"]}, fn -> @unknown end)
  end

  defp iso_date(date) when is_binary(date) do
    case NaiveDateTime.from_iso8601(date) do
      {:ok, timestamp} -> timestamp |> NaiveDateTime.to_date() |> Date.to_iso8601()
      _ -> if match?({:ok, _}, Date.from_iso8601(date)), do: date
    end
  end

  defp iso_date(_), do: nil

  defp json(url) do
    with {:ok, %{status: status, body: body}} when status in [200, 404] and is_binary(body) <-
           Req.get(url,
             redirect: false,
             retry: false,
             compressed: false,
             raw: true,
             receive_timeout: @timeout,
             request_timeout: @timeout,
             into: &collect/2
           ),
         {:ok, data} <- JSON.decode(body) do
      {status, data}
    else
      _ -> :unknown
    end
  end

  defp collect({:data, chunk}, {request, response}) do
    if byte_size(response.body) + byte_size(chunk) <= @max_bytes do
      {:cont, {request, %{response | body: response.body <> chunk}}}
    else
      {:halt, {request, %{response | body: nil}}}
    end
  end

  defp website(name) do
    with {:ok, %{status: 200, body: body, headers: headers, url: url}} <-
           SafeHTTP.fetch("https://#{name}/", max_bytes: @max_bytes, timeout: @timeout),
         {_, type} <- List.keyfind(headers, "content-type", 0),
         true <- String.valid?(body),
         {title, text} <- type |> String.split(";") |> hd() |> String.trim() |> String.downcase() |> page(body) do
      %{
        "status" => "reachable",
        "host" => URI.parse(url).host,
        "title" => title,
        "text" => compact(text, 1024),
        "sha256" => Base.encode16(:crypto.hash(:sha256, body), case: :lower)
      }
    else
      _ -> @unknown
    end
  end

  defp page("text/html", body) do
    doc = LazyHTML.from_document(body)
    title = doc |> LazyHTML.query("head > title:first-of-type") |> LazyHTML.text() |> compact(200)
    text = doc |> LazyHTML.query("body") |> LazyHTML.to_tree() |> visible_text() |> IO.iodata_to_binary()
    {title, text}
  end

  defp page("text/plain", body), do: {nil, body}
  defp page(_, _), do: :unknown

  defp visible_text(nodes) when is_list(nodes), do: Enum.map(nodes, &visible_text/1)
  defp visible_text(text) when is_binary(text), do: [text, " "]
  defp visible_text({tag, _, _}) when tag in ~w(script style template noscript svg), do: []

  defp visible_text({_, attrs, children}),
    do: if(List.keymember?(attrs, "hidden", 0), do: [], else: visible_text(children))

  defp visible_text(_), do: []

  defp compact(text, limit) do
    text
    |> String.replace(~r/[\s\p{C}]+/u, " ")
    |> String.trim()
    |> String.byte_slice(0, limit)
  end
end
