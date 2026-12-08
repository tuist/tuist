defmodule Tuist.BazelMigrations.Workers.RunMigration do
  @moduledoc """
  Runs one consented migration: checkout and CMake reference in the agent's
  workspace, the coding agent, Tuist's own check of the agent's changes, the
  Tuist project, then validation in a second workspace the agent never
  touched (`Tuist.BazelMigrations.Executor`).

  The executor's commands run on in the sandbox without the worker. A job
  follows them for at most `@follow_ms`, then snoozes, and the next job
  reattaches to the same command; that keeps every job well inside Lifeline's
  30-minute `rescue_after` (config/runtime.exs), which would otherwise start a
  second copy of a run that is still going. A deploy that kills a job leaves it
  for Lifeline, and the next attempt skips every step the row records as
  passed. The final attempt only marks the run failed, and a run older than
  `@max_run_hours` fails whatever it waits on, so a run never stays `running`.

  Only `ZTB` progress lines from the pipeline reach the row, plus the build
  files Tuist accepted (`BazelMigration.deliverable`); repository contents and
  logs stay in the executor.
  """
  use Oban.Worker,
    queue: :bazel_migrations,
    max_attempts: 4,
    unique: [period: :infinity, keys: [:migration_id], states: [:available, :scheduled, :executing, :retryable]]

  alias Tuist.Accounts
  alias Tuist.BazelMigrations
  alias Tuist.BazelMigrations.BazelMigration
  alias Tuist.BazelMigrations.ChatGPT
  alias Tuist.BazelMigrations.Deliverable
  alias Tuist.Projects
  alias Tuist.Repo

  require Logger

  @follow_ms to_timeout(minute: 20)
  @snooze_seconds 15
  @max_run_hours 12
  @failed_check "A check failed; the pull request was not offered."

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"migration_id" => id}} = job) do
    case BazelMigrations.get!(id) do
      %BazelMigration{status: status} = migration when status in ~w(queued running) ->
        cond do
          job.attempt >= job.max_attempts ->
            BazelMigrations.fail(migration, "Tuist couldn't finish the run. Start a new one.")
            :ok

          DateTime.diff(DateTime.utc_now(), migration.consented_at, :hour) >= @max_run_hours ->
            BazelMigrations.fail(migration, "The run took too long. Start a new one.")
            :ok

          true ->
            migration = BazelMigrations.update(migration, status: "running", error: nil)
            run(migration, System.monotonic_time(:millisecond) + @follow_ms)
        end

      _finished ->
        :ok
    end
  end

  defp run(migration, deadline) do
    executor = BazelMigrations.executor()

    with {:ok, migration} <- agent_steps(executor, migration, deadline),
         {:ok, migration} <- ensure_project(migration),
         {:ok, migration} <- validate(executor, migration, deadline),
         {:ok, migration} <- BazelMigrations.verify(migration) do
      # Publishing reads only the row, so a verified run keeps no sandbox.
      executor.cleanup(migration)
      {:ok, migration}
    else
      :still_running ->
        {:snooze, @snooze_seconds}

      {:error, %BazelMigration{} = migration, reason} ->
        BazelMigrations.fail(migration, reason)
        :ok

      {:error, :checks_not_passed} ->
        BazelMigrations.fail(BazelMigrations.get!(migration.id), @failed_check)
        :ok
    end
  end

  # Everything in the agent's workspace, which a run no longer needs once
  # Tuist stored the files it accepted.
  defp agent_steps(_executor, %BazelMigration{deliverable_sha256: sha} = migration, _deadline) when is_binary(sha),
    do: {:ok, migration}

  defp agent_steps(executor, migration, deadline) do
    with {:ok, workspace, migration} <- checkout(executor, migration, deadline),
         {:ok, migration} <- reference(executor, workspace, migration, deadline),
         {:ok, migration} <- migrate(executor, workspace, migration, deadline) do
      collect(executor, workspace, migration, deadline)
    end
  end

  defp checkout(executor, migration, deadline) do
    migration = BazelMigrations.put_step(migration, "checkout", "running")

    case executor.prepare(migration, :agent, deadline: deadline) do
      {:ok, workspace, sha} ->
        migration =
          migration
          |> BazelMigrations.update(base_sha: migration.base_sha || sha)
          |> BazelMigrations.put_step("checkout", "pass", %{"sha" => String.slice(sha, 0, 12)})

        {:ok, workspace, migration}

      {:error, :still_running} ->
        :still_running

      {:error, reason} ->
        Logger.warning("Bazel migration #{migration.id} checkout failed: #{inspect(reason)}")
        {:error, BazelMigrations.put_step(migration, "checkout", "fail"), "Tuist couldn't check out the repository."}
    end
  end

  defp reference(executor, workspace, migration, deadline) do
    if BazelMigrations.step_state(migration, "reference") == "pass" do
      {:ok, migration}
    else
      pipeline(executor, workspace, migration, "reference", "Tuist couldn't build the CMake project as it is.",
        deadline: deadline
      )
    end
  end

  defp migrate(executor, workspace, migration, deadline) do
    if get_in(migration.steps, ["migrate", "detail", "agent"]) == "done" do
      {:ok, migration}
    else
      migration = BazelMigrations.put_step(migration, "migrate", "running", %{"agent" => "running"})

      with {:ok, argv, env} <- agent_command(executor, workspace, migration),
           {:ok, 0} <- executor.run(workspace, argv, env: env, timeout_ms: to_timeout(hour: 1), deadline: deadline) do
        {:ok, BazelMigrations.put_step(migration, "migrate", "running", %{"agent" => "done"})}
      else
        # The run waits out an OpenAI outage, up to `@max_run_hours`.
        {:error, reason} when reason in [:still_running, :chatgpt_unavailable] ->
          :still_running

        {:error, :chatgpt_reconnect_required} ->
          {:error, BazelMigrations.put_step(migration, "migrate", "fail"),
           "Your ChatGPT connection expired. Connect ChatGPT again and start a new run."}

        other ->
          Logger.warning("Bazel migration #{migration.id} agent ended with #{inspect(other)}")
          {:error, BazelMigrations.put_step(migration, "migrate", "fail"), "The coding agent stopped before finishing."}
      end
    end
  end

  # The agent runs inside the executor, next to the checkout, so the
  # repository never leaves it. It is Codex on the user's ChatGPT plan, with
  # that user's own access token (only ever for their own run). `:replay`
  # applies a migration recorded earlier and exists for development and
  # tests only.
  defp agent_command(executor, workspace, migration) do
    case Application.get_env(:tuist, :bazel_migrations_replay) do
      dir when is_binary(dir) ->
        patch = Path.join([dir, migration.repository |> Path.basename() |> String.downcase(), "migration.patch"])
        {:ok, ["git", "apply", "--whitespace=nowarn", patch], []}

      nil ->
        codex_command(executor, workspace, migration)
    end
  end

  defp codex_command(executor, workspace, migration) do
    with {:ok, token} <- ChatGPT.access_token(Accounts.get_user_by_id(migration.user_id)),
         {:ok, prompt} <- prompt(executor, workspace) do
      argv = [
        "codex",
        "exec",
        "--sandbox",
        "danger-full-access",
        "-c",
        ~s(model_provider="openai_chatgpt_plan"),
        "-c",
        ~s(model_providers.openai_chatgpt_plan.name="ChatGPT plan"),
        "-c",
        ~s(model_providers.openai_chatgpt_plan.base_url="https://api.openai.com/v1"),
        "-c",
        ~s(model_providers.openai_chatgpt_plan.env_key="ACCESS_TOKEN"),
        "-c",
        ~s(model_providers.openai_chatgpt_plan.wire_api="responses"),
        "-c",
        "model_providers.openai_chatgpt_plan.requires_openai_auth=false",
        prompt
      ]

      {:ok, argv, [{"ACCESS_TOKEN", token}, {"SKILL_DIR", workspace.skill}]}
    end
  end

  # Read before the agent starts, so the file is still the pipeline's.
  defp prompt(executor, workspace) do
    with {:ok, json} <- executor.read_file(workspace, Path.join(workspace.work, "reference.json")) do
      {:ok, render_prompt(workspace, JSON.decode!(json))}
    end
  end

  defp render_prompt(workspace, reference) do
    :tuist
    |> Application.app_dir("priv/bazel_migrations/agent_prompt.md")
    |> File.read!()
    |> String.replace("{{skill_dir}}", workspace.skill)
    |> String.replace("{{cmake_root}}", reference["cmake_root"] || ".")
    |> String.replace("{{work_dir}}", workspace.work)
    |> String.replace("{{ctest_total}}", to_string(reference["ctest_total"] || 0))
  end

  # The agent's workspace only reports its changes; whether Tuist accepts them
  # is decided here, and the accepted files are stored on the row, the only
  # copy validation and the pull request use.
  defp collect(executor, workspace, migration, deadline) do
    with {:ok, migration} <-
           pipeline(executor, workspace, migration, "collect", "Tuist couldn't read the agent's changes.",
             env: [{"ZTB_BASE_SHA", migration.base_sha}],
             deadline: deadline
           ),
         {:ok, json} <- executor.read_file(workspace, Path.join(workspace.work, "changes.json")),
         {:ok, changes} <- JSON.decode(json) do
      accept(migration, changes)
    else
      :still_running ->
        :still_running

      {:error, %BazelMigration{}, _} = error ->
        error

      _ ->
        {:error, BazelMigrations.put_step(migration, "migrate", "fail"), "Tuist couldn't read the agent's changes."}
    end
  end

  defp accept(migration, changes) do
    count = changes |> Map.get("changed") |> then(&if(is_map(&1), do: map_size(&1), else: 0))

    case Deliverable.check(changes, secrets(migration)) do
      {:ok, files} ->
        binary = Deliverable.encode(files)

        migration =
          migration
          |> BazelMigrations.update(
            deliverable: binary,
            deliverable_sha256: Base.encode16(:crypto.hash(:sha256, binary), case: :lower)
          )
          |> BazelMigrations.put_step("migrate", "pass", %{"agent" => "done", "files" => count, "source_edits" => 0})

        {:ok, migration}

      {:error, reason, detail} ->
        detail = Map.merge(%{"agent" => "done", "files" => count, "reason" => to_string(reason)}, detail)
        {:error, BazelMigrations.put_step(migration, "migrate", "fail", detail), rejection(reason)}
    end
  end

  # The agent ran with the user's ChatGPT token; it must not end up in a file.
  defp secrets(migration) do
    case ChatGPT.connection(Accounts.get_user_by_id(migration.user_id)) do
      nil -> []
      connection -> [connection.access_token, connection.refresh_token]
    end
  end

  defp rejection(:source_edits), do: "The agent changed files other than Bazel build files."
  defp rejection(:no_changes), do: "The agent added no Bazel files."
  defp rejection(:credential), do: "The agent's files contain a credential, so Tuist discarded them."
  defp rejection(:unsafe), do: "The agent's files run code outside Bazel's sandbox, which Tuist doesn't validate."
  defp rejection(_), do: "Tuist couldn't accept the agent's files."

  defp ensure_project(%BazelMigration{project_id: id} = migration) when not is_nil(id), do: {:ok, migration}

  # The run only ever uses a project it created: the project and the row's
  # reference to it are written together, and an existing project, which
  # `BazelMigrations.start/3` already refused, fails the run unless this run
  # created it in a job that died before it saw the result.
  defp ensure_project(migration) do
    {:ok, account} = Accounts.get_account_by_id(migration.account_id)

    fn ->
      case Projects.create_project(%{name: migration.project_name, account: account}, build_system: :bazel) do
        {:ok, project} -> BazelMigrations.update(migration, project_id: project.id)
        {:error, _} -> Repo.rollback(:not_created)
      end
    end
    |> Repo.transaction()
    |> case do
      {:ok, migration} ->
        {:ok, migration}

      {:error, _} ->
        case BazelMigrations.get!(migration.id) do
          %{project_id: id} = current when not is_nil(id) -> {:ok, current}
          _ -> {:error, migration, "Tuist couldn't create the project #{migration.project_name}."}
        end
    end
  end

  # A second workspace the agent never touched: a fresh checkout of the
  # consented commit, a fresh skill and the pipeline Tuist ships, plus only
  # the files the row holds.
  defp validate(executor, migration, deadline) do
    with {:ok, workspace, sha} <- executor.prepare(migration, :validation, deadline: deadline),
         true <- sha == migration.base_sha || {:error, :unexpected_commit},
         :ok <- executor.write_file(workspace, Path.join(workspace.work, "migration.json"), migration.deliverable) do
      pipeline(executor, workspace, migration, "validate", @failed_check,
        env: [{"ZTB_BASE_SHA", migration.base_sha} | cache_env(migration)],
        deadline: deadline
      )
    else
      {:error, :still_running} ->
        :still_running

      {:error, reason} ->
        Logger.warning("Bazel migration #{migration.id} couldn't prepare validation: #{inspect(reason)}")
        {:error, migration, @failed_check}
    end
  end

  # The validation's cache credential is the requesting user's, narrowed to
  # the one project, and outlives the longest validation (90 minutes).
  defp cache_env(migration) do
    {:ok, account} = Accounts.get_account_by_id(migration.account_id)
    user = Accounts.get_user_by_id(migration.user_id)

    {:ok, token, _claims} =
      Tuist.Cache.issue_cache_token(user, scope: "#{account.name}/#{migration.project_name}", ttl: 6000)

    [
      {"ZTB_REMOTE_CACHE", BazelMigrations.remote_cache()},
      {"ZTB_INSTANCE_NAME", migration.project_name},
      {"ZTB_REMOTE_HEADERS", "x-tuist-account-handle=#{account.name}\nAuthorization=Bearer #{token}"}
    ]
  end

  defp pipeline(executor, workspace, migration, command, failure, opts) do
    parent = self()

    on_line = fn line ->
      with "ZTB " <> json <- line, {:ok, event} <- JSON.decode(json), do: send(parent, {:ztb, event})
    end

    task =
      Task.async(fn ->
        executor.run(
          workspace,
          ["python3", Path.join(workspace.work, "pipeline.py"), command, workspace.repo, workspace.work],
          env: [{"ZTB_SKILL_DIR", workspace.skill} | Keyword.get(opts, :env, [])] ++ BazelMigrations.pipeline_env(),
          on_line: on_line,
          timeout_ms: to_timeout(minute: 90),
          deadline: Keyword.get(opts, :deadline)
        )
      end)

    {result, migration} = follow(task, migration)

    case result do
      {:ok, 0} -> {:ok, migration}
      {:error, :still_running} -> :still_running
      _ -> {:error, migration, failure}
    end
  end

  # `on_line` sends from the task before the task replies, so every progress
  # line arrives before the result.
  defp follow(%Task{ref: ref} = task, migration) do
    receive do
      {:ztb, %{"step" => step, "state" => state} = event} when is_binary(step) ->
        migration = BazelMigrations.get!(migration.id)

        migration =
          if step in BazelMigration.steps() and step != "migrate",
            do: BazelMigrations.put_step(migration, step, state, Map.drop(event, ["step", "state"])),
            else: migration

        follow(task, migration)

      {^ref, result} ->
        Process.demonitor(ref, [:flush])
        {result, BazelMigrations.get!(migration.id)}
    end
  end
end
