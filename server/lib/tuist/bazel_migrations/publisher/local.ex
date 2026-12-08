defmodule Tuist.BazelMigrations.Publisher.Local do
  @moduledoc """
  Development publisher: commits the pull request's files on a branch of a
  local clone (`<root>/published/<id>`) instead of writing to GitHub.
  The commit, its parent and its files are what `Publisher.GitHub` would push.
  """
  @behaviour Tuist.BazelMigrations.Publisher

  alias Tuist.BazelMigrations.Publisher

  @impl true
  def publish(migration, files, pr) do
    root = System.get_env("TUIST_BAZEL_MIGRATIONS_LOCAL_ROOT", "/tmp/tuist-bazel-migrations")
    dir = Path.join([root, "published", migration.id])
    branch = Publisher.branch(migration)
    File.rm_rf!(dir)

    # The run's workspaces are gone by now; clone what the executor cloned.
    mirror =
      Path.join(
        System.get_env("TUIST_BAZEL_MIGRATIONS_MIRRORS", "/nonexistent"),
        migration.repository |> Path.basename() |> String.downcase()
      )

    source = if File.dir?(mirror), do: mirror, else: "https://github.com/#{migration.repository}.git"
    {_, 0} = System.cmd("git", ["clone", "-q", source, dir])
    {_, 0} = System.cmd("git", ["checkout", "-q", "-b", branch, migration.base_sha], cd: dir)

    for {path, content} <- files do
      File.mkdir_p!(Path.dirname(Path.join(dir, path)))
      File.write!(Path.join(dir, path), content)
    end

    File.write!(Path.join(dir, ".git/PULL_REQUEST.md"), "# #{pr.title}\n\n#{pr.body}")
    {_, 0} = System.cmd("git", ["add", "-A"], cd: dir)

    {_, 0} =
      System.cmd("git", ["-c", "user.name=Tuist", "-c", "user.email=bot@tuist.dev", "commit", "-q", "-m", pr.title],
        cd: dir
      )

    {:ok, %{branch: branch, url: nil}}
  end
end
