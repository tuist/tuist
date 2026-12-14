defmodule Tuist.Repo.Migrations.AddBaseShaToGitCommitListings do
  use Ecto.Migration

  # A client can upload a commit's files as a diff from a commit whose file
  # changes are written (`Tuist.GitHistory.record_upload/4`), staged in
  # ClickHouse `git_commit_diffs` rather than `git_commit_files`. The listing
  # row names that base, how many paths the diff staged and when, so a write knows
  # where to read the commit's files from and whether they all arrived.
  def change do
    alter table(:git_commit_listings) do
      add :base_sha, :string
      add :diff_count, :integer
      # The `inserted_at` the staged rows share (`git_commit_diffs` keeps
      # earlier attempts until they expire).
      add :diff_staged_at, :timestamptz
    end
  end
end
