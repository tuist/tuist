defmodule Tuist.GitHistory.FileChange do
  @moduledoc """
  A path a commit changed against the nearest written commit below it on the
  first-parent tree (`Tuist.GitHistory.FileChanges`), keyed by the commit's
  place (`ref_id`, `position`) and the path's number
  (`Tuist.GitHistory.Path`). A nil `blob` marks a path the commit no longer
  has. `blob` holds the object id's bytes. The rows of a ref expire together,
  at its `file_changes_expires_at` (`Tuist.GitHistory.Ref`).
  """
  use Ecto.Schema

  @primary_key false
  schema "git_file_changes" do
    field :repository_id, :integer, primary_key: true
    field :ref_id, :integer, primary_key: true
    field :path_id, :integer, primary_key: true
    field :position, :integer, primary_key: true
    field :blob, :binary
    field :mode, :integer, default: 0
  end
end
