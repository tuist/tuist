defmodule Tuist.Shards do
  @moduledoc """
  Context module for test sharding.

  Handles creating shard plans, computing shard assignments using
  historical timing data, and managing the upload/download of test bundles.
  """

  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Builds
  alias Tuist.ClickHouseRepo
  alias Tuist.FeatureFlags
  alias Tuist.IngestRepo
  alias Tuist.Projects.Project
  alias Tuist.Repo
  alias Tuist.Shards.BinPacker
  alias Tuist.Shards.RecentShardPlan
  alias Tuist.Shards.ShardPlan
  alias Tuist.Shards.ShardPlanModule
  alias Tuist.Shards.ShardPlanTestSuite
  alias Tuist.Shards.Storage, as: ShardStorage
  alias Tuist.Storage
  alias Tuist.TestImpactAnalysis
  alias Tuist.Tests.Test
  alias Tuist.Tests.TestModuleRun

  @default_module_duration_ms 30_000
  @default_suite_duration_ms 5_000
  @timing_lookback_days 30
  @suite_inventory_runs 5
  @timing_quantile 0.90
  @min_parallelism_factor 0.5
  @max_parallelism_factor 16.0
  @max_suite_parallelism_factor 256.0
  @concurrency_shard_runs 50
  @parallelism_module_runs 20
  # A module run whose suites' summed durations reach no more than this multiple of its wall clock ran
  # them one after another.
  @serial_concurrency_max 1.5
  @mode_module_runs 5
  @nested_jvm_class_regex ~r/^(?<class>[\p{L}_][\p{L}\p{N}_.]*)\$[\p{L}\p{N}_$]+$/u
  # The created plan, or `{:error, :selection_unavailable}` when its impact run
  # can't be read yet (`plan_inputs/3`), which the client should retry.
  def create_shard_plan(%Project{} = project, params, opts \\ []) do
    case plan_inputs(project, params) do
      {:error, :selection_unavailable} = error -> error
      inputs -> create_shard_plan(project, params, inputs, opts)
    end
  end

  defp create_shard_plan(project, params, inputs, opts) do
    reference = Map.fetch!(params, :reference)
    {granularity, units, concurrency, timing_data, test_impact_run_id, parallelism} = inputs

    units_with_durations =
      units
      |> assign_durations(timing_data, granularity)
      |> fold_nested_classes(granularity)
      |> scale_by_module_parallelism(project, granularity, parallelism)

    units_with_modes = with_execution_modes(units_with_durations, params, concurrency)

    shard_count =
      units_with_modes
      |> shard_count_units(concurrency)
      |> BinPacker.determine_shard_count(
        min: Map.get(params, :shard_min, 1),
        max: Map.get(params, :shard_max, 10),
        total: Map.get(params, :shard_total),
        max_duration: Map.get(params, :shard_max_duration)
      )

    assignment_shards =
      cond do
        granularity == "suite" -> BinPacker.pack(units_with_durations, shard_count, &suite_module/1)
        concurrency -> BinPacker.pack_concurrent(units_with_modes, shard_count, concurrency)
        true -> BinPacker.pack(units_with_durations, shard_count)
      end

    now = NaiveDateTime.utc_now()

    shard_assignments =
      Enum.map(assignment_shards, fn {index, shard_units, total} ->
        %{
          "index" => index,
          "test_targets" => Enum.map(shard_units, fn {name, _} -> name end),
          "estimated_duration_ms" => total
        }
      end)

    account = Repo.preload(project, :account).account

    attrs = %{
      id: Ecto.UUID.generate(),
      reference: reference,
      project_id: project.id,
      shard_count: shard_count,
      granularity: granularity,
      build_run_id: Map.get(params, :build_run_id),
      gradle_build_id: Map.get(params, :gradle_build_id),
      test_impact_run_id: test_impact_run_id,
      inserted_at: now,
      storage_target:
        ShardStorage.select(
          project,
          account,
          Keyword.get(opts, :runner_grant),
          Keyword.get(opts, :public_storage, false)
        ),
      reporting_version:
        if(FeatureFlags.immutable_shard_reports_enabled?(Repo.preload(project, :account)), do: 1, else: 0)
    }

    plan = %ShardPlan{} |> ShardPlan.create_changeset(attrs) |> Ecto.Changeset.apply_action!(:insert)

    {modules, suites} =
      shard_targets(plan, project.id, assignment_shards, granularity, now, module_inventory(params, units, granularity))

    assignments =
      JSON.encode!(%{
        modules: Enum.map(modules, &Map.delete(&1, :inserted_at)),
        test_suites: Enum.map(suites, &Map.delete(&1, :inserted_at))
      })

    plan = %{plan | assignments: assignments}

    recent = insert_recent_plan!(plan)

    # Best effort: when a ClickHouse insert visibly fails, the client gets an error and no job
    # should run this plan, so its Postgres copy goes too. A write that commits and then times
    # out, or a plan row whose assignment rows failed, still leaves the plan in ClickHouse.
    plan =
      try do
        {:ok, plan} = IngestRepo.insert(plan)
        if modules != [], do: IngestRepo.insert_all(ShardPlanModule, modules)
        if suites != [], do: IngestRepo.insert_all(ShardPlanTestSuite, suites)
        plan
      rescue
        error ->
          {_deleted, _} = Repo.delete_all(from(r in RecentShardPlan, where: r.plan_id == ^recent.plan_id))
          reraise error, __STACKTRACE__
      end

    :telemetry.execute(
      [:tuist, :shards, :plan, :created],
      %{count: 1},
      ShardStorage.telemetry_tags(plan.storage_target, account, Keyword.get(opts, :runner_grant))
    )

    %{
      plan: plan,
      shard_count: shard_count,
      shard_assignments: shard_assignments
    }
  end

  # A plan for an impact run that selected tests distributes the suites with
  # selected tests, priced by those tests' durations, at suite granularity. An
  # impact run that fell back plans as without one but keeps the run, so its
  # shards report it.
  #
  # An impact run that can't be read (`Runs.shard_units/2`) fails the plan
  # with a retryable error: planning without it would run every test and
  # store the plan without its run, so its shards' coverage would read as a
  # full run. The runs request stored it in PostgreSQL before answering, so
  # there is no replica to wait for.
  #
  # A build system whose plans distribute a selection by module (Mix) sends
  # only the modules with something to run, so its plan balances them as
  # without one and keeps the run, and each shard reads the run's skip list.
  # It keeps a fallback too, whose shards read the run without a skip list.
  defp plan_inputs(project, params) do
    with run_id when is_binary(run_id) <- Map.get(params, :test_impact_run_id),
         {:ok, selection} <- TestImpactAnalysis.Runs.shard_units(project.id, run_id) do
      case selection do
        %{granularity: "module"} ->
          project |> default_plan_inputs(params) |> put_elem(4, run_id)

        %{durations: durations} ->
          units = durations |> Map.keys() |> Enum.sort() |> reject_skipped_suites(project, params)
          # The selection prices tests by their averages over every run, which carry no execution
          # mode, so only the concurrency they are divided by follows the mode the plan's runs take.
          modules = units |> Enum.map(&suite_module/1) |> Enum.uniq()
          history = fetch_module_parallelism(project, modules, plan_branches(project, params))
          factors = for {module, %{factor: factor}} when is_number(factor) <- history, into: %{}, do: {module, factor}
          {"suite", units, nil, durations, run_id, factors}
      end
    else
      {:error, :unavailable} -> {:error, :selection_unavailable}
      {:error, :not_selected} -> project |> default_plan_inputs(params) |> put_elem(4, params.test_impact_run_id)
      _ -> default_plan_inputs(project, params)
    end
  end

  defp default_plan_inputs(project, params) do
    granularity = Map.get(params, :granularity, "module")

    case granularity do
      "suite" ->
        plan_branches = plan_branches(project, params)
        branches = suite_inventory_branches(project, plan_branches)
        units = resolve_units(project, params, granularity, branches)
        history = fetch_module_parallelism(project, units |> Enum.map(&suite_module/1) |> Enum.uniq(), plan_branches)
        modes = for {module, %{mode: mode}} when is_binary(mode) <- history, into: %{}, do: {module, mode}
        timing_data = fetch_timing_data(project, granularity, units, :p90, branches, modes)
        factors = for {module, %{factor: factor}} when is_number(factor) <- history, into: %{}, do: {module, factor}
        {granularity, units, nil, timing_data, nil, factors}

      _ ->
        units = resolve_units(project, params, granularity, [])
        concurrency = module_concurrency(project, params, granularity, units)
        timing_data = fetch_timing_data(project, granularity, units, timing_estimate(concurrency), [], %{})
        {granularity, units, concurrency, timing_data, nil, nil}
    end
  end

  # Shards report right after they run, which can be seconds after the plan was created.
  def get_shard_plan(id) do
    recent =
      case Ecto.UUID.cast(id) do
        {:ok, id} -> Repo.get(RecentShardPlan, id)
        :error -> nil
      end

    case recent_shard_plan(recent) ||
           read_plan(fn -> IngestRepo.one(from(s in ShardPlan, where: s.id == ^id, limit: 1)) end) do
      nil -> {:error, :not_found}
      plan -> {:ok, plan}
    end
  end

  def start_upload(%Project{} = project, %Account{} = account, reference, artifact \\ nil, opts \\ []) do
    case upload_plan_id(project.id, reference) do
      nil -> {:error, :not_found}
      plan_id -> start_upload_for_plan_id(project, account, plan_id, artifact, opts)
    end
  end

  def start_upload_for_plan(%Project{} = project, %Account{} = account, %ShardPlan{} = plan, artifact \\ nil, opts \\ []) do
    start_upload_for_plan_id(project, account, plan.id, artifact, opts)
  end

  def start_upload_for_plan_id(%Project{} = project, %Account{} = account, plan_id, artifact \\ nil, opts \\ []) do
    with {:ok, actor} <- plan_storage(project, account, plan_id, opts) do
      Storage.multipart_start(artifact_object_key(account, project, plan_id, artifact), actor)
    end
  end

  def get_shard(%Project{} = project, %Account{} = account, reference, shard_index, opts \\ []) do
    case get_plan(project.id, reference) do
      nil ->
        {:error, :not_found}

      plan ->
        get_shard_for_plan(project, account, plan, shard_index, opts)
    end
  end

  def get_shard_for_plan_id(%Project{} = project, %Account{} = account, plan_id, shard_index, opts \\ []) do
    case get_plan_by_id(project.id, plan_id) do
      nil ->
        {:error, :not_found}

      plan ->
        get_shard_for_plan(project, account, plan, shard_index, opts)
    end
  end

  def complete_upload(
        %Project{} = project,
        %Account{} = account,
        reference,
        upload_id,
        parts,
        artifact \\ nil,
        opts \\ []
      ) do
    case upload_plan_id(project.id, reference) do
      nil -> {:error, :not_found}
      plan_id -> complete_upload_for_plan(project, account, plan_id, upload_id, parts, artifact, opts)
    end
  end

  def complete_upload_for_plan(
        %Project{} = project,
        %Account{} = account,
        plan_id,
        upload_id,
        parts,
        artifact \\ nil,
        opts \\ []
      ) do
    with {:ok, actor} <- plan_storage(project, account, plan_id, opts) do
      key = artifact_object_key(account, project, plan_id, artifact)

      # Clients replay a completion whose response they lost, for example while the shard store
      # restarts; the store then no longer knows the upload, but the object is there.
      result =
        case Storage.multipart_complete_upload(key, upload_id, parts, actor) do
          {:error, :multipart_upload_not_found} = error ->
            if Storage.object_exists?(key, actor), do: :ok, else: error

          result ->
            result
        end

      if result == :ok, do: record_upload_completed(project, account, plan_id, opts)
      result
    end
  end

  # Uploads start right after the plan is written, so its age when an artifact
  # completes bounds that artifact's upload time, comparably across stores.
  defp record_upload_completed(project, account, plan_id, opts) do
    with %{storage_target: target, inserted_at: %DateTime{} = inserted_at} <- upload_plan(project.id, plan_id) do
      :telemetry.execute(
        [:tuist, :shards, :upload, :completed],
        %{plan_age: DateTime.diff(DateTime.utc_now(), inserted_at, :millisecond)},
        ShardStorage.telemetry_tags(target, account, Keyword.get(opts, :runner_grant))
      )
    end
  end

  def generate_upload_url(
        %Project{} = project,
        %Account{} = account,
        reference,
        upload_id,
        part_number,
        artifact \\ nil,
        opts \\ []
      ) do
    case upload_plan_id(project.id, reference) do
      nil -> {:error, :not_found}
      plan_id -> generate_upload_url_for_plan(project, account, plan_id, upload_id, part_number, artifact, opts)
    end
  end

  def generate_upload_url_for_plan(
        %Project{} = project,
        %Account{} = account,
        plan_id,
        upload_id,
        part_number,
        artifact \\ nil,
        opts \\ []
      ) do
    with {:ok, actor} <- plan_storage(project, account, plan_id, opts) do
      url =
        Storage.multipart_generate_url(
          artifact_object_key(account, project, plan_id, artifact),
          upload_id,
          part_number,
          actor
        )

      {:ok, url}
    end
  end

  # Uploads start right after the plan is written, before every ClickHouse replica has it. Only
  # projects that can route to explicit storage need the plan's target; the rest always use
  # the account's storage.
  defp plan_storage(project, account, plan_id, opts) do
    if ShardStorage.routable?(project) do
      case upload_plan(project.id, plan_id) do
        nil -> {:error, :not_found}
        plan -> ShardStorage.resolve_for_request(plan, account, Keyword.get(opts, :runner_grant))
      end
    else
      {:ok, account}
    end
  end

  # Postgres keeps a copy of a new plan, assignments included, until every ClickHouse replica
  # has it: uploads follow creation within a second and shards start as soon as the uploads
  # finish, while replicas have lagged minutes behind. Plans older than a day fall back to
  # ClickHouse. A reference resolves to its latest plan, as in `get_plan/2`.
  defp insert_recent_plan!(plan) do
    Repo.insert!(%RecentShardPlan{
      plan_id: plan.id,
      project_id: plan.project_id,
      reference: plan.reference,
      storage_target: plan.storage_target,
      inserted_at: DateTime.from_naive!(plan.inserted_at, "Etc/UTC"),
      shard_count: plan.shard_count,
      granularity: plan.granularity,
      assignments: plan.assignments,
      reporting_version: plan.reporting_version,
      build_run_id: plan.build_run_id,
      gradle_build_id: plan.gradle_build_id,
      test_impact_run_id: plan.test_impact_run_id
    })
  end

  # Rows written before the plan fields were added have no assignments and are read from
  # ClickHouse instead. An empty manifest would make `preload_assignments/2` read the
  # replicated assignment tables, so it falls back too.
  defp recent_shard_plan(%RecentShardPlan{assignments: assignments} = recent)
       when is_binary(assignments) and assignments != "" do
    %ShardPlan{
      id: recent.plan_id,
      reference: recent.reference,
      project_id: recent.project_id,
      shard_count: recent.shard_count,
      granularity: recent.granularity,
      build_run_id: recent.build_run_id,
      gradle_build_id: recent.gradle_build_id,
      inserted_at: DateTime.to_naive(recent.inserted_at),
      reporting_version: recent.reporting_version,
      assignments: assignments,
      storage_target: recent.storage_target,
      test_impact_run_id: recent.test_impact_run_id
    }
  end

  defp recent_shard_plan(_recent), do: nil

  defp upload_plan_id(project_id, reference) do
    recent_plan_id =
      Repo.one(
        from(r in RecentShardPlan,
          where: r.project_id == ^project_id and r.reference == ^reference,
          order_by: [desc: r.inserted_at],
          limit: 1,
          select: r.plan_id
        )
      )

    with nil <- recent_plan_id,
         %ShardPlan{id: plan_id} <- get_plan(project_id, reference) do
      plan_id
    end
  end

  defp upload_plan(project_id, plan_id) do
    with {:ok, plan_id} <- Ecto.UUID.cast(plan_id),
         %{} = plan <-
           Repo.one(
             from(r in RecentShardPlan,
               where: r.plan_id == ^plan_id and r.project_id == ^project_id,
               select: %{storage_target: r.storage_target, inserted_at: r.inserted_at}
             )
           ) do
      plan
    else
      _ ->
        case get_plan_by_id(project_id, plan_id) do
          nil -> nil
          plan -> %{storage_target: plan.storage_target, inserted_at: DateTime.from_naive!(plan.inserted_at, "Etc/UTC")}
        end
    end
  end

  # Each shard downloads only the products it needs: a single `shared` artifact (frameworks,
  # dylibs, the xctestrun, etc.) plus one per-module artifact for each module assigned to the
  # shard. Falls back to the legacy single per-plan bundle when split artifacts weren't uploaded.
  # Plans accept any module name (Mix names modules by file path), but uploads refuse one that isn't
  # a single key segment, so such a module has no artifact and its name must not reach a signed key.
  defp shard_download_urls(account, project, %{id: plan_id} = plan, modules, actor) do
    shared_key = artifact_object_key(account, project, plan_id, "shared")

    if (project.build_system == :xcode or plan.storage_target in [nil, ""]) and
         Storage.object_exists?(shared_key, actor) do
      shared_url = Storage.generate_download_url(shared_key, actor)

      module_urls =
        for module <- modules, Storage.valid_key_segment?(module) do
          Storage.generate_download_url(artifact_object_key(account, project, plan_id, "module:" <> module), actor)
        end

      {nil, [shared_url | module_urls]}
    else
      bundle_url = Storage.generate_download_url(bundle_object_key(account, project, plan_id), actor)
      {bundle_url, [bundle_url]}
    end
  end

  def plan_object_prefix(account, project, plan_id) do
    "#{account.id}/#{project.id}/shards/#{plan_id}/"
  end

  def bundle_object_key(account, project, plan_id) do
    plan_object_prefix(account, project, plan_id) <> "bundle.zip"
  end

  def artifact_object_key(account, project, plan_id, artifact) do
    prefix = plan_object_prefix(account, project, plan_id)

    case artifact do
      nil -> prefix <> "bundle.zip"
      "shared" -> prefix <> "shared.aar"
      "module:" <> module_name -> prefix <> "modules/#{module_name}.aar"
      _ -> prefix <> "bundle.zip"
    end
  end

  defp shard_targets(plan, project_id, shards, "module", now, _module_inventory) do
    rows =
      Enum.flat_map(shards, fn {index, shard_units, _total} ->
        Enum.map(shard_units, fn {name, duration} ->
          %{
            shard_plan_id: plan.id,
            project_id: project_id,
            shard_index: index,
            module_name: name,
            estimated_duration_ms: duration,
            inserted_at: now
          }
        end)
      end)

    {rows, []}
  end

  defp shard_targets(plan, project_id, shards, "suite", now, module_inventory) do
    suite_rows =
      Enum.flat_map(shards, fn {index, shard_units, _total} ->
        Enum.map(shard_units, fn {name, duration} ->
          {module_name, test_suite_name} =
            case String.split(name, "/", parts: 2) do
              [mod, suite] -> {mod, suite}
              [mod] -> {mod, mod}
            end

          %{
            shard_plan_id: plan.id,
            project_id: project_id,
            shard_index: index,
            module_name: module_name,
            test_suite_name: test_suite_name,
            estimated_duration_ms: duration,
            inserted_at: now
          }
        end)
      end)

    # Record the products each shard must download. Regular shards need only their assigned suites'
    # modules; the catch-all shard runs everything not skipped, so it downloads the full built-module
    # inventory (which includes targets that have no suite history and therefore no planned suites).
    {suite_download_modules(plan, project_id, shards, module_inventory, now), suite_rows}
  end

  defp suite_download_modules(plan, project_id, shards, module_inventory, now) do
    catch_all_index = plan.shard_count - 1

    rows =
      Enum.flat_map(shards, fn {index, shard_units, _total} ->
        modules =
          if index == catch_all_index do
            module_inventory
          else
            shard_units |> Enum.map(fn {name, _duration} -> suite_module(name) end) |> Enum.uniq()
          end

        Enum.map(modules, fn module_name ->
          %{
            shard_plan_id: plan.id,
            project_id: project_id,
            shard_index: index,
            module_name: module_name,
            estimated_duration_ms: 0,
            inserted_at: now
          }
        end)
      end)

    rows
  end

  defp fetch_shard_data(%ShardPlan{granularity: "module"} = plan, shard_index, _opts) do
    plan = preload_assignments(plan, :modules)

    modules =
      plan.modules
      |> Enum.filter(&(&1.shard_index == shard_index))
      |> Enum.map(& &1.module_name)

    if modules == [], do: nil, else: %{modules: modules, suites: %{}, skip: []}
  end

  defp fetch_shard_data(%ShardPlan{granularity: "suite"} = plan, shard_index, opts) do
    plan = preload_assignments(plan, [:test_suites, :modules])
    suite_catch_all? = Keyword.get(opts, :suite_catch_all?, false)

    results =
      plan.test_suites
      |> Enum.filter(&(&1.shard_index == shard_index))
      |> Enum.map(&{&1.module_name, &1.test_suite_name})

    # Each suite shard records the modules it must download (regular shards get their assigned
    # suites' modules; the catch-all gets the full built-module inventory, since it runs every
    # un-skipped target and the shared `.xctestrun` references them all).
    download_modules =
      plan.modules
      |> Enum.filter(&(&1.shard_index == shard_index))
      |> Enum.map(& &1.module_name)
      |> Enum.uniq()

    cond do
      shard_index < 0 or shard_index >= plan.shard_count ->
        nil

      suite_catch_all? and shard_index == plan.shard_count - 1 ->
        skip =
          plan.test_suites
          |> Enum.filter(&(&1.shard_index < shard_index))
          |> Enum.map(&"#{&1.module_name}/#{&1.test_suite_name}")

        %{
          modules: [],
          suites: %{},
          skip: skip,
          download_modules: download_modules_or(download_modules, all_suite_modules(plan))
        }

      results == [] ->
        if shard_index == plan.shard_count - 1 do
          %{
            modules: [],
            suites: %{},
            skip: [],
            download_modules: download_modules_or(download_modules, all_suite_modules(plan))
          }
        end

      true ->
        suites = Enum.group_by(results, fn {mod, _} -> mod end, fn {_, suite} -> suite end)
        modules = Map.keys(suites)
        %{modules: modules, suites: suites, skip: [], download_modules: download_modules_or(download_modules, modules)}
    end
  end

  # Plans created before per-shard download modules were recorded have no `shard_plan_modules` rows
  # for suite shards; fall back so a plan read across a deploy still downloads what it needs.
  defp download_modules_or([], fallback), do: fallback
  defp download_modules_or(download_modules, _fallback), do: download_modules

  defp all_suite_modules(plan), do: plan.test_suites |> Enum.map(& &1.module_name) |> Enum.uniq()

  defp get_plan(project_id, reference) do
    recent =
      Repo.one(
        from(r in RecentShardPlan,
          where: r.project_id == ^project_id and r.reference == ^reference,
          order_by: [desc: r.inserted_at],
          limit: 1
        )
      )

    # A newest copy without assignments (written by code that predates them) still names the
    # plan, so ClickHouse is read by its ID: a lagging replica could return an older plan for
    # the reference.
    case recent do
      nil ->
        read_plan(fn ->
          IngestRepo.one(
            from(s in ShardPlan,
              where: s.project_id == ^project_id,
              where: s.reference == ^reference,
              order_by: [desc: s.inserted_at],
              limit: 1
            )
          )
        end)

      recent ->
        recent_shard_plan(recent) || get_plan_by_id(project_id, recent.plan_id)
    end
  end

  defp get_plan_by_id(project_id, plan_id) do
    recent =
      case Ecto.UUID.cast(plan_id) do
        {:ok, plan_id} -> Repo.get_by(RecentShardPlan, plan_id: plan_id, project_id: project_id)
        :error -> nil
      end

    recent_shard_plan(recent) ||
      read_plan(fn ->
        IngestRepo.one(
          from(s in ShardPlan,
            where: s.project_id == ^project_id,
            where: s.id == ^plan_id,
            limit: 1
          )
        )
      end)
  end

  # A replica can see a plan before its separately inserted assignment rows. Keep reads atomic
  # whenever the plan carries its manifest, independently of its test-reporting contract.
  defp preload_assignments(%ShardPlan{assignments: assignments} = plan, _preloads) when assignments != "" do
    data = JSON.decode!(assignments)
    modules = Enum.map(data["modules"], &assignment_struct(ShardPlanModule, &1))
    suites = Enum.map(data["test_suites"], &assignment_struct(ShardPlanTestSuite, &1))
    %{plan | modules: modules, test_suites: suites}
  end

  defp preload_assignments(plan, preloads), do: read_plan(fn -> IngestRepo.preload(plan, preloads) end)

  defp assignment_struct(schema, attrs) do
    fields = Map.new(schema.__schema__(:fields), fn field -> {field, Map.get(attrs, Atom.to_string(field))} end)
    struct(schema, fields)
  end

  # The CLI uploads a plan's build seconds after creating it, so plans are read from the repository
  # that took the write.
  defp read_plan(fun), do: IngestRepo.with_retry(fun)

  defp get_shard_for_plan(project, account, plan, shard_index, opts) do
    case fetch_shard_data(plan, shard_index, opts) do
      nil ->
        {:error, :invalid_shard_index}

      %{modules: modules, suites: suites, skip: skip} = shard_data ->
        # The catch-all shard selects nothing via `-only-testing` (`modules` is empty) but must
        # still run every un-skipped target, so it downloads the plan's whole module inventory
        # rather than only its selection modules.
        download_modules = Map.get(shard_data, :download_modules, modules)

        with {:ok, actor} <- ShardStorage.resolve_for_request(plan, account, Keyword.get(opts, :runner_grant)) do
          {download_url, download_urls} = shard_download_urls(account, project, plan, download_modules, actor)

          shard = %{
            shard_plan_id: plan.id,
            modules: modules,
            suites: suites,
            skip: skip,
            download_url: download_url,
            download_urls: download_urls
          }

          {:ok, put_skipped_tests(shard, project, plan, shard_index, opts)}
        end
    end
  end

  # A shard of a plan for an impact run carries the run, which the shard
  # reports with its tests, and the tests selection skipped within what the
  # shard runs. The catch-all shard runs every suite the other shards don't
  # own, so its list also covers those suites. A plan that distributes it by
  # module gives every shard the run's whole skip list. Shards never ask the
  # server themselves, so each also carries the run's fallback reason and
  # the coverage scope its run policy chose, which the plan job's client got
  # from the runs request.
  defp put_skipped_tests(shard, _project, %ShardPlan{test_impact_run_id: nil}, _shard_index, _opts), do: shard

  defp put_skipped_tests(shard, project, plan, shard_index, opts) do
    shard
    |> put_impact_run(project, plan.test_impact_run_id)
    |> put_run_skips(project, plan, shard_index, opts)
  end

  defp put_impact_run(shard, project, run_id) do
    shard = Map.put(shard, :test_impact_run_id, run_id)

    case TestImpactAnalysis.Storage.get_run(project.id, run_id) do
      {:ok, run} ->
        shard
        |> put_present(:test_impact_fallback_reason, if(run.outcome == "fallback", do: run.reason))
        |> put_present(:coverage_scope, get_in(run.policy || %{}, ["coverage"]))

      {:error, :not_found} ->
        shard
    end
  end

  defp put_present(map, _key, value) when value in [nil, ""], do: map
  defp put_present(map, key, value), do: Map.put(map, key, value)

  defp put_run_skips(shard, project, %ShardPlan{granularity: "module"} = plan, _shard_index, _opts) do
    case TestImpactAnalysis.Runs.skipped_tests(project.id, plan.test_impact_run_id) do
      nil -> shard
      skipped_tests -> Map.put(shard, :skipped_tests, skipped_tests)
    end
  end

  defp put_run_skips(shard, project, plan, shard_index, opts) do
    plan = preload_assignments(plan, [:test_suites, :modules])
    {own, other} = Enum.split_with(plan.test_suites, &(&1.shard_index == shard_index))
    own = MapSet.new(own, &{&1.module_name, &1.test_suite_name})

    other =
      if Keyword.get(opts, :suite_catch_all?, false) and shard_index == plan.shard_count - 1,
        do: MapSet.new(other, &{&1.module_name, &1.test_suite_name})

    case TestImpactAnalysis.Runs.shard_skip(project.id, plan.test_impact_run_id, own, other) do
      nil -> shard
      skipped_tests -> Map.put(shard, :skipped_tests, skipped_tests)
    end
  end

  defp resolve_units(_project, params, "module", _branches), do: params_modules(params)

  # A client whose products limit a module to specific suites knows exactly what will run for it, so
  # those suites are used as given. Modules it selected nothing for are still resolved from history:
  # a selection usually covers part of a plan, and dropping the rest would hand whole modules to the
  # catch-all shard.
  #
  # Suites the products skip are then dropped from both. A skipped suite cannot run, so planning it
  # gives a shard work that executes nothing, and history is where that happens silently: a suite a
  # test plan disabled stays in the inventory until it ages out of the lookback window. Modules are
  # matched against the pre-skip selection, so a module whose every selected suite is skipped is not
  # resolved from history either: the products limit it to suites that no longer run, and history
  # would answer with ones outside that limit.
  defp resolve_units(project, params, "suite", branches) do
    selected = Map.get(params, :test_suites) || []
    selected_modules = MapSet.new(selected, &suite_module/1)
    unselected_modules = Enum.reject(params_modules(params), &MapSet.member?(selected_modules, &1))

    reject_skipped_suites(selected ++ latest_branch_suite_units(project, branches, unselected_modules), project, params)
  end

  # The Xcode CLI names a suite the products skip by its innermost name
  # (`Module/Inner`), while runs record a nested Swift Testing suite by its whole
  # path (`Module/Outer/Inner`), so a skip also takes out the nested suites with
  # that innermost name. One of them that wasn't skipped is left out of the plan
  # and runs in the catch-all shard.
  defp reject_skipped_suites(units, project, params) do
    case Map.get(params, :skipped_test_suites) || [] do
      [] ->
        units

      skipped ->
        skipped = MapSet.new(skipped)
        innermost? = project.build_system == :xcode

        Enum.reject(units, fn unit ->
          MapSet.member?(skipped, unit) or (innermost? and MapSet.member?(skipped, innermost_suite_unit(unit)))
        end)
    end
  end

  defp innermost_suite_unit(unit) do
    case String.split(unit, "/") do
      [module, _outer, _ | _] = parts -> "#{module}/#{List.last(parts)}"
      _ -> unit
    end
  end

  defp params_modules(params), do: Map.get(params, :modules) || []

  # The full set of test-target modules the plan covers, used to give the catch-all shard every
  # per-module product it needs to download. The client sends the deterministic `.xctestrun` module
  # universe; when it doesn't (e.g. a client-enumerated suite plan), derive it from the units so the
  # inventory still covers every module that has planned work.
  defp module_inventory(params, units, granularity) do
    case params_modules(params) do
      [_ | _] = modules -> Enum.uniq(modules)
      _ -> units |> Enum.map(&unit_module(&1, granularity)) |> Enum.uniq()
    end
  end

  defp unit_module(unit, "suite"), do: suite_module(unit)
  defp unit_module(unit, _granularity), do: unit

  defp latest_branch_suite_units(_project, _branches, []), do: []

  defp latest_branch_suite_units(project, branches, modules) do
    modules = Enum.uniq(modules)

    {units, unresolved} = suite_units(project, branches, modules, :excluded)

    # A run asked for a caller-supplied set of tests executed what it was given, not what the module
    # holds, so it can't stand in for the module's inventory. A module whose only history is such
    # runs still gets one: a partial inventory beats none, because what a plan misses lands on the
    # catch-all shard.
    {restricted_units, _} =
      if unresolved == [], do: {[], []}, else: suite_units(project, branches, unresolved, :included)

    Enum.uniq(units ++ restricted_units)
  end

  # Resolves each module against the preferred branches in order, then falls back to its most recent
  # CI runs on any branch. The preferred branches can come up empty for reasons that have nothing to
  # do with the module: a project that only runs tests on pull-request branches has no history on its
  # default branch, and the build run the branch is read from is written through an async ingestion
  # buffer, so it is usually still unflushed when the plan is created. Without the fallback every
  # module resolves no suites, and a plan with nothing to pack collapses to a single catch-all shard
  # that runs the whole suite serially. Returns the units it resolved and the modules it could not.
  defp suite_units(project, branches, modules, restricted_runs) do
    suites_by_branch_module = latest_branch_module_suite_units(project, branches, modules, restricted_runs)

    units_by_module =
      Map.new(modules, fn module ->
        {module, Enum.find_value(branches, fn branch -> Map.get(suites_by_branch_module, {branch, module}) end)}
      end)

    without_branch_history = for {module, nil} <- units_by_module, do: module
    any_branch_units = latest_module_suite_units(project, without_branch_history, restricted_runs)
    resolved_by_fallback = MapSet.new(any_branch_units, &suite_module/1)
    branch_units = units_by_module |> Map.values() |> Enum.reject(&is_nil/1) |> List.flatten()

    {branch_units ++ any_branch_units, Enum.reject(without_branch_history, &MapSet.member?(resolved_by_fallback, &1))}
  end

  # The branches the plan's tests are built from: the one the client names, then the build's.
  defp plan_branches(project, params) do
    [Map.get(params, :git_branch), build_run_git_branch(project, Map.get(params, :build_run_id))]
    |> Enum.reject(&blank?/1)
    |> Enum.uniq()
  end

  defp suite_inventory_branches(project, plan_branches) do
    (plan_branches ++ [project.default_branch])
    |> Enum.reject(&blank?/1)
    |> Enum.uniq()
  end

  defp build_run_git_branch(_project, nil), do: nil

  defp build_run_git_branch(project, build_run_id) do
    case Builds.get_build(build_run_id, project_id: project.id) do
      {:ok, build} -> build.git_branch
      {:error, :not_found} -> nil
    end
  end

  defp latest_branch_module_suite_units(_project, [], _modules, _restricted_runs), do: %{}
  defp latest_branch_module_suite_units(_project, _branches, [], _restricted_runs), do: %{}

  defp latest_branch_module_suite_units(project, branches, modules, restricted_runs) do
    query = """
    SELECT branch, module_name, name
    FROM (
      SELECT
        latest.branch AS branch,
        latest.module_name AS module_name,
        concat(mr.name, '/', sr.name) AS name
      FROM test_suite_runs AS sr
      INNER JOIN test_module_runs AS mr ON sr.test_module_run_id = mr.id
      INNER JOIN (
        #{recent_branch_module_runs_query(restricted_runs)}
      ) AS latest
        ON latest.test_run_id = sr.test_run_id
        AND latest.module_name = mr.name
        AND latest.branch = sr.git_branch
      WHERE sr.project_id = {project_id:Int64}
        AND sr.is_ci = true
        AND sr.git_branch IN {branches:Array(String)}
        AND sr.ran_at >= {cutoff:DateTime64(6)}
        AND mr.name IN {modules:Array(String)}
    )
    GROUP BY branch, module_name, name
    """

    {:ok, %{rows: rows}} =
      ClickHouseRepo.query(query, suite_inventory_params(project, modules, branches))

    Enum.group_by(
      rows,
      fn [branch, module_name, _name] -> {branch, module_name} end,
      fn [_branch, _module_name, name] -> name end
    )
  end

  # Suite inventory for modules that have no history on any of the preferred branches, taken from
  # each module's most recent CI runs regardless of branch. Suites that exist only on the branch
  # being built still run: they are absent from the plan, and the catch-all shard picks them up.
  defp latest_module_suite_units(_project, [], _restricted_runs), do: []

  defp latest_module_suite_units(project, modules, restricted_runs) do
    query = """
    SELECT name
    FROM (
      SELECT concat(mr.name, '/', sr.name) AS name
      FROM test_suite_runs AS sr
      INNER JOIN test_module_runs AS mr ON sr.test_module_run_id = mr.id
      INNER JOIN (
        #{recent_module_runs_query(restricted_runs)}
      ) AS latest
        ON latest.test_run_id = sr.test_run_id
        AND latest.module_name = mr.name
      WHERE sr.project_id = {project_id:Int64}
        AND sr.is_ci = true
        AND sr.ran_at >= {cutoff:DateTime64(6)}
        AND mr.name IN {modules:Array(String)}
    )
    GROUP BY name
    """

    {:ok, %{rows: rows}} = ClickHouseRepo.query(query, suite_inventory_params(project, modules))

    Enum.map(rows, fn [name] -> name end)
  end

  # A module's suites are spread across the test runs of the shards that executed them, and those
  # runs are uploaded as each shard finishes, and the catch-all shard, which carries every suite the
  # previous plan didn't know about, finishes last. Reading a single run therefore sees whatever
  # fraction of the module had been ingested when the plan was created, and the suites missing from
  # it are exactly the ones that were already unplanned, so they stay unplanned run after run.
  # Unioning the last few runs restores the module's full inventory, and also covers suites a
  # selective-testing run skipped. The bound keeps a deleted suite from lingering for the whole
  # timing lookback window.
  defp recent_branch_module_runs_query(restricted_runs) do
    """
    SELECT branch, module_name, test_run_id
    FROM (
      #{module_runs_by_recency_query("AND module_runs.git_branch IN {branches:Array(String)}", restricted_runs)}
      LIMIT {runs:UInt8} BY branch, module_name
    )
    """
  end

  defp recent_module_runs_query(restricted_runs) do
    """
    SELECT module_name, test_run_id
    FROM (
      #{module_runs_by_recency_query("", restricted_runs)}
      LIMIT {runs:UInt8} BY module_name
    )
    """
  end

  defp module_runs_by_recency_query(branch_filter, restricted_runs) do
    """
    SELECT
      module_runs.git_branch AS branch,
      module_runs.name AS module_name,
      module_runs.test_run_id AS test_run_id,
      max(module_runs.ran_at) AS ran_at
    FROM test_module_runs AS module_runs
    #{unrestricted_runs_join(restricted_runs)}
    WHERE module_runs.project_id = {project_id:Int64}
      AND module_runs.is_ci = true
      AND module_runs.test_run_id NOT IN (#{network_test_run_ids_sql()})
      AND module_runs.ran_at >= {cutoff:DateTime64(6)}
      AND module_runs.name IN {modules:Array(String)}
      AND module_runs.test_suite_count > 0
      #{branch_filter}
    GROUP BY branch, module_name, test_run_id
    ORDER BY ran_at DESC
    """
  end

  defp unrestricted_runs_join(:included), do: ""

  # A run the caller limited to specific tests executed what it was given, so its suites are not the
  # module's inventory. One the caller only excluded tests from still ran everything else, and stays
  # evidence: the union across runs covers what it skipped.
  defp unrestricted_runs_join(:excluded) do
    """
    INNER JOIN test_run_summaries AS runs
      ON runs.id = module_runs.test_run_id
      AND runs.project_id = {project_id:Int64}
      AND empty(runs.only_test_identifiers)
    """
  end

  defp suite_inventory_params(project, modules, branches \\ nil) do
    params = %{
      project_id: project.id,
      cutoff: DateTime.add(DateTime.utc_now(), -@timing_lookback_days, :day),
      modules: modules,
      runs: @suite_inventory_runs
    }

    if is_nil(branches), do: params, else: Map.put(params, :branches, branches)
  end

  defp blank?(nil), do: true
  defp blank?(""), do: true
  defp blank?(_), do: false

  # Suite units are named "Module/Suite"; the module prefix is what determines
  # which per-module test bundle a shard needs to download.
  defp suite_module(name) do
    case String.split(name, "/", parts: 2) do
      [module | _] -> module
      _ -> name
    end
  end

  # Retain orphaned historical child rows, but never use an unsigned parent's
  # client-supplied inventory, timing or parallelism to shape authenticated CI.
  defp network_test_run_ids_sql do
    "SELECT id FROM test_runs WHERE project_id = {project_id:Int64} AND submission_auth = 'network_trusted'"
  end

  defp network_test_run_ids(project_id) do
    from(t in Test, where: t.project_id == ^project_id and t.submission_auth == "network_trusted", select: t.id)
  end

  defp fetch_timing_data(_project, _granularity, [], _estimate, _branches, _modes), do: %{}

  defp fetch_timing_data(project, "module", modules, estimate, _branches, _modes) do
    cutoff = DateTime.add(DateTime.utc_now(), -@timing_lookback_days, :day)

    from(mr in TestModuleRun,
      where: mr.project_id == ^project.id,
      where: mr.is_ci == true,
      where: mr.test_run_id not in subquery(network_test_run_ids(project.id)),
      where: mr.ran_at >= ^cutoff,
      where: mr.name in ^modules,
      group_by: mr.name
    )
    |> select_timing(estimate)
    |> ClickHouseRepo.all()
    |> Map.new(fn %{name: name, duration: duration} -> {name, round_timing_duration(duration)} end)
  end

  # A suite is priced by its runs on the first of the plan's branches (`suite_inventory_branches/2`)
  # that has any, and by its runs on every branch otherwise. A change that restructures a suite, such
  # as splitting one large suite into several, lives on its branch until it merges, while every other
  # branch keeps running the suite as it was. Pooled, their runs outnumber the branch's, so the P90
  # stays at the old duration until those runs age out of the lookback window, and the plan keeps
  # giving the suite a shard of its own after it has stopped taking that long.
  #
  # Modules whose plan knows the mode they run in (`fetch_module_parallelism/3`) are priced only from
  # their runs in that mode; the rest, and any suite with no run in that mode, as described above.
  defp fetch_timing_data(project, "suite", units, :p90, branches, modes) when modes == %{} do
    cutoff = DateTime.add(DateTime.utc_now(), -@timing_lookback_days, :day)
    modules = units |> Enum.map(&suite_module/1) |> Enum.uniq()

    query = """
    SELECT
      concat(mr.name, '/', sr.name) AS name,
      if(has({branches:Array(String)}, sr.git_branch), sr.git_branch, '') AS branch,
      quantile({timing_quantile:Float64})(sr.duration) AS duration
    FROM test_suite_runs AS sr
    INNER JOIN test_module_runs AS mr ON sr.test_module_run_id = mr.id
    WHERE sr.project_id = {project_id:Int64}
      AND sr.is_ci = true
      AND sr.ran_at >= {cutoff:DateTime64(6)}
      AND mr.project_id = {project_id:Int64}
      AND mr.is_ci = true
      AND mr.test_run_id NOT IN (#{network_test_run_ids_sql()})
      AND mr.ran_at >= {cutoff:DateTime64(6)}
      AND mr.name IN {modules:Array(String)}
      AND concat(mr.name, '/', sr.name) IN {units:Array(String)}
    GROUP BY name, branch
    """

    params = %{
      project_id: project.id,
      timing_quantile: @timing_quantile,
      cutoff: cutoff,
      modules: modules,
      units: units,
      branches: branches
    }

    {:ok, %{rows: rows}} = ClickHouseRepo.query(query, params)

    # Runs on other branches share the '' bucket, which comes last.
    rows
    |> Enum.group_by(fn [name, _branch, _duration] -> name end, fn [_name, branch, duration] -> {branch, duration} end)
    |> Map.new(fn {name, durations} ->
      durations = Map.new(durations)
      {name, round_timing_duration(Enum.find_value(branches ++ [""], &Map.get(durations, &1)))}
    end)
  end

  # A serial run reports each suite's own duration; a parallel one reports durations stretched by
  # the suites around it, often by an order of magnitude. Pooled, a module that runs serially on one
  # branch and in parallel on others gets a P90 from its parallel runs and a concurrency from
  # whichever mode its latest runs happen to be in, and the two don't describe the same runs. So
  # each module's suites are priced from its runs in the mode the plan's runs take, classified as in
  # `fetch_module_parallelism/3`. The quantiles read physical rows, as the pooled query does.
  defp fetch_timing_data(project, "suite", units, :p90, branches, modes) do
    cutoff = DateTime.add(DateTime.utc_now(), -@timing_lookback_days, :day)
    modules = units |> Enum.map(&suite_module/1) |> Enum.uniq()
    {target_modules, target_modes} = modes |> Enum.sort() |> Enum.unzip()

    query = """
    WITH module_runs AS (
      SELECT id, name, argMax(duration, inserted_at) AS module_duration,
        argMax(execution_mode, inserted_at) AS recorded_mode
      FROM test_module_runs
      WHERE project_id = {project_id:Int64}
        AND is_ci = true
        AND ran_at >= {cutoff:DateTime64(6)}
        AND name IN {modules:Array(String)}
        AND test_run_id NOT IN (#{network_test_run_ids_sql()})
      GROUP BY id, name
    ),
    run_modes AS (
      SELECT m.id AS module_run_id, m.name AS module_name,
        #{run_mode_sql("m.recorded_mode", "t.suites", "t.suites_duration", "m.module_duration")} AS run_mode,
        transform(m.name, {target_modules:Array(String)}, {target_modes:Array(String)}, '') AS target_mode
      FROM module_runs AS m
      LEFT JOIN (#{suite_totals_sql()}) AS t ON t.test_module_run_id = m.id
    )
    SELECT
      concat(rm.module_name, '/', sr.name) AS unit,
      if(has({branches:Array(String)}, sr.git_branch), sr.git_branch, '') AS branch,
      quantile({timing_quantile:Float64})(sr.duration) AS duration,
      countIf(rm.run_mode != '' AND rm.run_mode = rm.target_mode) AS matched_runs,
      quantileIf({timing_quantile:Float64})(sr.duration, rm.run_mode != '' AND rm.run_mode = rm.target_mode) AS matched_duration
    FROM test_suite_runs AS sr
    INNER JOIN run_modes AS rm ON sr.test_module_run_id = rm.module_run_id
    WHERE sr.project_id = {project_id:Int64}
      AND sr.is_ci = true
      AND sr.ran_at >= {cutoff:DateTime64(6)}
      AND concat(rm.module_name, '/', sr.name) IN {units:Array(String)}
    GROUP BY unit, branch
    """

    params = %{
      project_id: project.id,
      timing_quantile: @timing_quantile,
      cutoff: cutoff,
      modules: modules,
      units: units,
      branches: branches,
      target_modules: target_modules,
      target_modes: target_modes,
      serial_concurrency_max: @serial_concurrency_max
    }

    {:ok, %{rows: rows}} = ClickHouseRepo.query(query, params)
    order = branches ++ [""]

    rows
    |> Enum.group_by(fn [unit | _] -> unit end, fn [_unit, branch, duration, matched_runs, matched] ->
      {branch, {duration, matched_runs, matched}}
    end)
    |> Map.new(fn {unit, by_branch} ->
      by_branch = Map.new(by_branch)

      matched =
        Enum.find_value(order, fn branch ->
          case Map.get(by_branch, branch) do
            {_duration, runs, matched} when runs > 0 -> matched
            _ -> nil
          end
        end)

      pooled = Enum.find_value(order, fn branch -> with {duration, _, _} <- Map.get(by_branch, branch), do: duration end)
      {unit, round_timing_duration(matched || pooled)}
    end)
  end

  # How a module run executed its suites: as the client recorded it, else as its suites' summed
  # durations over the module's wall clock measure it. Serial runs measure about 1 (0.4 to 0.8 when
  # the wall clock carries setup); parallel ones measure the number of suites they overlapped, from
  # 2 into the hundreds for Swift Testing. A run with one suite measures nothing.
  defp run_mode_sql(recorded, suites, suites_duration, module_duration) do
    """
    multiIf(#{recorded} IN ('parallel', 'serial'), #{recorded},
      #{suites} > 1 AND #{module_duration} > 0,
      if(#{suites_duration} / #{module_duration} <= {serial_concurrency_max:Float64}, 'serial', 'parallel'),
      '')
    """
  end

  # Each module run's suite count and summed suite durations, for `run_mode_sql/4`, over the
  # `module_runs` CTE of the query it goes in. A duplicate suite row would double a serial run's total,
  # so the sum is scaled by the share of distinct ids among the run's rows: a duplicate repeats its
  # row's duration, so this is the sum over one row per id, without the per-id grouping that holds
  # every suite row of the lookback window in memory at once. `uniq` counts exactly up to 65,536 ids,
  # far more suites than a module run has.
  defp suite_totals_sql do
    """
    SELECT test_module_run_id, sum(duration) * uniq(id) / count() AS suites_duration, uniq(id) AS suites
    FROM test_suite_runs
    WHERE project_id = {project_id:Int64}
      AND is_ci = true
      AND ran_at >= {cutoff:DateTime64(6)}
      AND test_module_run_id IN (SELECT id FROM module_runs)
    GROUP BY test_module_run_id
    """
  end

  defp select_timing(query, :p90),
    do: select(query, [mr], %{name: mr.name, duration: fragment("quantile(?)(?)", ^@timing_quantile, mr.duration)})

  defp select_timing(query, :mean), do: select(query, [mr], %{name: mr.name, duration: avg(mr.duration)})

  # JVM test runs record a nested class (`Outer$Inner`) as a suite of its own, but a test filter that
  # selects or excludes a class also selects or excludes its nested classes. Planning them as separate
  # units would run the nested class on two shards, so they are folded into their top-level class with
  # their durations summed. Only names shaped like JVM binary class names are folded: a Swift type name
  # cannot contain `$`, so Xcode suites keep their names.
  defp fold_nested_classes(units_with_durations, "suite") do
    {names, durations} =
      Enum.reduce(units_with_durations, {[], %{}}, fn {name, duration}, {names, durations} ->
        top_level = top_level_suite(name)

        if Map.has_key?(durations, top_level) do
          {names, Map.update!(durations, top_level, &(&1 + duration))}
        else
          {[top_level | names], Map.put(durations, top_level, duration)}
        end
      end)

    names |> Enum.reverse() |> Enum.map(&{&1, Map.fetch!(durations, &1)})
  end

  defp fold_nested_classes(units_with_durations, _granularity), do: units_with_durations

  defp top_level_suite(name) do
    with [module, suite] <- String.split(name, "/", parts: 2),
         %{"class" => class} <- Regex.named_captures(@nested_jvm_class_regex, suite) do
      module <> "/" <> class
    else
      _ -> name
    end
  end

  defp round_timing_duration(%Decimal{} = duration), do: duration |> Decimal.to_float() |> round()
  defp round_timing_duration(duration), do: round(duration)

  # A suite plan prices a shard as the sum of its suites' durations, which equals the shard's wall
  # clock only when a module runs its suites one after another. A module whose suites run
  # concurrently is overstated by as much as an order of magnitude, and the bin packer hands a whole
  # shard to work that finishes in a fraction of the budget. Dividing each suite by its module's
  # measured concurrency puts every unit back on the same wall-clock scale before packing.
  #
  # Every planned module is measured, whatever the client declares (`parallelizable_modules` is no
  # longer read). The declaration came from `ParallelizationEnabled` in the `.xctestrun`, which
  # governs XCTest's parallel clones only: Swift Testing runs a module's suites concurrently in
  # process whatever it says, so modules that overlapped their suites 10x or more were declared
  # serial and priced as if they took the sum. History is the only source that sees both. A module
  # that runs its suites one after another measures about 1 and keeps its durations, or a little
  # more when its wall clock carries setup its suites don't report.
  #
  # Nothing floors a module's price at its longest planned suite. Suite durations aren't spans of the
  # module's wall clock: Swift Testing reports suites that run longer than the whole module (in one
  # project, in 28 of 73 modules), so such a floor priced highly concurrent modules several times
  # above what their shard spends on them. A module's wall clock tracks its summed suite durations
  # divided by its concurrency, for the whole inventory and for part of it alike.
  defp scale_by_module_parallelism(units_with_durations, _project, "module", _factors), do: units_with_durations

  defp scale_by_module_parallelism(units_with_durations, project, "suite", factors) do
    factors =
      factors ||
        units_with_durations
        |> Enum.map(fn {name, _duration} -> suite_module(name) end)
        |> Enum.uniq()
        |> then(&fetch_module_parallelism(project, &1, []))
        |> Map.new(fn {module, %{factor: factor}} -> {module, factor} end)

    Enum.map(units_with_durations, fn {name, duration} ->
      case Map.get(factors, suite_module(name)) do
        nil -> {name, duration}
        factor -> {name, max(round(duration / factor), 1)}
      end
    end)
  end

  # Concurrency is measured per module run as its suites' total duration over its own wall clock,
  # then taken as the median across the module's latest runs so a single anomalous run cannot move
  # it. Only the latest runs count because the measurement is all that says whether a module runs
  # in parallel: a module that stops doing so (a test plan change, `.serialized`) is priced at its
  # summed durations again once half of them are serial, rather than once half of the lookback
  # window is. A run with one suite carries no concurrency signal, and the ratio is clamped because a
  # module row whose duration was recorded inconsistently with its suites' would otherwise scale that
  # module to near zero. The upper bound is high because real modules reach it: Swift Testing modules
  # measure over 200x, and pricing them at 16x left their shards idle.
  #
  # Both tables are `ReplacingMergeTree(inserted_at)` keyed on the row id, so a rewritten row (the
  # `is_flaky` update path) leaves a second physical copy behind until the parts merge. Summing and
  # counting physical rows would inflate a module's suite total, and a duplicate on the module side
  # multiplies through the join into every one of its suites. Both sides are folded back to one row
  # per id before the join, so neither aggregate can see a duplicate.
  #
  # Returns each module's `factor` and the `mode` its plan's runs take, nil when it can't be told.
  # Without the plan's branches nothing says which mode its runs take, so every module is measured
  # as above, whatever mode its runs were in.
  defp fetch_module_parallelism(_project, [], _plan_branches), do: %{}

  defp fetch_module_parallelism(project, modules, []) do
    query = """
    WITH module_runs AS (
      SELECT name, id, argMax(duration, inserted_at) AS module_duration, max(ran_at) AS last_ran_at
      FROM test_module_runs
      WHERE project_id = {project_id:Int64}
        AND is_ci = true
        AND ran_at >= {cutoff:DateTime64(6)}
        AND name IN {modules:Array(String)}
        AND test_run_id NOT IN (#{network_test_run_ids_sql()})
      GROUP BY name, id
    ),
    suite_runs AS (
      SELECT test_module_run_id, argMax(duration, inserted_at) AS suite_duration
      FROM test_suite_runs
      WHERE project_id = {project_id:Int64}
        AND is_ci = true
        AND ran_at >= {cutoff:DateTime64(6)}
        AND test_module_run_id IN (SELECT id FROM module_runs)
      GROUP BY test_module_run_id, id
    )
    SELECT module_name, toFloat64(median(concurrency))
    FROM (
      SELECT m.name AS module_name, sum(s.suite_duration) / any(m.module_duration) AS concurrency,
        any(m.last_ran_at) AS module_ran_at
      FROM module_runs AS m
      INNER JOIN suite_runs AS s ON s.test_module_run_id = m.id
      WHERE m.module_duration > 0
      GROUP BY m.name, m.id
      HAVING count() > 1
      ORDER BY module_ran_at DESC
      LIMIT {runs:UInt32} BY module_name
    )
    GROUP BY module_name
    """

    params = %{
      project_id: project.id,
      cutoff: DateTime.add(DateTime.utc_now(), -@timing_lookback_days, :day),
      modules: modules,
      runs: @parallelism_module_runs
    }

    {:ok, %{rows: rows}} = ClickHouseRepo.query(query, params)

    Map.new(rows, fn [name, factor] -> {name, %{mode: nil, factor: clamp_suite_parallelism(factor)}} end)
  end

  # A module that runs serially on one branch and in parallel on another, as when a branch records
  # per-test coverage evidence one suite at a time, has latest runs in either mode depending on which
  # branch ran last, and its median flips between them within a few runs, from tens to below 1, which
  # can price small modules far above their duration and keep a large module whole on one shard.
  # Each run is classified by the mode the client recorded, else by its measured concurrency
  # (`run_mode_sql/4`). The mode the plan's runs take is the majority of the latest classified runs on
  # the plan's own branches, else, for a branch other than the default with no classified run yet, on
  # the other branches but the default. The concurrency is then the median of the module's latest
  # runs in that mode, and, when the mode is unknown or none of its runs measured anything, of its
  # latest runs whatever the mode, as above.
  defp fetch_module_parallelism(project, modules, plan_branches) do
    query = """
    WITH module_runs AS (
      SELECT name, id, argMax(duration, inserted_at) AS module_duration, max(ran_at) AS last_ran_at,
        argMax(execution_mode, inserted_at) AS recorded_mode, argMax(git_branch, inserted_at) AS run_branch
      FROM test_module_runs
      WHERE project_id = {project_id:Int64}
        AND is_ci = true
        AND ran_at >= {cutoff:DateTime64(6)}
        AND name IN {modules:Array(String)}
        AND test_run_id NOT IN (#{network_test_run_ids_sql()})
      GROUP BY name, id
    ),
    suite_totals AS (#{suite_totals_sql()}),
    classified AS (
      SELECT m.name AS module_name, m.last_ran_at AS run_ran_at,
        s.suites > 1 AND m.module_duration > 0 AS measured,
        s.suites_duration / m.module_duration AS concurrency,
        #{run_mode_sql("m.recorded_mode", "s.suites", "s.suites_duration", "m.module_duration")} AS run_mode,
        if(run_mode = '', 0,
          multiIf(indexOf({branches:Array(String)}, m.run_branch) > 0, indexOf({branches:Array(String)}, m.run_branch),
            {other_branches:Bool} AND m.run_branch != {default_branch:String}, length({branches:Array(String)}) + 1,
            0)) AS priority
      FROM module_runs AS m
      LEFT JOIN suite_totals AS s ON s.test_module_run_id = m.id
    ),
    ranked AS (
      SELECT module_name, measured, concurrency, run_mode, priority,
        row_number() OVER (PARTITION BY module_name, measured ORDER BY run_ran_at DESC) AS measured_rank,
        row_number() OVER (PARTITION BY module_name, measured, run_mode ORDER BY run_ran_at DESC) AS mode_rank,
        row_number() OVER (PARTITION BY module_name, priority ORDER BY run_ran_at DESC) AS priority_rank,
        minIf(priority, priority > 0) OVER (PARTITION BY module_name) AS best_priority
      FROM classified
    )
    SELECT module_name,
      if(countIf(measured AND measured_rank <= {runs:UInt32}) > 0,
        toFloat64(medianIf(concurrency, measured AND measured_rank <= {runs:UInt32})), NULL) AS factor,
      if(countIf(measured AND run_mode = 'serial' AND mode_rank <= {runs:UInt32}) > 0,
        toFloat64(medianIf(concurrency, measured AND run_mode = 'serial' AND mode_rank <= {runs:UInt32})), NULL) AS serial_factor,
      if(countIf(measured AND run_mode = 'parallel' AND mode_rank <= {runs:UInt32}) > 0,
        toFloat64(medianIf(concurrency, measured AND run_mode = 'parallel' AND mode_rank <= {runs:UInt32})), NULL) AS parallel_factor,
      countIf(priority > 0 AND priority = best_priority AND priority_rank <= {mode_runs:UInt32} AND run_mode = 'serial') AS serial_votes,
      countIf(priority > 0 AND priority = best_priority AND priority_rank <= {mode_runs:UInt32} AND run_mode = 'parallel') AS parallel_votes
    FROM ranked
    GROUP BY module_name
    """

    default_branch = project.default_branch || ""

    params = %{
      project_id: project.id,
      cutoff: DateTime.add(DateTime.utc_now(), -@timing_lookback_days, :day),
      modules: modules,
      runs: @parallelism_module_runs,
      mode_runs: @mode_module_runs,
      branches: plan_branches,
      other_branches: default_branch not in plan_branches,
      default_branch: default_branch,
      serial_concurrency_max: @serial_concurrency_max
    }

    {:ok, %{rows: rows}} = ClickHouseRepo.query(query, params)

    Map.new(rows, fn [name, factor, serial_factor, parallel_factor, serial_votes, parallel_votes] ->
      {mode, matched} =
        cond do
          serial_votes > parallel_votes -> {"serial", serial_factor}
          parallel_votes > serial_votes -> {"parallel", parallel_factor}
          true -> {nil, nil}
        end

      factor = matched || factor
      {name, %{mode: mode, factor: factor && clamp_suite_parallelism(factor)}}
    end)
  end

  defp clamp_suite_parallelism(factor), do: factor |> max(@min_parallelism_factor) |> min(@max_suite_parallelism_factor)

  # `scale_by_module_parallelism/3` handles a runner that executes a module's suites concurrently while
  # modules run one after another. ExUnit sits a level above: it runs `async: true` modules alongside
  # each other and the `async: false` ones one by one after them, so summing durations prices a serial
  # module at a fraction of what it costs its shard. The split is the same as for suites: the client
  # declares which modules run concurrently (`concurrent_modules`, read from the source it is about to
  # run) and history answers how many run at once. `BinPacker.pack_concurrent/3` then packs them,
  # never pricing a shard below its longest concurrent module.
  # Without a declaration or a measurement the plan sums durations.
  defp module_concurrency(project, params, "module", modules) do
    if MapSet.size(declared_concurrent_modules(params)) > 0, do: fetch_module_concurrency(project, modules)
  end

  defp module_concurrency(_project, _params, _granularity, _units), do: nil

  defp declared_concurrent_modules(params), do: params |> Map.get(:concurrent_modules) |> List.wrap() |> MapSet.new()

  # A summed plan prices every unit at its P90, which inflates each a little and leaves the balance
  # alone. A plan priced with a measured concurrency is different: the concurrency comes from what
  # shards took, and a module running alongside others varies far more from run to run than one
  # running alone, so its P90 sits much further above a typical run (1.7x against 1.16x on Tuist's
  # suite). Dividing P90s by that concurrency would weigh concurrent modules against serial ones by
  # how noisy they are, and the plan would swing with small changes in the concurrency. The mean is in
  # the same terms as the measurement for both, so such a plan prices modules at it.
  defp timing_estimate(nil), do: :p90
  defp timing_estimate(_concurrency), do: :mean

  defp with_execution_modes(units_with_durations, _params, nil), do: units_with_durations

  defp with_execution_modes(units_with_durations, params, _concurrency) do
    declared = declared_concurrent_modules(params)

    Enum.map(units_with_durations, fn {name, duration} ->
      {name, duration, if(MapSet.member?(declared, name), do: :parallel, else: :serial)}
    end)
  end

  defp shard_count_units(units, nil), do: units

  defp shard_count_units(units, concurrency) do
    Enum.map(units, fn
      {name, duration, :parallel} -> {name, round(duration / concurrency)}
      {name, duration, :serial} -> {name, duration}
    end)
  end

  # Concurrency is measured per shard run as its concurrent modules' total duration over the time the
  # shard spent on them, which is its own duration less its serial modules, then taken as the median
  # across the project's latest shard runs and clamped as `fetch_module_parallelism/2` is. A shard run
  # counts only when every module it ran reported an execution mode and is part of this plan, which
  # leaves out runs from before the client reported modes and another build system's shards. Module
  # rows are folded to one per id first, since a rewritten row leaves a second copy until parts merge.
  # A shard reported more than once (a rerun of its job) is left out too: each report adds its modules
  # under new ids, while only the latest report's duration is kept, so the two would not match.
  defp fetch_module_concurrency(_project, []), do: nil

  defp fetch_module_concurrency(project, modules) do
    query = """
    WITH latest_shard_runs AS (
      SELECT
        toUUIDOrZero(test_run_id) AS test_run_id,
        toInt32(shard_index) AS shard_index,
        argMax(duration, inserted_at) AS duration
      FROM shard_run_summaries
      WHERE project_id = {project_id:Int64}
        AND ran_at >= {cutoff:DateTime64(6)}
      GROUP BY shard_plan_id, test_run_id, shard_index
      ORDER BY max(ran_at) DESC
      LIMIT {shard_runs:UInt32}
    ),
    module_runs AS (
      SELECT
        test_run_id,
        assumeNotNull(shard_index) AS shard_index,
        name,
        argMax(duration, inserted_at) AS duration,
        argMax(execution_mode, inserted_at) AS execution_mode
      FROM test_module_runs
      WHERE project_id = {project_id:Int64}
        AND test_run_id IN (SELECT test_run_id FROM latest_shard_runs)
        AND shard_index IS NOT NULL
      GROUP BY test_run_id, shard_index, id, name
    ),
    shards AS (
      SELECT
        test_run_id,
        shard_index,
        sumIf(duration, execution_mode = 'parallel') AS parallel_total,
        sumIf(duration, execution_mode = 'serial') AS serial_total,
        countIf(execution_mode NOT IN ('parallel', 'serial') OR name NOT IN {modules:Array(String)}) AS excluded,
        count() - uniqExact(name) AS repeated
      FROM module_runs
      GROUP BY test_run_id, shard_index
    )
    SELECT
      count() AS measured,
      median(toFloat64(s.parallel_total) / (toFloat64(r.duration) - toFloat64(s.serial_total))) AS concurrency
    FROM latest_shard_runs AS r
    INNER JOIN shards AS s ON s.test_run_id = r.test_run_id AND s.shard_index = r.shard_index
    WHERE s.excluded = 0
      AND s.repeated = 0
      AND s.parallel_total > 0
      AND toFloat64(r.duration) > toFloat64(s.serial_total)
    """

    params = %{
      project_id: project.id,
      cutoff: DateTime.add(DateTime.utc_now(), -@timing_lookback_days, :day),
      shard_runs: @concurrency_shard_runs,
      modules: modules
    }

    case ClickHouseRepo.query(query, params) do
      {:ok, %{rows: [[measured, concurrency]]}} when measured > 0 ->
        concurrency |> max(@min_parallelism_factor) |> min(@max_parallelism_factor)

      {:ok, _result} ->
        nil
    end
  end

  defp assign_durations(unit_names, timing_data, granularity) do
    known_durations = Map.values(timing_data)

    default_duration =
      if Enum.empty?(known_durations) do
        case granularity do
          "module" -> @default_module_duration_ms
          "suite" -> @default_suite_duration_ms
        end
      else
        known_durations |> Enum.sort() |> median()
      end

    Enum.map(unit_names, fn name ->
      duration = Map.get(timing_data, name, default_duration)
      {name, duration}
    end)
  end

  defp median(sorted_list) do
    len = length(sorted_list)
    mid = div(len, 2)

    if rem(len, 2) == 0 do
      div(Enum.at(sorted_list, mid - 1) + Enum.at(sorted_list, mid), 2)
    else
      Enum.at(sorted_list, mid)
    end
  end
end
