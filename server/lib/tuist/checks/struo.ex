defmodule Tuist.Checks.Struo do
  @moduledoc """
  The scripts a run's runner jobs execute and how their plan is read.

  Struo's `trigger(...)` declarations in the repository's root `struo.star`
  are its checks. The planning job asks Struo which of them an event
  starts (`plan_script/0`), which evaluates `struo.star` in Struo's Starlark
  sandbox and runs nothing from the repository.

  Each `invoke` entry then runs as an ordinary `struo build`, `test` or `run`
  (`job_script/4`) instead of `struo run --trigger`: a trigger run ignores the
  shared cache, runs its entries one after another and needs one platform for
  all of them.
  """

  # Every job of a run uses one release, so planning and running agree on the
  # language. The digests are the release assets', from GitHub.
  @version "4.12.0"
  @assets %{
    linux: {"x86_64-unknown-linux-gnu", "de981ce21e67238457b501170eabe665d27dc6ab9df76d2b6736a5c1e6073774"},
    macos: {"aarch64-apple-darwin", "47be7fcf2c0069cff5b134852d422d32650391474585eb01879f49c77c3258e8"}
  }
  @verbs ~w(build test run)
  @max_jobs 100
  @no_tests "struo: no tests to run. `struo query tests` lists the test targets Struo knows about"

  def version, do: @version

  @doc """
  Prints the plan to Tuist. `struo query workflows` says which triggers the
  event starts but not what they invoke, which `struo query triggers` does, so
  the plan is both. The first fails after printing what it could not read,
  which the plan then carries as diagnostics.
  """
  def plan_script do
    install(:linux) <>
      """
      plan=$(mktemp -d)
      printf '%s' "$TUIST_CHECKS_EVENT" >"$plan/event.json"
      struo --format json query workflows --at "$TUIST_JOB_COMMIT_SHA" --event "$plan/event.json" >"$plan/workflows.json" || true
      struo --format json query triggers >"$plan/triggers.json" || true
      for file in workflows triggers; do
        [ -s "$plan/$file.json" ] || { echo "Struo could not read struo.star." >&2; exit 1; }
      done
      { printf '{"workflows":'; cat "$plan/workflows.json"; printf ',"triggers":'; cat "$plan/triggers.json"; printf '}'; } >"$plan/plan.json"
      curl -fsS --retry 3 -X POST "$TUIST_URL/api/internal/checks/plan" \\
        -H "Authorization: Bearer $TUIST_CHECKS_TOKEN" -H "Content-Type: application/json" --data-binary "@$plan/plan.json"
      echo "Planned the workflow jobs of $TUIST_JOB_COMMIT_SHA"
      """
  end

  @doc """
  Runs one job. `changed_files` are the paths an `affected` job selects tests
  by, or nil to run every test.
  """
  def job_script(platform, job, prepare, changed_files) do
    install(platform) <>
      ~s([ -z "${TUIST_SECRETS_NOTICE:-}" ] || echo "$TUIST_SECRETS_NOTICE" >&2\n) <>
      prepare(prepare) <> run(job, changed_files)
  end

  defp run(%{target: nil}, []), do: "echo 'The change touches no files, so it affects no tests.'\n"

  # `struo test` fails when nothing is affected, which `struo run --trigger`
  # passes. Only its own last line tells that from a failed test. Another
  # release that words it differently fails the job rather than hide a failure.
  defp run(%{target: nil} = job, changed_files) do
    """
    #{announce(job, changed_files)}
    tuist_log=$(mktemp)
    tuist_status=0
    #{command(job, changed_files)} 2>&1 | tee "$tuist_log" || tuist_status=$?
    if [ "$tuist_status" -ne 0 ] && [ "$(tail -n 1 "$tuist_log")" = #{quote_arg(@no_tests)} ]; then
      echo "The change affects no tests."
      tuist_status=0
    fi
    exit "$tuist_status"
    """
  end

  defp run(job, changed_files), do: announce(job, changed_files) <> "\n" <> command(job, changed_files) <> "\n"

  defp announce(job, changed_files), do: "echo " <> quote_arg("$ struo " <> Enum.join(arguments(job, changed_files), " "))

  defp command(job, changed_files), do: Enum.map_join(["struo" | arguments(job, changed_files)], " ", &quote_arg/1)

  defp arguments(%{target: nil, configuration: configuration}, nil), do: ["test", "--all"] ++ config(configuration)

  defp arguments(%{target: nil, configuration: configuration}, files),
    do: ["test"] ++ Enum.map(files, &"--changed-path=#{&1}") ++ config(configuration)

  defp arguments(job, _files), do: [job.verb, job.target] ++ config(job.configuration)

  defp config(configuration) do
    pairs =
      [{"os", configuration["os"]}, {"arch", configuration["arch"]}] ++
        Enum.map(configuration["tokens"], &{"token", &1}) ++
        if(configuration["platform"], do: [{"platform", configuration["platform"]}], else: []) ++
        Enum.sort(configuration["flags"])

    Enum.flat_map(pairs, fn {key, value} -> ["--config", "#{key}=#{value}"] end)
  end

  defp install(platform) do
    {target, digest} = Map.fetch!(@assets, platform)
    archive = "struo-#{@version}-#{target}.tar.gz"

    """
    struo_dir=$(mktemp -d)
    curl -fsSL --retry 3 "https://github.com/tuist/struo/releases/download/#{@version}/#{archive}" -o "$struo_dir/struo.tar.gz"
    echo "#{digest}  $struo_dir/struo.tar.gz" | #{if platform == :macos, do: "shasum -a 256", else: "sha256sum"} -c - >/dev/null
    tar -xzf "$struo_dir/struo.tar.gz" -C "$struo_dir"
    struo_bin=$(find "$struo_dir" -type f -name struo | head -n 1)
    chmod +x "$struo_bin"
    export PATH="$(dirname "$struo_bin"):$PATH"
    """ <> libraries(platform)
  end

  # Struo's Linux binary links ALSA for `--sound`, which the runner image
  # doesn't have. Ubuntu 24.04 renamed the package. `grep -q` would end `ldd`
  # early, which `pipefail` counts as a failure.
  defp libraries(:linux) do
    """
    if ldd "$struo_bin" | grep 'libasound.so.2 => not found' >/dev/null; then
      sudo apt-get update -qq >/dev/null
      struo_asound=libasound2
      if apt-cache show libasound2t64 >/dev/null 2>&1; then struo_asound=libasound2t64; fi
      sudo apt-get install -y -qq --no-install-recommends "$struo_asound" >/dev/null
    fi
    """
  end

  defp libraries(:macos), do: ""

  # The script installs what the targets need; mise's shims make its tools
  # available to the command after it, as in remote builds.
  defp prepare(path) do
    if(path, do: "./#{quote_arg(path)}\n", else: "") <>
      """
      export PATH="$HOME/.local/bin:$PATH"
      if command -v mise >/dev/null 2>&1; then
        eval "$(mise activate bash --shims)"
      fi
      """
  end

  @doc "The part of a posted plan `jobs/1` reads: Struo's answers also carry its declaration schema and hints."
  def trim_plan(plan) do
    for {query, keys} <- [{"workflows", ["workflows", "diagnostics"]}, {"triggers", ["triggers"]}],
        is_map(plan[query]),
        into: %{},
        do: {query, Map.take(plan[query], keys)}
  end

  @doc """
  The jobs a plan starts, in declaration order: `{:ok, jobs}`, or
  `{:error, message}` when Struo could not read the triggers or the plan is
  not one.
  """
  def jobs(%{"workflows" => %{"diagnostics" => [_ | _] = diagnostics}}) do
    {:error, Enum.map_join(diagnostics, "\n", &to_string(&1["message"]))}
  end

  def jobs(%{"workflows" => %{"workflows" => workflows}, "triggers" => %{"triggers" => triggers}})
      when is_list(workflows) and is_list(triggers) do
    started = for %{"source" => "trigger", "started" => true, "id" => id} <- workflows, do: id

    entries =
      for %{"id" => id, "invoke" => invoke} when is_binary(id) and is_list(invoke) <- triggers,
          id in started,
          entry <- invoke,
          do: job(id, entry)

    cond do
      :invalid in entries -> {:error, "Struo's plan has an entry Tuist can't run."}
      length(entries) > @max_jobs -> {:error, "The event starts #{length(entries)} jobs; a run can have #{@max_jobs}."}
      true -> {:ok, entries}
    end
  end

  def jobs(_plan), do: {:error, "Struo could not read the triggers in struo.star."}

  defp job(trigger, %{"verb" => verb, "configuration" => %{"os" => os, "arch" => arch} = configuration} = entry)
       when verb in @verbs and is_binary(os) and is_binary(arch) do
    case target(entry) do
      {:ok, target} ->
        %{
          trigger: trigger,
          verb: verb,
          target: target,
          configuration: %{
            "os" => os,
            "arch" => arch,
            "tokens" => configuration["tokens"] || [],
            "platform" => configuration["platform"],
            "flags" => configuration["flags"] || %{}
          }
        }

      :error ->
        :invalid
    end
  end

  defp job(_trigger, _entry), do: :invalid

  defp target(%{"affected" => true, "verb" => "test"}), do: {:ok, nil}
  defp target(%{"affected" => true}), do: :error

  # A target that starts with a dash would be an option of the command.
  defp target(%{"target" => target}) when is_binary(target),
    do: if(target =~ ~r/\A[^-\s]/, do: {:ok, target}, else: :error)

  defp target(_entry), do: :error

  @doc "The runner platform a configuration builds on, or nil when Tuist has none."
  def platform(%{"os" => "linux", "arch" => arch}) when arch in ["x86_64", "amd64"], do: :linux
  def platform(%{"os" => os, "arch" => arch}) when os in ["macos", "darwin"] and arch in ["aarch64", "arm64"], do: :macos
  def platform(_configuration), do: nil

  defp quote_arg(value), do: "'" <> String.replace(value, "'", ~S('\'')) <> "'"
end
