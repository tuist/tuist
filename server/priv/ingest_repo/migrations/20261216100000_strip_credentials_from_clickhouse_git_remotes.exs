defmodule Tuist.IngestRepo.Migrations.StripCredentialsFromClickHouseGitRemotes do
  @moduledoc """
  Removes clone-URL credentials from the remotes Mix and Cargo builds stored.

  Before 1e5f2c3b76, `RemoteURL.strip_credentials/1` left a remote behind a
  git remote helper (`https::https://user:token@host/…`) as it was, and
  neither `tuist_ex` nor `tuist cargo` strips that form, so the token reached
  `mix_builds.git_remote_url_origin` and `cargo_builds.git_remote_url_origin`.
  The PostgreSQL migration `20261222100000_strip_credentials_from_stored_git_remotes`
  rewrote `snapshot_builds` and `git_repositories` only. These are the only
  ClickHouse columns that hold a reported remote.

  The userinfo of an http(s) or ftp(s) remote, also behind a helper, is
  removed with the PostgreSQL migration's regex, case-insensitively; scp-style,
  `ssh://` and other helpers' remotes are left as they are, as ingestion leaves
  them. One `ALTER … UPDATE` mutation per active partition bounds each unit of
  work to one month of one table; it reads and rewrites only that column
  (the others are hard-linked), and `mutations_sync = 0` returns before any of
  it runs, so the deploy does not wait on it. Rows inserted while it runs are
  not touched, and need not be: ingestion strips them. Running it again finds
  nothing to change. Watch the mutations in `system.mutations`; one that keeps
  failing (`latest_fail_reason`) holds back later mutations of its table and
  can be stopped with `KILL MUTATION`. Rows also expire 90 days after insertion.

  The credentials can't be restored, so `down` does nothing.
  """
  use Ecto.Migration

  alias Tuist.ClickHouse.IndexMaterialization
  alias Tuist.IngestRepo

  @disable_ddl_transaction true
  @disable_migration_lock true

  @tables ~w(mix_builds cargo_builds)
  @remote_credentials "(?i)^((?:[a-z][a-z0-9+.-]*::)?(?:https?|ftps?)://)[^/?#]*@"

  def up do
    %{rows: [[database]]} = IngestRepo.query!("SELECT currentDatabase()", [], log: false)

    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    database |> statements(IngestRepo, mutations_sync: 0) |> Enum.each(&execute/1)
  end

  def down, do: :ok

  def statements(database, repo, mutations_sync: sync) do
    for table <- @tables,
        partition_id <- IndexMaterialization.partition_ids(repo, database, table) do
      "ALTER TABLE `#{database}`.`#{table}` " <>
        "UPDATE git_remote_url_origin = replaceRegexpOne(git_remote_url_origin, '#{@remote_credentials}', '\\\\1') " <>
        "IN PARTITION ID '#{partition_id}' " <>
        "WHERE match(git_remote_url_origin, '#{@remote_credentials}') " <>
        "SETTINGS mutations_sync = #{sync}"
    end
  end
end
