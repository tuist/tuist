defmodule Mix.Tasks.Db.Create do
  @moduledoc ~S"""
  Creates every repo's database. It does not start the application: Oban
  refuses to start until its tables are migrated, which on a fresh database
  has not happened yet.
  """
  use Mix.Task
  use Boundary, classify_to: Tuist.MixTasks

  import Mix.Ecto

  def run(args) do
    Mix.Tasks.Ecto.Create.run(args)

    repos = parse_repo(args)

    for repo <- repos do
      ensure_repo(repo, args)
    end
  end
end
