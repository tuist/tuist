defmodule Mix.Tasks.Tuist.Test.Build do
  @shortdoc "Build for testing once and plan the test shards"

  @moduledoc """
  Compiles the project for testing, splits its tests into shards, and uploads
  the build so every shard can test without compiling again.

      mix tuist.test.build --shard-max 4 [ARGS...]

  Run it once per pipeline, on one machine. Then run `mix tuist.test` (or
  `mix test`, if you aliased it) on each shard with `TUIST_SHARD_INDEX` set:
  it downloads the build, runs only that shard's tests, and reports them as
  part of one test run.

  Tuist balances the shards with how long each test module took in earlier
  runs. Modules it has not seen yet get an estimate. Modules that `use` a
  case with `async: true` run alongside each other and the others one at a
  time, and the shards are balanced by that, with how many ran at once in
  earlier shards.

  ## Options

    * `--shard-max N` - the most shards to split into (default 2)
    * `--shard-min N` - the fewest shards to split into
    * `--shard-total N` - an exact number of shards, instead of a range
    * `--shard-max-duration MS` - the longest a shard should take, in
      milliseconds; Tuist picks the number of shards to fit
    * `--shard-reference REF` - the name the shards find the plan by. Derived
      from the pipeline run on GitHub Actions, GitLab, CircleCI and Buildkite;
      set it, or `TUIST_SHARD_REFERENCE`, anywhere else
    * `--no-upload` - plan the shards without uploading the build; each shard
      then compiles for itself
    * `--no-selective-testing` - plan every test module, even when the
      project selects tests by coverage; see "Coverage-based test selection"
      in `mix tuist.test`
    * `--cover` - instrument the build for native coverage once, so shards
      running `mix tuist.test --cover` don't each do it; see "Coverage" below.
      A plan selects tests with or without it; only `--cover` shards record
      evidence for later runs
    * `--scheme LABEL` - the execution variant the shards run as, which
      `mix tuist.test --scheme` also names: selection then decides from
      runs of the same variant
    * `--url`, `--project` - as in `mix tuist.test`

  Every other argument is forwarded to `mix compile`.

  ## What the shards need

  The same checkout, the same Elixir and Erlang versions, and `mix deps.get`.
  The uploaded build is the `_build/test` directory; dependency sources stay
  in `deps/`.

  ## Coverage

  `mix tuist.test --cover` counts lines with the runtime's native line
  counters, recompiling the modules with them when they don't carry them yet.
  With `--cover`, the project's modules and consolidated protocols are
  recompiled once, here, so the shards don't each do it.

  ## Output

  On GitHub Actions the shard indexes are written to `GITHUB_OUTPUT` as
  `matrix={"shard":[0,1,...]}`, ready for a job matrix. Elsewhere the plan is
  written to `.tuist-shard-matrix.json`.
  """

  use Mix.Task

  alias TuistEx.Analytics.Args
  alias TuistEx.Analytics.Coverage
  alias TuistEx.Analytics.Isolated
  alias TuistEx.Analytics.Shards
  alias TuistEx.Analytics.TestSelection

  @preferred_cli_env :test

  @switches [
    url: :string,
    project: :string,
    scheme: :string,
    shard_max: :integer,
    shard_min: :integer,
    shard_total: :integer,
    shard_max_duration: :integer,
    shard_reference: :string
  ]

  def run(args) do
    case Args.ensure_env(:test, "tuist.test.build", args) do
      :ok -> run_in_test_env(args)
      {:reexecuted, 0} -> :ok
      {:reexecuted, status} -> exit({:shutdown, status})
    end
  end

  defp run_in_test_env(args) do
    if Mix.Project.umbrella?(),
      do:
        Mix.raise(
          "Tuist does not shard from an umbrella's root yet. Run this inside one of its applications."
        )

    {options, compile_args} = Args.split(args, @switches)
    {upload?, compile_args} = pop_flag(compile_args, "--no-upload")
    {select?, compile_args} = pop_flag(compile_args, "--no-selective-testing")
    cover? = "--cover" in TuistEx.Analytics.Coverage.with_configured(compile_args)
    compile_args = List.delete(compile_args, "--cover")
    options = Keyword.put_new(options, :shard_max, 2)
    Application.put_env(:tuist_ex, :analytics_options, Keyword.take(options, [:url, :project]))

    reference = unwrap(Shards.reference(options))

    # Before compiling: a test file that cannot be parsed stops the plan here.
    {units, concurrent} = Shards.scan()
    if units == %{}, do: Mix.raise("No test files found, so there is nothing to shard.")

    Mix.Task.run("compile", compile_args)

    if cover? do
      {count, skipped} =
        Coverage.instrument([Mix.Project.compile_path(), Mix.Project.consolidation_path()])

      Mix.shell().info(
        "Tuist: instrumented #{Shards.count(count, "module")} for native coverage" <>
          if(skipped == [],
            do: "",
            else: " (#{length(skipped)} without debug info left as they were)"
          )
      )
    end

    {modules, options} =
      select(
        units,
        options,
        Mix.Tasks.Tuist.Test.selects?(coverage: cover?, no_selective_testing: not select?)
      )

    plan = unwrap(Shards.create_plan(reference, modules, concurrent, options))
    shards = plan["shards"] || []

    Mix.shell().info(
      "Tuist: planned #{Shards.count(length(shards), "shard")} for #{Shards.count(map_size(units), "test file")} (#{reference})"
    )

    for shard <- shards do
      Mix.shell().info(
        "  Shard #{shard["index"]}: #{Shards.count(length(shard["test_targets"]), "test file")}, about #{seconds(shard["estimated_duration_ms"])}"
      )
    end

    if upload? do
      size = unwrap(Shards.upload_build(reference, Mix.Project.build_path(), options))
      Mix.shell().info("Tuist: uploaded the build (#{Float.round(size / 1_048_576, 1)} MB)")
    end

    write_matrix(reference, shards)
    :ok
  end

  # Coverage-based test selection decides once, here, for every shard. A
  # selection plans only the modules with something selected, and each shard
  # leaves the rest of the run's skip list out of its files. One that left
  # nothing still plans every module, so each shard reports the run. A run
  # with a reason plans every module, and the shards run everything and
  # still report the run, so the test runs show why nothing was skipped.
  defp select(units, options, false), do: {Map.keys(units), options}

  defp select(units, options, true) do
    # The commit's history goes up first, as in `mix tuist.test`: the shards
    # upload it only once they report, long after this selection.
    history = Mix.Tasks.Tuist.Test.selection_history(Keyword.put(options, :coverage, true))
    decide_options = Mix.Tasks.Tuist.Test.selection_options(options, history)
    index = TestSelection.index(TestSelection.test_files())

    outcome =
      case Isolated.run(fn -> TestSelection.decide(index, decide_options) end, 600_000) do
        {:error, reason} -> {:failed, reason}
        outcome -> outcome
      end

    TestSelection.report(outcome)

    case outcome do
      {:selected, %{run_id: run_id, skipped_tests: skipped}} ->
        modules =
          case TestSelection.selected_units(units, index, skipped) do
            [] -> Map.keys(units)
            selected -> selected
          end

        {modules, Keyword.put(options, :test_impact_run_id, run_id)}

      {:fallback, %{run_id: run_id}} ->
        {Map.keys(units), Keyword.put(options, :test_impact_run_id, run_id)}

      _outcome ->
        {Map.keys(units), options}
    end
  end

  defp pop_flag(args, flag), do: {flag not in args, List.delete(args, flag)}

  defp unwrap({:ok, value}), do: value
  defp unwrap({:error, reason}) when is_binary(reason), do: Mix.raise(reason)
  defp unwrap({:error, reason}), do: Mix.raise("Tuist sharding failed: #{inspect(reason)}")

  defp seconds(nil), do: "an unknown time"
  defp seconds(ms), do: "#{Float.round(ms / 1000, 1)}s"

  @doc false
  def write_matrix(reference, shards, environment \\ &System.get_env/1) do
    indexes = Enum.map(shards, & &1["index"])

    case environment.("GITHUB_OUTPUT") do
      path when is_binary(path) and path != "" ->
        File.write!(path, "matrix=#{JSON.encode!(%{shard: indexes})}\n", [:append])
        Mix.shell().info("Tuist: wrote the shard matrix to GITHUB_OUTPUT")

      _ ->
        path = ".tuist-shard-matrix.json"

        File.write!(
          path,
          JSON.encode!(%{reference: reference, shard_count: length(shards), shards: shards})
        )

        Mix.shell().info("Tuist: wrote the shard plan to #{path}")
    end
  end
end
