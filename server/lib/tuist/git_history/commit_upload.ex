defmodule Tuist.GitHistory.CommitUpload do
  @moduledoc """
  An object a commit's files are staged in until its file changes are
  written (`Tuist.GitHistory.FileChanges`), in the account's storage:
  a client's upload (`Tuist.GitHistory.Upload`), the whole tree or, with
  `base_sha`, the change from that commit; or one the server wrote for each
  request of an inline listing (`Tuist.GitHistory.record_listing/4`), a
  commit's several being its listing's parts. Deleted with its object once
  the write is done, or after a few days
  (`Tuist.GitHistory.listing_retention_days/0`).
  """
  use Ecto.Schema

  schema "git_commit_uploads" do
    field :repository_id, :integer
    field :sha, :string
    field :storage_key, :string
    field :base_sha, :string
    field :entries_count, :integer
    field :inserted_at, :utc_datetime_usec
  end
end
