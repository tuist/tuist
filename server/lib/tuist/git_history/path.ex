defmodule Tuist.GitHistory.Path do
  @moduledoc """
  A path of a repository's files, stored once so a row of
  `Tuist.GitHistory.FileChange` holds its number rather than the path.
  """
  use Ecto.Schema

  schema "git_paths" do
    field :repository_id, :integer
    field :path, :string
  end
end
