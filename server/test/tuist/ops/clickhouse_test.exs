defmodule Tuist.Ops.ClickHouseTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Tuist.Ops.ClickHouse
  alias Tuist.OpsClickHouseRepo

  setup :set_mimic_from_context

  test "runs parameterized queries with read and resource limits" do
    expect(OpsClickHouseRepo, :query, fn statement, params, options ->
      assert statement =~ "SELECT *"
      assert statement =~ "FROM ("
      assert statement =~ "project_id IN {project_ids:Array(Int64)}"
      assert statement =~ "LIMIT 3"
      assert params == %{"project_ids" => [10, 20]}

      assert options[:decode] == false
      assert options[:format] == "JSONCompact"
      assert options[:timeout] == 15_000

      settings = options[:settings]
      refute Keyword.has_key?(settings, :readonly)
      assert settings[:max_execution_time] == 10
      assert settings[:max_threads] == 2
      assert settings[:max_result_rows] == 3
      assert settings[:max_result_bytes] == 5 * 1024 * 1024
      assert settings[:max_block_size] == 3
      assert settings[:result_overflow_mode] == "throw"

      {:ok,
       json_result(
         ["project_id", "runs"],
         [
           [10, 12],
           [20, 8],
           [30, 4]
         ]
       )}
    end)

    assert {:ok,
            %{
              columns: ["project_id", "runs"],
              rows: [
                %{"project_id" => 10, "runs" => 12},
                %{"project_id" => 20, "runs" => 8}
              ],
              num_rows: 2,
              truncated?: true
            }} =
             ClickHouse.execute(
               "SELECT project_id, count() AS runs FROM command_events WHERE project_id IN {project_ids:Array(Int64)} GROUP BY project_id",
               params: %{"project_ids" => [10, 20]},
               limit: 2
             )
  end

  test "rejects metadata statements" do
    assert {:error, "Only SELECT and WITH statements are allowed"} =
             ClickHouse.execute("SHOW TABLES")
  end

  test "rejects statements that can write before reaching ClickHouse" do
    assert {:error, error} = ClickHouse.execute("ALTER TABLE command_events DELETE WHERE 1")
    assert error =~ "Only SELECT"
  end

  test "rejects external and cluster table functions" do
    for statement <- [
          "SELECT * FROM url('http://169.254.169.254', 'CSV', 'value String')",
          "SELECT * FROM `s3`('https://bucket.example/file.csv')",
          "SELECT * FROM remote/**/('10.0.0.5', system, tables)",
          "SELECT * FROM executable('cat', 'TabSeparated', 'value String')",
          "SELECT '-- not a comment', s3('https://bucket.example/file.csv')"
        ] do
      assert {:error, "External and cluster table functions are not allowed"} =
               ClickHouse.execute(statement)
    end
  end

  test "ignores blocked tokens inside string literals" do
    statements = [
      "SELECT 'system.tables' AS value",
      "SELECT 's3(' AS value",
      "SELECT 'INTO OUTFILE result' AS value",
      "SELECT '-- not a comment' AS value, 'url(' AS function_name"
    ]

    expect(OpsClickHouseRepo, :query, length(statements), fn _statement, %{}, _options ->
      {:ok, json_result(["value"], [["allowed"]])}
    end)

    for statement <- statements do
      assert {:ok, %{rows: [%{"value" => "allowed"}]}} = ClickHouse.execute(statement)
    end
  end

  test "rejects blocked tokens that a quote inside a comment, heredoc or identifier would hide" do
    reject(&OpsClickHouseRepo.query/3)

    system_error = "System metadata tables are not available through the query endpoint"

    # Each statement is valid ClickHouse that reads system.tables or calls
    # url() outside any literal or comment.
    for {statement, error} <- [
          {"SELECT 1 AS a /* ' */ UNION ALL SELECT count() FROM system.tables /* ' */", system_error},
          {"SELECT 1 -- '\nUNION ALL SELECT count() FROM system.tables -- '", system_error},
          {"SELECT 1 ----'\n UNION ALL SELECT count() FROM system.tables --'", system_error},
          {"SELECT 1 # '\nUNION ALL SELECT count() FROM system.tables # '", system_error},
          {"SELECT 1 // '\nUNION ALL SELECT count() FROM system.tables // '", system_error},
          {"SELECT 1 /* /* */ ' */ UNION ALL SELECT count() FROM system.tables /* ' */", system_error},
          {"SELECT $$'$$ UNION ALL SELECT count() FROM system.tables /* ' */", system_error},
          {"SELECT $t$'$t$ AS a UNION ALL SELECT count() FROM system.tables -- '", system_error},
          {"SELECT 1 AS `a'` UNION ALL SELECT count() FROM system.tables -- '", system_error},
          {"SELECT 1 AS \"a'\" UNION ALL SELECT count() FROM system.tables -- '", system_error},
          {"SELECT ‘'’ UNION ALL SELECT count() FROM “system”.tables -- '", system_error},
          {"SELECT 1 /* ' */ UNION ALL SELECT * FROM url('http://192.0.2.1', 'CSV', 'v String') /* ' */",
           "External and cluster table functions are not allowed"},
          {"SELECT 1 /* ' */ FORMAT JSON /* ' */", "FORMAT and INTO OUTFILE clauses are not supported"}
        ] do
      assert {:error, ^error} = ClickHouse.execute(statement), "allowed: #{statement}"
    end
  end

  test "rejects ways to reach system tables or SQL that no token check can see" do
    reject(&OpsClickHouseRepo.query/3)

    assert {:error, "Identifier parameters and filter settings are not supported"} =
             ClickHouse.execute("SELECT name FROM {db:Identifier}.tables", params: %{"db" => "system"})

    assert {:error, "Identifier parameters and filter settings are not supported"} =
             ClickHouse.execute(
               "SELECT count() FROM bundles SETTINGS additional_table_filters={'bundles':'(SELECT count() FROM system.tables) > 1'}"
             )

    for statement <- [
          "SELECT * FROM loop(system, tables)",
          "SELECT * FROM mergeTreeIndex(system, query_log)",
          "SELECT * FROM icebergS3('https://bucket.example/t')"
        ] do
      assert {:error, "External and cluster table functions are not allowed"} = ClickHouse.execute(statement),
             "allowed: #{statement}"
    end

    assert {:error, "Query is longer than 256 KiB"} =
             ClickHouse.execute("SELECT '" <> String.duplicate("a", 256 * 1024) <> "'")
  end

  test "rejects statements it cannot tokenize, as ClickHouse would" do
    reject(&OpsClickHouseRepo.query/3)

    for statement <- [
          "SELECT 'unterminated",
          "SELECT 1 /* unterminated",
          "SELECT 1 /* nested /* */",
          # ClickHouse decodes `\x73` in quoted identifiers, so this names system.
          "SELECT * FROM `sy\\x73tem`.tables",
          "SELECT `u\\x72l`('http://192.0.2.1', 'CSV', 'v String')",
          "SELECT 1 #comment",
          # Valid ClickHouse, refused because telling Unicode whitespace from
          # other bytes would need ClickHouse's UTF-8 tables.
          "SELECT 1 \u00A0 FROM t"
        ] do
      assert {:error, "Unterminated literal or comment, or syntax the query endpoint does not support"} =
               ClickHouse.execute(statement),
             "allowed: #{statement}"
    end
  end

  test "allows comments, heredocs and quoted names around ordinary queries" do
    statements = [
      "SELECT 1 AS value -- don't touch system.tables\n",
      "SELECT /* it's url('x') */ 1 AS value",
      "SELECT 1 AS value # it's fine",
      "SELECT $$it's system.tables$$ AS value",
      "SELECT 'it''s' AS value, 'a\\'b' AS other",
      "SELECT `it's` AS value FROM `command_events`",
      "SELECT 1e-5 AS value, 0x1F, 1_000, t.1 FROM t",
      "WITH 'system.tables' AS value SELECT value"
    ]

    expect(OpsClickHouseRepo, :query, length(statements), fn _statement, %{}, _options ->
      {:ok, json_result(["value"], [["allowed"]])}
    end)

    for statement <- statements do
      assert {:ok, %{rows: [%{"value" => "allowed"}]}} = ClickHouse.execute(statement), "rejected: #{statement}"
    end
  end

  test "rejects direct system table access" do
    assert {:error, "System metadata tables are not available through the query endpoint"} =
             ClickHouse.execute("SELECT * FROM `system`.`query_log`")

    assert {:error, "System metadata tables are not available through the query endpoint"} =
             ClickHouse.execute("SELECT * FROM information_schema.tables")
  end

  test "allows internal table discovery queries" do
    expect(OpsClickHouseRepo, :query, fn statement, %{}, _options ->
      assert statement =~ "FROM system.tables"
      {:ok, json_result(["database", "name"], [["tuist", "command_events"]])}
    end)

    assert {:ok, [%{"database" => "tuist", "name" => "command_events"}]} =
             ClickHouse.list_table_overviews()
  end

  test "rejects output clauses that cannot be wrapped" do
    assert {:error, "FORMAT and INTO OUTFILE clauses are not supported"} =
             ClickHouse.execute("SELECT 1 FORMAT JSON")

    assert {:error, "FORMAT and INTO OUTFILE clauses are not supported"} =
             ClickHouse.execute("SELECT 1 INTO OUTFILE '/tmp/result'")
  end

  test "rejects non-object query parameters" do
    assert {:error, "Query parameters must be an object"} =
             ClickHouse.execute("SELECT 1", params: [project_id: 1])
  end

  test "reports unavailable connections without exposing transport details" do
    expect(OpsClickHouseRepo, :query, fn _statement, _params, _options ->
      raise DBConnection.ConnectionError, message: "connection unavailable"
    end)

    assert {:error, :unavailable} = ClickHouse.execute("SELECT 1")
  end

  test "does not expose ClickHouse query errors" do
    expect(OpsClickHouseRepo, :query, fn _statement, _params, _options ->
      {:error, RuntimeError.exception("secret query details")}
    end)

    assert {:error, :query_failed} = ClickHouse.execute("SELECT 1")
  end

  test "rejects oversized responses before decoding" do
    expect(OpsClickHouseRepo, :query, fn _statement, _params, _options ->
      {:ok, %{data: :binary.copy("a", 5 * 1024 * 1024 + 1)}}
    end)

    assert {:error, :result_too_large} = ClickHouse.execute("SELECT 1")
  end

  defp json_result(columns, rows) do
    metadata = Enum.map(columns, &%{"name" => &1, "type" => "String"})

    %{
      data:
        JSON.encode!(%{
          "meta" => metadata,
          "data" => rows,
          "rows" => length(rows)
        })
    }
  end
end
