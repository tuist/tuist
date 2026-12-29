defmodule Atlas.Accounts.Workers.SalesAlertTest do
  use Atlas.DataCase, async: true
  use Oban.Testing, repo: Atlas.Repo
  use Mimic

  alias Atlas.Accounts.Workers.SalesAlert
  alias Atlas.Accounts.Workers.SalesAlert.Config

  @url "https://example.invalid/opaque"
  @secret String.duplicate("a", 64)

  setup_all do
    Mimic.copy(Config)
  end

  setup do
    stub(Config, :url, fn -> @url end)
    stub(Config, :secret, fn -> @secret end)
    %{args: %{"account_id" => Atlas.UUIDv7.generate(), "alert_id" => Atlas.UUIDv7.generate()}}
  end

  test "only queues one job per alert, with no credentials", %{args: args} do
    for _ <- 1..2 do
      assert :ok = SalesAlert.enqueue(args["account_id"], args["alert_id"])
    end

    assert [%{args: ^args}] = all_enqueued(worker: SalesAlert)
  end

  test "insertion errors reach the caller's transaction", %{args: args} do
    expect(Oban, :insert!, fn _ -> raise "insert failed" end)

    assert_raise RuntimeError, "insert failed", fn ->
      SalesAlert.enqueue(args["account_id"], args["alert_id"])
    end
  end

  test "missing or unsafe configuration disables both enqueue and delivery", %{args: args} do
    for {url, secret} <- [{nil, @secret}, {"http://example.invalid", @secret}, {@url, nil}, {@url, ""}] do
      stub(Config, :url, fn -> url end)
      stub(Config, :secret, fn -> secret end)
      assert :ok = SalesAlert.enqueue(args["account_id"], args["alert_id"])
      assert {:cancel, :delivery_disabled} = perform_job(SalesAlert, args)
    end

    refute_enqueued(worker: SalesAlert)
  end

  test "signs only IDs and reuses the idempotency key", %{args: args} do
    expect(Req, :post, 2, fn url, opts ->
      send(self(), {:request, url, opts})
      {:ok, %Req.Response{status: 202}}
    end)

    for _ <- 1..2 do
      assert :ok = perform_job(SalesAlert, Map.put(args, "notes", "private"))
      assert_received {:request, @url, opts}
      assert opts[:redirect] == false
      assert opts[:retry] == false
      assert Jason.decode!(opts[:body]) == args
      headers = Map.new(opts[:headers])
      assert headers["idempotency-key"] == args["alert_id"]
      ["t=" <> timestamp, signature] = String.split(headers["atlas-signature"], ",v1=")
      mac = :crypto.mac(:hmac, :sha256, @secret, timestamp <> "." <> opts[:body])
      assert signature == Base.encode16(mac, case: :lower)
    end
  end

  test "delivery errors retry without persisting provider details", %{args: args} do
    expect(Req, :post, fn _, _ -> {:ok, %Req.Response{status: 429, body: @url}} end)
    expect(Req, :post, fn _, _ -> {:error, @url} end)
    expect(Req, :post, fn _, _ -> raise @url end)

    assert {:error, {:http_status, 429}} = perform_job(SalesAlert, args)
    assert {:error, :delivery_failed} = perform_job(SalesAlert, args)
    assert {:error, :delivery_failed} = perform_job(SalesAlert, args)
  end
end
