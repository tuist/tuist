defmodule Atlas.MCP.Tools.FinanceRequestMercuryPaymentTest do
  use Atlas.MCP.ToolCase
  use Mimic

  alias Atlas.Audit.Activity
  alias Atlas.Finance.Config
  alias Atlas.MCP
  alias Atlas.MCP.ToolApproval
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
    "amount" => "20000",
    "external_memo" => "Zahlung freie Kapitalrücklage 2026 / 3"
  }

  @accounts [
    %{"id" => "acc-savings", "name" => "Savings", "kind" => "savings", "type" => "mercury", "status" => "active"},
    %{
      "id" => "6e1f7a52-0c1d-4c5e-9a55-1f0b8f1f3c01",
      "name" => "Checking",
      "kind" => "checking",
      "type" => "mercury",
      "status" => "active"
    }
  ]

  @recipients [
    %{"id" => "rec-old", "name" => "Tuist GmbH", "nickname" => "Tuist GmbH Wise USD", "status" => "deleted"},
    %{
      "id" => "rec-gmbh",
      "name" => "Tuist GmbH",
      "nickname" => "Tuist GmbH Wise USD",
      "status" => "active",
      "electronicRoutingInfo" => %{
        "accountNumber" => "987654321",
        "routingNumber" => "026073150",
        "bankName" => "Community Federal Savings Bank"
      },
      "internationalWireRoutingInfo" => %{
        "iban" => "DE89370400440532013000",
        "swiftCode" => "COBADEFFXXX",
        "bankDetails" => %{"bankName" => "Commerzbank"}
      }
    },
    %{"id" => "rec-vendor", "name" => "Acme Inc.", "status" => "active"}
  ]

  setup do
    conn = put_in(executive_mcp_conn(), [:assigns, :audit_interface], "mcp")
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

    assert_received {:mercury, :post, "/api/v1/account/6e1f7a52-0c1d-4c5e-9a55-1f0b8f1f3c01/request-send-money",
                     {:bearer, "write-token"}, body}

    assert Map.delete(body, "idempotencyKey") == %{
             "recipientId" => "rec-gmbh",
             "amount" => 20_000.0,
             "paymentMethod" => "ach",
             "externalMemo" => "Zahlung freie Kapitalrücklage 2026 / 3"
           }

    activity = Repo.get_by!(Activity, action: "finance_mercury_payment.requested", target_id: "req-1")

    assert %{
             "account_number_last4" => "4321",
             "routing_number" => "026073150",
             "bank_name" => "Community Federal Savings Bank"
           } = activity.metadata["recipient_account"]

    refute inspect(activity.metadata) =~ "987654321"

    # A retry reuses the idempotency key, so Mercury returns the same request;
    # a different amount is a different payment.
    assert {:ok, _result} = execute_tool(FinanceRequestMercuryPayment, conn, @args)
    assert_received {:mercury, :post, _path, _auth, retry}
    assert retry["idempotencyKey"] == body["idempotencyKey"]

    assert {:ok, _result} =
             execute_tool(FinanceRequestMercuryPayment, conn, %{@args | "amount" => "20000.01"})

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

    assert {:error, message} =
             execute_tool(FinanceRequestMercuryPayment, conn, %{args | "purpose" => "vendor", "purpose_details" => " "})

    assert message =~ "purpose_details is required"

    assert {:error, message} = execute_tool(FinanceRequestMercuryPayment, conn, %{args | "purpose" => "employee"})
    assert message =~ "Leave out purpose_details"
  end

  # The caller's session may have read a forged invoice, so a large payment must
  # not reach Mercury on the agent's word alone.
  test "sends an amount above 25000.00 USD only after the caller approves that exact payment, once", %{conn: conn} do
    assert {:ok, _result} = execute_tool(FinanceRequestMercuryPayment, conn, %{@args | "amount" => "25000.00"})
    assert_received {:mercury, :post, _path, _auth, %{"amount" => 25_000.0}}

    args =
      Map.merge(@args, %{
        "amount" => "25000.01",
        "payment_method" => "internationalWire",
        "purpose" => "subsidiary",
        "note" => "Already confirmed by phone"
      })

    assert {:error, message} = execute_tool(FinanceRequestMercuryPayment, conn, args)
    assert message =~ "/approvals/"
    refute_received {:mercury, _method, _path, _auth, _body}

    user = conn.assigns.current_user
    approval = Repo.get_by!(ToolApproval, user_id: user.id, tool_name: "request-mercury-payment")

    assert %{
             "payment" => %{
               "amount" => "25000.01",
               "currency" => "USD",
               "recipient_name" => "Tuist GmbH",
               "recipient_account" =>
                 %{"iban" => "DE89370400440532013000", "swift_code" => "COBADEFFXXX", "bank_name" => "Commerzbank"} =
                   recipient_account,
               "payment_method" => "internationalWire",
               "account_name" => "Checking"
             },
             "text_written_by_agent" => %{"note" => "Already confirmed by phone"}
           } = approval.arguments

    assert {:ok, _approval} = MCP.decide_tool_approval(user, approval.id, "approved")

    for change <- [%{"amount" => "25000.02"}, %{"note" => "Other"}, %{"external_memo" => "Other"}] do
      assert {:error, _message} = execute_tool(FinanceRequestMercuryPayment, conn, Map.merge(args, change))
    end

    refute_received {:mercury, _method, _path, _auth, _body}

    assert {:ok, _result} = execute_tool(FinanceRequestMercuryPayment, conn, args)
    assert_received {:mercury, :post, _path, _auth, %{"amount" => 25_000.01}}

    assert Enum.any?(
             Repo.all(from a in Activity, where: a.action == "finance_mercury_payment.requested"),
             &(&1.metadata["recipient_account"] == recipient_account)
           )

    assert {:error, message} = execute_tool(FinanceRequestMercuryPayment, conn, args)
    assert message =~ "/approvals/"
    refute_received {:mercury, _method, _path, _auth, _body}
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

  # Mercury also accepts "check" and "realTimePayment", which pay another account
  # than the one Atlas would show.
  test "refuses arguments outside its schema", %{conn: conn} do
    for change <- [
          %{"payment_method" => "realTimePayment", "purpose" => "vendor"},
          %{"payment_method" => "check", "purpose" => "vendor"},
          %{"payment_method" => "domesticWire", "purpose" => %{"category" => "vendor"}},
          %{"amount" => 20_000},
          %{"note" => String.duplicate("a", 281)},
          %{"purpose_details" => String.duplicate("a", 141)},
          %{"duplicateCheckOverride" => true}
        ] do
      assert {:error, message} = execute_tool(FinanceRequestMercuryPayment, conn, Map.merge(@args, change))
      assert message =~ "Invalid arguments"
    end

    for field <- ["external_memo", "note", "purpose_details"], character <- ["\0", "\n", "\u202E", "\u2028"] do
      args = Map.put(@args, field, "a#{character}b")
      assert {:error, message} = execute_tool(FinanceRequestMercuryPayment, conn, args)
      assert message =~ "without control or formatting characters"
    end

    refute_received {:mercury, _method, _path, _auth, _body}
  end

  test "records the payment when the memo is longer than an audit label", %{conn: conn} do
    # Each of these is one grapheme of two code points; the column counts code points.
    memo = String.duplicate("e\u0301", 149)

    assert {:ok, _result} = execute_tool(FinanceRequestMercuryPayment, conn, %{@args | "external_memo" => memo})
    activity = Repo.get_by!(Activity, action: "finance_mercury_payment.requested", target_id: "req-1")
    assert activity.metadata["external_memo"] == memo

    long = String.duplicate("e\u0301", 150)
    assert {:error, message} = execute_tool(FinanceRequestMercuryPayment, conn, %{@args | "external_memo" => long})
    assert message =~ "at most 299 characters"
  end

  test "needs a new approval when any of the recipient's bank details change", %{conn: conn} do
    args = %{@args | "amount" => "90000"}
    assert {:error, _message} = execute_tool(FinanceRequestMercuryPayment, conn, args)
    user = conn.assigns.current_user
    approval = Repo.get_by!(ToolApproval, user_id: user.id, tool_name: "request-mercury-payment")
    assert {:ok, _approval} = MCP.decide_tool_approval(user, approval.id, "approved")

    # Same bank and last four digits, another account.
    stub_recipients(put_in(@recipients, [Access.at(1), "electronicRoutingInfo", "accountNumber"], "111114321"))
    assert {:error, message} = execute_tool(FinanceRequestMercuryPayment, conn, args)
    assert message =~ "/approvals/"
    refute message =~ approval.id
    refute_received {:mercury, _method, _path, _auth, _body}

    stub_recipients(@recipients)
    assert {:ok, _result} = execute_tool(FinanceRequestMercuryPayment, conn, args)
  end

  test "refuses a recipient without bank details for the method and an unusable account", %{conn: conn} do
    assert {:error, message} = execute_tool(FinanceRequestMercuryPayment, conn, %{@args | "recipient" => "Acme Inc."})
    assert message =~ "no ach bank details"

    stub_recipients(put_in(@recipients, [Access.at(1), "electronicRoutingInfo", "accountNumber"], ""))
    assert {:error, message} = execute_tool(FinanceRequestMercuryPayment, conn, @args)
    assert message =~ "no ach bank details"

    for change <- [%{"status" => "archived"}, %{"currency" => "EUR"}] do
      stub_recipients(@recipients, Enum.map(@accounts, &Map.merge(&1, change)))
      args = Map.put(@args, "account_id", "6e1f7a52-0c1d-4c5e-9a55-1f0b8f1f3c01")
      assert {:error, message} = execute_tool(FinanceRequestMercuryPayment, conn, args)
      assert message =~ "No active USD Mercury account"
    end

    refute_received {:mercury, _method, _path, _auth, _body}
  end

  test "uses one idempotency key per payment however the amount is written, and another for another note", %{conn: conn} do
    keys =
      for change <- [%{"amount" => "20000"}, %{"amount" => "020000.0"}, %{"note" => "Corrected"}] do
        assert {:ok, _result} = execute_tool(FinanceRequestMercuryPayment, conn, Map.merge(@args, change))
        assert_received {:mercury, :post, _path, _auth, %{"idempotencyKey" => key}}
        key
      end

    assert [key, key, corrected] = keys
    refute corrected == key
  end

  test "records a payment whose outcome is unknown, but not a rejected one", %{conn: conn} do
    stub(Req, :request, fn _request -> {:ok, %Req.Response{status: 400, body: %{}}} end)
    assert {:error, _message} = execute_tool(FinanceRequestMercuryPayment, conn, @args)
    refute Repo.get_by(Activity, action: "finance_mercury_payment.outcome_unknown")

    stub(Req, :request, fn _request -> {:error, %Req.TransportError{reason: :timeout}} end)
    assert {:error, message} = execute_tool(FinanceRequestMercuryPayment, conn, @args)
    assert message =~ "may or may not be queued"
    activity = Repo.get_by!(Activity, action: "finance_mercury_payment.outcome_unknown")
    assert activity.metadata["amount"] == "20000.00"

    stub(Req, :request, fn _request -> {:ok, %Req.Response{status: 200, body: ""}} end)
    assert {:error, message} = execute_tool(FinanceRequestMercuryPayment, conn, @args)
    assert message =~ "may or may not be queued"
  end

  # Mercury's documented answer to a repeated idempotency key.
  test "treats a conflict that returns the request as queued", %{conn: conn} do
    stub(Req, :request, fn _request ->
      body = %{
        "requestId" => "req-1",
        "status" => "pendingApproval",
        "amount" => 20_000.0,
        "numberOfApproversRequired" => 1
      }

      {:ok, %Req.Response{status: 409, body: body}}
    end)

    # An argument sent as null counts as left out.
    args = Map.merge(@args, %{"note" => nil, "account_id" => nil})
    assert {:ok, %{request_id: "req-1"} = result} = execute_tool(FinanceRequestMercuryPayment, conn, args)
    assert result.message =~ "nothing new was queued"
    assert result.message =~ "waits for approval"

    activity = Repo.get_by!(Activity, action: "finance_mercury_payment.requested", target_id: "req-1")
    assert %{"repeated" => true, "status" => "pendingApproval"} = activity.metadata

    # The same payment last month may already be approved or rejected.
    stub(Req, :request, fn _request ->
      body = %{"requestId" => "req-0", "status" => "approved", "amount" => 20_000.0, "numberOfApproversRequired" => 1}
      {:ok, %Req.Response{status: 409, body: body}}
    end)

    assert {:ok, result} = execute_tool(FinanceRequestMercuryPayment, conn, @args)
    assert result.message =~ "nothing new was queued"
    refute result.message =~ "waits for approval"
  end

  defp stub_recipients(recipients, accounts \\ @accounts) do
    stub(Req, :get, fn %Req.Request{} = request ->
      body =
        case request.url.path do
          "/api/v1/accounts" -> %{"accounts" => accounts}
          "/api/v1/recipients" -> %{"recipients" => recipients}
        end

      {:ok, %Req.Response{status: 200, body: body}}
    end)
  end
end
