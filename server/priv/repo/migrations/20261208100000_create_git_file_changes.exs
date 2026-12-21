defmodule Tuist.Repo.Migrations.CreateGitFileChanges do
  @moduledoc """
  Git file state in PostgreSQL (`Tuist.GitHistory.FileChanges`), moved from
  ClickHouse's `git_file_changes`:

  - `git_paths`: each repository's paths, once, so a row holds a number
    rather than the path. Unique by the path's MD5, since a B-tree entry
    can't hold the longest paths Git allows.
  - `git_file_changes`: the paths a listed commit changed, keyed by its place
    on the first-parent tree, a null `blob` marking a path the commit no
    longer has. The blob is the object id's bytes (20 for SHA-1, 32 for
    SHA-256), half its hex. Rows carry no expiry: a ref's rows expire
    together, at `git_refs.file_changes_expires_at`, so renewing a branch
    rewrites one row rather than all of its rows.
  - `git_commit_uploads`: the objects a commit's files are staged in until
    they are written (a client's upload, or one the server wrote for each
    request of an inline listing).

  `git_repositories.file_changes_store` says where a repository's file
  changes are: null for ClickHouse, until
  `Tuist.GitHistory.Workers.FileChangesBackfillWorker` copies them, and
  `postgres` for every repository created from now on.

  Sizes: object ids are at most 64 characters (SHA-256 hex), as in the
  other Git history tables; paths and object-storage keys are `text`,
  since Git and the keys bound neither.

  `git_refs.file_changes_expires_at` is when the ref's rows expire: null
  until a commit's file changes are written on it, far ahead on a ref that
  forks from none.

  `test_impact_runs.server_diff` marks a run whose diff the server took
  from Git file state: that diff is no longer stored, and is read from the
  same file state again.
  """
  use Ecto.Migration

  def change do
    create table(:git_paths) do
      add :repository_id, references(:git_repositories, on_delete: :delete_all), null: false
      add :path, :text, null: false
    end

    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create unique_index(:git_paths, ["repository_id", "md5(path)"],
             name: :git_paths_repository_id_path_md5_index
           )

    create table(:git_file_changes, primary_key: false) do
      add :repository_id, references(:git_repositories, on_delete: :delete_all), primary_key: true
      add :ref_id, :bigint, primary_key: true
      add :path_id, :bigint, primary_key: true
      add :position, :integer, primary_key: true
      add :blob, :binary
      add :mode, :integer, null: false, default: 0
    end

    # Partial so that a query uses it only when it says `position > 0`: the
    # per-path lookups along a chain must stay on the primary key even when
    # the statistics predate a new repository's rows, which make this index
    # look as cheap and walk the ref's every row for each path.
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:git_file_changes, [:repository_id, :ref_id, :position], where: "position > 0")

    create table(:git_commit_uploads) do
      add :repository_id, references(:git_repositories, on_delete: :delete_all), null: false
      add :sha, :string, size: 64, null: false
      add :storage_key, :text, null: false
      add :base_sha, :string, size: 64
      add :entries_count, :integer, null: false
      add :inserted_at, :timestamptz, null: false
    end

    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:git_commit_uploads, [:repository_id, :sha])
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:git_commit_uploads, [:inserted_at])

    alter table(:git_repositories) do
      add :file_changes_store, :string, size: 16
    end

    alter table(:git_refs) do
      add :file_changes_expires_at, :timestamptz
    end

    alter table(:test_impact_runs) do
      # Constant default: PostgreSQL stores it in the catalog without a rewrite.
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :server_diff, :boolean, null: false, default: false
    end
  end
end
