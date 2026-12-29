defmodule Tuist.BazelMigrations.Executor do
  @moduledoc """
  Where a migration's commands run. Production uses disposable Tuist Linux
  sandboxes (`Executor.Sandbox`); development uses local directories
  (`Executor.Local`).

  A migration has two workspaces, each a fresh checkout of the consented
  commit with the pinned EngFlow skill beside it:

    * `:agent`, where the coding agent runs with full access. Once it ran,
      nothing in it is trusted: Tuist only reads the changes out of it and
      checks them on the server.
    * `:validation`, which the agent never touches. Tuist writes the files it
      accepted into it and runs its own checks there.

  A workspace is a map: `:repo` is the checkout, `:work` scratch space outside
  it and `:skill` the skill. Commands receive their environment explicitly;
  executors add no ambient credentials.
  """

  @doc """
  Whether `user` may use `repository` for `account`: `:read` to check it out,
  `:write` to have a pull request opened on it.
  """
  @callback authorize(account :: term(), user :: term(), repository :: String.t(), level :: :read | :write) ::
              :ok | {:error, atom()}

  @doc """
  Prepares (or, after a restart, finds again) one of the migration's
  workspaces and checks out the repository at `base_sha` (the branch head the
  first time) when the checkout does not exist yet. Writes the pipeline script
  every time. Returns the workspace and the checked-out commit. Takes
  `:deadline` like `run/3`.
  """
  @callback prepare(migration :: term(), role :: :agent | :validation, opts :: keyword()) ::
              {:ok, workspace :: map(), sha :: String.t()} | {:error, term()}

  @doc """
  Runs `argv` in the workspace and returns its exit status. Every output line
  is passed to `on_line`; only `ZTB` progress lines are interpreted. With
  `:deadline` (monotonic milliseconds), an executor whose commands outlive the
  caller returns `{:error, :still_running}` at the deadline, and the same
  migration and argv reattach to that command later.
  """
  @callback run(workspace :: map(), argv :: [String.t()], opts :: keyword()) ::
              {:ok, non_neg_integer()} | {:error, term()}

  @callback read_file(workspace :: map(), path :: String.t()) :: {:ok, binary()} | {:error, term()}

  @callback write_file(workspace :: map(), path :: String.t(), content :: binary()) :: :ok | {:error, term()}

  @doc "Deletes both of the migration's workspaces."
  @callback cleanup(migration :: term()) :: :ok

  @doc "Deletes one of the migration's workspaces, `:agent` or `:validation`."
  @callback release(migration :: term(), role :: :agent | :validation) :: :ok

  def pipeline_source, do: Application.app_dir(:tuist, "priv/bazel_migrations/pipeline.py")

  def skill_repository, do: "https://github.com/EngFlow/any2bazel"
  def skill_commit, do: "1ceba9f9715b8b96c2c69f97ff5a87c61141ce7b"
end
