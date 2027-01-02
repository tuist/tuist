defmodule Tuist.Runners.ImageRolloutsTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import TuistTestSupport.Fixtures.AccountsFixtures

  alias Tuist.Repo
  alias Tuist.Runners.ImageLineHold
  alias Tuist.Runners.ImageRollout
  alias Tuist.Runners.ImageRolloutLine
  alias Tuist.Runners.ImageRollouts
  alias Tuist.Runners.ImageRolloutWaveAssignment
  alias Tuist.Runners.ImageStaging
  alias Tuist.Runners.LineImages
  alias Tuist.Runners.RunnerSession
  alias Tuist.Runners.WorkflowJob

  @digest "sha256:" <> String.duplicate("a", 64)
  @line_pool "tuist-ber1-b27"
  @candidate_pool "tuist-ber1-b27-candidate"

  setup do
    tuist = account_fixture()
    stub_flagged([tuist])
    stub(LineImages, :open_candidate, fn _pool, _image -> :ok end)
    stub(LineImages, :promote, fn _line, _image -> :ok end)
    stub(LineImages, :close_candidate, fn _pool -> :ok end)
    stub(ImageStaging, :staged?, fn _platform, _line, _since -> false end)
    %{tuist: tuist}
  end

  defp stub_flagged(accounts) do
    gates =
      Enum.map(accounts, &%FunWithFlags.Gate{type: :actor, for: "account:#{&1.id}", enabled: true}) ++
        [%FunWithFlags.Gate{type: :actor, for: "account:999999999", enabled: false}]

    stub(FunWithFlags, :get_flag, fn :runner_image_candidate_rollout ->
      %FunWithFlags.Flag{name: :runner_image_candidate_rollout, gates: gates}
    end)
  end

  defp line(key \\ "bundle-27.stacked", pool \\ @candidate_pool) do
    %{
      line: key,
      candidate_pool: pool,
      baseline_image: "ghcr.io/tuist/runner@#{@digest}",
      target_image: "ghcr.io/tuist/runner@#{@digest}"
    }
  end

  defp linux_line do
    image = "ghcr.io/tuist/tuist-linux-runner@#{@digest}"

    %{
      line: "linux.4vcpu-16gb",
      candidate_pool: "tuist-runner-pool-linux-4vcpu-16gb-candidate",
      baseline_image: image,
      target_image: image
    }
  end

  defp linux_job(account) do
    Repo.insert!(%WorkflowJob{
      workflow_job_id: System.unique_integer([:positive]),
      account_id: account.id,
      fleet_name: "tuist-runner-pool-linux-4vcpu-16gb",
      status: "completed",
      conclusion: "success",
      platform: "linux",
      enqueued_at: DateTime.utc_now()
    })
  end

  defp macos_jobs(account, count) do
    for _ <- 1..count//1 do
      Repo.insert!(%WorkflowJob{
        workflow_job_id: System.unique_integer([:positive]),
        account_id: account.id,
        fleet_name: @line_pool,
        status: "completed",
        conclusion: "success",
        platform: "macos",
        enqueued_at: DateTime.utc_now()
      })
    end
  end

  # A job routed to the candidate pool and run by `pod_pool`'s runner.
  defp outcome(account, pod_pool, conclusion) do
    id = System.unique_integer([:positive])
    now = DateTime.utc_now()

    Repo.insert!(%WorkflowJob{
      workflow_job_id: id,
      account_id: account.id,
      fleet_name: @candidate_pool,
      status: "completed",
      conclusion: conclusion,
      platform: "macos",
      enqueued_at: now
    })

    Repo.insert!(%RunnerSession{
      account_id: account.id,
      workflow_job_id: id,
      executed_workflow_job_id: id,
      fleet_name: @candidate_pool,
      pod_name: "#{pod_pool}-runner-#{id}",
      started_at: now,
      inserted_at: DateTime.truncate(now, :second),
      updated_at: DateTime.truncate(now, :second)
    })
  end

  defp ago(seconds), do: DateTime.utc_now() |> DateTime.add(-seconds, :second) |> DateTime.truncate(:second)

  defp set(%ImageRollout{} = rollout, attrs) do
    rollout |> Ecto.Changeset.change(attrs) |> Repo.update!()
  end

  defp set_lines(rollout, attrs) do
    ImageRolloutLine
    |> where([l], l.runner_image_rollout_id == ^rollout.id)
    |> Repo.update_all(set: attrs)
  end

  defp reload(rollout), do: Repo.get!(ImageRollout, rollout.id)

  defp actions(rollout), do: rollout |> ImageRollouts.events() |> Enum.map(& &1.action)

  defp promoted_metadata(rollout) do
    [%{metadata: metadata}] = rollout |> ImageRollouts.events() |> Enum.filter(&(&1.action == "line_promoted"))
    metadata
  end

  defp waves(rollout) do
    ImageRolloutWaveAssignment
    |> where([a], a.runner_image_rollout_id == ^rollout.id)
    |> select([a], {a.account_id, a.wave})
    |> Repo.all()
    |> Map.new()
  end

  # Staged, probe passed and wave 0 started, as a progressive rollout is
  # once its lines are ready.
  defp running_wave(wave, opts \\ []) do
    {:ok, rollout} = ImageRollouts.start_rollout("0.84.0", [line()], mode: :progressive)
    set_lines(rollout, staged_at: Keyword.get(opts, :staged_at, ago(3600)), probe_status: :passed)
    set(rollout, current_wave: wave, wave_started_at: Keyword.get(opts, :wave_started_at, ago(60)))
  end

  describe "start_rollout/3" do
    test "puts flagged accounts in wave 0 and splits the rest by recent macOS jobs, fewest first", %{tuist: tuist} do
      macos_jobs(tuist, 50)
      customers = for count <- [8, 1, 7, 2, 6, 3, 5, 4], do: {account_fixture(), count}
      for {account, count} <- customers, do: macos_jobs(account, count)
      idle = account_fixture()

      {:ok, rollout} = ImageRollouts.start_rollout("0.84.0", [line()], mode: :progressive)

      by_usage = customers |> Enum.sort_by(&elem(&1, 1)) |> Enum.map(&elem(&1, 0).id)
      # 8 customers: wave 1 takes ceil(8 × 5%) = 1, wave 2 ceil(7 × 25%) = 2, wave 3 the other 5.
      expected =
        Map.new(
          [{tuist.id, 0}] ++
            Enum.zip(by_usage, [1, 2, 2, 3, 3, 3, 3, 3])
        )

      assert waves(rollout) == expected
      refute Map.has_key?(waves(rollout), idle.id)
      assert rollout.status == :running and rollout.wave_started_at == nil
    end

    test "supersedes the active rollout" do
      {:ok, first} = ImageRollouts.start_rollout("0.84.0", [line()], mode: :progressive)
      {:ok, second} = ImageRollouts.start_rollout("0.84.1", [line()], mode: :progressive)

      assert reload(first).status == :superseded
      assert ImageRollouts.active_rollout().id == second.id
      assert "superseded" in actions(first)
    end

    test "rejects a target image that is not pinned by digest and leaves the active rollout alone" do
      {:ok, first} = ImageRollouts.start_rollout("0.84.0", [line()], mode: :progressive)

      assert {:error, %Ecto.Changeset{}} =
               ImageRollouts.start_rollout("0.84.1", [%{line() | target_image: "ghcr.io/tuist/runner:0.84.1"}])

      assert reload(first).status == :running
    end

    test "a Linux rollout leaves the macOS one running and splits accounts by their Linux jobs", %{tuist: tuist} do
      macos_customer = account_fixture()
      linux_customer = account_fixture()
      macos_jobs(macos_customer, 5)
      linux_job(linux_customer)

      {:ok, macos} = ImageRollouts.start_rollout("0.84.0", [line()], mode: :progressive)
      {:ok, linux} = ImageRollouts.start_rollout("0.84.0", [linux_line()], mode: :progressive, platform: :linux)

      assert reload(macos).status == :running
      assert ImageRollouts.active_rollout(:macos).id == macos.id
      assert ImageRollouts.active_rollout(:linux).id == linux.id
      assert waves(linux) == %{tuist.id => 0, linux_customer.id => 1}

      {:ok, next} = ImageRollouts.start_rollout("0.84.1", [linux_line()], mode: :progressive, platform: :linux)
      assert reload(linux).status == :superseded
      assert ImageRollouts.active_rollout(:linux).id == next.id
      assert reload(macos).status == :running
    end

    test "is expedited outside production, without waves" do
      {:ok, rollout} = ImageRollouts.start_rollout("0.84.0", [line()])

      assert rollout.mode == :expedited
      assert waves(rollout) == %{}
    end
  end

  describe "sync/0" do
    test "an expedited rollout promotes once every unskipped line is staged" do
      {:ok, rollout} = ImageRollouts.start_rollout("0.84.0", [line("a"), line("b"), line("c")])
      {:ok, _} = ImageRollouts.record_staged(rollout, "a")
      {:ok, _} = ImageRollouts.skip_line(rollout, "c", "host image budget full")

      ImageRollouts.sync()
      assert reload(rollout).status == :running

      {:ok, _} = ImageRollouts.record_staged(rollout, "b")
      ImageRollouts.sync()

      assert reload(rollout).status == :completed
      promoted = rollout |> ImageRollouts.lines() |> Map.new(&{&1.line, &1.promoted_at != nil})
      assert promoted == %{"a" => true, "b" => true, "c" => false}
    end

    test "a Linux line soaks only once its probe passed, as a macOS line does" do
      {:ok, linux} = ImageRollouts.start_rollout("0.84.0", [linux_line()], mode: :progressive, platform: :linux)
      set_lines(linux, staged_at: ago(3600))
      set(linux, wave_started_at: ago(20 * 60), wave_healthy_since: ago(16 * 60))

      ImageRollouts.sync()
      assert %ImageRollout{current_wave: 0, wave_healthy_since: nil} = reload(linux)

      {:ok, _} = ImageRollouts.record_probe(linux, "linux.4vcpu-16gb", :passed)
      set(reload(linux), wave_healthy_since: ago(16 * 60))
      ImageRollouts.sync()

      assert reload(linux).current_wave == 1
    end

    test "wave 0 starts only once every line is staged, and routes only its accounts", %{tuist: tuist} do
      customer = account_fixture()
      macos_jobs(customer, 3)
      {:ok, rollout} = ImageRollouts.start_rollout("0.84.0", [line()], mode: :progressive)

      ImageRollouts.sync()
      assert reload(rollout).wave_started_at == nil
      assert ImageRollouts.candidate_routing(tuist.id, @candidate_pool) == false

      {:ok, _} = ImageRollouts.record_staged(rollout, "bundle-27.stacked")
      ImageRollouts.sync()

      assert %ImageRollout{current_wave: 0, wave_started_at: %DateTime{}} = reload(rollout)
      assert ImageRollouts.candidate_routing(tuist.id, @candidate_pool) == true
      assert ImageRollouts.candidate_routing(customer.id, @candidate_pool) == false
      assert ImageRollouts.wave_for_account(customer.id) == 1
      # A pool no rollout owns is left to the caller.
      assert ImageRollouts.candidate_routing(tuist.id, "tuist-ber1-26-6-candidate") == :none

      {:ok, _} = ImageRollouts.skip_line(rollout, "bundle-27.stacked", "host image budget full")
      assert ImageRollouts.candidate_routing(tuist.id, @candidate_pool) == false
    end

    test "wave 0 soaks 15 minutes of continuous health before wave 1 starts" do
      rollout = running_wave(0)

      ImageRollouts.sync()
      rollout = reload(rollout)
      assert rollout.current_wave == 0 and rollout.wave_healthy_since != nil

      set(rollout, wave_healthy_since: ago(14 * 60))
      ImageRollouts.sync()
      assert reload(rollout).current_wave == 0

      set(rollout, wave_healthy_since: ago(15 * 60))
      ImageRollouts.sync()
      assert %ImageRollout{current_wave: 1, wave_healthy_since: nil} = reload(rollout)
      assert ["created", "wave_completed", "wave_started"] == actions(rollout)
    end

    test "later waves soak 5 minutes, and the last one completes the rollout" do
      rollout = 2 |> running_wave() |> set(wave_healthy_since: ago(5 * 60))

      ImageRollouts.sync()
      rollout = reload(rollout)
      assert rollout.current_wave == 3

      set(rollout, wave_healthy_since: ago(5 * 60))
      ImageRollouts.sync()

      assert %ImageRollout{status: :completed, completed_at: %DateTime{}} = reload(rollout)
      assert [%ImageRolloutLine{promoted_at: %DateTime{}}] = ImageRollouts.lines(rollout)
      assert %{"gate" => "soak_only"} = promoted_metadata(rollout)
    end

    test "a line with enough jobs to compare is promoted as judged", %{tuist: tuist} do
      rollout = 3 |> running_wave() |> set(wave_healthy_since: ago(5 * 60))
      for _ <- 1..3, do: outcome(tuist, @candidate_pool, "success")
      for _ <- 1..30, do: outcome(tuist, @line_pool, "success")

      ImageRollouts.sync()

      assert reload(rollout).status == :completed

      assert %{"gate" => "judged", "candidate" => %{"jobs" => 3}, "control" => %{"jobs" => 30}} =
               promoted_metadata(rollout)
    end

    test "a failed probe resets the soak clock, and the wave deadline pauses the rollout" do
      rollout = 1 |> running_wave() |> set(wave_healthy_since: ago(4 * 60))
      {:ok, _} = ImageRollouts.record_probe(rollout, "bundle-27.stacked", :failed, "https://example.com/run")

      ImageRollouts.sync()
      assert %ImageRollout{status: :running, wave_healthy_since: nil} = reload(rollout)

      set(rollout, wave_started_at: ago(2 * 60 * 60))
      ImageRollouts.sync()
      assert %ImageRollout{status: :paused, pause_reason: "wave_deadline_exceeded"} = reload(rollout)
    end

    test "a candidate failing more than its control pauses the rollout at once", %{tuist: tuist} do
      rollout = 0 |> running_wave() |> set(wave_healthy_since: ago(10 * 60))
      for _ <- 1..20, do: outcome(tuist, @candidate_pool, "success")
      for _ <- 1..10, do: outcome(tuist, @candidate_pool, "failure")
      for _ <- 1..30, do: outcome(tuist, @line_pool, "success")

      ImageRollouts.sync()

      assert %ImageRollout{status: :paused, pause_reason: "regressed", current_wave: 0} = reload(rollout)
    end

    test "counts only jobs since the line was staged", %{tuist: tuist} do
      for _ <- 1..10, do: outcome(tuist, @candidate_pool, "failure")
      for _ <- 1..30, do: outcome(tuist, @line_pool, "success")
      rollout = running_wave(0, staged_at: DateTime.add(DateTime.utc_now(), 60, :second))

      ImageRollouts.sync()

      assert reload(rollout).status == :running
    end
  end

  describe "expedited rollouts in production" do
    setup do
      stub(Tuist.Environment, :prod?, fn -> true end)
      :ok
    end

    # 0.88.3 and 0.88.4 passed probes; a `skip_staging` release did not
    # even run them.
    test "open the candidates and promote only once every line's probe passed" do
      {:ok, rollout} = ImageRollouts.start_rollout("0.84.0", [line()], mode: :expedited)
      {:ok, _} = ImageRollouts.record_staged(rollout, "bundle-27.stacked")

      ImageRollouts.sync()
      assert reload(rollout).status == :running
      assert ImageRollouts.open_candidate_pool?(@candidate_pool)

      {:ok, _} = ImageRollouts.record_probe(rollout, "bundle-27.stacked", :passed)
      ImageRollouts.sync()
      assert reload(rollout).status == :completed
    end

    test "a failed probe pauses the rollout, and an operator can waive it", %{tuist: tuist} do
      {:ok, rollout} = ImageRollouts.start_rollout("0.84.0", [line()], mode: :expedited)
      {:ok, _} = ImageRollouts.record_staged(rollout, "bundle-27.stacked")
      {:ok, _} = ImageRollouts.record_probe(rollout, "bundle-27.stacked", :failed, "https://example.com/run")

      ImageRollouts.sync()
      assert %ImageRollout{status: :paused, pause_reason: "probe_failed"} = paused = reload(rollout)
      # No wave started, so no account was ever routed to the candidate.
      assert ImageRollouts.candidate_routing(tuist.id, @candidate_pool) == false

      {:ok, _} = ImageRollouts.expedite(paused, "ops@tuist.dev", "known flaky probe", waive_probes: true)
      ImageRollouts.sync()

      assert reload(rollout).status == :completed
      assert "probe_waived" in actions(rollout)
    end

    test "a probe that never reports pauses the rollout at the wave deadline" do
      {:ok, rollout} = ImageRollouts.start_rollout("0.84.0", [line()], mode: :expedited)
      set_lines(rollout, staged_at: ago(2 * 60 * 60))

      ImageRollouts.sync()

      assert %ImageRollout{status: :paused, pause_reason: "probe_deadline_exceeded"} = reload(rollout)
    end
  end

  describe "post-promotion watch" do
    @baseline "ghcr.io/tuist/runner@sha256:" <> String.duplicate("b", 64)
    @target "ghcr.io/tuist/runner@sha256:" <> String.duplicate("c", 64)

    # A completed rollout whose line was promoted `promoted` seconds ago,
    # staged an hour before that.
    defp promoted(promoted \\ 3600) do
      {:ok, rollout} =
        ImageRollouts.start_rollout("0.88.3", [%{line() | baseline_image: @baseline, target_image: @target}])

      set_lines(rollout,
        staged_at: ago(promoted + 3600),
        probe_status: :passed,
        promoted_at: ago(promoted),
        watch_status: :watching
      )

      set(rollout, status: :completed, completed_at: ago(promoted))
    end

    # A finished job a runner on `image` ran `seconds_ago`, on any pool.
    defp ran(account, image, conclusion, seconds_ago, pool \\ "tuist-ber1-b27-m4") do
      id = System.unique_integer([:positive])
      at = DateTime.add(DateTime.utc_now(), -seconds_ago, :second)

      Repo.insert!(%WorkflowJob{
        workflow_job_id: id,
        account_id: account.id,
        fleet_name: pool,
        status: "completed",
        conclusion: conclusion,
        platform: "macos",
        enqueued_at: at
      })

      Repo.insert!(%RunnerSession{
        account_id: account.id,
        workflow_job_id: id,
        executed_workflow_job_id: id,
        fleet_name: pool,
        pod_name: "#{pool}-runner-#{id}",
        image: image,
        started_at: at,
        inserted_at: DateTime.truncate(at, :second),
        updated_at: DateTime.truncate(at, :second)
      })
    end

    # 15 Dec: about 9% of bundle-27 jobs failed the week before, 14% and
    # more on the duplicate-runtime images.
    defp regress(account) do
      for i <- 1..100, do: ran(account, @baseline, if(i <= 9, do: "failure", else: "success"), 3 * 86_400)
      for i <- 1..60, do: ran(account, @target, if(i <= 20, do: "failure", else: "success"), 600)
    end

    defp watch(rollout), do: rollout |> ImageRollouts.lines() |> hd()

    test "a line failing more than the week before goes back to its baseline", %{tuist: tuist} do
      rollout = promoted()
      regress(tuist)
      stub(ImageStaging, :baseline_cached?, fn :macos, _line -> true end)
      expect(LineImages, :promote, fn "bundle-27.stacked", @baseline -> :ok end)

      ImageRollouts.sync()

      assert %ImageRolloutLine{watch_status: :reverted} = watch(rollout)
      assert "line_reverted" in actions(rollout)
      assert ImageRollouts.withdrawn_image?(@target)
      refute ImageRollouts.withdrawn_image?(@baseline)
      assert ImageRollouts.attention(:macos) == 0
    end

    test "a line whose hosts no longer hold the baseline stays and needs an operator", %{tuist: tuist} do
      rollout = promoted()
      regress(tuist)
      stub(ImageStaging, :baseline_cached?, fn :macos, _line -> false end)
      stub(LineImages, :promote, fn _line, _image -> flunk("the line moved without its baseline on the hosts") end)

      ImageRollouts.sync()

      assert %ImageRolloutLine{watch_status: :regressed} = watch(rollout)
      refute ImageRollouts.withdrawn_image?(@target)
      assert ImageRollouts.attention(:macos) == 1

      # An operator can still force it back, and jobs then wait on a pull.
      stub(LineImages, :promote, fn "bundle-27.stacked", @baseline -> :ok end)

      assert {:ok, :reverted} =
               ImageRollouts.revert_line(rollout, "bundle-27.stacked", "ops@tuist.dev", "hotfix", force: true)

      assert ImageRollouts.attention(:macos) == 0
    end

    test "failing at the week before's rate keeps watching, then clears after a day", %{tuist: tuist} do
      rollout = promoted()
      for i <- 1..100, do: ran(tuist, @baseline, if(i <= 9, do: "failure", else: "success"), 3 * 86_400)
      for i <- 1..60, do: ran(tuist, @target, if(i <= 6, do: "failure", else: "success"), 600)
      reject(&LineImages.promote/2)

      ImageRollouts.sync()
      assert %ImageRolloutLine{watch_status: :watching, watch_checked_at: %DateTime{}} = watch(rollout)

      set_lines(rollout, promoted_at: ago(25 * 3600), watch_checked_at: ago(20 * 60))
      ImageRollouts.sync()
      assert %ImageRolloutLine{watch_status: :cleared} = watch(rollout)
    end

    test "jobs run before promotion or by other accounts do not count", %{tuist: tuist} do
      rollout = promoted()
      other = account_fixture()
      for i <- 1..100, do: ran(tuist, @baseline, if(i <= 9, do: "failure", else: "success"), 3 * 86_400)
      # Candidate runners ran the target before promotion; other accounts
      # have no control to compare with.
      for _ <- 1..30, do: ran(tuist, @target, "failure", 2 * 3600)
      for _ <- 1..30, do: ran(other, @target, "failure", 600)
      reject(&LineImages.promote/2)

      ImageRollouts.sync()

      assert %ImageRolloutLine{watch_status: :watching} = watch(rollout)
    end

    test "a newer rollout of the platform ends the watch", %{tuist: tuist} do
      rollout = promoted()
      regress(tuist)
      {:ok, _newer} = ImageRollouts.start_rollout("0.88.5", [line()])
      reject(&LineImages.promote/2)

      ImageRollouts.sync()

      assert %ImageRolloutLine{watch_status: :cleared} = watch(rollout)
    end

    @linux_pool "tuist-tuist-runner-pool-linux-2vcpu-8gb"
    @linux_baseline "ghcr.io/tuist/tuist-linux-runner@sha256:" <> String.duplicate("d", 64)
    @linux_target "ghcr.io/tuist/tuist-linux-runner@sha256:" <> String.duplicate("e", 64)

    defp promoted_linux do
      {:ok, rollout} =
        ImageRollouts.start_rollout(
          "0.51.6",
          [
            %{
              line: "linux.2vcpu-8gb",
              candidate_pool: @linux_pool <> "-candidate",
              baseline_image: @linux_baseline,
              target_image: @linux_target
            }
          ],
          platform: :linux
        )

      set_lines(rollout, staged_at: ago(7200), probe_status: :passed, promoted_at: ago(3600), watch_status: :watching)
      set(rollout, status: :completed, completed_at: ago(3600))
    end

    # `jobs` finished jobs of `account` on `image` in `pool`, `failures` of them failed.
    defp ran_many(account, image, failures, jobs, seconds_ago, pool \\ @linux_pool) do
      started = DateTime.add(DateTime.utc_now(), -seconds_ago, :second)
      at = DateTime.truncate(started, :second)
      ids = for _ <- 1..jobs//1, do: System.unique_integer([:positive])

      ids
      |> Enum.with_index()
      |> Enum.chunk_every(1000)
      |> Enum.each(fn chunk ->
        Repo.insert_all(
          WorkflowJob,
          for {id, i} <- chunk do
            %{
              workflow_job_id: id,
              account_id: account.id,
              fleet_name: pool,
              status: "completed",
              conclusion: if(i < failures, do: "failure", else: "success"),
              platform: "linux",
              enqueued_at: started,
              inserted_at: at,
              updated_at: at
            }
          end
        )

        Repo.insert_all(
          RunnerSession,
          for {id, _i} <- chunk do
            %{
              account_id: account.id,
              workflow_job_id: id,
              executed_workflow_job_id: id,
              fleet_name: pool,
              pod_name: "#{pool}-runner-#{id}",
              image: image,
              started_at: started,
              inserted_at: at,
              updated_at: at
            }
          end
        )
      end)
    end

    # 2026-12-31, production's Linux watch of 0.51.6, with the week before
    # scaled down ten times: {failures, jobs} since promotion and on the
    # baseline, per account. Pooled, the control fails 1.2% of jobs, led by
    # an account that ran 4,461 baseline jobs and 27 since; account by
    # account the same jobs were expected to fail about 2.4%, and 25 in 954 did.
    test "a line failing at its accounts' own rates stays, however the week before's jobs split" do
      rollout = promoted_linux()

      for {{cf, cj}, {kf, kj}} <- [
            {{11, 98}, {1, 50}},
            {{10, 356}, {12, 378}},
            {{3, 294}, {19, 1057}},
            {{1, 27}, {30, 4461}},
            {{0, 9}, {0, 6}},
            {{0, 31}, {0, 11}},
            {{0, 66}, {5, 167}},
            {{0, 1}, {0, 2}},
            {{0, 72}, {13, 382}}
          ] do
        account = account_fixture()
        ran_many(account, @linux_baseline, kf, kj, 3 * 86_400)
        ran_many(account, @linux_target, cf, cj, 600)
      end

      reject(&LineImages.promote/2)

      ImageRollouts.sync()

      assert %ImageRolloutLine{watch_status: :watching} = watch(rollout)
    end

    test "a Linux line failing far above its accounts' own rates goes back to its baseline", %{tuist: tuist} do
      rollout = promoted_linux()
      ran_many(tuist, @linux_baseline, 9, 100, 3 * 86_400)
      ran_many(tuist, @linux_target, 20, 60, 600)
      stub(ImageStaging, :baseline_cached?, fn :linux, _line -> true end)
      expect(LineImages, :promote, fn "linux.2vcpu-8gb", @linux_baseline -> :ok end)

      ImageRollouts.sync()

      assert %ImageRolloutLine{watch_status: :reverted} = watch(rollout)
    end

    test "a Linux line is judged on its own pool, not the other shapes on the same image", %{tuist: tuist} do
      rollout = promoted_linux()
      other_shape = "tuist-tuist-runner-pool-linux-4vcpu-16gb"
      ran_many(tuist, @linux_baseline, 9, 100, 3 * 86_400)
      ran_many(tuist, @linux_target, 6, 60, 600)
      ran_many(tuist, @linux_baseline, 1, 100, 3 * 86_400, other_shape)
      ran_many(tuist, @linux_target, 30, 60, 600, other_shape)
      reject(&LineImages.promote/2)

      ImageRollouts.sync()

      assert %ImageRolloutLine{watch_status: :watching} = watch(rollout)
    end

    test "a Linux regression on one shape withdraws the image from the quiet shapes too", %{tuist: tuist} do
      rollout = promoted_linux()
      quiet = "tuist-tuist-runner-pool-linux-16vcpu-64gb"

      {:ok, _quiet_line} =
        %{
          line: "linux.16vcpu-64gb",
          candidate_pool: quiet <> "-candidate",
          baseline_image: @linux_baseline,
          target_image: @linux_target,
          runner_image_rollout_id: rollout.id
        }
        |> ImageRolloutLine.create_changeset()
        |> Repo.insert()

      set_lines(rollout, staged_at: ago(7200), probe_status: :passed, promoted_at: ago(3600), watch_status: :watching)
      ran_many(tuist, @linux_baseline, 2, 100, 3 * 86_400)
      ran_many(tuist, @linux_target, 20, 60, 600)
      # Too few jobs on its own to judge.
      ran_many(tuist, @linux_baseline, 1, 100, 3 * 86_400, quiet)
      ran_many(tuist, @linux_target, 10, 10, 600, quiet)
      stub(ImageStaging, :baseline_cached?, fn :linux, _line -> true end)
      expect(LineImages, :promote, 2, fn _line, @linux_baseline -> :ok end)

      ImageRollouts.sync()

      assert rollout |> ImageRollouts.lines() |> Enum.map(& &1.watch_status) == [:reverted, :reverted]
    end

    test "two regressed Linux shapes on one image are each withdrawn once", %{tuist: tuist} do
      rollout = promoted_linux()
      other = "tuist-tuist-runner-pool-linux-16vcpu-64gb"

      {:ok, _other_line} =
        %{
          line: "linux.16vcpu-64gb",
          candidate_pool: other <> "-candidate",
          baseline_image: @linux_baseline,
          target_image: @linux_target,
          runner_image_rollout_id: rollout.id
        }
        |> ImageRolloutLine.create_changeset()
        |> Repo.insert()

      set_lines(rollout, staged_at: ago(7200), probe_status: :passed, promoted_at: ago(3600), watch_status: :watching)

      for pool <- [@linux_pool, other] do
        ran_many(tuist, @linux_baseline, 2, 100, 3 * 86_400, pool)
        ran_many(tuist, @linux_target, 20, 60, 600, pool)
      end

      stub(ImageStaging, :baseline_cached?, fn :linux, _line -> true end)
      expect(LineImages, :promote, 2, fn _line, @linux_baseline -> :ok end)

      ImageRollouts.sync()

      assert rollout |> actions() |> Enum.count(&(&1 == "line_reverted")) == 2
    end

    # Another shape of the rollout on the same image, promoted an hour ago.
    defp linux_sibling(rollout, line, watch_status) do
      %{
        line: line,
        candidate_pool: "tuist-tuist-runner-pool-#{String.replace(line, ".", "-")}-candidate",
        baseline_image: @linux_baseline,
        target_image: @linux_target,
        runner_image_rollout_id: rollout.id
      }
      |> ImageRolloutLine.create_changeset()
      |> Repo.insert!()
      |> ImageRolloutLine.update_changeset(%{
        staged_at: ago(7200),
        probe_status: :passed,
        promoted_at: ago(3600),
        watch_status: watch_status
      })
      |> Repo.update!()
    end

    defp watch_statuses(rollout), do: Map.new(ImageRollouts.lines(rollout), &{&1.line, &1.watch_status})

    test "a Linux regression withdraws the image from shapes whose watch already cleared", %{tuist: tuist} do
      rollout = promoted_linux()
      linux_sibling(rollout, "linux.16vcpu-64gb", :cleared)
      linux_sibling(rollout, "linux.4vcpu-16gb", :cleared)
      linux_sibling(rollout, "linux.8vcpu-32gb", :cleared)

      Repo.insert!(
        ImageLineHold.create_changeset(%{
          line: "linux.4vcpu-16gb",
          image: @linux_target,
          previous_image: @linux_baseline,
          reason: "held by hand",
          held_by: "ops@tuist.dev"
        })
      )

      ran_many(tuist, @linux_baseline, 2, 100, 3 * 86_400)
      ran_many(tuist, @linux_target, 20, 60, 600)
      stub(ImageStaging, :baseline_cached?, fn :linux, _line -> true end)

      # A later rollback moved linux.8vcpu-32gb off the image.
      stub(LineImages, :image, fn
        "linux.8vcpu-32gb" -> {:ok, @linux_baseline}
        _line -> {:ok, @linux_target}
      end)

      expect(LineImages, :promote, 2, fn line, @linux_baseline when line in ["linux.2vcpu-8gb", "linux.16vcpu-64gb"] ->
        :ok
      end)

      ImageRollouts.sync()

      assert watch_statuses(rollout) == %{
               "linux.2vcpu-8gb" => :reverted,
               "linux.16vcpu-64gb" => :reverted,
               "linux.4vcpu-16gb" => :cleared,
               "linux.8vcpu-32gb" => :cleared
             }
    end

    test "an operator's revert of a Linux line takes the shapes still on its image back too" do
      rollout = promoted_linux()
      linux_sibling(rollout, "linux.16vcpu-64gb", :cleared)
      linux_sibling(rollout, "linux.4vcpu-16gb", :regressed)
      linux_sibling(rollout, "linux.8vcpu-32gb", :reverted)
      # Forced: the hosts no longer hold the baseline.
      stub(ImageStaging, :baseline_cached?, fn :linux, _line -> false end)
      stub(LineImages, :image, fn _line -> {:ok, @linux_target} end)

      assert {:ok, :reverted} =
               ImageRollouts.revert_line(rollout, "linux.2vcpu-8gb", "ops@tuist.dev", "hotfix", force: true)

      assert rollout |> watch_statuses() |> Map.values() |> Enum.uniq() == [:reverted]
      # The line already reverted is not re-pinned.
      assert rollout |> actions() |> Enum.count(&(&1 == "line_reverted")) == 3
    end

    test "a Linux sibling whose pin cannot be read stays and asks an operator", %{tuist: tuist} do
      rollout = promoted_linux()
      linux_sibling(rollout, "linux.16vcpu-64gb", :cleared)
      ran_many(tuist, @linux_baseline, 2, 100, 3 * 86_400)
      ran_many(tuist, @linux_target, 20, 60, 600)
      stub(ImageStaging, :baseline_cached?, fn :linux, _line -> true end)
      stub(LineImages, :image, fn _line -> {:error, :timeout} end)
      expect(LineImages, :promote, fn "linux.2vcpu-8gb", @linux_baseline -> :ok end)

      ImageRollouts.sync()

      assert watch_statuses(rollout) == %{"linux.2vcpu-8gb" => :reverted, "linux.16vcpu-64gb" => :regressed}
      assert ImageRollouts.attention(:linux) == 1
    end

    test "a Linux line failing on accounts new to it still goes back to its baseline", %{tuist: tuist} do
      rollout = promoted_linux()
      newcomer = account_fixture()
      ran_many(tuist, @linux_baseline, 2, 100, 3 * 86_400)
      ran_many(tuist, @linux_target, 1, 100, 600)
      ran_many(newcomer, @linux_target, 50, 50, 600)
      stub(ImageStaging, :baseline_cached?, fn :linux, _line -> true end)
      expect(LineImages, :promote, fn "linux.2vcpu-8gb", @linux_baseline -> :ok end)

      ImageRollouts.sync()

      assert %ImageRolloutLine{watch_status: :reverted} = watch(rollout)
    end

    test "a promotion starts the watch" do
      rollout = 3 |> running_wave() |> set(wave_healthy_since: ago(5 * 60))

      ImageRollouts.sync()

      assert %ImageRolloutLine{watch_status: :watching} = watch(rollout)
    end
  end

  describe "staging" do
    test "a tick records the lines whose hosts hold the target" do
      {:ok, rollout} = ImageRollouts.start_rollout("0.84.0", [line("a"), line("b")], mode: :progressive)
      stub(ImageStaging, :staged?, fn _platform, line, _since -> line.line == "a" end)

      ImageRollouts.sync()

      staged = rollout |> ImageRollouts.lines() |> Map.new(&{&1.line, &1.staged_at != nil})
      assert staged == %{"a" => true, "b" => false}
      assert reload(rollout).wave_started_at == nil
    end
  end

  describe "candidate pools" do
    test "wave 0 waits for the candidate pool the cluster refused, and opens it once", %{tuist: tuist} do
      {:ok, rollout} = ImageRollouts.start_rollout("0.84.0", [line()], mode: :progressive)
      {:ok, _} = ImageRollouts.record_staged(rollout, "bundle-27.stacked")
      expect(LineImages, :open_candidate, fn @candidate_pool, _image -> {:error, :forbidden} end)

      ImageRollouts.sync()
      assert reload(rollout).wave_started_at == nil
      refute ImageRollouts.open_candidate_pool?(@candidate_pool)
      assert ImageRollouts.candidate_routing(tuist.id, @candidate_pool) == false

      expect(LineImages, :open_candidate, fn @candidate_pool, _image -> :ok end)
      ImageRollouts.sync()
      assert %ImageRollout{wave_started_at: %DateTime{}} = reload(rollout)
      assert ImageRollouts.open_candidate_pool?(@candidate_pool)

      # Opened lines are not opened again.
      reject(&LineImages.open_candidate/2)
      ImageRollouts.sync()
      assert "candidate_opened" in actions(rollout)
    end

    test "the rollout completes only once every line's pools moved" do
      rollout = 3 |> running_wave() |> set(wave_healthy_since: ago(5 * 60))
      expect(LineImages, :promote, fn "bundle-27.stacked", _image -> {:error, :timeout} end)

      ImageRollouts.sync()
      assert reload(rollout).status == :running
      assert [%ImageRolloutLine{promoted_at: nil}] = ImageRollouts.lines(rollout)

      expect(LineImages, :promote, fn "bundle-27.stacked", _image -> :ok end)
      ImageRollouts.sync()
      assert reload(rollout).status == :completed
      assert [%ImageRolloutLine{promoted_at: %DateTime{}}] = ImageRollouts.lines(rollout)
      assert Enum.count(actions(rollout), &(&1 == "wave_completed")) == 1
    end

    test "an ended rollout's candidate pool closes once no job is in flight on it", %{tuist: tuist} do
      rollout = running_wave(0)
      set_lines(rollout, candidate_opened_at: ago(600))
      {:ok, _} = ImageRollouts.abort(rollout, "ops@tuist.dev", "bad image")

      job =
        Repo.insert!(%WorkflowJob{
          workflow_job_id: System.unique_integer([:positive]),
          account_id: tuist.id,
          fleet_name: @candidate_pool,
          status: "queued",
          platform: "macos",
          enqueued_at: DateTime.utc_now()
        })

      test_pid = self()

      stub(LineImages, :close_candidate, fn pool ->
        send(test_pid, {:closed, pool})
        :ok
      end)

      ImageRollouts.sync()
      refute_received {:closed, _pool}
      assert ImageRollouts.open_candidate_pool?(@candidate_pool)

      job |> Ecto.Changeset.change(status: "completed", conclusion: "success") |> Repo.update!()
      ImageRollouts.sync()

      assert_received {:closed, @candidate_pool}
      refute ImageRollouts.open_candidate_pool?(@candidate_pool)
      assert "candidate_closed" in actions(rollout)
    end

    test "a newer rollout that reopened the pool takes it over instead of closing it" do
      {:ok, first} = ImageRollouts.start_rollout("0.84.0", [line()], mode: :progressive)
      set_lines(first, candidate_opened_at: ago(600))
      {:ok, second} = ImageRollouts.start_rollout("0.84.1", [line()], mode: :progressive)
      set_lines(second, candidate_opened_at: ago(60))

      reject(&LineImages.close_candidate/1)
      ImageRollouts.sync()

      assert [%ImageRolloutLine{candidate_closed_at: %DateTime{}}] = ImageRollouts.lines(first)
      assert [%ImageRolloutLine{candidate_closed_at: nil}] = ImageRollouts.lines(second)
      assert ImageRollouts.open_candidate_pool?(@candidate_pool)
    end

    test "a newer rollout that has not opened the pool yet still keeps it from being deleted" do
      # The tick that creates a rollout's first wave sweeps drained candidates
      # before it opens the new ones under the same names.
      {:ok, first} = ImageRollouts.start_rollout("0.84.0", [line()], mode: :progressive)
      set_lines(first, candidate_opened_at: ago(600))
      {:ok, second} = ImageRollouts.start_rollout("0.84.1", [line()], mode: :progressive)

      reject(&LineImages.close_candidate/1)
      ImageRollouts.sync()

      assert [%ImageRolloutLine{candidate_closed_at: %DateTime{}}] = ImageRollouts.lines(first)
      assert [%ImageRolloutLine{candidate_closed_at: nil}] = ImageRollouts.lines(second)
    end
  end

  describe "judge/1" do
    defp outcomes(cj, cf, kj, kf), do: %{candidate: %{jobs: cj, failures: cf}, control: %{jobs: kj, failures: kf}}

    test "a candidate failing at its control's rate is healthy" do
      assert ImageRollouts.judge(outcomes(100, 10, 100, 9)) == :healthy
    end

    test "a significant excess of failures is a regression" do
      assert {:regressed, _} = ImageRollouts.judge(outcomes(100, 20, 100, 5))
    end

    test "three failures in a rollout's few candidate jobs are a regression against a low control rate" do
      # 0.86.4's bundle-26: 9 failures in 451 control jobs.
      assert {:regressed, _} = ImageRollouts.judge(outcomes(4, 3, 451, 9))
      assert ImageRollouts.judge(outcomes(4, 2, 451, 9)) == :healthy
    end

    test "the test is exact: three failures that a 5% control rate explains are healthy" do
      # 3/10 at 5% is ~1.8% likely, 4/10 ~0.2%.
      assert ImageRollouts.judge(outcomes(10, 3, 100, 5)) == :healthy
      assert {:regressed, _} = ImageRollouts.judge(outcomes(10, 4, 100, 5))
    end

    test "a control without failures does not make three failures in many jobs a regression" do
      assert ImageRollouts.judge(outcomes(100, 3, 100, 0)) == :healthy
    end

    test "too few jobs to compare is healthy unless the candidate already failed 3" do
      assert ImageRollouts.judge(outcomes(2, 2, 200, 0)) == :healthy
      assert ImageRollouts.judge(outcomes(100, 2, 29, 0)) == :healthy
      assert ImageRollouts.judge(outcomes(100, 3, 29, 0)) == {:unhealthy, :too_few_jobs_with_failures}
    end
  end

  describe "operator verbs" do
    test "pause stops the waves; resume names the pause it read and restarts the wave clock" do
      rollout = running_wave(1, wave_started_at: ago(90 * 60))

      {:ok, paused} = ImageRollouts.pause(rollout, "ops@tuist.dev", "investigating")
      assert paused.pause_reason == "manual"
      ImageRollouts.sync()
      assert reload(rollout).status == :paused

      assert {:error, :stale_revision} =
               ImageRollouts.resume(paused, "ops@tuist.dev", "ok", expected_paused_at: ago(3600))

      {:ok, resumed} = ImageRollouts.resume(paused, "ops@tuist.dev", "ok", expected_paused_at: paused.paused_at)
      assert resumed.status == :running
      assert DateTime.diff(DateTime.utc_now(), resumed.wave_started_at) < 5

      {:ok, again} = ImageRollouts.pause(resumed, "ops@tuist.dev", "new incident")
      assert {:error, :stale_revision} = ImageRollouts.resume(paused, "ops@tuist.dev", "late retry")
      assert reload(again).status == :paused
    end

    test "expedite promotes a paused rollout on the next tick" do
      rollout = running_wave(1)
      {:ok, paused} = ImageRollouts.pause(rollout, "ops@tuist.dev", "hold")

      {:ok, _} = ImageRollouts.expedite(paused, "ops@tuist.dev", "urgent fix")
      ImageRollouts.sync()

      assert reload(rollout).status == :completed
    end

    test "abort is terminal and routes no account to the candidates", %{tuist: tuist} do
      rollout = running_wave(0)
      assert ImageRollouts.candidate_routing(tuist.id, @candidate_pool) == true

      {:ok, aborted} = ImageRollouts.abort(rollout, "ops@tuist.dev", "bad image")

      assert aborted.status == :aborted
      assert ImageRollouts.candidate_routing(tuist.id, @candidate_pool) == false
      assert {:error, {:not_resumable, :aborted}} = ImageRollouts.resume(aborted, "ops@tuist.dev", "")
      assert [%ImageRolloutLine{promoted_at: nil}] = ImageRollouts.lines(rollout)
    end
  end
end
