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
         body: %{
           "id" => "3fa85f64-5717-4562-b3fc-2c963f66afa6",
           "note" => body["note"],
           "categoryData" => category,
           "counterpartyName" => "Investor"
         }
       }}
    end)

    :ok
  end

  test "sets the note and the category named case-insensitively" do
    args = %{
      "source_key" => "mercury",
      "transaction_external_id" => "3fa85f64-5717-4562-b3fc-2c963f66afa6",
      "note" => "SAFE from Investor, see resolution",
      "category" => "safe INVESTMENT"
    }

    assert {:ok, result} = execute_tool(FinanceUpdateMercuryTransaction, executive_mcp_conn(), args)
    assert result.category == "SAFE investment"
    assert result.note == "SAFE from Investor, see resolution"

    assert_received {:mercury, :patch, "/api/v1/transaction/3fa85f64-5717-4562-b3fc-2c963f66afa6",
                     {:bearer, "write-token"}, body}

    assert body == %{"note" => "SAFE from Investor, see resolution", "categoryId" => "cat-safe"}

    assert Repo.get_by!(Activity,
             action: "finance_mercury_transaction.updated",
             target_id: "3fa85f64-5717-4562-b3fc-2c963f66afa6"
           )
  end

  # The ID becomes part of the path of a request signed with the write token.
  # "../../recipients" is 16 bytes, which Ecto.UUID.cast/1 takes for a raw UUID.
  test "refuses an ID that is not a UUID, such as one naming another endpoint" do
    for id <- [
          "../recipient/%s?x=1",
          "../../recipients",
          "%s/attachments",
          "%s?x=1",
          "%s\n",
          ""
        ] do
      id = String.replace(id, "%s", "3fa85f64-5717-4562-b3fc-2c963f66afa6")
      args = %{"source_key" => "mercury", "transaction_external_id" => id, "note" => "n"}

      assert {:error, message} = execute_tool(FinanceUpdateMercuryTransaction, executive_mcp_conn(), args)
      assert message =~ "transaction_external_id must be a Mercury transaction ID"
    end

    refute_received {:mercury, _method, _path, _auth, _body}
  end

  test "clears only the fields it is given" do
    args = %{
      "source_key" => "mercury",
      "transaction_external_id" => "3fa85f64-5717-4562-b3fc-2c963f66afa6",
      "category" => ""
    }

    assert {:ok, _result} = execute_tool(FinanceUpdateMercuryTransaction, executive_mcp_conn(), args)
    assert_received {:mercury, :patch, _path, _auth, body}
    assert body == %{"categoryId" => nil}
  end

  test "lists the categories for an unknown name and requires a change" do
    args = %{
      "source_key" => "mercury",
      "transaction_external_id" => "3fa85f64-5717-4562-b3fc-2c963f66afa6",
      "category" => "Equity"
    }

    assert {:error, message} = execute_tool(FinanceUpdateMercuryTransaction, executive_mcp_conn(), args)
    assert message =~ "Its categories: Revenue, SAFE investment."

    assert {:error, message} =
             execute_tool(FinanceUpdateMercuryTransaction, executive_mcp_conn(), Map.delete(args, "category"))

    assert message =~ "Pass note, category, or both."
    refute_received {:mercury, _method, _path, _auth, _body}
  end
end
