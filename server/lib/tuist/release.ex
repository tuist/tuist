defmodule Tuist.Release do
  @moduledoc ~S"""
  Used for executing DB release tasks when run in production without Mix
  installed.
  """
  import Ecto.Query, only: [from: 2]

  alias Ecto.Adapters.SQL
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.CredentialRevocation
  alias Tuist.Accounts.Workers.CredentialRotationNoticeWorker
  alias Tuist.Billing.AirUsageNotifications
  alias Tuist.ClickHouseCapabilities
  alias Tuist.Environment
  alias Tuist.IngestRepo
  alias Tuist.Ops.Database
  alias Tuist.Repo
  alias Tuist.Runners.CacheVolumes
  alias Tuist.Runners.Workers.BackfillWorkflowJobsWorker
  alias Tuist.Sandboxes.Archives
  alias Tuist.Tests.Coverage
  alias Tuist.Tests.Workers.RunSelectionsBackfillWorker
  alias Tuist.Vault.Reencryption

  require Logger

  @app :tuist
  @processor_write_tables ~w(
    oban_jobs
    oban_peers
    test_case_run_flaky_corrections
    bazel_test_invocations
    bazel_test_results
    bazel_test_summaries
    snapshot_builds
    snapshot_images
    snapshot_commits
    clickhouse_inserts
    coverage_receipts
    coverage_reports
  )
  @processor_read_tables ~w(
    accounts
    projects
    automation_alerts
    webhook_endpoints
    feature_flags
    coverage_commits
    git_repositories
    git_refs
    git_commits
    git_commit_parents
    recent_shard_plans
  )
  @swift_registry_sync_write_tables ~w(oban_jobs oban_peers)
  @grafana_query_log_view "grafana_query_log"
  # What the macOS xcresult processors write and read in ClickHouse: one test
  # run's rows, its coverage, and the history ingestion compares them with.
  # They parse customer-uploaded bundles on internet-facing Mac minis, so a
  # credential taken from one must not reach other tables, drop or alter
  # anything, or manage users. The materialized views on these tables fill
  # their targets without the inserting user's grants, so the targets need
  # none. ClickHouse accepts a grant on a table that does not exist, so
  # `Tuist.ReleaseXcresultClickHouseTest` checks every name against the schema.
  @xcresult_clickhouse_insert_tables ~w(
    coverage_file_layouts coverage_files coverage_run_files coverage_runs
    shard_runs shard_test_reports test_case_events test_case_failures
    test_case_run_arguments test_case_run_attachments
    test_case_run_crash_reports test_case_run_repetitions test_case_runs
    test_cases test_module_runs test_run_destinations test_run_errors
    test_run_stress_candidates test_runs test_suite_runs
  )
  @xcresult_clickhouse_select_tables ~w(
    coverage_file_layouts coverage_files coverage_run_files coverage_runs
    shard_plans shard_runs test_case_branch_presence test_case_current_states
    test_case_events test_case_runs test_case_runs_by_commit test_cases
    test_run_destinations test_runs
  )

  # Exact column allowlist for the Grafana role behind the "Tuist Product Usage"
  # dashboard, runner cache warm-rate alert and runner lifecycle incident queries.
  # Column-level rather than table-level because application data sits next to a
  # secret in the same row: table-level SELECT would hand the dashboard's
  # credential — the one we store in Grafana Cloud — `users.encrypted_password`,
  # `projects.slack_webhook_url`, `accounts.s3_secret_access_key`, and
  # `organizations.oauth2_encrypted_client_secret`. `users` is the clearest case:
  # the dashboard needs only the signup timestamp. The runner cache volume
  # columns leave out the account, repository and pod the rows belong to.
  #
  # Adding a column to a panel or rule is a deliberate change here, not something
  # a Grafana edit widens silently. Keep in sync with
  # infra/cnpg/tuist-grafana-ro-grants.sql (a test asserts this).
  @grafana_read_columns [
    # Whether custom image builds work at all, without whose they are or what they ran.
    {"account_image_builds", ~w(state build_error finished_at)},
    {"accounts", ~w(id name billing_email organization_id user_id)},
    {"bundles", ~w(project_id inserted_at git_ref)},
    {"organizations", ~w(id created_at)},
    {"previews", ~w(project_id inserted_at)},
    {"projects", ~w(id name account_id created_at build_system)},
    {"roles", ~w(id resource_id resource_type)},
    {"runner_cache_volume_uses", ~w(volume_id base_generation warm attached_at)},
    {"runner_cache_volumes", ~w(id key platform)},
    # Admission uses live claims and limits; historical limit-held exclusions
    # use sessions overlapping enqueue-to-executor-claim, not deleted claims.
    # Exclude repository/branch metadata, execution_identity and outbox payloads.
    {"runner_claims",
     ~w(pod_name workflow_job_id account_id fleet_name site claimed_at platform vcpus memory_gb lifecycle_state
        runner_name executed_workflow_job_id pod_missing_since)},
    {"runner_concurrency_limits", ~w(account_id platform vcpus memory_gb updated_at)},
    {"runner_sessions",
     ~w(id account_id workflow_job_id executed_workflow_job_id fleet_name platform vcpus memory_gb started_at ended_at
        job_started_at job_ended_at pod_name runner_name node_name)},
    {"runner_workflow_jobs",
     ~w(workflow_job_id account_id fleet_name status conclusion platform vcpus memory_gb enqueued_at claimed_at
        executor_claimed_at started_at completed_at pod_name runner_name executed_workflow_job_id)},
    {"subscriptions", ~w(account_id status)},
    {"users", ~w(created_at)},
    {"users_roles", ~w(user_id role_id)}
  ]

  def migrate do
    load_app()

    Logger.info("Migrating with a pool of size of #{:tuist |> Application.get_env(Repo) |> Keyword.get(:pool_size)}")

    assert_supported_clickhouse_version()

    for repo <- repos() do
      {:ok, _, _} =
        Ecto.Migrator.with_repo(repo, fn repo ->
          ensure_database_schema(repo)
          Ecto.Migrator.run(repo, :up, all: true)
          assert_all_migrations_up(repo)
          grant_runtime_role(repo)
          grant_processor_role(repo)
          grant_swift_registry_sync_role(repo)
          grant_grafana_role(repo)
          grant_atlas_read_role(repo)
          reconcile_ops_clickhouse(repo)
          reconcile_grafana_clickhouse(repo)
          reconcile_xcresult_clickhouse(repo)
        end)
    end
  end

  # A migration that brings the VM down instead of raising (an exit signal from a
  # linked process, say) leaves `Ecto.Migrator.run/3` looking like it succeeded,
  # so the deploy would report success and boot against a half-migrated database.
  # Fail loudly instead of trusting the run's return value.
  defp assert_all_migrations_up(repo) do
    pending =
      repo
      |> Ecto.Migrator.migrations()
      |> Enum.filter(fn {status, _version, _name} -> status == :down end)

    if !Enum.empty?(pending) do
      versions = Enum.map_join(pending, ", ", fn {_status, version, _name} -> version end)

      raise "Migrations are still pending for #{inspect(repo)} after migrating: #{versions}"
    end
  end

  @doc """
  Sets the coverage tables' time-to-live to the retention now configured
  (`TUIST_COVERAGE_FILE_RETENTION_DAYS`, `TUIST_COVERAGE_COMMIT_RETENTION_DAYS`).
  The tables take it when they are created, so a change made afterwards only
  applies once this runs:

      bin/tuist eval "Tuist.Release.apply_coverage_retention()"
  """
  def apply_coverage_retention do
    load_app()

    {:ok, _, _} =
      Ecto.Migrator.with_repo(IngestRepo, fn _repo ->
        for {table, days} <- Coverage.apply_retention() do
          Logger.info("#{table}: rows expire after #{days} days")
        end
      end)

    :ok
  end

  @doc """
  Writes the coverage file deltas of every complete commit whose runs' rows
  are still kept (`Tuist.Tests.Coverage.Deltas.backfill/1`), for one project
  or every project, each ref's oldest commit first. The migration that
  ships the tables queues it on its own
  (`Tuist.Tests.Coverage.Workers.DeltaBackfillWorker`); this runs it again
  by hand. It reads through the application's repositories and caches, so
  it runs on a live node, and repeating it rewrites nothing that is current:

      bin/tuist rpc "Tuist.Release.backfill_coverage_deltas()"
      bin/tuist rpc "Tuist.Release.backfill_coverage_deltas(<project id>)"
  """
  def backfill_coverage_deltas(project_id \\ nil) do
    counts =
      case project_id && Tuist.Projects.get_project_by_id(project_id) do
        nil when is_nil(project_id) -> Coverage.Deltas.backfill_all()
        nil -> %{}
        project -> %{project.id => Coverage.Deltas.backfill(project)}
      end

    for {id, %{written: written, unavailable: unavailable}} <- counts do
      Logger.info("Coverage deltas of project #{id}: #{written} commits written, #{unavailable} without their runs' rows")
    end

    counts
  end

  @doc """
  Queues the backfill of `test_run_selections`, the per-run test selection
  effectiveness the dashboards read
  (`Tuist.Tests.Workers.RunSelectionsBackfillWorker`), for one project or
  every project with runs to fill. The migration that ships the table queues
  it on its own; this queues it again, on a live node. Repeating it rewrites
  each run's row with the same counts:

      bin/tuist rpc "Tuist.Release.backfill_test_run_selections()"
      bin/tuist rpc "Tuist.Release.backfill_test_run_selections(<project id>)"
  """
  def backfill_test_run_selections(project_id \\ nil) do
    args = if project_id, do: %{project_ids: [project_id]}, else: %{}
    {:ok, _job} = args |> RunSelectionsBackfillWorker.new() |> Oban.insert()
    :ok
  end

  @doc """
  Brings runner jobs that predate `runner_workflow_jobs` into it from
  ClickHouse (`Tuist.Runners.Workers.BackfillWorkflowJobsWorker`). The
  migration that ships the worker queues it on its own; this runs it
  again by hand, on a live node, and rewrites nothing that is current:

      bin/tuist rpc "Tuist.Release.backfill_runner_workflow_jobs()"
  """
  def backfill_runner_workflow_jobs do
    %{inserted: inserted, archive_markers: archive_markers} = BackfillWorkflowJobsWorker.backfill(1_000)
    Logger.info("Backfilled #{inserted} runner lifecycle rows and #{archive_markers} archive markers")
  end

  @doc """
  Moves one archived sandbox's in-rack archive to its account's storage,
  such as one under the retired Garage store's ID, which the periodic
  offload never moves. Run it once per sandbox, one at a time:

      bin/tuist rpc 'Tuist.Release.sandbox_archive_offload("<sandbox id>")'

  The copy is read back and checked against the recorded size and SHA-256
  before the row switches to it; the rack copy is deleted two hours later.
  Raises, so the command exits nonzero, unless the row switched.
  """
  def sandbox_archive_offload(sandbox_id) when is_binary(sandbox_id) do
    case Archives.offload_archive(sandbox_id) do
      :ok -> IO.puts("#{sandbox_id}: moved to account storage; the rack copy is deleted in two hours")
      other -> raise "#{sandbox_id} was not moved: #{inspect(other)}"
    end
  end

  @doc """
  The sandbox drain check before a Linux runner box's Machine is deleted:
  lists the sandboxes the box still holds and queues the next archive, on a
  live node:

      bin/tuist rpc 'Tuist.Release.sandbox_node_drain("<node>")'

  Cordoning the Node starts the drain (`Tuist.Sandboxes.Archives.node_drain/2`).
  Raises, so the command exits nonzero, until no sandbox but errored ones is
  left; rerun it until it passes. A turn that does not end moves too with
  `pause_turns: true`, which pauses it with its memory:

      bin/tuist rpc 'Tuist.Release.sandbox_node_drain("<node>", pause_turns: true)'
  """
  def sandbox_node_drain(node_name, opts \\ []) when is_binary(node_name) do
    drain = Archives.node_drain(node_name, opts)

    if !drain.reclaiming,
      do: IO.puts("#{node_name} is not reclaimed by CI: cordon the Node; nothing is archived until it is.")

    if !drain.archive_tier,
      do: IO.puts("The archive tier is off (TUIST_SANDBOX_ARCHIVE_AFTER_HOURS): paused sandboxes cannot leave the node.")

    Enum.each(drain.sandboxes, fn sandbox ->
      IO.puts(
        Enum.join(
          [
            sandbox.state,
            sandbox.id,
            "account=#{sandbox.account}",
            "orb=#{sandbox.amp_orb_id || "-"}",
            "in_turn=#{not is_nil(sandbox.residency_work_id)}",
            "paused_at=#{sandbox.paused_at || "-"}",
            "uploading=#{sandbox.uploading}",
            "last_archive_attempt=#{sandbox.archive_attempted_at || "-"}"
          ],
          " "
        )
      )
    end)

    if drain.reclaiming, do: print_failed_archives(drain.sandboxes)

    left = Enum.count(drain.sandboxes, &(&1.state != :error))

    if drain.drained do
      IO.puts("DRAINED: #{node_name} holds no sandbox to archive; its Machine can be deleted.")
    else
      raise "#{node_name} still holds #{left} sandbox(es) to archive; rerun the check."
    end
  end

  # A failed archive backs its sandbox off for a few minutes while the next
  # one moves; a row that keeps failing never leaves the node on its own.
  defp print_failed_archives(sandboxes) do
    failed = Enum.count(sandboxes, &(&1.state == :paused and not &1.uploading and not is_nil(&1.archive_attempted_at)))

    if failed > 0,
      do:
        IO.puts(
          "#{failed} paused sandbox(es) failed their last archive and are retried after a backoff: " <>
            "server logs \"sandboxes: could not move a sandbox off a node CI reclaims\" give the reason."
        )
  end

  @doc """
  Clears an account's runner cache volume, the same clear as
  **Runners → Volumes**:

      bin/tuist eval 'Tuist.Release.clear_runner_cache_volume(<account id>, "<volume id>")'

  Clearing schedules the deletion of the volume's saved master as an Oban job,
  and an `eval` node runs no Oban, so this starts an instance that only inserts
  jobs; the server's nodes run them. Raises when the account has no such volume.
  """
  def clear_runner_cache_volume(account_id, volume_id) do
    Application.load(@app)

    {:ok, result, _apps} =
      Ecto.Migrator.with_repo(Repo, fn _repo ->
        with_insert_only_oban(fn -> CacheVolumes.delete(account_id, volume_id) end)
      end)

    case result do
      {:ok, volume} ->
        Logger.info(
          "Cleared runner cache volume #{volume.id} (#{volume.key}) of account #{account_id}, now at generation #{volume.generation}"
        )

        {:ok, volume}

      {:error, :not_found} ->
        raise "Account #{account_id} has no runner cache volume #{inspect(volume_id)}"
    end
  end

  @doc """
  Revokes customer-facing credentials in bulk
  (`Tuist.Accounts.CredentialRevocation`), for everyone or for one account,
  on a live node so connected dashboards are disconnected too:

      bin/tuist rpc 'Tuist.Release.revoke_credentials(<account id>)'
      bin/tuist rpc 'Tuist.Release.revoke_credentials(:everything)'

  Follow it with `send_credential_rotation_notice/2` so admins know to create
  new tokens.
  """
  def revoke_credentials(:everything) do
    counts = CredentialRevocation.revoke_everything()
    Logger.warning("Revoked every customer credential: #{inspect(counts)}")
    counts
  end

  def revoke_credentials(account_id) when is_integer(account_id) do
    case CredentialRevocation.revoke_account(account_id) do
      {:ok, counts} ->
        Logger.warning("Revoked the credentials of account #{account_id}: #{inspect(counts)}")
        counts

      {:error, :not_found} ->
        raise "No account #{account_id}"
    end
  end

  @doc """
  Emails the admins of one account, or of every account (personal accounts
  reach their owner), a credential rotation notice
  (`Tuist.Accounts.Workers.CredentialRotationNoticeWorker`), on a live node:

      bin/tuist rpc 'Tuist.Release.send_credential_rotation_notice(<account id>, kind: :revoked)'
      bin/tuist rpc 'Tuist.Release.send_credential_rotation_notice(:everything, kind: :rotate, details_url: "https://...")'

  `kind` is `:revoked` after `revoke_credentials/1`, or `:rotate` to ask
  admins to rotate them. `notice_id` names the sending: pass the one a run
  returned to resume it without emailing anyone twice. Returns how many
  notices it queued, not counting those an earlier run already queued.
  """
  def send_credential_rotation_notice(scope, opts) do
    kind = Keyword.fetch!(opts, :kind)
    true = kind in [:revoked, :rotate]
    notice_id = Keyword.get_lazy(opts, :notice_id, &Ecto.UUID.generate/0)
    args = %{notice_id: notice_id, kind: kind, details_url: Keyword.get(opts, :details_url)}

    queued =
      case scope do
        :everything ->
          queue_rotation_notices_from(0, args, 0)

        account_id when is_integer(account_id) ->
          queue_rotation_notices(Repo.all(from(a in Account, where: a.id == ^account_id)), args)
      end

    Logger.info("Queued #{queued} credential rotation notices for notice #{notice_id}")
    %{notice_id: notice_id, queued: queued}
  end

  defp queue_rotation_notices_from(after_id, args, queued) do
    accounts = Repo.all(from(a in Account, where: a.id > ^after_id, order_by: a.id, limit: 500))

    case accounts do
      [] -> queued
      _ -> queue_rotation_notices_from(List.last(accounts).id, args, queued + queue_rotation_notices(accounts, args))
    end
  end

  defp queue_rotation_notices(accounts, args) do
    accounts
    |> Enum.flat_map(fn account ->
      account
      |> AirUsageNotifications.recipients()
      |> Enum.reject(&(is_nil(&1) or not &1.active))
      |> Enum.uniq_by(& &1.id)
      |> Enum.map(&CredentialRotationNoticeWorker.new(Map.merge(args, %{account_id: account.id, user_id: &1.id})))
    end)
    # One insert per job, because uniqueness, which makes a resumed sending
    # skip the notices already queued, is not enforced by `Oban.insert_all/1`.
    |> Enum.count(fn changeset -> match?({:ok, %Oban.Job{conflict?: false}}, Oban.insert(changeset)) end)
  end

  @doc """
  Re-encrypts every stored `Tuist.Vault.Binary` value, and the ciphertexts
  `Tuist.Vault.Reencryption` lists in tables without a schema and in object
  storage, under `key_id`, which must already be the current encryption key
  (`TUIST_SECRET_KEY_ENCRYPTION_CURRENT_KEY`) on every node:

      bin/tuist eval 'Tuist.Release.reencrypt_vault("<key id>")'

  It works in bounded batches and skips values already under the key, so
  rerun it after an interruption. Raises, so the command exits nonzero, when
  a value could not be decrypted with any configured key; drop a retired key
  only after a run passes, and after the Oban jobs queued before the key
  change have run, since some carry values encrypted with `Tuist.Vault`.
  Options: `batch_size` (default 500).
  """
  def reencrypt_vault(key_id, opts \\ []) when is_binary(key_id) do
    Application.load(@app)

    {:ok, counts, _apps} =
      Ecto.Migrator.with_repo(Repo, fn _repo ->
        with_vault(fn -> with_object_storage(fn -> Reencryption.run(key_id, opts) end) end)
      end)

    failed = for {field, %{failed: failed}} <- counts, failed != 0, do: "#{field} (#{failed})"

    if failed != [] do
      raise "Some values could not be re-encrypted: #{Enum.join(failed, ", ")}. Keep the retired keys."
    end

    counts
  end

  defp with_vault(fun) do
    if Process.whereis(Tuist.Vault) do
      fun.()
    else
      {:ok, pid} = Tuist.Vault.start_link()

      try do
        fun.()
      after
        GenServer.stop(pid)
      end
    end
  end

  defp with_object_storage(fun) do
    if Process.whereis(Tuist.Finch) || Environment.object_storage_provider() != :s3 do
      fun.()
    else
      {:ok, _} = Application.ensure_all_started([:ex_aws, :req])

      {endpoint, pool} =
        TuistCommon.FinchPools.s3_pool(
          endpoint: Environment.s3_endpoint(),
          size: Environment.s3_pool_size(),
          count: 1,
          protocols: Environment.s3_protocols(),
          use_ipv6: Environment.use_ipv6?() in ~w(true 1),
          ca_cert_pem: Environment.s3_ca_cert_pem()
        )

      {:ok, pid} = Finch.start_link(name: Tuist.Finch, pools: %{endpoint => pool})

      try do
        fun.()
      after
        Supervisor.stop(pid)
      end
    end
  end

  defp with_insert_only_oban(fun) do
    {:ok, _} = Application.ensure_all_started(:oban)

    if Oban.whereis(Oban) do
      fun.()
    else
      config =
        @app
        |> Application.fetch_env!(Oban)
        |> Keyword.merge(queues: false, plugins: false, peer: false)

      {:ok, pid} = Oban.start_link(config)

      try do
        fun.()
      after
        Supervisor.stop(pid)
      end
    end
  end

  def seed do
    Application.load(@app)

    # Disable the web server and PromEx so seeding doesn't bind ports.
    # This allows running the seed while a dev server is already running.
    endpoint_config = Application.get_env(@app, TuistWeb.Endpoint, [])
    Application.put_env(@app, TuistWeb.Endpoint, Keyword.put(endpoint_config, :server, false))

    promex_config = Application.get_env(@app, Tuist.PromEx, [])
    Application.put_env(@app, Tuist.PromEx, Keyword.put(promex_config, :disabled, true))

    {:ok, _} = Application.ensure_all_started(@app)

    seed_script = Application.app_dir(@app, "priv/repo/seeds.exs")
    Code.eval_file(seed_script)

    # The full app is running (Oban, etc.) so the BEAM won't exit on its own.
    System.halt(0)
  end

  def rollback do
    load_app()
    version = "ROLLBACK_VERSION" |> System.fetch_env!() |> String.to_integer()

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
    end
  end

  def rollback(repo, version) do
    load_app()

    {:ok, _, _} =
      Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to_exclusive: version))
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    # We don't need more than a connection to run migrations
    System.put_env("TUIST_DATABASE_POOL_SIZE", "1")
    migration_database_url = use_migration_database_url()

    Application.load(@app)

    configure_migration_database_url(migration_database_url)
  end

  defp use_migration_database_url do
    case Environment.migration_database_url() do
      url when is_binary(url) and url != "" ->
        System.put_env("DATABASE_URL", url)
        url

      _ ->
        nil
    end
  end

  defp configure_migration_database_url(nil), do: :ok

  defp configure_migration_database_url(url) do
    config = Application.fetch_env!(@app, Repo)

    # Release migrations run through Ecto.Migrator.with_repo/3, which starts
    # the Repo from application config and does not accept a separate URL.
    # Mutate the loaded Repo config so migrations can use the owner URL even
    # when the runtime DATABASE_URL points at a narrower web role.
    Application.put_env(
      @app,
      Repo,
      Keyword.merge(config, Environment.database_config_from_url(url))
    )
  end

  # Ahead of the migration loop rather than inside it: `repos/0` migrates Postgres
  # first, so checking per-repo would only reject a below-floor ClickHouse after
  # Postgres had already migrated.
  defp assert_supported_clickhouse_version do
    if IngestRepo in repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(IngestRepo, &ClickHouseCapabilities.assert_supported_version!/1)
    end
  end

  defp ensure_database_schema(repo) when repo == Repo do
    if Environment.default_database_schema?() do
      :ok
    else
      schema = Environment.quote_postgres_identifier(Environment.database_schema())
      SQL.query!(repo, "CREATE SCHEMA IF NOT EXISTS #{schema}", [])
    end
  end

  defp ensure_database_schema(_repo), do: :ok

  defp reconcile_ops_clickhouse(repo) when repo == IngestRepo do
    reconcile_clickhouse_identity(
      repo,
      Environment.ops_clickhouse_username(),
      Environment.ops_clickhouse_password(),
      Environment.ops_clickhouse_role(),
      &ops_clickhouse_reconciliation_queries/4
    )
  end

  defp reconcile_ops_clickhouse(_repo), do: :ok

  defp reconcile_grafana_clickhouse(repo) when repo == IngestRepo do
    role = Environment.grafana_clickhouse_role()

    if is_binary(role) and role != "" do
      ensure_grafana_query_log_view(repo)
    end

    reconcile_clickhouse_identity(
      repo,
      Environment.grafana_clickhouse_username(),
      Environment.grafana_clickhouse_password(),
      role,
      &grafana_clickhouse_reconciliation_queries/4
    )
  end

  defp reconcile_grafana_clickhouse(_repo), do: :ok

  defp reconcile_xcresult_clickhouse(repo) when repo == IngestRepo do
    reconcile_clickhouse_identity(
      repo,
      Environment.xcresult_clickhouse_username(),
      Environment.xcresult_clickhouse_password(),
      Environment.xcresult_clickhouse_role(),
      &xcresult_clickhouse_reconciliation_queries/4
    )
  end

  defp reconcile_xcresult_clickhouse(_repo), do: :ok

  # Querying another replica needs the `REMOTE` grant, which the Grafana
  # identity does not have, so this view reads every replica's query log with
  # its definer's rights instead. The `default` cluster comes from the server's
  # configuration, which a replica reads only when it restarts, after this
  # pre-upgrade migration. A server without one skips the view until a later
  # migrate; the view resolves the cluster when it is read, so one created
  # before the restart covers every replica after it.
  defp ensure_grafana_query_log_view(repo) do
    %{rows: rows} = repo.query!("SELECT 1 FROM system.clusters WHERE cluster = 'default' LIMIT 1", [], log: false)

    if rows == [] do
      Logger.info("Skipping the #{@grafana_query_log_view} view: this server has no `default` cluster yet.")
    else
      database = repo.config() |> Keyword.fetch!(:database) |> to_string()
      repo.query!(grafana_query_log_view_statement(database), [], log: false)
    end
  end

  @doc false
  def grafana_query_log_view_statement(database) do
    database = quote_clickhouse_identifier!(database, "ClickHouse database")

    """
    CREATE OR REPLACE VIEW #{database}.#{@grafana_query_log_view}
    DEFINER = default SQL SECURITY DEFINER
    AS SELECT
      hostName() AS replica,
      event_time,
      user,
      type,
      exception_code,
      query_duration_ms,
      normalized_query_hash,
      query,
      http_user_agent
    FROM clusterAllReplicas('default', system.query_log)
    WHERE event_time >= now() - INTERVAL 1 DAY
      AND is_initial_query
      AND type IN ('QueryFinish', 'ExceptionBeforeStart', 'ExceptionWhileProcessing')
    """
  end

  defp reconcile_clickhouse_identity(repo, username, password, role, reconciliation_queries) do
    if Enum.all?([username, password, role], &(is_binary(&1) and &1 != "")) do
      database = repo.config() |> Keyword.fetch!(:database) |> to_string()
      password_hash = :sha256 |> :crypto.hash(password) |> Base.encode16(case: :lower)

      {setup_queries, assignment_queries} =
        database
        |> reconciliation_queries.(username, role, password_hash)
        |> Enum.split(-2)

      Enum.each(setup_queries, &run_clickhouse_access_query(repo, &1))
      revoke_unexpected_clickhouse_roles(repo, username, role)
      Enum.each(assignment_queries, &run_clickhouse_access_query(repo, &1))
    end

    :ok
  end

  defp revoke_unexpected_clickhouse_roles(repo, username, expected_role) do
    result =
      repo.query!(
        """
        SELECT granted_role_name
        FROM system.role_grants
        WHERE user_name = {username:String}
          AND granted_role_name != {expected_role:String}
        """,
        %{"username" => username, "expected_role" => expected_role},
        log: false
      )

    Enum.each(result.rows, fn [role] ->
      role = quote_clickhouse_identifier!(role, "granted ClickHouse role")
      username = quote_clickhouse_identifier!(username, "ClickHouse username")
      run_clickhouse_access_query(repo, {"REVOKE #{role} FROM #{username}", []})
    end)
  end

  defp run_clickhouse_access_query(repo, {statement, params}) do
    repo.query!(statement, params, log: false)
  end

  @doc false
  def ops_clickhouse_reconciliation_queries(database, username, role, password_hash) do
    database = quote_clickhouse_identifier!(database, "ClickHouse database")
    username = quote_clickhouse_identifier!(username, "TUIST_OPS_CLICKHOUSE_USERNAME")
    role = quote_clickhouse_identifier!(role, "TUIST_OPS_CLICKHOUSE_ROLE")
    password_hash = validate_clickhouse_password_hash!(password_hash)

    # Mode 2 still rejects writes but permits client-supplied query settings.
    # The bounds below prevent callers from raising or disabling resource limits.
    readonly_clickhouse_identity_queries(
      username,
      role,
      password_hash,
      """
      ALTER ROLE #{role} SETTINGS
        readonly = 2,
        max_execution_time = 10 MIN 1 MAX 10,
        max_memory_usage = 1073741824 MIN 1 MAX 1073741824,
        max_rows_to_read = 100000000 MIN 1 MAX 100000000,
        max_bytes_to_read = 5000000000 MIN 1 MAX 5000000000,
        max_result_rows = 10001 MIN 1 MAX 10001,
        max_result_bytes = 5242880 MIN 1 MAX 5242880,
        max_block_size = 10001 MIN 1 MAX 10001,
        max_threads = 2 MIN 1 MAX 2
      """,
      ["#{database}.*", "system.tables", "system.columns"],
      ["#{database}.#{@grafana_query_log_view}"]
    )
  end

  @doc false
  def grafana_clickhouse_reconciliation_queries(database, username, role, password_hash) do
    database = quote_clickhouse_identifier!(database, "ClickHouse database")
    username = quote_clickhouse_identifier!(username, "TUIST_GRAFANA_CLICKHOUSE_USERNAME")
    role = quote_clickhouse_identifier!(role, "TUIST_GRAFANA_CLICKHOUSE_ROLE")
    password_hash = validate_clickhouse_password_hash!(password_hash)

    # Dashboards and alert rules aggregate over weeks of builds, so the bounds
    # are wider than the ops role's, but still capped so a panel cannot take the
    # memory or cores the application's own queries need. The slow-query
    # alert reads every replica's query log through the `grafana_query_log`
    # view, which the database grant covers on the replica it reaches. The
    # other replicas run their part as this role rather than as the view's
    # definer, so it also reads `system.query_log` itself.
    readonly_clickhouse_identity_queries(
      username,
      role,
      password_hash,
      """
      ALTER ROLE #{role} SETTINGS
        readonly = 2,
        max_execution_time = 60 MIN 1 MAX 120,
        max_memory_usage = 8589934592 MIN 1 MAX 8589934592,
        max_threads = 8 MIN 1 MAX 8
      """,
      ["#{database}.*", "system.tables", "system.columns", "system.query_log"]
    )
  end

  @doc false
  def xcresult_clickhouse_reconciliation_queries(database, username, role, password_hash) do
    database = quote_clickhouse_identifier!(database, "ClickHouse database")
    username = quote_clickhouse_identifier!(username, "TUIST_XCRESULT_CLICKHOUSE_USERNAME")
    role = quote_clickhouse_identifier!(role, "TUIST_XCRESULT_CLICKHOUSE_ROLE")
    password_hash = validate_clickhouse_password_hash!(password_hash)

    # `system.clusters` tells the coverage writer whether to ask for a quorum.
    [
      {"CREATE ROLE IF NOT EXISTS #{role}", []},
      {"REVOKE ALL ON *.* FROM #{role}", []}
    ] ++
      Enum.map(@xcresult_clickhouse_insert_tables, &{"GRANT INSERT ON #{database}.#{&1} TO #{role}", []}) ++
      Enum.map(@xcresult_clickhouse_select_tables, &{"GRANT SELECT ON #{database}.#{&1} TO #{role}", []}) ++
      [{"GRANT SELECT ON system.clusters TO #{role}", []}] ++
      clickhouse_user_queries(username, role, password_hash)
  end

  defp readonly_clickhouse_identity_queries(username, role, password_hash, role_settings, readable, unreadable \\ []) do
    [
      {"CREATE ROLE IF NOT EXISTS #{role}", []},
      {"REVOKE ALL ON *.* FROM #{role}", []},
      {role_settings, []}
    ] ++
      Enum.map(readable, &{"GRANT SELECT ON #{&1} TO #{role}", []}) ++
      Enum.map(unreadable, &{"REVOKE SELECT ON #{&1} FROM #{role}", []}) ++
      clickhouse_user_queries(username, role, password_hash)
  end

  defp clickhouse_user_queries(username, role, password_hash) do
    [
      {
        """
        CREATE USER IF NOT EXISTS #{username}
        IDENTIFIED WITH sha256_hash BY '#{password_hash}'
        """,
        []
      },
      {
        """
        ALTER USER #{username}
        IDENTIFIED WITH sha256_hash BY '#{password_hash}'
        """,
        []
      },
      {"REVOKE ALL ON *.* FROM #{username}", []},
      {"GRANT #{role} TO #{username}", []},
      {"ALTER USER #{username} DEFAULT ROLE #{role}", []}
    ]
  end

  defp quote_clickhouse_identifier!(identifier, source) do
    identifier = to_string(identifier)

    if Regex.match?(~r/\A[a-zA-Z_][a-zA-Z0-9_]*\z/, identifier) do
      "`#{identifier}`"
    else
      raise "#{source} must be a valid ClickHouse identifier, got: #{inspect(identifier)}"
    end
  end

  defp validate_clickhouse_password_hash!(password_hash) do
    if Regex.match?(~r/\A[0-9a-f]{64}\z/, password_hash) do
      password_hash
    else
      raise "ClickHouse password hash must be a lowercase SHA-256 hash"
    end
  end

  defp grant_runtime_role(repo) when repo == Repo do
    case Environment.database_runtime_role() do
      role when is_binary(role) and role != "" ->
        do_grant_runtime_role(repo, role)

      _ ->
        :ok
    end
  end

  defp grant_runtime_role(_repo), do: :ok

  defp do_grant_runtime_role(repo, role) do
    Environment.validate_postgres_identifier!(role, "TUIST_DATABASE_RUNTIME_ROLE")

    role = Environment.quote_postgres_identifier(role)
    database = repo.config() |> Keyword.fetch!(:database) |> Environment.quote_postgres_identifier()
    schema = Environment.database_schema()
    quoted_schema = Environment.quote_postgres_identifier(schema)

    Enum.each(
      [
        "REVOKE CREATE ON SCHEMA #{quoted_schema} FROM PUBLIC",
        "REVOKE CREATE ON DATABASE #{database} FROM PUBLIC",
        "GRANT CONNECT ON DATABASE #{database} TO #{role}",
        "GRANT USAGE ON SCHEMA #{quoted_schema} TO #{role}",
        "REVOKE CREATE ON SCHEMA #{quoted_schema} FROM #{role}",
        "GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA #{quoted_schema} TO #{role}",
        "GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA #{quoted_schema} TO #{role}",
        grant_execute_on_owned_functions(schema, role),
        "REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER ON TABLE " <>
          "#{quoted_schema}.schema_migrations FROM #{role}",
        "GRANT SELECT ON TABLE #{quoted_schema}.schema_migrations TO #{role}",
        "ALTER DEFAULT PRIVILEGES IN SCHEMA #{quoted_schema} GRANT SELECT, INSERT, UPDATE, DELETE " <>
          "ON TABLES TO #{role}",
        "ALTER DEFAULT PRIVILEGES IN SCHEMA #{quoted_schema} GRANT USAGE, SELECT ON SEQUENCES TO #{role}",
        "ALTER DEFAULT PRIVILEGES IN SCHEMA #{quoted_schema} GRANT EXECUTE ON FUNCTIONS TO #{role}"
      ],
      &SQL.query!(repo, &1, [])
    )
  end

  # The processor role (the macOS xcresult processor and the in-cluster
  # build processor connect as it) runs the Oban ingestion path, which
  # touches a small, explicitly enumerated set of tables. Applying its
  # per-table grants here — as the schema owner, on every migrate — keeps
  # them in lockstep with schema changes instead of drifting behind the
  # manual `infra/cnpg/tuist-processor-grants.sql` runbook. That drift is
  # exactly what let new tables reach the ingestion path ungranted — first
  # `webhook_endpoints` (test_case.created dispatch), then `automation_alerts`
  # (flaky-alert enqueue) one table further down — each raising `42501`
  # mid-run and discarding the job into partial data. Gated on
  # TUIST_DATABASE_PROCESSOR_ROLE, which the chart
  # sets only for managed CNPG migration Jobs, so self-hosted and non-CNPG
  # deployments leave the role untouched.
  defp grant_processor_role(repo) when repo == Repo do
    case Environment.database_processor_role() do
      role when is_binary(role) and role != "" ->
        do_grant_processor_role(repo, role)

      _ ->
        :ok
    end
  end

  defp grant_processor_role(_repo), do: :ok

  defp do_grant_processor_role(repo, role) do
    Environment.validate_postgres_identifier!(role, "TUIST_DATABASE_PROCESSOR_ROLE")

    role = Environment.quote_postgres_identifier(role)
    database = repo.config() |> Keyword.fetch!(:database) |> Environment.quote_postgres_identifier()
    quoted_schema = Environment.quote_postgres_identifier(Environment.database_schema())

    {:ok, :ok} =
      repo.transaction(fn ->
        Enum.each(
          processor_role_grant_statements(role, database, quoted_schema),
          &SQL.query!(repo, &1, [])
        )

        :ok
      end)
  end

  @doc false
  def processor_role_grant_statements(role, database, quoted_schema) do
    write_tables = qualify_tables(quoted_schema, @processor_write_tables)
    read_tables = qualify_tables(quoted_schema, @processor_read_tables)

    # Deny by default: strip every table privilege first, then re-grant only
    # the enumerated surface. A table dropped from the list, or granted out of
    # band, cannot linger. `REVOKE … ON ALL TABLES` only warns (never errors)
    # on tables this role can't revoke, and every GRANT targets a table this
    # migration role owns, so none can hit the permission-denied abort a
    # blanket `GRANT … ON ALL` would.
    [
      "REVOKE ALL ON ALL TABLES IN SCHEMA #{quoted_schema} FROM #{role}",
      # Table-level REVOKE does not remove column-level privileges.
      "REVOKE ALL (compressed, state, error, updated_at) ON TABLE #{quoted_schema}.bazel_profile_uploads FROM #{role}",
      "REVOKE ALL (account_id, event_name, project_id, refresh_before) ON TABLE #{quoted_schema}.mcp_event_subscriptions FROM #{role}",
      "GRANT CONNECT ON DATABASE #{database} TO #{role}",
      "GRANT USAGE ON SCHEMA #{quoted_schema} TO #{role}",
      "GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE #{write_tables} TO #{role}",
      "GRANT USAGE, SELECT ON SEQUENCE #{quoted_schema}.oban_jobs_id_seq TO #{role}",
      "GRANT SELECT ON TABLE #{read_tables} TO #{role}",
      "GRANT SELECT, UPDATE (compressed, state, error, updated_at) ON TABLE #{quoted_schema}.bazel_profile_uploads TO #{role}",
      # Event publishing only checks whether an agent is subscribed and records
      # fan-out dedup keys. Columns, not the table, so callback URLs and signing
      # secrets stay out of reach.
      "GRANT SELECT (account_id, event_name, project_id, refresh_before) ON TABLE #{quoted_schema}.mcp_event_subscriptions TO #{role}",
      "GRANT SELECT, INSERT ON TABLE #{quoted_schema}.mcp_event_job_keys TO #{role}",
      # Build ingestion reserves an id it cannot find stored yet.
      "GRANT SELECT, INSERT ON TABLE #{quoted_schema}.idempotent_requests TO #{role}"
    ]
  end

  # The swift_registry_sync worker (TUIST_MODE=swift_registry_sync) only
  # touches Oban: it consumes :swift_registry_sync and inserts
  # :swift_registry_release jobs, everything else lives in S3. So its grant
  # is a strict subset of the processor's — the Oban tables, no
  # accounts/projects reads. Applied here on every migrate, as the schema
  # owner, so enabling swiftRegistrySync carries its own grants instead of
  # the drift-prone manual `infra/cnpg/tuist-swift-registry-sync-grants.sql`
  # runbook.
  defp grant_swift_registry_sync_role(repo) when repo == Repo do
    case Environment.database_swift_registry_sync_role() do
      role when is_binary(role) and role != "" ->
        do_grant_swift_registry_sync_role(repo, role)

      _ ->
        :ok
    end
  end

  defp grant_swift_registry_sync_role(_repo), do: :ok

  defp do_grant_swift_registry_sync_role(repo, role) do
    Environment.validate_postgres_identifier!(role, "TUIST_DATABASE_SWIFT_REGISTRY_SYNC_ROLE")

    role = Environment.quote_postgres_identifier(role)
    database = repo.config() |> Keyword.fetch!(:database) |> Environment.quote_postgres_identifier()
    quoted_schema = Environment.quote_postgres_identifier(Environment.database_schema())

    {:ok, :ok} =
      repo.transaction(fn ->
        Enum.each(
          swift_registry_sync_role_grant_statements(role, database, quoted_schema),
          &SQL.query!(repo, &1, [])
        )

        :ok
      end)
  end

  # Column-level SELECTs for the Grafana dashboard role. Gated on
  # TUIST_DATABASE_GRAFANA_ROLE, which the chart sets only for managed CNPG
  # migration Jobs, so self-hosted and non-CNPG deployments leave the role
  # untouched. Applied on every migrate so the allowlist tracks the schema
  # declaratively rather than drifting behind a manual psql runbook — the
  # `.sql` file is only a bootstrap/restore fallback.
  defp grant_grafana_role(repo) when repo == Repo do
    case Environment.database_grafana_role() do
      role when is_binary(role) and role != "" ->
        do_grant_grafana_role(repo, role)

      _ ->
        :ok
    end
  end

  defp grant_grafana_role(_repo), do: :ok

  defp do_grant_grafana_role(repo, role) do
    Environment.validate_postgres_identifier!(role, "TUIST_DATABASE_GRAFANA_ROLE")

    # CloudNativePG creates this role from the Cluster CR, which Helm applies
    # only after this pre-upgrade migration Job. On the deploy that first
    # introduces the role it therefore does not exist yet: skip the grants
    # rather than aborting the migration (which, under --rollback-on-failure,
    # would roll the release back before CNPG ever creates the role). The next
    # migrate, once the role exists, applies them.
    if role_exists?(repo, role) do
      quoted_role = Environment.quote_postgres_identifier(role)
      database = repo.config() |> Keyword.fetch!(:database) |> Environment.quote_postgres_identifier()
      quoted_schema = Environment.quote_postgres_identifier(Environment.database_schema())

      {:ok, :ok} =
        repo.transaction(fn ->
          Enum.each(
            grafana_role_grant_statements(quoted_role, database, quoted_schema),
            &SQL.query!(repo, &1, [])
          )

          :ok
        end)
    else
      Logger.info(
        "Skipping Grafana role grants: role #{inspect(role)} does not exist yet " <>
          "(CloudNativePG creates it after this migration hook)."
      )

      :ok
    end
  end

  defp role_exists?(repo, role) do
    %{rows: rows} = SQL.query!(repo, "SELECT 1 FROM pg_roles WHERE rolname = $1", [role])
    rows != []
  end

  @doc false
  def grafana_role_grant_statements(role, database, quoted_schema) do
    column_grants =
      Enum.map(@grafana_read_columns, fn {table, columns} ->
        "GRANT SELECT (#{Enum.join(columns, ", ")}) ON #{quoted_schema}.#{table} TO #{role}"
      end)

    [
      # Revoking table privileges also drops the column privileges on that table,
      # so this resets the role to zero before re-granting. That makes the
      # allowlist authoritative: dropping a column here actually removes access
      # on the next migrate instead of leaving a stale grant behind.
      "REVOKE ALL ON ALL TABLES IN SCHEMA #{quoted_schema} FROM #{role}",
      "GRANT CONNECT ON DATABASE #{database} TO #{role}",
      "GRANT USAGE ON SCHEMA #{quoted_schema} TO #{role}"
    ] ++
      column_grants ++
      [
        # Unlike pg_read_all_data, a table added by a future migration must not
        # silently become readable by a credential a third party holds.
        "ALTER DEFAULT PRIVILEGES IN SCHEMA #{quoted_schema} REVOKE ALL ON TABLES FROM #{role}"
      ]
  end

  # The Atlas SQL runner logs in as TUIST_ATLAS_DB_READONLY_ROLE and runs
  # whatever SELECT Atlas sends, so the role may read every column except the
  # credentials the table preview redacts (`Tuist.Ops.Database.secret_column?/2`):
  # OAuth access and refresh tokens, device codes, password and token digests,
  # client secrets. Re-derived on every migrate, so a table or column added
  # since is covered by the same rule. Skipped while the role does not exist.
  defp grant_atlas_read_role(repo) when repo == Repo do
    case Environment.atlas_db_readonly_role() do
      role when is_binary(role) ->
        Environment.validate_postgres_identifier!(role, "TUIST_ATLAS_DB_READONLY_ROLE")

        if role_exists?(repo, role) do
          database = repo.config() |> Keyword.fetch!(:database) |> Environment.quote_postgres_identifier()
          schema = Environment.database_schema()

          {:ok, :ok} =
            repo.transaction(fn ->
              repo
              |> atlas_read_role_grant_statements(Environment.quote_postgres_identifier(role), database, schema)
              |> Enum.each(&SQL.query!(repo, &1, []))

              :ok
            end)
        else
          Logger.info(
            "Skipping Atlas read role grants: role #{inspect(role)} does not exist yet " <>
              "(CloudNativePG creates it after this migration hook)."
          )
        end

      _ ->
        :ok
    end

    :ok
  end

  defp grant_atlas_read_role(_repo), do: :ok

  @doc false
  def atlas_read_role_grant_statements(repo, role, database, schema) do
    quoted_schema = Environment.quote_postgres_identifier(schema)

    %{rows: rows} =
      SQL.query!(
        repo,
        """
        SELECT c.table_name, c.column_name, c.data_type
        FROM information_schema.columns c
        JOIN information_schema.tables t
          ON t.table_schema = c.table_schema AND t.table_name = c.table_name
        -- Tables only: a view reads with its owner's rights, so granting one
        -- could expose a credential under a harmless column name.
        WHERE c.table_schema = $1 AND t.table_type = 'BASE TABLE'
        ORDER BY c.table_name, c.ordinal_position
        """,
        [schema]
      )

    table_grants =
      rows
      |> Enum.group_by(fn [table, _, _] -> table end, fn [_, name, type] -> %{"name" => name, "type" => type} end)
      |> Enum.flat_map(fn {table, columns} ->
        readable = Enum.reject(columns, &Database.secret_column?(table, &1))
        quoted_table = "#{quoted_schema}.#{Environment.quote_postgres_identifier(table)}"

        cond do
          readable == [] ->
            []

          length(readable) == length(columns) ->
            ["GRANT SELECT ON #{quoted_table} TO #{role}"]

          true ->
            names = Enum.map_join(readable, ", ", &Environment.quote_postgres_identifier(&1["name"]))
            ["GRANT SELECT (#{names}) ON #{quoted_table} TO #{role}"]
        end
      end)

    [
      # Also drops column privileges, so a column that became a credential
      # since the last migrate loses its grant.
      "REVOKE ALL ON ALL TABLES IN SCHEMA #{quoted_schema} FROM #{role}",
      "GRANT CONNECT ON DATABASE #{database} TO #{role}",
      "GRANT USAGE ON SCHEMA #{quoted_schema} TO #{role}"
    ] ++ table_grants
  end

  @doc false
  def swift_registry_sync_role_grant_statements(role, database, quoted_schema) do
    write_tables = qualify_tables(quoted_schema, @swift_registry_sync_write_tables)

    [
      "REVOKE ALL ON ALL TABLES IN SCHEMA #{quoted_schema} FROM #{role}",
      "GRANT CONNECT ON DATABASE #{database} TO #{role}",
      "GRANT USAGE ON SCHEMA #{quoted_schema} TO #{role}",
      "GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE #{write_tables} TO #{role}",
      "GRANT USAGE, SELECT ON SEQUENCE #{quoted_schema}.oban_jobs_id_seq TO #{role}"
    ]
  end

  defp qualify_tables(quoted_schema, tables) do
    Enum.map_join(tables, ", ", &"#{quoted_schema}.#{&1}")
  end

  # `GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA <schema>` requires the
  # migration role to own every function in the schema, and aborts the
  # whole statement otherwise. The CNPG PgBouncer pooler installs a
  # superuser-owned `user_search` auth function into public, so a blanket
  # grant can fail with `permission denied for function user_search`.
  # Grant only on functions the migration role owns; `ALTER DEFAULT
  # PRIVILEGES` above already covers functions the role creates later.
  defp grant_execute_on_owned_functions(schema, role) do
    """
    DO $tuist_grant$
    DECLARE
      function_signature text;
    BEGIN
      FOR function_signature IN
        SELECT format(
          '%I.%I(%s)', n.nspname, p.proname,
          pg_catalog.pg_get_function_identity_arguments(p.oid)
        )
        FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = '#{schema}'
          AND p.prokind <> 'p'
          AND p.proowner = current_user::regrole
      LOOP
        EXECUTE 'GRANT EXECUTE ON FUNCTION ' || function_signature || ' TO #{role}';
      END LOOP;
    END
    $tuist_grant$;
    """
  end
end
