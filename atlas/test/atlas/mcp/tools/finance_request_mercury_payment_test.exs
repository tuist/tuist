defmodule Atlas.MCP.Tools.FinanceRequestMercuryPaymentTest do
  use Atlas.MCP.ToolCase
  use Mimic

  alias Atlas.Audit.Activity
  alias Atlas.Finance.Config
  alias Atlas.MCP.Tools.FinanceRequestMercuryPayment

  @source %{
    key: "mercury",
    provider: :mercury,
    name: "Mercury",
    api_token: "read-token",
    write_api_token: "write-token"
  }

  @args %{
    "source_key" => "mercury",
    "recipient" => "tuist gmbh wise usd",
    "amount" => "100000",
    "external_memo" => "Zahlung freie Kapitalrücklage 2026 / 3"
  }

  @accounts [
    %{"id" => "acc-savings", "name" => "Savings", "kind" => "savings", "type" => "mercury", "status" => "active"},
    %{"id" => "acc-checking", "name" => "Checking", "kind" => "checking", "type" => "mercury", "status" => "active"}
  ]

  @recipients [
    %{"id" => "rec-old", "name" => "Tuist GmbH", "nickname" => "Tuist GmbH Wise USD", "status" => "deleted"},
    %{"id" => "rec-gmbh", "name" => "Tuist GmbH", "nickname" => "Tuist GmbH Wise USD", "status" => "active"},
    %{"id" => "rec-vendor", "name" => "Acme Inc.", "status" => "active"}
  ]

  setup do
    conn = executive_mcp_conn()
    stub(Config, :payment_initiator_emails, fn -> ["someone-else@tuist.dev", conn.assigns.current_user.email] end)

    stub(Config, :fetch_source, fn
      "mercury" -> {:ok, @source}
      _other -> {:error, :source_not_configured}
    end)

    stub(Config, :configured_sources, fn -> [@source] end)

    test_pid = self()

    stub(Req, :get, fn %Req.Request{} = request ->
      assert request.options.auth == {:bearer, "read-token"}

      case request.url.path do
        "/api/v1/accounts" -> {:ok, %Req.Response{status: 200, body: %{"accounts" => @accounts, "page" => %{}}}}
        "/api/v1/recipients" -> {:ok, %Req.Response{status: 200, body: %{"recipients" => @recipients, "page" => %{}}}}
      end
    end)

    stub(Req, :request, fn %Req.Request{} = request ->
      send(test_pid, {:mercury, request.method, request.url.path, request.options[:auth], request.options[:json]})

      {:ok,
       %Req.Response{
         status: 200,
         body: %{
           "requestId" => "req-1",
           "status" => "pendingApproval",
           "amount" => 100_000.0,
           "numberOfApproversRequired" => 1
         }
       }}
    end)

    %{conn: conn}
  end

  test "queues an approval request from the checking account to the saved recipient with the write token", %{conn: conn} do
    assert {:ok, result} = execute_tool(FinanceRequestMercuryPayment, conn, @args)
    assert result.request_id == "req-1"
    assert result.status == "pendingApproval"
    assert result.account == "Checking"
    assert result.recipient == "Tuist GmbH"
    assert result.message =~ "other than the person who created"

    assert_received {:mercury, :post, "/api/v1/account/acc-checking/request-send-money", {:bearer, "write-token"}, body}

    assert Map.delete(body, "idempotencyKey") == %{
             "recipientId" => "rec-gmbh",
             "amount" => 100_000.0,
             "paymentMethod" => "ach",
             "externalMemo" => "Zahlung freie Kapitalrücklage 2026 / 3"
           }

    assert Repo.get_by!(Activity, action: "finance_mercury_payment.requested", target_id: "req-1")

    # A retry reuses the idempotency key, so Mercury returns the same request;
    # a different amount is a different payment.
    assert {:ok, _result} = execute_tool(FinanceRequestMercuryPayment, conn, @args)
    assert_received {:mercury, :post, _path, _auth, retry}
    assert retry["idempotencyKey"] == body["idempotencyKey"]

    assert {:ok, _result} =
             execute_tool(FinanceRequestMercuryPayment, conn, %{@args | "amount" => "100000.01"})

    assert_received {:mercury, :post, _path, _auth, other}
    refute other["idempotencyKey"] == body["idempotencyKey"]
  end

  test "sends a wire's purpose and requires one", %{conn: conn} do
    args = Map.merge(@args, %{"payment_method" => "internationalWire", "recipient" => "rec-gmbh"})

    assert {:error, message} = execute_tool(FinanceRequestMercuryPayment, conn, args)
    assert message =~ "purpose is required"
    refute_received {:mercury, _method, _path, _auth, _body}

    args = Map.merge(args, %{"purpose" => "subsidiary", "purpose_details" => "Tuist GmbH"})
    assert {:ok, _result} = execute_tool(FinanceRequestMercuryPayment, conn, args)
    assert_received {:mercury, :post, _path, _auth, body}
    assert body["paymentMethod"] == "internationalWire"
    assert body["purpose"] == %{"simple" => %{"category" => "subsidiary", "additionalInfo" => "Tuist GmbH"}}
  end

  test "refuses recipients that are not saved in Mercury or match several", %{conn: conn} do
    assert {:error, message} =
             execute_tool(FinanceRequestMercuryPayment, conn, %{@args | "recipient" => "Tuist"})

    assert message =~ "No saved Mercury recipient is named 'Tuist'"
    assert message =~ "rec-gmbh"
    refute message =~ "rec-old"

    stub(Req, :get, fn %Req.Request{} = request ->
      case request.url.path do
        "/api/v1/accounts" ->
          {:ok, %Req.Response{status: 200, body: %{"accounts" => @accounts}}}

        "/api/v1/recipients" ->
          recipients = [%{"id" => "rec-a", "name" => "Acme Inc.", "status" => "active"} | @recipients]
          {:ok, %Req.Response{status: 200, body: %{"recipients" => recipients}}}
      end
    end)

    assert {:error, message} =
             execute_tool(FinanceRequestMercuryPayment, conn, %{@args | "recipient" => "ACME INC."})

    assert message =~ "Several Mercury recipients match"
    refute_received {:mercury, _method, _path, _auth, _body}
  end

  test "explains a missing write token and rejects malformed amounts", %{conn: conn} do
    stub(Config, :fetch_source, fn "mercury" -> {:ok, Map.delete(@source, :write_api_token)} end)

    assert {:error, message} = execute_tool(FinanceRequestMercuryPayment, conn, @args)
    assert message =~ "MERCURY_WRITE_API_TOKEN"

    for amount <- ["100,000", "1.001", "0"] do
      assert {:error, message} =
               execute_tool(FinanceRequestMercuryPayment, conn, %{@args | "amount" => amount})

      assert message =~ "amount must be"
    end

    refute_received {:mercury, _method, _path, _auth, _body}
  end

  test "refuses executives who are not payment initiators and the Slack agent", %{conn: conn} do
    assert {:error, message} = execute_tool(FinanceRequestMercuryPayment, executive_mcp_conn(), @args)
    assert message =~ "can only be used by someone-else@tuist.dev and"

    slack_conn = put_in(conn.assigns[:audit_interface], "slack")
    assert {:error, _message} = execute_tool(FinanceRequestMercuryPayment, slack_conn, @args)

    refute_received {:mercury, _method, _path, _auth, _body}
  end
end
