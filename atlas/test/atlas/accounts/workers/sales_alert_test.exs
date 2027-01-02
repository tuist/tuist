defmodule Atlas.Accounts.Workers.SalesAlertTest do
  use Atlas.DataCase, async: true
  use Oban.Testing, repo: Atlas.Repo
  use Mimic

  alias Atlas.Accounts.SalesReview
  alias Atlas.Accounts.ShadowObligation
  alias Atlas.Accounts.Workers.SalesAlert
  alias Atlas.Accounts.Workers.SalesAlert.Config
  alias Atlas.MCP.ToolCase

  @url "https://example.invalid/opaque"
  @secret String.duplicate("a", 64)
  @args %{"date" => "2026-11-02", "alert_id" => "01a2d7d2-9b79-7178-9b91-62b5bf592a4c"}

  setup_all do
    Mimic.copy(Config)
  end

  setup do
    stub(Config, :url, fn -> @url end)
    stub(Config, :secret, fn -> @secret end)
    :ok
  end

  test "a review's open question or failure waits for the Monday list" do
    account = ToolCase.insert_account!(%{name: "Example"})
    monday = ~D[2026-11-02]
    gaps = fn date -> ShadowObligation.nudged(date).data_gaps end

    review = fn extract, final ->
      ToolCase.insert_event!(account, %{body: "New evidence"})
      SalesReview.reconcile(account.id, extract, final)
    end

    ask = fn question -> fn _ -> {:ok, %{"deals" => [], "question" => question, "commitments" => []}} end end
    listed = fn code -> [%{account_id: account.id, name: "Example", gaps: [code]}] end

    assert :ok = review.(ask.("Which term applies?"), false)
    assert gaps.(monday) == listed.("conflicting_evidence")
    assert gaps.(Date.add(monday, 1)) == []

    assert :ok = review.(ask.(""), false)
    assert gaps.(monday) == []

    assert {:error, :timeout} = review.(fn _ -> {:error, :timeout} end, true)
    assert gaps.(monday) == listed.("reconciliation_failed")
    refute_enqueued(worker: SalesAlert)
  end

  test "tool call markup in a question is retried instead of stored" do
    account = ToolCase.insert_account!()
    ToolCase.insert_event!(account, %{body: "New evidence"})

    extract = fn input ->
      question = if input[:retry_reason], do: "", else: "</question>\n</function>\n<function=submit_result>"
      {:ok, %{"deals" => [], "question" => question, "commitments" => []}}
    end

    assert :ok = SalesReview.reconcile(account.id, extract)
    assert %{question: "", failed: false} = SalesReview.follow_ups(account.id)
  end

  test "only queues a message when a destination is configured" do
    for {url, secret} <- [{nil, @secret}, {"http://example.invalid", @secret}, {@url, nil}, {@url, ""}] do
      stub(Config, :url, fn -> url end)
      stub(Config, :secret, fn -> secret end)
      refute SalesAlert.enqueue_nudge(~D[2026-11-02])
      assert {:cancel, :delivery_disabled} = perform_job(SalesAlert, @args)
    end

    refute_enqueued(worker: SalesAlert)
  end

  test "a daily nudge sends only its date and ID" do
    assert :queued = SalesAlert.enqueue_nudge(~D[2026-11-02])
    assert [%{args: %{"date" => "2026-11-02", "alert_id" => id} = args}] = all_enqueued(worker: SalesAlert)

    expect(Req, :post, fn @url, opts ->
      assert opts[:redirect] == false
      assert opts[:retry] == false
      assert Jason.decode!(opts[:body]) == args
      headers = Map.new(opts[:headers])
      assert headers["idempotency-key"] == id
      ["t=" <> timestamp, signature] = String.split(headers["atlas-signature"], ",v1=")
      mac = :crypto.mac(:hmac, :sha256, @secret, timestamp <> "." <> opts[:body])
      assert signature == Base.encode16(mac, case: :lower)
      {:ok, %Req.Response{status: 202}}
    end)

    assert :ok = perform_job(SalesAlert, args)
  end

  test "delivery errors retry without persisting provider details" do
    expect(Req, :post, fn _, _ -> {:ok, %Req.Response{status: 429, body: @url}} end)
    expect(Req, :post, fn _, _ -> {:error, @url} end)
    expect(Req, :post, fn _, _ -> raise @url end)

    assert {:error, {:http_status, 429}} = perform_job(SalesAlert, @args)
    assert {:error, :delivery_failed} = perform_job(SalesAlert, @args)
    assert {:error, :delivery_failed} = perform_job(SalesAlert, @args)
  end
end
