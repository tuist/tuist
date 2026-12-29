defmodule Tuist.ReleaseXcresultClickHouseTest do
  # The xcresult processors run on internet-facing Mac minis and parse
  # customer-uploaded bundles. Their ClickHouse identity must be able to ingest
  # a test run and nothing else: no other tables, no DDL or mutations, no user
  # management, no external sources.
  use ExUnit.Case, async: false

  alias Ecto.Adapters.SQL.Sandbox
  alias Tuist.IngestRepo
  alias Tuist.Release

  setup do
    owner = Sandbox.start_owner!(IngestRepo, shared: true, sandbox: false)
    suffix = 8 |> :crypto.strong_rand_bytes() |> Base.encode16(case: :lower)
    username = "tuist_xcresult_test_#{suffix}"
    role = "tuist_xcresult_writer_test_#{suffix}"
    probe = "xcresult_access_probe_#{suffix}"
    database = IngestRepo.config() |> Keyword.fetch!(:database) |> to_string()
    password_hash = :sha256 |> :crypto.hash("test-password") |> Base.encode16(case: :lower)

    database
    |> Release.xcresult_clickhouse_reconciliation_queries(username, role, password_hash)
    |> Enum.each(fn {statement, params} -> IngestRepo.query!(statement, params, log: false) end)

    IngestRepo.query!("CREATE TABLE #{probe} (value UInt8) ENGINE = MergeTree ORDER BY value", [], log: false)

    {:ok, connection} =
      IngestRepo.config()
      |> Keyword.take([:hostname, :port, :scheme, :database, :transport_opts])
      |> Keyword.merge(username: username, password: "test-password")
      |> Ch.start_link()

    on_exit(fn ->
      IngestRepo.query!("DROP TABLE IF EXISTS #{probe}", [], log: false)
      IngestRepo.query!("DROP USER IF EXISTS `#{username}`", [], log: false)
      IngestRepo.query!("DROP ROLE IF EXISTS `#{role}`", [], log: false)
      Sandbox.stop_owner(owner)
    end)

    %{connection: connection, database: database, role: role, username: username, probe: probe}
  end

  test "grants only reads and inserts on test tables that exist", %{database: database, role: role} do
    %{rows: grants} =
      IngestRepo.query!(
        "SELECT access_type, database, table FROM system.grants WHERE role_name = {role:String}",
        %{"role" => role},
        log: false
      )

    assert ["system.clusters"] ==
             for([_, db, table] <- grants, db != database, uniq: true, do: "#{db}.#{table}")

    assert grants |> Enum.map(&hd/1) |> Enum.uniq() |> Enum.sort() == ["INSERT", "SELECT"]

    %{rows: missing} =
      IngestRepo.query!(
        """
        SELECT DISTINCT table FROM system.grants
        WHERE role_name = {role:String} AND database = {database:String}
          AND table NOT IN (SELECT name FROM system.tables WHERE database = {database:String})
        """,
        %{"role" => role, "database" => database},
        log: false
      )

    assert missing == []
  end

  test "ingests a test run", %{connection: connection, username: username} do
    assert %Ch.Result{rows: [[^username]]} = Ch.query!(connection, "SELECT currentUser()")
    Ch.query!(connection, "INSERT INTO test_runs (id) SELECT generateUUIDv4() WHERE 0")
    Ch.query!(connection, "INSERT INTO coverage_run_files (project_id) SELECT 1 WHERE 0")
    Ch.query!(connection, "SELECT count() FROM test_case_runs WHERE 0")
  end

  test "cannot reach other tables, change schemas or data, or manage access", %{
    connection: connection,
    probe: probe
  } do
    for statement <- [
          "SELECT count() FROM build_runs",
          "SELECT count() FROM #{probe}",
          "INSERT INTO #{probe} SELECT 1 WHERE 0",
          "ALTER TABLE test_runs DELETE WHERE 0",
          "ALTER TABLE #{probe} DELETE WHERE 1",
          "TRUNCATE TABLE #{probe}",
          "DROP TABLE #{probe}",
          "OPTIMIZE TABLE #{probe}",
          "CREATE TABLE forbidden_xcresult_write (value UInt8) ENGINE = Memory",
          "CREATE USER forbidden_xcresult_user",
          "GRANT SELECT ON *.* TO default",
          "SELECT * FROM url('http://127.0.0.1:8123/?query=SELECT+1', LineAsString)",
          "SELECT count() FROM system.query_log"
        ] do
      assert {:error, %Ch.Error{code: code}} = Ch.query(connection, statement), statement
      assert code == 497, "#{statement} failed with #{code} instead of ACCESS_DENIED"
    end

    assert %{rows: [[1]]} = IngestRepo.query!("SELECT count() FROM system.tables WHERE name = '#{probe}'", [], log: false)
  end
end
