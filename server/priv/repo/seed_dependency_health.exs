# Run with mix run priv/repo/seed_dependency_health.exs after the standard development seeds.
alias Tuist.Accounts
alias Tuist.Bazel
alias Tuist.BuildEntities.Identity
alias Tuist.Builds
alias Tuist.Cargo
alias Tuist.ClickHouseRepo
alias Tuist.Dependencies
alias Tuist.Gradle
alias Tuist.IngestRepo
alias Tuist.Mix, as: MixBuilds
alias Tuist.OnceEvents
alias Tuist.OnceEvents.Dependency
alias Tuist.OnceEvents.DependencyReceipt
alias Tuist.OnceEvents.DependencyScan
alias Tuist.OnceEvents.DependencyScope
alias Tuist.Projects
alias Tuist.Projects.Project
alias Tuist.Repo

if Mix.env() != :dev or
     not Enum.all?([Repo, IngestRepo], &String.starts_with?(&1.config()[:database], "tuist_development_")) do
  raise "Dependency demo requires a local development database"
end

{:ok, user} = Accounts.get_user_by_email("tuistrocks@tuist.dev")
account = Repo.preload(user, :account).account

project =
  Repo.get_by(Project, account_id: account.id, name: "storefront") ||
    Projects.create_project!(%{name: "storefront", account: %{id: account.id}}, build_system: :once, visibility: :public)

id = "dependency-demo-1842"
now = DateTime.utc_now()
started = DateTime.add(now, -92)

Repo.transaction(fn ->
  if !OnceEvents.get_run(project.id, id) do
    {:ok, run} =
      OnceEvents.upsert_run(%{
        project_id: project.id,
        run_id: id,
        started_at: started,
        is_ci: true,
        git_branch: "main",
        git_rev: String.duplicate("a83bf75c", 5),
        acked_seq: 2,
        command_display: "struo build //storefront:release",
        host_class: "linux-arm64"
      })

    for {target, index} <-
          Enum.with_index(
            ~w(Storefront Checkout Cart Catalog Routing Payments Search Profile Assets Networking Core DesignSystem)
          ) do
      {:ok, _} =
        OnceEvents.ingest_action(run, %{
          target_execution_id: target,
          capability: "build",
          action_index: 0,
          display_name: "Build #{target}",
          result: "succeeded",
          was_cached: index > 2,
          duration_ms: if(index > 2, do: 115, else: 15_000),
          started_at: started,
          finished_at: DateTime.add(started, 16)
        })
    end

    {:ok, _} = OnceEvents.finalize_run(run, %{exit_status: 0, wall_ms: 92_000, finalized_at: now})

    scope =
      Repo.insert!(%DependencyScope{
        once_run_id: run.id,
        scope_id: "storefront",
        completion: %{
          "chunk_count" => 1,
          "dependency_count" => 42,
          "complete" => true,
          "coverage" => [%{"resolver_family" => "javascript.v1"}]
        }
      })

    Repo.insert!(%DependencyReceipt{once_run_id: run.id, scope_record_id: scope.id, seq: 1, chunk_index: 0})

    for i <- 1..42 do
      name = "demo-" <> (Enum.at(~w(router payments parser styles icons logger forms), i - 1) || "component-#{i}")

      {latest, kind} =
        cond do
          i == 1 -> {"3.0.0", "major"}
          i <= 3 -> {"2.6.1", "minor"}
          i <= 7 -> {"2.4.3", "patch"}
          i <= 40 -> {"2.4.1", "current"}
          true -> {nil, "unknown"}
        end

      coordinate = %{"ecosystem" => "npm", "name" => name, "version" => "2.4.1"}

      advisories =
        if i in [2, 5],
          do: [%{"id" => "DEMO-#{i}", "summary" => "Synthetic advisory for the demo build", "fixed_versions" => [latest]}],
          else: []

      scan =
        Repo.insert!(%DependencyScan{
          id: Ecto.UUID.generate(),
          once_run_id: run.id,
          coordinate: coordinate,
          advisories: advisories,
          status: "succeeded",
          scanned_at: DateTime.truncate(now, :second),
          database: "Synthetic demo",
          next_scan_at: ~U[9999-01-01 00:00:00Z]
        })

      Repo.insert!(%Dependency{
        id: Ecto.UUID.generate(),
        scope_record_id: scope.id,
        scan_id: scan.id,
        latest_version: latest,
        update_kind: kind,
        osv: coordinate,
        namespace: "npm",
        name: name,
        version: "2.4.1",
        source_id: :crypto.hash(:sha256, name),
        revision: "",
        declared_license: %{"declaration" => "MIT", "provenance" => "package.json"}
      })
    end
  end
end)

IO.puts("/#{account.name}/#{project.name}/once/runs/#{id}")

