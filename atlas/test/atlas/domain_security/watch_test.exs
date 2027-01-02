defmodule Atlas.DomainSecurity.WatchTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Atlas.DomainSecurity.Watch
  alias Atlas.Moodboard.SafeHTTP

  @rdap "https://rdap.publicinterestregistry.org/rdap/domain/tuist.org"
  @ct "https://crt.sh/?q=tuist.org&output=json"

  test "retains only registry facts, latest exact certificate and compact page evidence" do
    registry = %{
      objectClassName: "domain",
      ldhName: "TUIST.ORG",
      events: [
        %{eventAction: "registration", eventDate: "2021-01-02T15:00:00Z"},
        %{eventAction: "last changed", eventDate: "2024-03-04T15:00:00Z"},
        %{eventAction: "expiration", eventDate: "2030-04-05T15:00:00Z"}
      ],
      entities: [
        %{roles: ["registrant"], vcardArray: ["vcard", [["fn", %{}, "text", "private"]]]},
        %{
          roles: ["registrar"],
          vcardArray: ["vcard", [["fn", %{}, "text", "Example Registrar"], ["email", %{}, "text", "private"]]]
        }
      ]
    }

    cert = %{
      name_value: "www.tuist.org\nTUIST.ORG",
      not_before: "2025-08-13T00:00:00",
      issuer_name: "Example CA",
      id: 13
    }

    expect(Req, :get, 2, fn
      @rdap, opts ->
        assert opts[:redirect] == false
        assert opts[:retry] == false
        response(200, registry)

      @ct, _ ->
        response(200, [cert, %{cert | name_value: "nottuist.org", id: 14}, %{cert | not_before: "2024-05-06", id: 15}])
    end)

    html = """
    <title>Example &amp; Co</title><style>private</style><script>private</script>
    <h1>Hello</h1><div hidden>private</div><a href="private">Sign in</a><p>#{String.duplicate("é", 1100)}</p>
    """

    expect(SafeHTTP, :fetch, fn "https://tuist.org/", opts ->
      assert opts[:timeout] == 6000
      assert opts[:max_bytes] == 512_000

      {:ok,
       %{
         status: 200,
         body: html,
         headers: [{"content-type", "text/html; charset=utf-8"}],
         url: "https://www.tuist.org/?private"
       }}
    end)

    result = Watch.check("tuist.org")
    assert result["checks"] == %{"Registration" => "registered", "Certificates" => "logged", "Website" => "reachable"}
    assert length(result["alerts"]) == 3
    evidence = result["evidence"]
    assert {:ok, _, 0} = DateTime.from_iso8601(evidence["captured_at"])

    assert evidence["registration"] == %{
             "status" => "registered",
             "registered" => "2021-01-02",
             "updated" => "2024-03-04",
             "expires" => "2030-04-05",
             "registrar" => "Example Registrar"
           }

    assert %{"name" => "tuist.org", "id" => 13, "issuer" => "Example CA", "not_before" => "2025-08-13"} =
             evidence["certificate"]

    site = evidence["website"]
    assert site["host"] == "www.tuist.org"
    assert site["title"] == "Example & Co"
    assert String.starts_with?(site["text"], "Hello Sign in é")
    assert byte_size(site["text"]) <= 1024
    assert site["sha256"] == Base.encode16(:crypto.hash(:sha256, html), case: :lower)
    encoded = JSON.encode!(result)
    refute encoded =~ "private"
    assert JSON.decode!(encoded) == result
  end

  test "only a registry RDAP not-found response indicates absence" do
    expect(Req, :get, fn @rdap, _ -> response(404, %{errorCode: 404}) end)
    expect(Req, :get, fn @rdap, _ -> response(404, %{}) end)
    expect(Req, :get, fn @rdap, _ -> response(200, %{objectClassName: "domain", ldhName: "other.org"}) end)

    assert Watch.registration("tuist.org") == %{"status" => "not found", "expires" => nil}
    assert Watch.registration("tuist.org")["status"] == "unknown"
    assert Watch.registration("tuist.org")["status"] == "unknown"
  end

  test "unsupported registries, subdomains and invalid input never trigger a registry request" do
    reject(Req, :get, 2)
    reject(SafeHTTP, :fetch, 2)

    for name <- ["tuist.invalid", "www.tuist.org", "127.0.0.1"] do
      assert Watch.registration(name) == %{"status" => "unknown", "expires" => nil}
    end

    assert Watch.check("user@tuist.org")["alerts"] == []
  end

  test "transport failure, excessive CT response and rejected website remain unknown" do
    expect(Req, :get, 2, fn
      @rdap, _ ->
        {:error, :timeout}

      @ct, opts ->
        collect = opts[:into]
        assert {:cont, acc} = collect.({:data, "[]"}, {nil, Req.Response.new()})
        assert {:halt, {_, response}} = collect.({:data, String.duplicate(" ", 512_000)}, acc)
        {:ok, response}
    end)

    expect(SafeHTTP, :fetch, fn _, _ -> {:error, :unsafe_url} end)
    result = Watch.check("tuist.org")
    assert result["checks"] == %{"Registration" => "unknown", "Certificates" => "unknown", "Website" => "unknown"}
    assert result["alerts"] == []
  end

  test "generates a stable bounded set of unique alternate suffixes, omissions, repeats and swaps" do
    names = Watch.candidates("tuist")
    assert names == Watch.candidates("tuist")
    assert names == Enum.uniq(names)
    assert length(names) <= 32
    assert ~w(tuist.org tust.dev tuuist.com tiust.dev) -- names == []
    assert "kura.com" in Watch.candidates("kura")
    assert Watch.candidates("bad.label") == []
  end

  defp response(status, data), do: {:ok, Req.Response.new(status: status, body: JSON.encode!(data))}
end
