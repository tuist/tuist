Code.require_file(
  Path.expand(
    "../../../priv/ingest_repo/migrations/20261216100000_strip_credentials_from_clickhouse_git_remotes.exs",
    __DIR__
  )
)

defmodule Tuist.IngestRepo.Migrations.StripCredentialsFromClickHouseGitRemotesTest do
  # Runs `ALTER … UPDATE`, which DataCase's ClickHouse transaction can't hold,
  # so the tables are copies in a database of the test's own.
  use ExUnit.Case, async: false

  alias Ecto.Adapters.SQL.Sandbox
  alias Tuist.IngestRepo
  alias Tuist.IngestRepo.Migrations.StripCredentialsFromClickHouseGitRemotes, as: Migration

  @remotes %{
    "https::https://x-access-token:ghs_secret@github.com/tuist/tuist.git" => "https::https://github.com/tuist/tuist.git",
    "HTTPS::https://oauth2:p@ss@gitlab.com:8443/group/repo" => "HTTPS::https://gitlab.com:8443/group/repo",
    "ftps::ftps://u:t@ftp.example.com/repo.git" => "ftps::ftps://ftp.example.com/repo.git",
    "https://user:token@github.com/tuist/tuist.git" => "https://github.com/tuist/tuist.git",
    "https://github.com/user@example.com/repo.git" => "https://github.com/user@example.com/repo.git",
    "git@github.com:tuist/tuist.git" => "git@github.com:tuist/tuist.git",
    "ssh://git@github.com/tuist/tuist.git" => "ssh://git@github.com/tuist/tuist.git",
    "codecommit::us-east-1://profile@repo" => "codecommit::us-east-1://profile@repo",
    "" => ""
  }

  setup do
    owner = Sandbox.start_owner!(IngestRepo, shared: true, sandbox: false)
    %{rows: [[source]]} = IngestRepo.query!("SELECT currentDatabase()")
    database = "strip_remotes_#{System.unique_integer([:positive])}"
    IngestRepo.query!("CREATE DATABASE #{database}")

    for table <- ~w(mix_builds cargo_builds),
        do: IngestRepo.query!("CREATE TABLE #{database}.#{table} AS #{source}.#{table}")

    on_exit(fn ->
      IngestRepo.query!("DROP DATABASE IF EXISTS #{database}")
      Sandbox.stop_owner(owner)
    end)

    %{database: database}
  end

  test "strips the userinfo of http(s) and ftp(s) remotes in every partition of both tables", %{database: database} do
    # Two months, so each table has two partitions to rewrite.
    months = [Date.utc_today(), Date.add(Date.utc_today(), -35)]

    for table <- ~w(mix_builds cargo_builds), month <- months, {remote, _} <- @remotes do
      IngestRepo.query!(
        """
        INSERT INTO #{database}.#{table} (id, project_id, account_id, status, git_remote_url_origin, inserted_at)
        VALUES (generateUUIDv4(), 1, 1, 'success', {remote:String}, {inserted_at:DateTime})
        """,
        %{"remote" => remote, "inserted_at" => NaiveDateTime.new!(month, ~T[12:00:00])}
      )
    end

    statements = Migration.statements(database, IngestRepo, mutations_sync: 2)
    assert length(statements) == 4
    Enum.each(statements, &IngestRepo.query!/1)

    expected = @remotes |> Map.values() |> Enum.flat_map(&[&1, &1]) |> Enum.sort()

    for table <- ~w(mix_builds cargo_builds) do
      %{rows: rows} = IngestRepo.query!("SELECT git_remote_url_origin FROM #{database}.#{table}")
      assert rows |> List.flatten() |> Enum.sort() == expected
    end
  end

  test "an empty table needs no statement", %{database: database} do
    assert Migration.statements(database, IngestRepo, mutations_sync: 0) == []
  end
end
