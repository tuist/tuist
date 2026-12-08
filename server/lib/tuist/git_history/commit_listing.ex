defmodule Tuist.GitHistory.CommitListing do
  @moduledoc """
  Marks that a commit's file listing is stored (its uploaded objects,
  `Tuist.GitHistory.CommitUpload`), with how many files it has and whether
  the client stopped at the limit. The objects are kept for a few days,
  enough to write the commit's file changes from them; a row whose objects
  expired before that, or whose file changes expired since, counts as
  missing and the next upload replaces it
  (`Tuist.GitHistory.missing_listings/2`). A commit is complete
  (`Tuist.GitHistory.listing_complete?/2`) while its file changes are
  written where it sits.

  `changes_ref_id` and `changes_position` are the place the commit's file
  changes were written for (`Tuist.GitHistory.FileChanges`), nil until they
  are, `changes_expires_at` until when those rows are kept, and
  `changes_count` how many rows the place holds.

  `staged` is false for a commit whose file changes were written from a
  coverage-based selection diff (`Tuist.GitHistory.FileChanges.write_from_diff/5`)
  rather than from uploaded files: it has no staged objects, so its files
  are known only while those changes are current, and it counts as missing
  otherwise.

  `base_sha` is set when the commit's files were uploaded as a diff from
  that commit rather than as a listing, with `diff_count` the paths it
  changed: a write applies them to the base's files, so the commit's files
  are complete only once that write is done.
  """
  use Ecto.Schema

  @primary_key false
  schema "git_commit_listings" do
    field :repository_id, :integer
    field :sha, :string
    field :files_count, :integer
    field :truncated, :boolean, default: false
    field :staged, :boolean, default: true
    field :inserted_at, :utc_datetime
    field :changes_ref_id, :integer
    field :changes_position, :integer
    field :changes_expires_at, :utc_datetime
    field :changes_count, :integer
    field :base_sha, :string
    field :diff_count, :integer
  end
end
