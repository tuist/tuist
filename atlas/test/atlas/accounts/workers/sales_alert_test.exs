defmodule Atlas.Accounts.Workers.SalesAlertTest do
  use Atlas.DataCase, async: true
  use Oban.Testing, repo: Atlas.Repo
  use Mimic

  alias Atlas.Accounts.SalesReview
  alias Atlas.Accounts.Workers.SalesAlert
  alias Atlas.Accounts.Workers.SalesAlert.Config
  alias Atlas.MCP.ToolCase
  alias Atlas.Tasks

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

  test "routine reminder windows stay silent, only new uncertainty interrupts" do
    user = ToolCase.insert_user!()
    account = ToolCase.insert_account!()
    today = Date.utc_today()
    attrs = %{assignee_id: user.id, account_id: account.id, due_on: Date.add(today, 2), title: "Send invoice"}
    {:ok, task} = Tasks.create_task(attrs, user)
    assert :ok = SalesReview.reconcile(account.id)
    refute_enqueued(worker: SalesAlert)

    for offset <- [1, 0, -1] do
      {:ok, _} = Tasks.update_task(Tasks.get_task(task.id), %{due_on: Date.add(today, offset)}, user)
      assert :ok = SalesReview.reconcile(account.id)
      refute_enqueued(worker: SalesAlert)
    end

    for {question, count} <- [
          {"Which term applies?", 1},
          {"Which term applies?", 1},
          {"Which order applies?", 2},
          {"", 2}
        ] do
      ToolCase.insert_event!(account, %{body: "New evidence"})

      assert :ok =
               SalesReview.reconcile(account.id, fn _ ->
                 {:ok, %{"deals" => [], "question" => question, "commitments" => []}}
               end)

      assert :ok = SalesReview.reconcile(account.id)
      assert length(all_enqueued(worker: SalesAlert)) == count
    end

    ToolCase.insert_event!(account, %{body: "Later evidence"})

    for _ <- 1..2 do
      assert {:error, :timeout} = SalesReview.reconcile(account.id, fn _ -> {:error, :timeout} end, true)
      assert length(all_enqueued(worker: SalesAlert)) == 3
    end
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

  test "a daily nudge sends only its date and ID" do
    assert :queued = SalesAlert.enqueue_nudge(~D[2026-11-02])
    assert [%{args: %{"date" => "2026-11-02", "alert_id" => id} = args}] = all_enqueued(worker: SalesAlert)

    expect(Req, :post, fn @url, opts ->
      assert Jason.decode!(opts[:body]) == args
      assert Map.new(opts[:headers])["idempotency-key"] == id
      {:ok, %Req.Response{status: 202}}
    end)

    assert :ok = perform_job(SalesAlert, args)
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
