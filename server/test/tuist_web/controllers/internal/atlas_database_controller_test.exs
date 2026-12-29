defmodule TuistWeb.Internal.AtlasDatabaseControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Ecto.Adapters.SQL
  alias Tuist.AtlasWorkloadIdentity
  alias Tuist.Environment
  alias Tuist.Ops.Database
  alias Tuist.Release
  alias Tuist.Repo
  alias TuistWeb.RateLimit

  setup :set_mimic_from_context

  # The login is a role of its own, committed outside the sandbox so the
  # runner's separate connection can log in as it, and granted by the same
  # statements `Tuist.Release.migrate/0` runs. Rows the test inserts stay in
  # its sandbox, so these assert on privileges rather than on row contents.
  setup_all do
    database = Keyword.fetch!(Repo.config(), :database)
    role = "#{database}_atlas_ro"
    # Fixed rather than random: the role outlives the test run.
    password = role

    # A connection of its own: the test's sandbox would roll the role back.
    {:ok, owner} = Repo.start_link(name: nil, pool: DBConnection.ConnectionPool, pool_size: 1)

    SQL.query!(
      owner,
      """
      DO $$ BEGIN
        CREATE ROLE "#{role}" LOGIN;
      EXCEPTION WHEN duplicate_object THEN NULL;
      END $$
      """,
      []
    )

    SQL.query!(owner, ~s(ALTER ROLE "#{role}" LOGIN PASSWORD '#{password}'), [])

    for statement <- Release.atlas_read_role_grant_statements(owner, ~s("#{role}"), ~s("#{database}"), "public") do
      SQL.query!(owner, statement, [])
    end

    Supervisor.stop(owner)

    %{role: role, password: password}
  end

  setup do
    stub(RateLimit.Atlas, :hit, fn _conn -> {:allow, 1} end)
    :ok
  end

  defp ok_workload_identity_stub do
    stub(AtlasWorkloadIdentity, :verify, fn "valid-token" ->
      {:ok, %{namespace: "atlas-production", name: "atlas"}}
    end)
  end

  defp authed(conn) do
    put_req_header(conn, "authorization", "Bearer valid-token")
  end

  describe "POST /api/internal/atlas/db/query" do
    test "runs a read-only query and returns column-keyed rows", %{conn: conn} do
      ok_workload_identity_stub()

      conn =
        conn
        |> authed()
        |> post("/api/internal/atlas/db/query", %{"query" => "SELECT 1 AS one, 'x' AS letter"})

      assert %{"columns" => ["one", "letter"], "rows" => [%{"one" => 1, "letter" => "x"}], "truncated" => false} =
               json_response(conn, 200)
    end

    test "rejects non-read-only statements with 422", %{conn: conn} do
      ok_workload_identity_stub()

      conn =
        conn
        |> authed()
        |> post("/api/internal/atlas/db/query", %{"query" => "DELETE FROM accounts"})

      assert %{"error" => error} = json_response(conn, 422)
      assert error =~ "Only SELECT"
    end

    test "clamps an oversized limit to the server-side maximum", %{conn: conn} do
      ok_workload_identity_stub()

      conn =
        conn
        |> authed()
        |> post("/api/internal/atlas/db/query", %{
          "query" => "SELECT generate_series(1, 1000) AS n",
          "limit" => 100_000
        })

      assert %{"rows" => rows, "truncated" => true} = json_response(conn, 200)
      assert length(rows) == 200
    end

    test "returns 400 when query is missing", %{conn: conn} do
      ok_workload_identity_stub()

      conn = conn |> authed() |> post("/api/internal/atlas/db/query", %{})

      assert %{"error" => "missing query"} = json_response(conn, 400)
    end

    test "returns 401 without a bearer token", %{conn: conn} do
      conn = post(conn, "/api/internal/atlas/db/query", %{"query" => "SELECT 1"})

      assert json_response(conn, 401)
    end

    test "returns 401 when workload identity rejects the token", %{conn: conn} do
      stub(AtlasWorkloadIdentity, :verify, fn _ -> {:error, :invalid_signature} end)

      conn =
        conn
        |> authed()
        |> post("/api/internal/atlas/db/query", %{"query" => "SELECT 1"})

      assert json_response(conn, 401)
    end
  end

  describe "POST /api/internal/atlas/db/query with the read-only login" do
    setup %{role: role, password: password} do
      stub(Environment, :atlas_db_readonly_role, fn -> role end)
      stub(Environment, :atlas_db_readonly_password, fn -> password end)
      ok_workload_identity_stub()

      %{role: role}
    end

    test "runs the statement as the login role", %{conn: conn, role: role} do
      conn =
        conn
        |> authed()
        |> post("/api/internal/atlas/db/query", %{
          "query" => "SELECT current_user AS user, (SELECT count(*) FROM accounts) >= 0 AS read_accounts"
        })

      assert %{"rows" => [%{"user" => ^role, "read_accounts" => true}]} = json_response(conn, 200)
    end

    test "reads OAuth grants but not the tokens the API accepts", %{conn: conn} do
      readable =
        conn
        |> authed()
        |> post("/api/internal/atlas/db/query", %{
          "query" => "SELECT id, sub, client_id, scope, expires_at, revoked_at FROM oauth_tokens"
        })

      assert json_response(readable, 200)

      for query <- [
            "SELECT sub, value FROM oauth_tokens WHERE revoked_at IS NULL",
            "SELECT refresh_token FROM oauth_tokens",
            "SELECT * FROM oauth_tokens",
            # Switching back to the role the connection logged in as, then
            # reading through dynamic SQL, which is checked only once it runs.
            "SELECT query_to_xml('SELECT value FROM oauth_tokens', true, false, '')::text " <>
              "FROM (SELECT set_config('role', 'none', true) OFFSET 0) AS reset"
          ] do
        denied = build_conn() |> authed() |> post("/api/internal/atlas/db/query", %{"query" => query})

        assert %{"error" => error} = json_response(denied, 422), query
        assert error =~ "permission denied", query
      end
    end

    test "the login role reads exactly the columns that are not credentials", %{role: role} do
      %{rows: columns} =
        SQL.query!(
          Repo,
          """
          SELECT table_name, column_name, data_type, has_column_privilege($1, format('public.%I', table_name), column_name, 'SELECT')
          FROM information_schema.columns
          JOIN information_schema.tables USING (table_schema, table_name)
          WHERE table_schema = 'public' AND table_type = 'BASE TABLE'
          """,
          [role]
        )

      for {table, column} <- [
            {"oauth_tokens", "value"},
            {"oauth_tokens", "refresh_token"},
            {"users", "encrypted_password"}
          ] do
        assert [^table, ^column, _, false] = Enum.find(columns, &match?([^table, ^column, _, _], &1))
      end

      for [table, name, type, readable] <- columns do
        assert readable == not Database.secret_column?(table, %{"name" => name, "type" => type}),
               "#{table}.#{name} readable: #{readable}"
      end
    end

    test "refuses to run when the role has no password, instead of using the application pool", %{conn: conn} do
      stub(Environment, :atlas_db_readonly_password, fn -> nil end)

      conn = conn |> authed() |> post("/api/internal/atlas/db/query", %{"query" => "SELECT value FROM oauth_tokens"})

      assert %{"error" => "read-only database login is not configured"} = json_response(conn, 503)
    end
  end

  describe "GET /api/internal/atlas/db/tables" do
    test "lists tables", %{conn: conn} do
      ok_workload_identity_stub()

      conn = conn |> authed() |> get("/api/internal/atlas/db/tables")

      assert %{"tables" => tables} = json_response(conn, 200)
      assert is_list(tables)
    end
  end

  describe "GET /api/internal/atlas/db/tables/:schema/:name" do
    test "describes an existing table", %{conn: conn} do
      ok_workload_identity_stub()

      conn = conn |> authed() |> get("/api/internal/atlas/db/tables/public/accounts")

      assert %{"schema" => "public", "name" => "accounts", "columns" => columns} = json_response(conn, 200)
      assert is_list(columns)
      assert Enum.any?(columns, &(&1["name"] == "id"))
    end

    test "returns 404 for an unknown table", %{conn: conn} do
      ok_workload_identity_stub()

      conn = conn |> authed() |> get("/api/internal/atlas/db/tables/public/does_not_exist")

      assert %{"error" => "table_not_found"} = json_response(conn, 404)
    end

    test "returns 404 for catalog tables outside the app-owned schemas", %{conn: conn} do
      ok_workload_identity_stub()

      conn = conn |> authed() |> get("/api/internal/atlas/db/tables/pg_catalog/pg_class")

      assert %{"error" => "table_not_found"} = json_response(conn, 404)
    end
  end
end
