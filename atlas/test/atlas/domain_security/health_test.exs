defmodule Atlas.DomainSecurity.HealthTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Atlas.DomainSecurity.Health
  alias Atlas.Moodboard.Resolver
  alias Atlas.Moodboard.SafeHTTP
  alias Mint.HTTP

  setup :verify_on_exit!

  @domain "example.com"
  @parked %{
    {@domain, 16} => ["verification=secret", ~s("v=spf1 " "-all")],
    {"_dmarc.example.com", 16} => ["v=DMARC1; p=reject"],
    {@domain, 48} => ["257 3 13 ..."],
    {@domain, 15} => ["0 ."]
  }

  test "parked requires only null MX, no authorized senders, full rejection and authenticated DNSKEY" do
    dns(@parked)
    reject(SafeHTTP, :fetch, 2)
    result = Health.check(@domain, "parked", [], nil)
    assert result["checks"] == %{"SPF" => "pass", "DMARC" => "pass", "DNSSEC" => "pass", "MX" => "pass"}
    assert result["alerts"] == []
    refute JSON.encode!(result) =~ "secret"
    assert JSON.decode!(JSON.encode!(result)) == result

    dns(%{
      {@domain, 16} => ["v=spf1 include:mail.example -all"],
      {"_dmarc.example.com", 16} => ["v=DMARC1; p=reject; sp=none"],
      {@domain, 48} => %{"Status" => 0, "AD" => false, "Answer" => [%{"type" => 48, "data" => "key"}]},
      {@domain, 15} => ["0 .", "10 mail.example."]
    })

    assert %{"checks" => %{"SPF" => "weak", "DMARC" => "weak", "DNSSEC" => "unvalidated", "MX" => "invalid"}} =
             Health.check(@domain, "parked", [], nil)
  end

  test "duplicate policies are not resolved by taking the first; DKIM keys must be usable" do
    dns(%{
      {@domain, 16} => ["v=spf1 -all", "v=spf1 +all"],
      {"_dmarc.example.com", 16} => ["v=DMARC1; p=reject", "v=DMARC1; p=none"],
      {@domain, 15} => ["10 mail.example.com."],
      {"old._domainkey.example.com", 16} => ["v=DKIM1; p="],
      {"bad._domainkey.example.com", 16} => ["p=bad", "p=bad2"],
      {"current._domainkey.example.com", 16} => ["v=DKIM1; k=ed25519; p=#{Base.encode64(:binary.copy("x", 32))}"]
    })

    expect(SafeHTTP, :fetch, fn "https://example.com/", _ -> {:ok, %{status: 200, headers: []}} end)
    result = Health.check(@domain, "mail", ~w(old bad current), nil)
    assert result["checks"]["SPF"] == "duplicate"
    assert result["checks"]["DMARC"] == "duplicate"
    assert result["checks"]["DKIM old"] == "weak"
    assert result["checks"]["DKIM bad"] == "duplicate"
    assert result["checks"]["DKIM current"] == "pass"
    assert result["checks"]["MX"] == "pass"
    assert result["checks"]["HTTPS"] == "pass"
  end

  test "checks aggregate and forensic reporting authorization without disclosing mailboxes" do
    dns(%{
      {@domain, 16} => ["v=spf1 +all -all"],
      {"_dmarc.example.com", 16} => [
        "v=DMARC1; p=reject; pct=50; rua=mailto:private@a.example!10m,mailto:local@example.com; ruf=mailto:private@b.example"
      ],
      {"example.com._report._dmarc.a.example", 16} => ["v=DMARC1;"]
    })

    expect(SafeHTTP, :fetch, fn "https://example.com/", _ -> {:error, :unsafe_url} end)
    result = Health.check(@domain, "web", [], nil)
    assert result["checks"]["SPF"] == "weak"
    assert result["checks"]["DMARC"] == "weak"
    assert result["checks"]["DMARC reporting a.example"] == "pass"
    assert result["checks"]["DMARC reporting b.example"] == "missing"
    refute result["checks"]["DMARC reporting example.com"]
    assert result["checks"]["HTTPS"] == "unavailable"
    refute JSON.encode!(result) =~ "private"
  end

  test "distinguishes negative answers from SERVFAIL, transport failure and truncated answers" do
    dns(%{
      {@domain, 16} => %{"Status" => 3},
      {"_dmarc.example.com", 16} => %{"Status" => 2},
      {@domain, 48} => :timeout,
      {@domain, 15} => %{"Status" => 0, "TC" => true}
    })

    result = Health.check(@domain, "parked", [], nil)

    assert result["checks"] == %{
             "SPF" => "missing",
             "DMARC" => "unavailable",
             "DNSSEC" => "unavailable",
             "MX" => "unavailable"
           }

    assert length(result["alerts"]) == 4
  end

  test "probes only apex and www, pins TLS, stops at headers and rejects credentials in Location" do
    dns(@parked)

    for {host, location} <- [
          {@domain, "https://target.example/path?secret"},
          {"www.example.com", "https://secret@target.example/"}
        ] do
      expect(Resolver, :resolve, fn ^host -> {:ok, [{93, 184, 216, 34}]} end)

      expect(HTTP, :connect, fn :https, {93, 184, 216, 34}, 443, opts ->
        assert opts[:hostname] == host
        assert opts[:transport_opts][:verify] == :verify_peer
        {:ok, :conn}
      end)

      expect(HTTP, :request, fn :conn, "GET", "/", _, nil -> {:ok, :conn, :ref} end)

      expect(HTTP, :recv, fn :conn, 0, _ ->
        {:ok, :conn, [{:status, :ref, 301}, {:headers, :ref, [{"location", location}]}]}
      end)

      expect(HTTP, :close, fn :conn -> {:ok, :closed} end)
    end

    result = Health.check(@domain, "parked", [], "target.example")
    assert result["checks"]["HTTPS"] == "pass"
    assert result["checks"]["HTTPS www"] == "mismatch"
    refute JSON.encode!(result) =~ "secret"
  end

  defp dns(records) do
    stub(Req, :get, fn "https://dns.google/resolve", opts ->
      assert opts[:redirect] == false
      assert opts[:params][:cd] == false
      type = opts[:params][:type]

      case Map.get(records, {opts[:params][:name], type}, []) do
        :timeout ->
          {:error, :timeout}

        body when is_map(body) ->
          {:ok, %{status: 200, body: JSON.encode!(body)}}

        entries ->
          answers = Enum.map(entries, &%{"type" => type, "data" => &1})
          {:ok, %{status: 200, body: JSON.encode!(%{"Status" => 0, "AD" => true, "Answer" => answers})}}
      end
    end)
  end
end
