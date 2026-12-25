defmodule Tuist.Tests.Coverage.Xcode do
  @moduledoc """
  What Xcode's coverage depends on that only Xcode builds say, from the
  targets each run's command event reported: which targets a run took from
  the binary cache without coverage counters (the code its tests executed in
  them is never measured: `Tuist.Tests.Coverage.Instrumentation`), and the
  hash and hit selective testing gave each test target.
  """
  import Ecto.Query

  alias Tuist.ClickHouseRepo
  alias Tuist.CommandEvents.Event
  alias Tuist.Tests.Coverage
  alias Tuist.Tests.TestModuleRun
  alias Tuist.Xcode.XcodeTarget

  # Products with no code a test could execute: a resource bundle holds none, and
  # a macro's runs at compile time. Taken from the cache, they hide nothing.
  @uncounted_products ["bundle", "macro"]

  @product_extensions ~w(.app .appex .bundle .dylib .framework .xctest)

  @doc """
  The name of the target a run's coverage names by its product's file:
  `Lib` for `Lib.framework` and `libLib.a`. Any other name, such as another
  build system's module, is returned as it is.
  """
  def product_name(name) do
    cond do
      Path.extname(name) in @product_extensions -> Path.rootname(name)
      String.starts_with?(name, "lib") and Path.extname(name) == ".a" -> name |> Path.rootname() |> String.slice(3..-1//1)
      true -> name
    end
  end

  @doc """
  The repository targets each run took from the binary cache without coverage
  counters, as `%{test_run_id => [target name]}`; a run that took none has no
  entry. A remote package's targets carry its revision as their
  `external_hash`, and no coverage is kept outside the repository anyway; a
  local package has none, so it counts. Resource bundles and macros hold no
  code a test executes and never count. A hit the client reported as
  instrumented (`binary_cache_instrumented`) carries counters and is left out;
  a client that reports nothing leaves its hits counting as plain.

  A hit counts only when its binary replaced the target. The client fetches a
  binary for every hit but replaces a target only when its direct dependencies
  were all replaced, so a hit above a miss is built from source (or not built
  at all) and its fetched binary goes unused. The run's own targets say which:
  a hit is replaced when every target its `dependencies` name is a replaced
  hit too. A client that reports no dependencies leaves every hit replaced.
  """
  def uninstrumented_targets(_project_id, []), do: %{}

  def uninstrumented_targets(project_id, run_ids) do
    {events, since} = command_events(project_id, run_ids)

    events
    |> Map.keys()
    |> Coverage.id_chunks()
    |> Enum.flat_map(fn ids ->
      ClickHouseRepo.all(
        from(t in XcodeTarget,
          where: t.command_event_id in ^ids and t.inserted_at >= ^since,
          where: t.project_id in ^[0, project_id],
          where: fragment("? != 'miss'", t.binary_cache_hit),
          select: %{
            command_event_id: t.command_event_id,
            name: t.name,
            product: t.product,
            external_hash: t.external_hash,
            instrumented: t.binary_cache_instrumented,
            dependencies: t.dependencies
          }
        )
      )
    end)
    |> Enum.group_by(& &1.command_event_id)
    |> Enum.flat_map(fn {event, hits} ->
      replaced = replaced_targets(hits)

      for hit <- hits,
          MapSet.member?(replaced, hit.name),
          hit.external_hash == "" and hit.instrumented != true and hit.product not in @uncounted_products,
          do: {events[event], hit.name}
    end)
    |> Enum.group_by(fn {run_id, _name} -> run_id end, fn {_run_id, name} -> name end)
    |> Map.new(fn {run_id, names} -> {run_id, names |> Enum.uniq() |> Enum.sort()} end)
  end

  # The client's `CacheGraphMutator` rule, over one run's hits: a target is
  # replaced when it is a hit and every direct dependency is replaced, so a
  # miss keeps every target above it as source.
  defp replaced_targets(hits) do
    dependencies =
      Enum.reduce(hits, %{}, &Map.update(&2, &1.name, &1.dependencies, fn deps -> deps ++ &1.dependencies end))

    dependencies
    |> Map.keys()
    |> Enum.reduce(%{}, fn name, memo -> name |> replaced?(dependencies, memo) |> elem(1) end)
    |> Enum.filter(fn {_name, replaced} -> replaced end)
    |> MapSet.new(fn {name, _replaced} -> name end)
  end

  defp replaced?(name, dependencies, memo) do
    cond do
      Map.has_key?(memo, name) ->
        {memo[name], memo}

      not Map.has_key?(dependencies, name) ->
        {false, Map.put(memo, name, false)}

      true ->
        {replaced, memo} =
          Enum.reduce_while(dependencies[name], {true, Map.put(memo, name, false)}, fn dependency, {true, memo} ->
            case replaced?(dependency, dependencies, memo) do
              {true, memo} -> {:cont, {true, memo}}
              {false, memo} -> {:halt, {false, memo}}
            end
          end)

        {replaced, Map.put(memo, name, replaced)}
    end
  end

  @doc """
  The selective-testing hash and hit each run's command event reported per
  target. A run that ignored selective testing still hashes its targets,
  and reports them as misses. The targets are read by command event, from
  the time the earliest event was created: joined to the events, nothing
  bounded the read of a table ordered by time.
  """
  def selective_testing_hashes(_project_id, []), do: []

  def selective_testing_hashes(project_id, run_ids) do
    {events, since} = command_events(project_id, run_ids)

    events
    |> Map.keys()
    |> Coverage.id_chunks()
    |> Enum.flat_map(fn ids ->
      ClickHouseRepo.all(
        from(t in XcodeTarget,
          where: t.command_event_id in ^ids and t.inserted_at >= ^since,
          where: t.project_id in ^[0, project_id],
          where: not is_nil(t.selective_testing_hash),
          distinct: true,
          select: %{
            command_event_id: t.command_event_id,
            name: t.name,
            hash: t.selective_testing_hash,
            hit: t.selective_testing_hit
          }
        )
      )
    end)
    |> Enum.map(fn target ->
      target |> Map.delete(:command_event_id) |> Map.put(:test_run_id, events[target.command_event_id])
    end)
    |> Enum.uniq()
  end

  @doc """
  Whether a commit skipped, unchanged, every test target that reaches a file
  its nearest measured ancestor's runs (`basis_runs`) measured, as a function
  of the targets that compiled the file. `hits` are the targets selective
  testing skipped at the commit, as `{scheme, name, hash}`.

  A test target counts as unchanged when each basis run that executed it
  hashed it as every hit of the run's scheme did. The hash covers the target
  and everything it depends on, so what it executed, the app that hosts it
  launching included, is what it would execute again. It reaches the targets
  it depends on, directly or not, in the basis runs' graph. The answer is no
  whenever that graph can't tell: an executed or compiling target it doesn't
  name, a file no executed target reaches, or a client that reports no
  dependencies.
  """
  def skipped_unchanged(project_id, basis_runs, hits) do
    run_ids = Enum.map(basis_runs, & &1.test_run_id)
    graph = graph_targets(project_id, run_ids)
    dependencies = dependencies(graph)

    hashes =
      Enum.group_by(Enum.reject(graph, &is_nil(&1.hash)), &{&1.test_run_id, &1.name}, & &1.hash)

    hit_hashes = Enum.group_by(hits, fn {scheme, name, _hash} -> {scheme, name} end, &elem(&1, 2))
    schemes = Map.new(basis_runs, &{&1.test_run_id, &1.scheme})

    executed = executed_targets(project_id, run_ids)
    known? = Enum.all?(executed, fn {_run_id, name} -> Map.has_key?(dependencies, name) end)

    {unchanged, others} =
      Enum.split_with(executed, fn {run_id, name} ->
        ran = Enum.sort(Enum.uniq(Map.get(hashes, {run_id, name}, [])))
        hit = Enum.sort(Enum.uniq(Map.get(hit_hashes, {schemes[run_id], name}, [])))
        ran != [] and ran == hit
      end)

    reached_only_by(graph, dependencies, known?, {Enum.map(unchanged, &elem(&1, 1)), Enum.map(others, &elem(&1, 1))})
  end

  @doc """
  `skipped_unchanged/3` against one run of the pull request's earlier pushes:
  whether every test target that reaches a file is as it was in `run`, so
  that what the run covered in the file still stands.

  Here a target the run built or skipped itself counts too, not only one it
  executed: under the same hash, its tests are carried into both commits
  alike. One the run built without recording a test of it counts only when
  `ran_none?` says, by name, that it had none to run. The answer is no when the commit skipped a target the run
  doesn't name, or one of another scheme.
  """
  def unchanged_since_run(project_id, run, hits, ran_none?) do
    graph = graph_targets(project_id, [run.test_run_id])
    dependencies = dependencies(graph)
    executed = project_id |> executed_targets([run.test_run_id]) |> MapSet.new(&elem(&1, 1))
    hit_hashes = Enum.group_by(hits, &elem(&1, 1), &elem(&1, 2))
    tested = graph |> Enum.reject(&is_nil(&1.hash)) |> Enum.group_by(& &1.name)

    known? =
      Enum.all?(hits, fn {scheme, name, _hash} -> scheme == run.scheme and is_map_key(tested, name) end) and
        Enum.all?(executed, &is_map_key(dependencies, &1))

    {unchanged, others} =
      Enum.split_with(tested, fn {name, targets} ->
        same? = targets |> Enum.map(& &1.hash) |> Enum.uniq() == hit_hashes |> Map.get(name, []) |> Enum.uniq()
        skipped? = Enum.all?(targets, &(&1.hit in ["local", "remote"]))
        same? and (skipped? or MapSet.member?(executed, name) or ran_none?.(name))
      end)

    reached_only_by(graph, dependencies, known?, {Enum.map(unchanged, &elem(&1, 0)), Enum.map(others, &elem(&1, 0))})
  end

  defp dependencies(graph) do
    graph |> Enum.group_by(& &1.name, & &1.dependencies) |> Map.new(fn {name, lists} -> {name, Enum.concat(lists)} end)
  end

  # Whether some of the `unchanged` test targets and none of the `others`
  # reach a file, as a function of the targets that compiled it.
  defp reached_only_by(graph, dependencies, known?, {unchanged, others}) do
    names = Enum.group_by(graph, &product(&1), & &1.name)
    unchanged = reachable(unchanged, dependencies, MapSet.new())
    others = reachable(others, dependencies, MapSet.new())

    fn targets ->
      compiled = Enum.map(targets, &Map.get(names, compiled_product(&1), []))
      reached? = fn names, reach -> Enum.any?(names, &MapSet.member?(reach, &1)) end

      known? and [] not in compiled and Enum.any?(compiled, &reached?.(&1, unchanged)) and
        not Enum.any?(compiled, &reached?.(&1, others))
    end
  end

  # A file's targets are named by their product's file (`App.app`,
  # `Lib.framework`, `libLib.a`).
  defp compiled_product("lib" <> file) when binary_part(file, byte_size(file), -2) == ".a", do: Path.rootname(file)
  defp compiled_product(file), do: Path.rootname(file)

  defp product(%{product_name: "", name: name}), do: name
  defp product(%{product_name: product_name}), do: product_name

  defp reachable([], _dependencies, reached), do: reached

  defp reachable([name | rest], dependencies, reached) do
    if name in reached,
      do: reachable(rest, dependencies, reached),
      else: reachable(Map.get(dependencies, name, []) ++ rest, dependencies, MapSet.put(reached, name))
  end

  # Run ids come from the client, so another project's modules can carry one.
  defp executed_targets(project_id, run_ids) do
    run_ids
    |> Coverage.id_chunks()
    |> Enum.flat_map(fn ids ->
      ClickHouseRepo.all(
        from(m in TestModuleRun,
          where: m.project_id == ^project_id and m.test_run_id in ^ids,
          distinct: true,
          select: {m.test_run_id, m.name}
        )
      )
    end)
  end

  defp graph_targets(project_id, run_ids) do
    {events, since} = command_events(project_id, run_ids)

    events
    |> Map.keys()
    |> Coverage.id_chunks()
    |> Enum.flat_map(fn ids ->
      ClickHouseRepo.all(
        from(t in XcodeTarget,
          where: t.command_event_id in ^ids and t.inserted_at >= ^since,
          where: t.project_id in ^[0, project_id],
          select: %{
            command_event_id: t.command_event_id,
            name: t.name,
            product_name: t.product_name,
            hash: t.selective_testing_hash,
            hit: t.selective_testing_hit,
            dependencies: t.dependencies
          }
        )
      )
    end)
    |> Enum.map(&Map.put(&1, :test_run_id, events[&1.command_event_id]))
  end

  # The runs' command events, by id, and the earliest time their targets can
  # have been written. `xcode_targets` is ordered by `inserted_at` and every
  # project's rows share it, so without that bound a read by event scans the
  # targets every project wrote since the table's retention began. An event's
  # targets are written in the request that creates it, stamped with the
  # server's clock truncated to the second, so they land at or after its
  # `created_at`; the margin is `Tuist.Xcode.xcode_targets_preload_query/1`'s.
  @targets_written_margin -300

  defp command_events(project_id, run_ids) do
    events =
      run_ids
      |> Coverage.id_chunks()
      |> Enum.flat_map(fn runs ->
        ClickHouseRepo.all(
          from(e in Event,
            where: e.project_id == ^project_id and e.test_run_id in ^runs,
            select: {e.id, e.test_run_id, e.created_at}
          )
        )
      end)

    since =
      events
      |> Enum.map(&elem(&1, 2))
      |> Enum.min(NaiveDateTime, fn -> NaiveDateTime.utc_now() end)
      |> NaiveDateTime.add(@targets_written_margin, :second)
      |> NaiveDateTime.truncate(:second)

    {Map.new(events, fn {id, run_id, _created_at} -> {id, run_id} end), since}
  end
end
