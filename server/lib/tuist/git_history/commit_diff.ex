defmodule Tuist.GitHistory.CommitDiff do
  @moduledoc """
  One changed path of a commit's files, as a client diffed them against a
  commit whose file changes are written (`base_sha`): its status (`A`, `M` or
  `D`), its blob at the commit (empty for a deleted path) and its mode (0
  when the client didn't say, which keeps the base's). Staged here for a few
  days (`Tuist.GitHistory.listing_retention_days/0`), only to write the
  commit's file changes from (`Tuist.GitHistory.FileChanges`), as a listing
  is in `Tuist.GitHistory.CommitFile`.
  """
  use Ecto.Schema

  @primary_key false
  schema "git_commit_diffs" do
    field :repository_id, Ch, type: "Int64"
    field :sha, Ch, type: "String"
    field :base_sha, Ch, type: "String"
    field :path, Ch, type: "String"
    field :status, Ch, type: "LowCardinality(String)"
    field :git_blob_id, Ch, type: "String", default: ""
    field :mode, Ch, type: "UInt32", default: 0
    field :inserted_at, Ch, type: "DateTime64(6)"
  end
end
