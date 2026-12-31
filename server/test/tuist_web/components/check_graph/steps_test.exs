defmodule TuistWeb.CheckGraph.StepsTest do
  use ExUnit.Case, async: true

  alias Tuist.Checks.Job
  alias Tuist.Checks.Target
  alias TuistWeb.CheckGraph
  alias TuistWeb.CheckGraph.Steps

  @at ~U[2026-12-31 10:00:00Z]

  defp job(id, target, opts \\ []) do
    struct!(
      %Job{
        id: id,
        trigger: "ci",
        verb: "build",
        target: target,
        status: "running",
        token_id: "token",
        started_at: @at,
        configuration: %{"os" => "linux", "arch" => "x86_64", "tokens" => [], "flags" => %{}}
      },
      opts
    )
  end

  defp mac(id, target, opts \\ []), do: job(id, target, [configuration: %{"os" => "macos", "arch" => "aarch64"}] ++ opts)

  defp target(id, status, deps \\ [], opts \\ []),
    do: struct!(%Target{target_id: id, status: status, deps: deps, kind: "genrule"}, opts)

  defp build(jobs_with_targets) do
    jobs = Enum.map(jobs_with_targets, &elem(&1, 0))
    reported = for {job, targets} <- jobs_with_targets, targets != [], into: %{}, do: {job.id, targets}
    jobs |> Steps.build(reported) |> Map.new(&{&1.target_id, &1})
  end

  defp statuses(steps), do: Map.new(steps, fn {id, step} -> {id, step.status} end)

  test "machines that need the same dependency share it" do
    steps =
      build([
        {job(1, "app"), [target("app", :running, ["core"]), target("core", :cached, ["net"]), target("net", :cached)]},
        {job(2, "cli"), [target("cli", :queued, ["core"]), target("core", :passed, ["net"], log_bytes: 9)]}
      ])

    assert statuses(steps) == %{"app" => :running, "cli" => :queued, "core" => :passed, "net" => :cached}
    # It shows the machine that built it, which has its log.
    assert %{job: %{id: 2}, log_bytes: 9, target: %Target{}, requested_by: []} = steps["core"]
    assert [%{id: 1}] = steps["app"].requested_by
  end

  test "a shared dependency that one machine still builds, or failed to, says so" do
    status = fn first, second ->
      steps = build([{job(1, "app"), [target("core", first)]}, {job(2, "cli"), [target("core", second)]}])
      steps["core"].status
    end

    assert status.(:failed, :passed) == :failed
    assert status.(:passed, :running) == :running
    assert status.(:queued, :cached) == :cached
  end

  test "what two jobs asked for is done when both are" do
    built = {job(1, "app", status: "passed"), [target("app", :passed)]}

    assert %{"app" => %{status: :queued, note: :waiting, requested_by: [_, _]}} =
             build([built, {job(2, "app", verb: "test", status: "queued"), []}])

    assert %{"app" => %{status: :not_run}} = build([built, {job(2, "app", verb: "test", status: "cancelled"), []}])
    assert %{"app" => %{status: :passed}} = build([built, {job(2, "app", status: "passed"), [target("app", :cached)]}])
  end

  test "a target built for two systems is two, and each step names its system" do
    core = target("lib/core", :passed, [], generated_by: "cargo")

    steps =
      build([
        {job(1, "app"), [target("app", :running, ["lib/core"]), core]},
        {mac(2, "app"), [target("app", :failed, ["lib/core"]), core]}
      ])

    assert statuses(steps) == %{
             "app (Linux)" => :running,
             "app (macOS)" => :failed,
             "lib/core (Linux)" => :passed,
             "lib/core (macOS)" => :passed
           }

    assert steps["app (macOS)"].deps == ["lib/core (macOS)"]
    assert steps["lib/core (macOS)"].generated_by == "cargo (macOS)"
    assert steps["app (macOS)"].target.target_id == "app"
    assert CheckGraph.name("lib/core (macOS)") == "core"
    assert CheckGraph.location("lib/core (macOS)") == "macOS · lib"
    assert CheckGraph.location("app") == nil
  end

  test "flags that change the build tell its targets apart too" do
    release = %{"os" => "linux", "platform" => "//platforms:arm", "flags" => %{"mode" => "release"}}
    steps = build([{job(1, "app"), []}, {job(2, "app", configuration: release), []}])
    assert Map.keys(steps) == ["app (Linux)", "app (Linux, -platforms-arm, mode=release)"]
    assert CheckGraph.name("app (Linux, -platforms-arm, mode=release)") == "app"
  end

  test "a target is drawn before its machine reports anything" do
    note = fn job -> then(build([{job, []}])["app"], &{&1.status, &1.note}) end

    assert note.(job(1, "app", status: "queued")) == {:queued, :waiting}
    assert note.(job(1, "app")) == {:queued, :preparing}
    # Nothing will ever be heard from it.
    assert note.(job(1, "app", token_id: nil)) == {:running, nil}
    assert note.(job(1, "app", token_id: nil, status: "passed")) == {:passed, nil}
    assert note.(job(1, "app", status: "cancelled")) == {:not_run, nil}
  end

  test "a machine that fails without a failed target blames the one it was asked for" do
    failed = job(1, "app", status: "failed")
    assert %{"app" => %{status: :failed, target: nil}} = build([{failed, []}])

    steps = build([{failed, [target("app", :passed, ["core"]), target("core", :passed)]}])
    assert statuses(steps) == %{"app" => :failed, "core" => :passed}

    # Struo fails the requested target along with the one that broke.
    steps = build([{failed, [target("app", :failed, ["core"]), target("core", :failed)]}])
    assert statuses(steps) == %{"app" => :not_run, "core" => :failed}
  end

  test "what `struo run` starts waits for what the plan built first" do
    targets = [target("deploy", :failed, [], kind: nil), target("app", :failed, ["core"]), target("core", :failed)]
    steps = build([{job(1, "deploy", verb: "run", status: "failed"), targets}])
    assert steps["deploy"].deps == ["app"]
    assert statuses(steps) == %{"app" => :not_run, "core" => :failed, "deploy" => :not_run}
  end

  test "affected tests are one step until the machine says which they are" do
    affected = job("id", nil, verb: "test")
    assert %{"affected:id" => %{status: :queued, note: :preparing}} = build([{affected, []}])
    assert CheckGraph.name("affected:id") == "Affected tests"
    assert CheckGraph.location("affected:id") == nil
    assert CheckGraph.full_name("affected:id (macOS)") == "Affected tests (macOS)"

    steps = build([{affected, [target("a", :running, ["core"]), target("b", :passed), target("core", :passed)]}])
    assert Map.keys(steps) == ["a", "b", "core"]
    assert {[_], [_], []} = {steps["a"].requested_by, steps["b"].requested_by, steps["core"].requested_by}

    # None of them failed, so the job's own step does.
    steps = build([{%{affected | status: "failed"}, [target("a", :passed)]}])
    assert statuses(steps) == %{"a" => :passed, "affected:id" => :failed}
  end
end
