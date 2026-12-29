defmodule Atlas.MCP.Tools.FinanceCreateWiseTransferTest do
  use Atlas.MCP.ToolCase
  use Mimic

  import Atlas.FinanceFixtures

  alias Atlas.Audit.Activity
  alias Atlas.Finance.Config
  alias Atlas.MCP.Tools.FinanceCreateWiseTransfer

  @source %{key: "wise", provider: :wise, name: "Wise", api_token: "token", profile_id: "777"}
  @qonto_iban "DE89370400440532013000"

  @args %{
    "source_key" => "wise",
    "currency" => "usd",
    "amount" => "1234.56",
    "iban" => "DE89 3704 0044 0532 0130 00",
    "reference" => "INV-0042 Acme PO 77"
  }

  setup do
    conn = executive_mcp_conn()
    stub(Config, :payment_initiator_emails, fn -> ["someone-else@tuist.dev", conn.assigns.current_user.email] end)

    stub(Config, :fetch_source, fn
      "wise" -> {:ok, @source}
      _other -> {:error, :source_not_configured}
    end)

    stub(Config, :configured_sources, fn -> [@source] end)

    test_pid = self()

    stub(Req, :get, fn %Req.Request{} = request ->
      send(test_pid, {:wise, :get, request.url.path, request.options[:params]})
      assert request.options.auth == {:bearer, "token"}

      recipients =
        if request.options.params[:currency] == "EUR" do
          [
            %{"id" => 1, "details" => %{"iban" => "FR7617789000011055062300111"}},
            %{"id" => 2, "details" => %{"iban" => @qonto_iban}, "commonFieldMap" => %{"accountNumberField" => "iban"}}
          ]
        else
          []
        end

      {:ok, %Req.Response{status: 200, body: %{"content" => recipients}}}
    end)

    stub(Req, :post, fn %Req.Request{} = request, [json: body] ->
      send(test_pid, {:wise, :post, request.url.path, body})

      case request.url.path do
        "/v3/profiles/777/quotes" ->
          {:ok, %Req.Response{status: 200, body: %{"id" => "quote-1"}}}

        "/v1/transfers" ->
          {:ok,
           %Req.Response{
             status: 200,
             body: %{
               "id" => 1_000_002,
               "status" => "incoming_payment_waiting",
               "sourceValue" => 1234.56,
               "sourceCurrency" => "USD",
               "targetValue" => 1150.0,
               "targetCurrency" => "EUR",
               "rate" => 0.9315
             }
           }}
      end
    end)

    source = insert_finance_source!(%{provider: "qonto", config_key: "qonto"})
    insert_finance_account!(source, %{iban: "DE89 3704 0044 0532 0130 00", currency: "EUR"})
    %{conn: conn}
  end

  test "drafts a Wise transfer to the matching saved Qonto recipient", %{conn: conn} do
    assert {:ok, result} = execute_tool(FinanceCreateWiseTransfer, conn, @args)
    assert result.id == "1000002"
    assert result.status == "incoming_payment_waiting"
    assert result.target_amount == 1150.0
    assert result.message =~ "pay it from the USD balance"

    assert_received {:wise, :get, "/v2/accounts", params}
    assert params[:profileId] == "777"

    assert_received {:wise, :post, "/v3/profiles/777/quotes", quote}

    assert quote == %{
             "sourceCurrency" => "USD",
             "targetCurrency" => "EUR",
             "sourceAmount" => 1234.56,
             "targetAccount" => 2,
             "payIn" => "BALANCE"
           }

    assert_received {:wise, :post, "/v1/transfers", transfer}
    assert transfer["targetAccount"] == 2
    assert transfer["quoteUuid"] == "quote-1"
    assert transfer["details"] == %{"reference" => "INV-0042 Acme PO 77"}

    assert transfer["customerTransactionId"] =~
             ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/

    assert Repo.get_by!(Activity, action: "finance_wise_transfer.created", target_id: "1000002")

    # A retry reuses the customer transaction ID, so Wise returns the same
    # transfer; a different amount is a different transfer.
    assert {:ok, _result} = execute_tool(FinanceCreateWiseTransfer, conn, @args)
    assert_received {:wise, :post, "/v1/transfers", retry}
    assert retry["customerTransactionId"] == transfer["customerTransactionId"]

    assert {:ok, _result} =
             execute_tool(FinanceCreateWiseTransfer, conn, %{@args | "amount" => "5000"})

    assert_received {:wise, :post, "/v1/transfers", other}
    refute other["customerTransactionId"] == transfer["customerTransactionId"]
  end

  test "refuses an IBAN that is not one of Tuist's Qonto accounts before calling Wise", %{conn: conn} do
    # Money we received from an account does not make it ours.
    source = insert_finance_source!(%{provider: "mercury", config_key: "mercury"})
    insert_finance_account!(source, %{iban: "LT121000011101001000"})

    args = %{@args | "iban" => "LT12 1000 0111 0100 1000"}

    assert {:error, message} = execute_tool(FinanceCreateWiseTransfer, conn, args)
    assert message =~ "not one of Tuist's synced Qonto accounts"
    refute_received {:wise, _method, _path, _body}
  end

  test "asks for the recipient to be added in Wise when it is not saved there", %{conn: conn} do
    args = %{@args | "currency" => "USD"}
    stub(Req, :get, fn _request -> {:ok, %Req.Response{status: 200, body: %{"content" => []}}} end)

    assert {:error, message} = execute_tool(FinanceCreateWiseTransfer, conn, args)
    assert message =~ "is not a saved EUR recipient in Wise"
    refute_received {:wise, :post, _path, _body}
  end

  test "rejects malformed amounts and unknown sources", %{conn: conn} do
    for amount <- ["1,234.56", "1234.561", "0"] do
      assert {:error, message} =
               execute_tool(FinanceCreateWiseTransfer, conn, %{@args | "amount" => amount})

      assert message =~ "amount must be"
    end

    assert {:error, message} =
             execute_tool(FinanceCreateWiseTransfer, conn, %{@args | "source_key" => "qonto"})

    assert message =~ "Wise source keys: wise"

    assert {:error, message} = execute_tool(FinanceCreateWiseTransfer, executive_mcp_conn(), @args)
    assert message =~ "Wise transfers can only be used by"
    refute_received {:wise, _method, _path, _body}
  end
end