for {system, schema, path, namespace, scope, prefix} <- [
      {:xcode, Builds.Build, "build-runs", "swiftpm", "swiftpm-pins", "demo.example"},
      {:cargo, Cargo.Build, "cargo-builds", "cargo.public", "cargo-packages", "demo-example-"},
      {:mix, MixBuilds.Build, "mix-builds", "hex.public", "mix:dev:host", "demo_example_"},
      {:gradle, Gradle.Build, "build-runs", "maven.public", "resolved-configurations", "dev.demo:example-"},
      {:bazel, Bazel.Invocation, "invocations", "bzlmod.public", "bzlmod-modules", "demo_example_"}
    ] do
  name = "dependencies-#{system}"

  project =
    Repo.get_by(Project, account_id: account.id, name: name) ||
      Projects.create_project!(%{name: name, account: %{id: account.id}}, build_system: system, visibility: :public)

  # Keep demo builds inside the last real feed observation without advancing its cursor or coverage.
  feed = %{mix: "hex", bazel: "bazel"}[system]

  covered_at =
    if feed do
      Repo.query!(
        """
        INSERT INTO release_feeds AS f (provider, checked_at) VALUES ($1, $2)
        ON CONFLICT (provider) DO UPDATE SET checked_at = coalesce(f.checked_at, excluded.checked_at)
        RETURNING checked_at
        """,
        [feed, now]
      ).rows
      |> hd()
      |> hd()
    else
      now
    end

  build_id = Identity.observation_id("dependency-demo", to_string(project.id), namespace <> (feed || ""))
  key = if system == :bazel, do: :invocation_id, else: :id
  lookup = [{key, build_id}, {:project_id, project.id}]

  if !ClickHouseRepo.get_by(schema, lookup) do
    attrs = %{
      id: build_id,
      project_id: project.id,
      account_id: account.id,
      started_at: DateTime.truncate(DateTime.add(covered_at, -92), :second),
      status: "success",
      duration_ms: 92_000,
      is_ci: true,
      git_branch: "main",
      git_commit_sha: String.duplicate("a83bf75c", 5)
    }

    case system do
      :xcode ->
        {:ok, _} =
          Builds.create_build(
            Map.merge(attrs, %{
              duration: attrs.duration_ms,
              scheme: "Storefront",
              configuration: "Release",
              category: "incremental"
            })
          )

        Builds.Build.Buffer.flush()

      :cargo ->
        {:ok, _} =
          Cargo.create_build(Map.merge(attrs, %{command: "build", rust_version: "rustc 1.97.1", contract_version: "1"}))

        Cargo.Build.Buffer.flush()

      :mix ->
        {:ok, _} = MixBuilds.create_build(Map.merge(attrs, %{elixir_version: "1.19", otp_version: "28", mix_env: "dev"}))
        MixBuilds.Build.Buffer.flush()

      :gradle ->
        {:ok, _} =
          Gradle.create_build(
            Map.merge(attrs, %{
              root_project_name: "Storefront",
              gradle_version: "9.0",
              java_version: "21",
              requested_tasks: [":app:assembleRelease"]
            })
          )

        Gradle.Build.Buffer.flush()

      :bazel ->
        invocation =
          Map.merge(attrs, %{
            invocation_id: build_id,
            account_handle: account.name,
            project_handle: name,
            command: "build",
            target_patterns: ["//storefront:release"],
            exit_code: 0,
            started_at: DateTime.to_naive(attrs.started_at),
            finished_at: DateTime.to_naive(DateTime.add(attrs.started_at, 92)),
            bazel_version: "8.4.2",
            cache_endpoint: ""
          })

        {1, _} = Bazel.create_invocations([invocation])
    end
  end

  build = ClickHouseRepo.get_by!(schema, lookup)
  started_at = DateTime.from_naive!(build.started_at, "Etc/UTC")

  rows =
    for i <- 1..12 do
      source = if system == :gradle and i > 10, do: "maven", else: namespace
      %{namespace: source, name: "#{prefix}#{i}", version: "2.4.1"}
    end

  system = to_string(system)
  :ok = Dependencies.put(project, system, build_id, %{version: 1, scope: scope, dependencies: rows})

  {index, ecosystem} =
    Map.fetch!(
      %{
        "xcode" => {"swiftpm", nil},
        "cargo" => {"cargo", "crates.io"},
        "mix" => {"hex", "Hex"},
        "gradle" => {"maven", "Maven"},
        "bazel" => {"bazel", nil}
      },
      system
    )

  observed = DateTime.to_unix(started_at) - 3600

  for {row, i} <- Enum.with_index(rows, 1) do
    latest = Enum.at(["3.0.0", "2.6.1", "2.4.3", "2.4.3"], i - 1, row.version)
    versions = Map.new([row.version, latest], &{&1, observed})

    if system == "xcode" do
      for at <- [observed, DateTime.to_unix(now)] do
        Tuist.ReleaseIndex.observe_swift(String.replace(row.name, ".", "/"), Map.keys(versions), at)
      end
    else
      Repo.insert_all(
        "package_release_index",
        [
          %{ecosystem: index, name: row.name, versions: versions, checked_at: now, refresh_at: DateTime.add(now, 1, :day)}
        ],
        conflict_target: [:ecosystem, :name],
        on_conflict: {:replace, [:versions, :checked_at, :refresh_at]}
      )
    end

    if ecosystem do
      findings =
        if i == 2,
          do: [%{"id" => "DEMO-2", "summary" => "Synthetic advisory for the demo build", "fixed_versions" => [latest]}],
          else: []

      Tuist.AdvisoryIndex.store(
        %{"ecosystem" => ecosystem, "name" => row.name, "version" => row.version},
        findings,
        now
      )
    end
  end

  IO.puts("/#{account.name}/#{name}/builds/#{path}/#{build_id}")
end
