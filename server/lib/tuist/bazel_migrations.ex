defmodule Tuist.BazelMigrations do
  @moduledoc """
  Zero to Bazel: an agent migrates one consented repository to Bazel in an
  isolated executor, Tuist verifies the result itself (clean build, tests,
  source coverage or CMake action parity, a control and a cross-checkout remote cache hit),
  and only after the user approves does Tuist open a pull request.

  Progress lives on the `bazel_migrations` row, so a page that reconnects, or
  a worker resumed after a deploy, reads where the run stands. Every change is
  broadcast on `topic/1`.

  Activation: `verified_at` is set once, when every check including the remote
  cache hit passes. An account has activated Zero to Bazel when it has a
  migration with `verified_at` set; setup, failed runs and internal jobs never
  set it, and no repository content is recorded with it.
  """
  import Ecto.Query, except: [update: 2, update: 3]

  alias Tuist.Accounts.Account
  alias Tuist.Accounts.User
  alias Tuist.BazelMigrations.BazelMigration
  alias Tuist.BazelMigrations.ModelKeys
  alias Tuist.BazelMigrations.Workers.PublishMigration
  alias Tuist.BazelMigrations.Workers.RunMigration
  alias Tuist.Repo

  @steps BazelMigration.steps()
  @check_steps ~w(build test parity control cache)

  @doc """
  Whether Zero to Bazel is on for this visitor (`nil` when signed out).
  Enable the `:bazel_migrations` flag for single users to try it in
  production; everyone else, crawlers included, gets a 404.
  """
  def enabled?(nil), do: launched?()
  def enabled?(%User{} = user), do: FunWithFlags.enabled?(:bazel_migrations, for: user)

  @doc """
  Whether Zero to Bazel is on for everyone (the flag's boolean gate). Only
  then is the landing page indexable and listed in the sitemap.
  """
  def launched?, do: FunWithFlags.enabled?(:bazel_migrations)

  def topic(%BazelMigration{id: id}), do: topic(id)
  def topic(id) when is_binary(id), do: "bazel_migration:" <> id

  def subscribe(id), do: Phoenix.PubSub.subscribe(Tuist.PubSub, topic(id))

  def list(accounts) when is_list(accounts) do
    ids = Enum.map(accounts, & &1.id)
    Repo.all(from(m in BazelMigration, where: m.account_id in ^ids, order_by: [desc: m.inserted_at], limit: 50))
  end

  def get(id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %BazelMigration{} = migration <- Repo.get(BazelMigration, id) do
      {:ok, migration}
    else
      _ -> {:error, :not_found}
    end
  end

  def get!(id), do: Repo.get!(BazelMigration, id)

  @doc """
  Records the user's consent and queues the run. `attrs` names the
  repository, its base branch and the Tuist project to create. Consent covers
  checking that repository out at the branch's current commit, sending it to
  the coding agent, running it in an isolated executor and creating the
  project; it does not cover any write to the repository.
  """
  def start(%Account{} = account, %User{} = user, attrs) do
    changeset = BazelMigration.create_changeset(attrs)

    with {:ok, _} <- Ecto.Changeset.apply_action(changeset, :insert),
         true <- enabled?(user) || {:error, :not_enabled},
         :ok <- model_connected(user),
         :ok <- new_project(account, Ecto.Changeset.get_field(changeset, :project_name)),
         :ok <- executor().authorize(account, user, Ecto.Changeset.get_field(changeset, :repository), :read) do
      steps = Map.new(BazelMigration.steps(), &{&1, %{"state" => "pending"}})

      Ecto.Multi.new()
      |> Ecto.Multi.insert(
        :migration,
        Ecto.Changeset.change(changeset,
          account_id: account.id,
          user_id: user.id,
          status: "queued",
          steps: steps,
          consented_at: DateTime.utc_now(:second)
        )
      )
      |> Oban.insert(:job, fn %{migration: m} -> RunMigration.new(%{migration_id: m.id}) end)
      |> Repo.transaction()
      |> case do
        {:ok, %{migration: migration}} -> {:ok, migration}
        {:error, :migration, changeset, _} -> {:error, changeset}
      end
    else
      {:error, %Ecto.Changeset{} = changeset} -> {:error, changeset}
      {:error, :project_exists} -> {:error, Ecto.Changeset.add_error(changeset, :project_name, "is already taken")}
      {:error, reason} -> {:error, Ecto.Changeset.add_error(changeset, :repository, reason_message(reason))}
    end
  end

  # A run creates its project and never takes over an existing one.
  defp new_project(account, name) do
    if Tuist.Projects.get_project_by_account_and_project_handles(account.name, name),
      do: {:error, :project_exists},
      else: :ok
  end

  # The agent runs on model access the user connected; Tuist pays for no model usage.
  defp model_connected(user), do: if(ModelKeys.provider(user), do: :ok, else: {:error, :model_not_connected})

  defp reason_message(:not_enabled), do: "Zero to Bazel isn't available to you yet"
  defp reason_message(:model_not_connected), do: "connect a model provider first"
  defp reason_message(:repository_access_denied), do: "you don't have access to this repository"
  defp reason_message(:app_not_installed), do: "install the Zero to Bazel GitHub app on this repository first"
  defp reason_message(_), do: "this repository isn't available to the account's GitHub app"

  @doc "Sets one step's state and an optional bounded summary, then broadcasts."
  def put_step(%BazelMigration{} = migration, step, state, detail \\ nil) when step in @steps do
    entry = %{"state" => state, "detail" => detail, "at" => DateTime.to_iso8601(DateTime.utc_now(:second))}
    # The worker may still hold the snapshot from before the agent ran.
    {1, [updated]} =
      Repo.update_all(
        from(m in BazelMigration,
          where: m.id == ^migration.id,
          select: m,
          update: [
            set: [
              steps: fragment("? || ?", m.steps, type(^%{step => entry}, :map)),
              updated_at: ^DateTime.utc_now(:second)
            ]
          ]
        ),
        []
      )

    Phoenix.PubSub.broadcast(Tuist.PubSub, topic(updated), {:bazel_migration, updated})
    updated
  end

  @doc "Records the agent's current activity, separately from independently verified check states."
  def report_agent_progress(id, label, visual) do
    result =
      Repo.transaction(fn ->
        migration =
          Repo.one(
            from m in BazelMigration,
              where: m.id == ^id and m.status == "running",
              where: fragment("?->'migrate'->>'state' = 'running'", m.steps),
              where: fragment("?->'migrate'->'detail'->>'agent' IS DISTINCT FROM 'done'", m.steps),
              lock: "FOR UPDATE"
          )

        if is_nil(migration), do: Repo.rollback(:agent_not_running)
        previous = get_in(migration.steps, ["agent_progress", "trail"]) || []
        progress = %{"trail" => [label | previous] |> Enum.dedup() |> Enum.take(6), "visual" => visual}
        migration |> Ecto.Changeset.change(steps: Map.put(migration.steps, "agent_progress", progress)) |> Repo.update!()
      end)

    case result do
      {:ok, migration} ->
        Phoenix.PubSub.broadcast(Tuist.PubSub, topic(migration), {:bazel_migration, migration})
        :ok

      _ ->
        {:error, :agent_not_running}
    end
  end

  def step_state(%BazelMigration{steps: steps}, step), do: get_in(steps, [step, "state"]) || "pending"

  def update(%BazelMigration{} = migration, changes) do
    migration = migration |> Ecto.Changeset.change(changes) |> Repo.update!()
    Phoenix.PubSub.broadcast(Tuist.PubSub, topic(migration), {:bazel_migration, migration})
    migration
  end

  @doc "Marks the run failed and deletes its executor workspace, which holds the checkout."
  def fail(%BazelMigration{} = migration, error) do
    migration = update(migration, status: "failed", error: error)
    executor().cleanup(migration)
    migration
  end

  @doc """
  Marks the run verified once every check passed. Sets `verified_at`, the
  activation signal, only the first time.
  """
  def verify(%BazelMigration{} = migration) do
    if Enum.all?(@check_steps, &(step_state(migration, &1) == "pass")) do
      {:ok, update(migration, status: "verified", verified_at: migration.verified_at || DateTime.utc_now(:second))}
    else
      {:error, :checks_not_passed}
    end
  end

  @doc """
  The user's explicit approval to open the pull request. Only the user who
  consented may approve, only once, only a verified run, and only while they
  can write to the repository on GitHub.
  """
  def approve(%BazelMigration{status: "verified", user_id: user_id} = migration, %User{id: user_id} = user) do
    {:ok, account} = Tuist.Accounts.get_account_by_id(migration.account_id)

    case executor().authorize(account, user, migration.repository, :write) do
      :ok -> claim(migration)
      {:error, _} -> {:error, :repository_write_denied}
    end
  end

  def approve(%BazelMigration{status: "verified"}, %User{}), do: {:error, :not_requester}
  def approve(%BazelMigration{}, _), do: {:error, :not_verified}

  defp claim(migration) do
    Ecto.Multi.new()
    |> Ecto.Multi.update_all(
      :claim,
      from(m in BazelMigration, where: m.id == ^migration.id and m.status == "verified"),
      set: [status: "publishing", approved_at: DateTime.utc_now(:second)]
    )
    |> Ecto.Multi.run(:claimed, fn _repo, %{claim: {count, _}} ->
      if count == 1, do: {:ok, :claimed}, else: {:error, :already_approved}
    end)
    |> Oban.insert(:job, PublishMigration.new(%{migration_id: migration.id}))
    |> Repo.transaction()
    |> case do
      {:ok, _} ->
        migration = get!(migration.id)
        Phoenix.PubSub.broadcast(Tuist.PubSub, topic(migration), {:bazel_migration, migration})
        {:ok, migration}

      {:error, :claimed, reason, _} ->
        {:error, reason}
    end
  end

  def activated?(%Account{id: account_id}) do
    Repo.exists?(from(m in BazelMigration, where: m.account_id == ^account_id and not is_nil(m.verified_at)))
  end

  def publisher, do: Application.get_env(:tuist, :bazel_migrations_publisher, Tuist.BazelMigrations.Publisher.GitHub)

  def connect_repository?, do: Application.get_env(:tuist, :bazel_migrations_connect_repository, true)

  def remote_cache, do: Application.get_env(:tuist, :bazel_migrations_remote_cache, "grpcs://tuist.cache.tuist.dev")

  @doc "Extra environment for the pipeline, such as the Bazel binary in development."
  def pipeline_env, do: Application.get_env(:tuist, :bazel_migrations_pipeline_env, [])

  def executor, do: Application.get_env(:tuist, :bazel_migrations_executor, Tuist.BazelMigrations.Executor.Sandbox)
end
