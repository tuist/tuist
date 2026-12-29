defmodule Atlas.Finance.Providers.WiseTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Atlas.Finance.Account
  alias Atlas.Finance.Providers.Wise

  setup :verify_on_exit!

  @config [api_token: "token", profile_id: "777"]

  test "lists the profile's standard balances as accounts" do
    expect(Req, :get, fn %Req.Request{} = request ->
      assert URI.to_string(request.url) == "https://api.wise.com/v4/profiles/777/balances"
      assert request.options.auth == {:bearer, "token"}
      assert request.options.params[:types] == "STANDARD"

      {:ok,
       %Req.Response{
         status: 200,
         body: [
           %{"id" => 101, "currency" => "USD", "type" => "STANDARD", "amount" => %{"value" => 1234.56}},
           %{"id" => 102, "currency" => "EUR", "type" => "STANDARD", "amount" => %{"value" => 0}, "visible" => false}
         ]
       }}
    end)

    assert {:ok, [usd, eur]} = Wise.list_accounts(@config)
    assert usd.external_id == "101"
    assert usd.name == "Wise USD"
    assert usd.currency == "USD"
    assert Decimal.equal?(usd.balance_value, Decimal.new("1234.56"))
    assert eur.status == "hidden"
  end

  test "books activity legs on the balance whose currency they moved" do
    deposit = %{
      "id" => "act-deposit",
      "type" => "BALANCE_DEPOSIT",
      "resource" => %{"type" => "BALANCE_TRANSACTION", "id" => "1000001"},
      "title" => "<strong>Acme Inc.</strong>",
      "description" => "",
      "primaryAmount" => "<positive>+ 1,234.56 USD</positive>",
      "secondaryAmount" => "",
      "status" => "COMPLETED",
      "createdOn" => "2026-12-18T11:30:00.000Z",
      "updatedOn" => "2026-12-18T11:30:05.000Z"
    }

    # A USD balance paying EUR to Qonto: the primary amount is what Qonto
    # received, the secondary what left the USD balance.
    transfer = %{
      "id" => "act-transfer",
      "type" => "TRANSFER",
      "resource" => %{"type" => "TRANSFER", "id" => "1000002"},
      "title" => "<strong>Tuist GmbH &amp; Co</strong>",
      "description" => "Sent by you",
      "primaryAmount" => "1,150.00 EUR",
      "secondaryAmount" => "1,234.56 USD",
      "status" => "COMPLETED",
      "createdOn" => "2026-12-18T12:37:00.000Z",
      "updatedOn" => "2026-12-18T12:38:00.000Z"
    }

    conversion = %{
      "id" => "act-convert",
      "type" => "INTERBALANCE",
      "title" => "To <strong>EUR</strong>",
      "primaryAmount" => "93.38 EUR",
      "secondaryAmount" => "100 USD",
      "status" => "COMPLETED",
      "createdOn" => "2026-12-17T09:00:00.000Z",
      "updatedOn" => "2026-12-17T09:00:00.000Z"
    }

    pending = %{transfer | "id" => "act-pending", "status" => "REQUIRES_ATTENTION"}

    expect(Req, :get, fn %Req.Request{} = request ->
      assert URI.to_string(request.url) == "https://api.wise.com/v1/profiles/777/activities"
      assert request.options.params[:since] == "2026-11-18T12:00:00Z"
      refute Keyword.has_key?(request.options.params, :nextCursor)
      {:ok, %Req.Response{status: 200, body: %{"cursor" => "page-2", "activities" => [deposit, transfer]}}}
    end)

    expect(Req, :get, fn %Req.Request{} = request ->
      assert request.options.params[:nextCursor] == "page-2"
      {:ok, %Req.Response{status: 200, body: %{"cursor" => nil, "activities" => [conversion, pending]}}}
    end)

    account = %Account{external_id: "101", currency: "USD"}

    assert {:ok, %{transactions: legs}} =
             Wise.list_transactions(@config, account,
               synced_after: ~U[2026-12-18 00:00:00Z],
               now: ~U[2026-12-18 12:00:00Z]
             )

    assert [credit, debit, convert_out, pending_out] = legs

    assert credit.direction == "credit"
    assert Decimal.equal?(credit.amount_value, Decimal.new("1234.56"))
    assert credit.counterparty_name == "Acme Inc."
    assert credit.affects_cash_balance and credit.affects_runway

    assert debit.direction == "debit"
    assert Decimal.equal?(debit.amount_value, Decimal.new("1234.56"))
    assert debit.amount_currency == "USD"
    assert debit.counterparty_name == "Tuist GmbH & Co"
    assert debit.metadata["resource_id"] == "1000002"

    assert convert_out.external_id == "act-convert:debit"
    assert Decimal.equal?(convert_out.amount_value, Decimal.new("100"))
    refute convert_out.affects_runway

    assert pending_out.status == "requires_attention"
    refute pending_out.affects_cash_balance
  end
end
