defmodule Atlas.MCP.Tools.FinanceUpdateMercuryTransactionTest do
  use Atlas.MCP.ToolCase
  use Mimic

  alias Atlas.Audit.Activity
  alias Atlas.Finance.Config
  alias Atlas.MCP.Tools.FinanceUpdateMercuryTransaction

  @source %{
    key: "mercury",
    provider: :mercury,
    name: "Mercury",
    api_token: "read-token",
    write_api_token: "write-token"
  }

  @categories [
    %{"id" => "cat-revenue", "name" => "Revenue"},
    %{"id" => "cat-safe", "name" => "SAFE investment"}
  ]

  setup do
    stub(Config, :fetch_source, fn
      "mercury" -> {:ok, @source}
      _other -> {:error, :source_not_configured}
    end)

    stub(Config, :configured_sources, fn -> [@source] end)

    stub(Req, :get, fn %Req.Request{url: %URI{path: "/api/v1/categories"}} ->
      {:ok, %Req.Response{status: 200, body: %{"categories" => @categories, "page" => %{}}}}
    end)

    test_pid = self()

    stub(Req, :request, fn %Req.Request{} = request ->
      body = request.options[:json]
      send(test_pid, {:mercury, request.method, request.url.path, request.options[:auth], body})
      category = Enum.find(@categories, &(&1["id"] == body["categoryId"]))

      {:ok,
       %Req.Response{
         status: 200,
         body: %{"id" => "txn-1", "note" => body["note"], "categoryData" => category, "counterpartyName" => "Investor"}
       }}
    end)

    :ok
  end

  test "sets the note and the category named case-insensitively" do
    args = %{
      "source_key" => "mercury",
      "transaction_external_id" => "txn-1",
      "note" => "SAFE from Investor, see resolution",
      "category" => "safe INVESTMENT"
    }

    assert {:ok, result} = execute_tool(FinanceUpdateMercuryTransaction, executive_mcp_conn(), args)
    assert result.category == "SAFE investment"
    assert result.note == "SAFE from Investor, see resolution"

    assert_received {:mercury, :patch, "/api/v1/transaction/txn-1", {:bearer, "write-token"}, body}
    assert body == %{"note" => "SAFE from Investor, see resolution", "categoryId" => "cat-safe"}
    assert Repo.get_by!(Activity, action: "finance_mercury_transaction.updated", target_id: "txn-1")
  end

  test "clears only the fields it is given" do
    args = %{"source_key" => "mercury", "transaction_external_id" => "txn-1", "category" => ""}

    assert {:ok, _result} = execute_tool(FinanceUpdateMercuryTransaction, executive_mcp_conn(), args)
    assert_received {:mercury, :patch, _path, _auth, body}
    assert body == %{"categoryId" => nil}
  end

  test "lists the categories for an unknown name and requires a change" do
    args = %{"source_key" => "mercury", "transaction_external_id" => "txn-1", "category" => "Equity"}

    assert {:error, message} = execute_tool(FinanceUpdateMercuryTransaction, executive_mcp_conn(), args)
    assert message =~ "Its categories: Revenue, SAFE investment."

    assert {:error, message} =
             execute_tool(FinanceUpdateMercuryTransaction, executive_mcp_conn(), Map.delete(args, "category"))

    assert message =~ "Pass note, category, or both."
    refute_received {:mercury, _method, _path, _auth, _body}
  end
end
