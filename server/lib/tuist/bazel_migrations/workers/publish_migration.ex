defmodule Tuist.BazelMigrations.Workers.PublishMigration do
  @moduledoc """
  After the user's approval, opens one pull request with the files Tuist
  validated plus the Tuist wiring. The files come from the row's
  deliverable, the copy validation ran, and only when it still hashes to the
  SHA-256 Tuist recorded when it accepted it; no sandbox is read.

  Publishing is idempotent (the publisher reuses the branch and an open pull
  request), so a job a deploy killed runs again. A failure, or the final
  attempt, returns the run to `verified` with the error and the user can
  approve again.
  """
  use Oban.Worker, queue: :bazel_migrations, max_attempts: 3

  alias Tuist.Accounts
  alias Tuist.BazelMigrations
  alias Tuist.BazelMigrations.Deliverable
  alias Tuist.BazelMigrations.SetupFiles

  require Logger

  @failure "Tuist couldn't open the pull request. Try again."

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"migration_id" => id}} = job) do
    case BazelMigrations.get!(id) do
      %{status: "publishing"} = migration when job.attempt >= job.max_attempts ->
        BazelMigrations.update(migration, status: "verified", error: @failure)
        :ok

      %{status: "publishing"} = migration ->
        publish(migration)

      _ ->
        :ok
    end
  end

  defp publish(migration) do
    executor = BazelMigrations.executor()
    {:ok, account} = Accounts.get_account_by_id(migration.account_id)
    user = Accounts.get_user_by_id(migration.user_id)

    with :ok <- executor.authorize(account, user, migration.repository, :write),
         {:ok, deliverable} <- deliverable(migration),
         {bazelrc, files} = Map.pop(deliverable, ".bazelrc"),
         setup = SetupFiles.files(account.name, migration.project_name, migration.base_branch, bazelrc),
         :ok <- connect_repository(migration),
         {:ok, result} <-
           BazelMigrations.publisher().publish(migration, Enum.sort(files) ++ setup, pull_request(account, migration)) do
      migration =
        BazelMigrations.update(migration,
          status: "published",
          deliverable: nil,
          branch: result.branch,
          pr_url: result.url,
          published_at: DateTime.utc_now(:second),
          error: nil
        )

      executor.cleanup(migration)
      :ok
    else
      error ->
        Logger.warning("Bazel migration #{migration.id} publication failed: #{inspect(error)}")
        BazelMigrations.update(migration, status: "verified", error: @failure)
        :ok
    end
  end

  defp deliverable(%{deliverable: binary, deliverable_sha256: expected}) when is_binary(binary) do
    files = Deliverable.decode(binary)

    if Base.encode16(:crypto.hash(:sha256, binary), case: :lower) == expected and
         Enum.all?(Map.keys(files), &Deliverable.build_file?/1),
       do: {:ok, files},
       else: {:error, :deliverable_changed}
  end

  defp deliverable(_), do: {:error, :deliverable_missing}

  # GitHub OIDC maps a workflow's token to the projects connected to its
  # repository, so the pull request's CI reaches this project and no other.
  defp connect_repository(migration) do
    if BazelMigrations.connect_repository?() do
      project = Tuist.Projects.get_project_by_id(migration.project_id)

      case Tuist.VCS.connect_github_repository(project, migration.repository, created_by_id: migration.user_id) do
        {:ok, _} -> :ok
        {:error, reason} -> {:error, {:connect_repository, reason}}
      end
    else
      :ok
    end
  end

  defp pull_request(account, migration) do
    steps = migration.steps
    detail = &(get_in(steps, [&1, "detail", &2]) || 0)
    project_url = Tuist.Web.endpoint().url() <> "/#{account.name}/#{migration.project_name}"

    comparison =
      case get_in(steps, ["parity", "detail", "sources"]) do
        nil ->
          "Compile and link actions match CMake | no differences (#{detail.("test", "cmake_tests")} CTest tests in the original build)"

        count ->
          "Source files used by Bazel actions | #{count} detected sources included. Original build flags and test equivalence were not independently compared."
      end

    %{
      title: "Build with Bazel and the Tuist cache",
      body: """
      This pull request adds Bazel build files alongside the existing build. Tuist checked the agent's changes from a clean checkout of `#{String.slice(migration.base_sha, 0, 12)}` on Linux. No source files changed.

      | Check | Result |
      | --- | --- |
      | Clean `bazel build //...` | passed |
      | `bazel test //...` | #{detail.("test", "passed")} of #{detail.("test", "total")} tests passed |
      | #{comparison} |
      | A broken source breaks the build | yes, `#{get_in(steps, ["control", "detail", "file"])}` |
      | Remote cache from a second, clean checkout | #{detail.("cache", "hits")} of #{detail.("cache", "actions")} actions were cache hits; a changed file missed as expected |

      ## Tuist

      The workflow in `#{SetupFiles.workflow_path()}` signs in with GitHub's OIDC token, which Tuist accepts only for projects connected to this repository, so it needs no secret. `tuist bazel setup` writes `.bazelrc.tuist` (keep it out of Git); the committed `.bazelrc` imports it.

      Project: [#{account.name}/#{migration.project_name}](#{project_url})
      """
    }
  end
end
