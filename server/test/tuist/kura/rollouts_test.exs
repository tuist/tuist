defmodule Tuist.Kura.RolloutsTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import Ecto.Query
  import Mimic

  alias Tuist.Accounts
  alias Tuist.Kura
  alias Tuist.Kura.Deployment
  alias Tuist.Kura.Provisioner
  alias Tuist.Kura.Rollout
  alias Tuist.Kura.Rollouts
  alias Tuist.Kura.RolloutServer
  alias Tuist.Kura.RolloutWaveAssignment
  alias Tuist.Kura.Server
  alias Tuist.Kura.Usage
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.AccountsFixtures

  setup :set_mimic_from_context

  @baseline_tag "0.5.2"
  @target_tag "0.6.0"

  setup do
    stub(Tuist.Kura.Rollouts.Notifier, :notify, fn _event, _rollout, _metadata -> :ok end)
    stub(Usage, :recent_request_counts_by_account, fn _account_ids, _days -> %{} end)
    stub(Tuist.Environment, :kura_runtime_image_tag, fn -> @target_tag end)
    stub(Tuist.Environment, :kura_available_region_ids, fn -> ["local-controller"] end)
    stub(Tuist.Environment, :kura_canary_account_handles, fn -> [] end)
    stub(Tuist.Environment, :kura_rollout_expedite_tag, fn -> nil end)
    stub(Tuist.Environment, :kura_rollout_pacing, fn -> nil end)
    stub(Provisioner, :rollout_health, fn _server -> {:ok, healthy_health()} end)
    :ok
  end

  defp healthy_health(overrides \\ %{}) do
    Map.merge(
      %{
        ready: true,
        serving: true,
        ring_consistent: true,
        backfilling_peers: 0,
        backfill_degraded: false,
        backfill_budget_exhausted_peers: 0,
        fd_timeout_count: 0,
        peer_connection_failures: 0,
        memory_pressure_state: 0,
        sampled_pods: 1,
        expected_pods: 1,
        sampled_at: DateTime.utc_now()
      },
      overrides
    )
  end

  defp create_active_server(_context \\ %{}) do
    user = AccountsFixtures.user_fixture()
    account = Accounts.get_account_from_user(user)

    {:ok, server} =
      Kura.create_server(%{account_id: account.id, region: "local-controller", image_tag: @baseline_tag})

    # Close the initial install deployment the way the reconciler's apply
    # path would: a server holds at most one open deployment, so the
    # rollout can only mint once the install has finished.
    close_open_deployments(server)

    {:ok, server} = Kura.activate_server(server, @baseline_tag)
    %{account: account, server: server}
  end

  defp close_open_deployments(server) do
    Deployment
    |> where([d], d.kura_server_id == ^server.id and d.status in [:pending, :running])
    |> Repo.all()
    |> Enum.each(fn deployment ->
      {:ok, deployment} =
        case deployment.status do
          :pending -> Kura.mark_running(deployment)
          :running -> {:ok, deployment}
        end

      {:ok, _} = Kura.mark_succeeded(deployment)
    end)
  end

  defp rollout_server(rollout, server) do
    Repo.get_by(RolloutServer, kura_rollout_id: rollout.id, kura_server_id: server.id)
  end

  defp back_date_rollout_server(rollout, server, field, seconds) do
    value = DateTime.utc_now() |> DateTime.add(-seconds, :second) |> DateTime.truncate(:second)

    {1, _} =
      RolloutServer
      |> where([rs], rs.kura_rollout_id == ^rollout.id and rs.kura_server_id == ^server.id)
      |> Repo.update_all(set: [{field, value}])

    :ok
  end

  defp back_date(rollout, field, seconds) do
    value = DateTime.utc_now() |> DateTime.add(-seconds, :second) |> DateTime.truncate(:second)

    {1, _} =
      Rollout
      |> where([r], r.id == ^rollout.id)
      |> Repo.update_all(set: [{field, value}])

    Repo.get!(Rollout, rollout.id)
  end

  defp stub_held(held_server_ids, hold \\ "SpreadUnplaceable") do
    held = MapSet.new(held_server_ids)

    stub(Provisioner, :rollout_health, fn server ->
      image_hold = if MapSet.member?(held, server.id), do: hold
      {:ok, Map.put(healthy_health(), :image_hold, image_hold)}
    end)
  end

  defp canary_accounts(accounts) do
    stub(Tuist.Environment, :kura_canary_account_handles, fn ->
      Enum.map(accounts, &String.downcase(&1.name))
    end)
  end

  describe "sync/0 in expedited mode" do
    test "assigns the entire fleet even when assignments exceed one PostgreSQL statement" do
      now = DateTime.utc_now()
      naive_now = now |> DateTime.to_naive() |> NaiveDateTime.truncate(:second)
      prefix = "large-fleet-#{System.unique_integer([:positive])}"

      users =
        1..11_001
        |> Enum.map(
          &%{
            email: "#{prefix}-#{&1}@example.com",
            created_at: naive_now,
            updated_at: naive_now
          }
        )
        |> Enum.chunk_every(500)
        |> Enum.flat_map(fn rows ->
          {_, users} = Repo.insert_all(Tuist.Accounts.User, rows, returning: [:id])
          users
        end)

      accounts =
        users
        |> Enum.map(
          &%{
            name: "#{prefix}-#{&1.id}",
            billing_email: "#{prefix}@example.com",
            user_id: &1.id,
            created_at: naive_now,
            updated_at: naive_now
          }
        )
        |> Enum.chunk_every(500)
        |> Enum.flat_map(fn rows ->
          {_, accounts} = Repo.insert_all(Tuist.Accounts.Account, rows, returning: [:id])
          accounts
        end)

      accounts
      |> Enum.map(
        &%{
          account_id: &1.id,
          region: "local-controller",
          status: :active,
          current_image_tag: @baseline_tag,
          provisioner_node_ref: "#{prefix}-#{&1.id}",
          inserted_at: now,
          updated_at: now
        }
      )
      |> Enum.chunk_every(500)
      |> Enum.each(&Repo.insert_all(Server, &1))

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()
      assignments = Repo.all(from(a in RolloutWaveAssignment, where: a.kura_rollout_id == ^rollout.id))
      assert length(assignments) == length(accounts)
      assert MapSet.new(assignments, & &1.account_id) == MapSet.new(accounts, & &1.id)

      assert :ok = Rollouts.sync()
      assert Repo.aggregate(RolloutWaveAssignment, :count) == length(assignments)
    end

    test "mints an expedited rollout, fans out, and completes on convergence" do
      %{server: server} = create_active_server()

      assert :ok = Rollouts.sync()

      rollout = Rollouts.active_rollout()
      assert rollout.image_tag == @target_tag
      assert rollout.mode == :expedited
      assert rollout.status == :running
      # No previous rollout to chain from, so the baseline is read off the
      # fleet — which is still on the pre-rollout image at creation.
      assert rollout.baseline_image_tag == @baseline_tag

      rollout_server = rollout_server(rollout, server)
      assert rollout_server.wave >= 0

      deployment = Repo.get!(Deployment, rollout_server.deployment_id)
      assert deployment.image_tag == @target_tag
      assert deployment.kura_rollout_id == rollout.id

      {:ok, _server} = Kura.activate_server(Repo.get!(Server, server.id), @target_tag)

      assert :ok = Rollouts.sync()
      assert Repo.get!(Rollout, rollout.id).status == :completed
    end

    test "a same-tag sync leaves a paused rollout untouched" do
      create_active_server()

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()
      {:ok, paused} = Rollouts.pause(rollout, "op@tuist.dev", "investigating")

      assert :ok = Rollouts.sync()

      reloaded = Repo.get!(Rollout, paused.id)
      assert reloaded.status == :paused
      assert Rollouts.active_rollout().id == paused.id
    end

    test "a tag change supersedes the active rollout and cancels its open deployments" do
      %{server: server} = create_active_server()

      assert :ok = Rollouts.sync()
      first = Rollouts.active_rollout()
      first_deployment = Repo.get!(Deployment, rollout_server(first, server).deployment_id)
      assert first_deployment.status == :pending

      stub(Tuist.Environment, :kura_runtime_image_tag, fn -> "0.7.0" end)
      assert :ok = Rollouts.sync()

      assert Repo.get!(Rollout, first.id).status == :superseded
      assert Repo.get!(Deployment, first_deployment.id).status == :cancelled

      second = Rollouts.active_rollout()
      assert second.image_tag == "0.7.0"
    end

    test "a supersede leaves a rollout an operator aborted after the tick read it as aborted" do
      create_active_server()

      assert :ok = Rollouts.sync()
      first = Rollouts.active_rollout()

      stub(Tuist.Environment, :kura_runtime_image_tag, fn -> "0.7.0" end)

      # The supersede check reads the deploy's expedite tag between the tick's
      # unlocked read of the active rollout and its write: abort there.
      stub(Tuist.Environment, :kura_rollout_expedite_tag, fn ->
        if Repo.get!(Rollout, first.id).status == :running,
          do: {:ok, _aborted} = Rollouts.abort(first, "operator", "bad image")

        nil
      end)

      assert :ok = Rollouts.sync()

      assert Repo.get!(Rollout, first.id).status == :aborted
      refute Repo.exists?(where(Tuist.Kura.RolloutEvent, kura_rollout_id: ^first.id, action: "superseded"))
      assert Rollouts.active_rollout().image_tag == "0.7.0"
    end

    test "an older tag does not supersede a newer rollout while the deploy is still settling" do
      # A rolling deploy runs two server cohorts at once, each reading its own
      # desired tag from the environment, and every replica mints rollouts.
      # Unguarded, the two supersede each other every tick.
      create_active_server()

      assert :ok = Rollouts.sync()
      newer = Rollouts.active_rollout()
      assert newer.image_tag == @target_tag

      stub(Tuist.Environment, :kura_runtime_image_tag, fn -> @baseline_tag end)
      assert :ok = Rollouts.sync()

      assert Repo.get!(Rollout, newer.id).status == :running
      assert Rollouts.active_rollout().id == newer.id
    end

    test "an older tag supersedes once the deploy has settled, so a rollback still lands" do
      create_active_server()

      assert :ok = Rollouts.sync()
      newer = Rollouts.active_rollout()

      stub(Tuist.Environment, :kura_runtime_image_tag, fn -> @baseline_tag end)
      back_date(newer, :inserted_at, 11 * 60)
      assert :ok = Rollouts.sync()

      assert Repo.get!(Rollout, newer.id).status == :superseded
      assert Repo.exists?(where(Rollout, [r], r.image_tag == ^@baseline_tag))
    end

    test "an expedited rollback supersedes a settling newer rollout and holds against the old cohort" do
      # The rolled-back cohort's pods still read the newer tag. Without the
      # expedite taking precedence, they supersede the rollback on their next
      # tick and the bad tag holds the fleet for the whole settle window.
      create_active_server()
      rollback_tag = "0.5.1"

      assert :ok = Rollouts.sync()
      newer = Rollouts.active_rollout()
      assert newer.image_tag == @target_tag

      stub(Tuist.Environment, :kura_runtime_image_tag, fn -> rollback_tag end)
      stub(Tuist.Environment, :kura_rollout_expedite_tag, fn -> rollback_tag end)
      assert :ok = Rollouts.sync()

      assert Repo.get!(Rollout, newer.id).status == :superseded
      rollback = Rollouts.active_rollout()
      assert rollback.image_tag == rollback_tag
      assert rollback.mode == :expedited

      # An old-cohort pod: newer tag, no expedite input.
      stub(Tuist.Environment, :kura_runtime_image_tag, fn -> @target_tag end)
      stub(Tuist.Environment, :kura_rollout_expedite_tag, fn -> nil end)
      assert :ok = Rollouts.sync()

      assert Repo.get!(Rollout, rollback.id).status == :running
      assert Rollouts.active_rollout().id == rollback.id

      # Once it has settled, a later deploy of a newer tag rolls forward again.
      back_date(rollback, :inserted_at, 11 * 60)
      assert :ok = Rollouts.sync()

      assert Repo.get!(Rollout, rollback.id).status == :superseded
      assert Rollouts.active_rollout().image_tag == @target_tag
    end

    test "a completed expedited rollback still holds against the old cohort while it settles" do
      # The server already runs the rollback tag, so the rollback completes on
      # its first tick and nothing is active when the old cohort's pod ticks.
      create_active_server()

      assert :ok = Rollouts.sync()
      # Rollout timestamps have second precision; keep the rollback the latest.
      back_date(Rollouts.active_rollout(), :inserted_at, 20 * 60)

      stub(Tuist.Environment, :kura_runtime_image_tag, fn -> @baseline_tag end)
      stub(Tuist.Environment, :kura_rollout_expedite_tag, fn -> @baseline_tag end)
      assert :ok = Rollouts.sync()

      rollback = Repo.one!(where(Rollout, [r], r.image_tag == ^@baseline_tag))
      assert rollback.status == :completed

      stub(Tuist.Environment, :kura_runtime_image_tag, fn -> @target_tag end)
      stub(Tuist.Environment, :kura_rollout_expedite_tag, fn -> nil end)
      assert :ok = Rollouts.sync()

      assert Rollouts.active_rollout() == nil
      assert Rollouts.latest_rollout().id == rollback.id

      back_date(rollback, :inserted_at, 11 * 60)
      assert :ok = Rollouts.sync()

      assert Rollouts.active_rollout().image_tag == @target_tag
    end

    test "an incomparable tag does not supersede a settling rollout" do
      # Staging tracks per-commit `sha-…` images, which no version ordering
      # can compare. Those cohorts ping-pong exactly like semver ones, so
      # comparability cannot be what decides whether a supersede is allowed.
      create_active_server()

      stub(Tuist.Environment, :kura_runtime_image_tag, fn -> "sha-aaaaaaa" end)
      assert :ok = Rollouts.sync()
      first = Rollouts.active_rollout()
      assert first.image_tag == "sha-aaaaaaa"

      stub(Tuist.Environment, :kura_runtime_image_tag, fn -> "sha-bbbbbbb" end)
      assert :ok = Rollouts.sync()

      assert Repo.get!(Rollout, first.id).status == :running
      assert Rollouts.active_rollout().id == first.id

      back_date(first, :inserted_at, 11 * 60)
      assert :ok = Rollouts.sync()

      assert Repo.get!(Rollout, first.id).status == :superseded
      assert Rollouts.active_rollout().image_tag == "sha-bbbbbbb"
    end

    test "a server with an open install deployment does not abort the tick" do
      # The rollout mints deployments while holding the rollout row lock, and
      # `Kura.create_deployment/3` rolls back when the server already has one
      # open. Without a savepoint that rollback aborts the outer transaction
      # and every later step of the reconcile tick raises, so this server is
      # left deliberately `:provisioning` with its install deployment open.
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, server} =
        Kura.create_server(%{account_id: account.id, region: "local-controller", image_tag: @baseline_tag})

      assert Repo.get_by(Deployment, kura_server_id: server.id).status == :pending

      assert :ok = Rollouts.sync()

      # Scoped with no deployment of its own; `mint_missing_deployments/1`
      # picks it up once the install closes.
      rollout = Rollouts.active_rollout()
      rollout_server = rollout_server(rollout, server)
      assert rollout_server
      assert is_nil(rollout_server.deployment_id)
    end

    test "servers in retired regions are not scoped into the rollout" do
      %{server: server} = create_active_server()

      # The region catalog no longer lists the server's region: the
      # control plane cannot deploy to it, so it must not hold waves open.
      stub(Tuist.Environment, :kura_available_region_ids, fn -> ["some-other-region"] end)

      assert :ok = Rollouts.sync()

      # Nothing is in scope, so the rollout completes immediately — and
      # the retired-region server was never scoped.
      rollout = Rollouts.latest_rollout()
      assert rollout.status == :completed
      refute rollout_server(rollout, server)
    end

    test "abort cancels adopted deployments, not only rollout-minted ones" do
      create_active_server()

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()

      # A server created mid-rollout provisions straight onto the target;
      # its initial install deployment stays open and the rollout adopts
      # it instead of double-deploying.
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, adopted_server} =
        Kura.create_server(%{account_id: account.id, region: "local-controller", image_tag: @target_tag})

      assert :ok = Rollouts.sync()

      adopted_rollout_server = rollout_server(rollout, adopted_server)
      adopted_deployment = Repo.get!(Deployment, adopted_rollout_server.deployment_id)
      assert adopted_deployment.kura_rollout_id == nil
      assert adopted_deployment.status == :pending

      {:ok, _} = Rollouts.abort(rollout, "op@tuist.dev", "wrong tag")

      assert Repo.get!(Deployment, adopted_deployment.id).status == :cancelled
    end

    test "a paused rollout pins fresh servers to the baseline even in expedited mode" do
      %{account: account} = create_active_server()

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()
      assert rollout.mode == :expedited

      {1, _} =
        Rollout
        |> where([r], r.id == ^rollout.id)
        |> Repo.update_all(set: [baseline_image_tag: @baseline_tag])

      stub(Tuist.FeatureFlags, :kura_rollout_orchestration_enabled?, fn -> true end)

      # Running expedited: fan-out intent, fresh servers take the target.
      assert Rollouts.provisioning_image_tag(account.id, @target_tag) == @target_tag

      {:ok, _} = Rollouts.pause(Repo.get!(Rollout, rollout.id), "op@tuist.dev", "suspect")

      # Paused: the target is suspect; fresh servers stay on the baseline.
      assert Rollouts.provisioning_image_tag(account.id, @target_tag) == @baseline_tag
    end

    test "critical memory pressure pauses an expedited rollout" do
      %{server: server} = create_active_server()

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()
      assert rollout.mode == :expedited

      {:ok, _} = Kura.activate_server(Repo.get!(Server, server.id), @target_tag)

      stub(Provisioner, :rollout_health, fn _server ->
        {:ok, healthy_health(%{memory_pressure_state: 2})}
      end)

      assert :ok = Rollouts.sync()

      reloaded = Repo.get!(Rollout, rollout.id)
      assert reloaded.status == :paused
      assert reloaded.pause_reason == "memory_pressure_critical"
    end

    test "an expedited rollout that never converges pauses at the deadline" do
      create_active_server()

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()
      assert rollout.mode == :expedited
      assert rollout.wave_started_at

      # Nothing converges (a deployment that never finishes). Without a clock
      # the rollout would sit :running forever and the promotion gate would
      # time out with nothing to point at.
      rollout = back_date(rollout, :wave_started_at, 61 * 60)
      assert :ok = Rollouts.sync()

      rollout = Repo.get!(Rollout, rollout.id)
      assert rollout.status == :paused
      assert rollout.pause_reason == "wave_deadline_exceeded"
    end

    test "pauses on a terminal deployment failure" do
      %{server: server} = create_active_server()

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()
      deployment = Repo.get!(Deployment, rollout_server(rollout, server).deployment_id)
      {:ok, deployment} = Kura.mark_running(deployment)
      {:ok, _} = Kura.mark_failed(deployment, "node lost")

      assert :ok = Rollouts.sync()

      reloaded = Repo.get!(Rollout, rollout.id)
      assert reloaded.status == :paused
      assert reloaded.pause_reason == "deployment_failed"
    end
  end

  describe "sync/0 in progressive mode" do
    setup do
      stub(Tuist.Environment, :kura_rollout_pacing, fn -> "progressive" end)
      :ok
    end

    test "schedules the canary wave first and holds later waves behind the soak" do
      %{account: canary_account, server: canary_server} = create_active_server()
      %{server: customer_server} = create_active_server()

      stub(Tuist.Environment, :kura_canary_account_handles, fn -> [String.downcase(canary_account.name)] end)

      assert :ok = Rollouts.sync()

      rollout = Rollouts.active_rollout()
      assert rollout.mode == :progressive
      assert rollout.current_wave == 0

      assert Repo.get_by(RolloutWaveAssignment, kura_rollout_id: rollout.id, account_id: canary_account.id).wave == 0

      assert rollout_server(rollout, canary_server)
      refute rollout_server(rollout, customer_server)
    end

    test "completes a wave after convergence plus a continuously healthy soak" do
      %{account: canary_account, server: canary_server} = create_active_server()
      %{server: customer_server} = create_active_server()

      stub(Tuist.Environment, :kura_canary_account_handles, fn -> [String.downcase(canary_account.name)] end)

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()

      {:ok, _} = Kura.activate_server(Repo.get!(Server, canary_server.id), @target_tag)

      # Converged and healthy: the soak clock starts but the wave does not
      # complete yet.
      assert :ok = Rollouts.sync()
      rollout = Repo.get!(Rollout, rollout.id)
      assert rollout.current_wave == 0
      assert rollout.wave_healthy_since

      # After the canary soak has elapsed the wave completes and the next
      # wave schedules the customer account's server.
      rollout = back_date(rollout, :wave_healthy_since, 16 * 60)
      assert :ok = Rollouts.sync()

      rollout = Repo.get!(Rollout, rollout.id)
      assert rollout.current_wave == 1
      assert rollout_server(rollout, customer_server)
    end

    test "an empty canary wave advances immediately" do
      %{server: customer_server} = create_active_server()

      assert :ok = Rollouts.sync()

      rollout = Rollouts.active_rollout()
      assert rollout.current_wave == 1
      assert rollout_server(rollout, customer_server)
    end

    test "a failing gate resets the soak clock and the deadline pauses the rollout" do
      %{account: canary_account, server: canary_server} = create_active_server()

      stub(Tuist.Environment, :kura_canary_account_handles, fn -> [String.downcase(canary_account.name)] end)

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()

      {:ok, _} = Kura.activate_server(Repo.get!(Server, canary_server.id), @target_tag)
      assert :ok = Rollouts.sync()
      assert Repo.get!(Rollout, rollout.id).wave_healthy_since

      stub(Provisioner, :rollout_health, fn _server ->
        {:ok, healthy_health(%{serving: false})}
      end)

      assert :ok = Rollouts.sync()
      rollout = Repo.get!(Rollout, rollout.id)
      assert rollout.wave_healthy_since == nil
      assert rollout.status == :running

      rollout = back_date(rollout, :wave_started_at, 61 * 60)
      assert :ok = Rollouts.sync()

      rollout = Repo.get!(Rollout, rollout.id)
      assert rollout.status == :paused
      assert rollout.pause_reason == "wave_deadline_exceeded"
    end

    test "critical memory pressure pauses immediately" do
      %{account: canary_account, server: canary_server} = create_active_server()

      stub(Tuist.Environment, :kura_canary_account_handles, fn -> [String.downcase(canary_account.name)] end)

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()

      {:ok, _} = Kura.activate_server(Repo.get!(Server, canary_server.id), @target_tag)

      stub(Provisioner, :rollout_health, fn _server ->
        {:ok, healthy_health(%{memory_pressure_state: 2})}
      end)

      assert :ok = Rollouts.sync()

      rollout = Repo.get!(Rollout, rollout.id)
      assert rollout.status == :paused
      assert rollout.pause_reason == "memory_pressure_critical"
    end

    test "a soak-ineligible server's pre-existing sickness cannot pause the rollout" do
      %{account: canary_account, server: canary_server} = create_active_server()
      # A second, healthy account so the wave still carries gate evidence.
      create_active_server()

      stub(Tuist.Environment, :kura_canary_account_handles, fn -> [String.downcase(canary_account.name)] end)

      # Already at critical pressure when the wave schedules, which is one of
      # the conditions that makes a server soak-ineligible.
      stub(Provisioner, :rollout_health, fn server ->
        if server.id == canary_server.id do
          {:ok, healthy_health(%{memory_pressure_state: 2})}
        else
          {:ok, healthy_health()}
        end
      end)

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()
      refute rollout_server(rollout, canary_server).soak_eligible

      {:ok, _} = Kura.activate_server(Repo.get!(Server, canary_server.id), @target_tag)

      assert :ok = Rollouts.sync()

      # Sickness that pre-dates the wave is not attributed to the new image.
      # Re-raising it here paused the rollout with no verb able to clear it,
      # since resume only re-attempts servers that have not converged.
      rollout = Repo.get!(Rollout, rollout.id)
      assert rollout.status == :running
      assert is_nil(rollout.pause_reason)
    end

    test "a server reclaimed by the demand-driven lifecycle drops out of the wave" do
      %{account: canary_account, server: canary_server} = create_active_server()

      stub(Tuist.Environment, :kura_canary_account_handles, fn -> [String.downcase(canary_account.name)] end)

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()
      assert rollout_server(rollout, canary_server)

      # The lifecycle reclaims the idle instance mid-wave; the reconciler
      # cancels its deployment, so it can never converge on the target.
      {1, _} =
        Server
        |> where([s], s.id == ^canary_server.id)
        |> Repo.update_all(set: [status: :archived])

      assert :ok = Rollouts.sync()

      # The wave completes on the servers still in scope instead of holding
      # open until the deadline pauses the rollout.
      rollout = back_date(Repo.get!(Rollout, rollout.id), :wave_healthy_since, 16 * 60)
      assert :ok = Rollouts.sync()
      assert Repo.get!(Rollout, rollout.id).current_wave > 0
    end

    test "a cancelled attempt is re-minted once the server is back in scope" do
      %{account: canary_account, server: canary_server} = create_active_server()

      stub(Tuist.Environment, :kura_canary_account_handles, fn -> [String.downcase(canary_account.name)] end)

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()
      original = Repo.get!(Deployment, rollout_server(rollout, canary_server).deployment_id)

      # Entering drain cancels the deployment; demand then returns and the
      # server comes back on its old image with the dead id still attached.
      {:ok, _} = Kura.mark_cancelled(original, "server is drain_pending; skipping rollout")

      assert :ok = Rollouts.sync()

      rollout_server = rollout_server(rollout, canary_server)
      assert rollout_server.deployment_id != original.id
      assert Repo.get!(Deployment, rollout_server.deployment_id).status == :pending
    end

    test "a late joiner of the final wave is scoped before the rollout completes" do
      %{server: first_server} = create_active_server()

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()
      {:ok, _} = Kura.activate_server(Repo.get!(Server, first_server.id), @target_tag)

      # Let convergence be recorded first: it is marked after the completion
      # check, so without this tick the rollout could not complete anyway and
      # the test would pass whether or not the unscoped check exists.
      assert :ok = Rollouts.sync()
      assert rollout_server(rollout, first_server).converged_at

      # A server whose account has no wave assignment yet appears while the
      # rollout sits past its last wave, one tick from completing.
      %{server: late_server} = create_active_server()

      {1, _} =
        Rollout
        |> where([r], r.id == ^rollout.id)
        |> Repo.update_all(set: [current_wave: 4])

      assert :ok = Rollouts.sync()

      # Everything scoped has converged, so without the unscoped check the
      # rollout would complete here and leave the late server behind.
      rollout = Repo.get!(Rollout, rollout.id)
      assert rollout.status == :running
      assert rollout_server(rollout, late_server)
    end

    test "a baseline-unhealthy server is excluded from the soak but still must converge" do
      %{account: canary_account, server: canary_server} = create_active_server()

      stub(Tuist.Environment, :kura_canary_account_handles, fn -> [String.downcase(canary_account.name)] end)

      stub(Provisioner, :rollout_health, fn _server ->
        {:ok, healthy_health(%{ready: false, serving: false})}
      end)

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()

      rollout_server = rollout_server(rollout, canary_server)
      refute rollout_server.soak_eligible
      assert rollout_server.deployment_id

      # Unconverged: the wave cannot complete even though the sick server
      # is ungated.
      rollout = back_date(Repo.get!(Rollout, rollout.id), :wave_healthy_since, 16 * 60)
      assert :ok = Rollouts.sync()
      assert Repo.get!(Rollout, rollout.id).current_wave == 0
    end
  end

  describe "the health gate arithmetic" do
    setup do
      stub(Tuist.Environment, :kura_rollout_pacing, fn -> "progressive" end)
      :ok
    end

    # Drives one converged, soak-eligible server to the point where the gate
    # is the only thing deciding, then reports whether the wave advanced.
    # Each call mints its own rollout (a newer target tag supersedes the
    # previous one) so several verdicts can be taken in a single test. The
    # tag has to move forward: an older one cannot displace a newer rollout
    # while the deploy is still settling.
    defp gate_verdict(baseline_health, post_health) do
      target = "0.6.#{System.unique_integer([:positive, :monotonic])}"
      stub(Tuist.Environment, :kura_runtime_image_tag, fn -> target end)

      %{account: account, server: server} = create_active_server()
      stub(Tuist.Environment, :kura_canary_account_handles, fn -> [String.downcase(account.name)] end)
      stub(Provisioner, :rollout_health, fn _server -> {:ok, baseline_health} end)

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()
      assert rollout.image_tag == target
      assert rollout_server(rollout, server).soak_eligible

      {:ok, _} = Kura.activate_server(Repo.get!(Server, server.id), target)
      stub(Provisioner, :rollout_health, fn _server -> {:ok, post_health} end)

      assert :ok = Rollouts.sync()
      back_date_rollout_server(rollout, server, :converged_at, 6 * 60)
      rollout = back_date(Repo.get!(Rollout, rollout.id), :wave_healthy_since, 16 * 60)
      assert :ok = Rollouts.sync()

      rollout = Repo.get!(Rollout, rollout.id)
      if rollout.current_wave > 0, do: :passed, else: :held
    end

    test "failure counters tolerate the rollout's own reconnect churn" do
      # A rollout restarts every pod, so a handful of new peer errors is
      # expected; sustained growth past the band is not.
      assert gate_verdict(
               healthy_health(%{peer_connection_failures: 0}),
               healthy_health(%{peer_connection_failures: 25})
             ) == :passed

      assert gate_verdict(
               healthy_health(%{peer_connection_failures: 0}),
               healthy_health(%{peer_connection_failures: 26})
             ) == :held
    end

    test "a counter that went backwards after a restart is not a regression" do
      assert gate_verdict(
               healthy_health(%{fd_timeout_count: 90}),
               healthy_health(%{fd_timeout_count: 3})
             ) == :passed
    end

    test "a counter the aggregate never reported is not compared" do
      # A runtime predating the counter reports nothing, so the baseline is
      # unknown; the first reading from a newer runtime must not read as a
      # regression from a baseline that was never measured.
      assert gate_verdict(
               healthy_health(%{peer_connection_failures: nil}),
               healthy_health(%{peer_connection_failures: 40})
             ) == :passed
    end

    test "each absolute condition holds the wave" do
      for {label, overrides} <- [
            {:not_ready, %{ready: false}},
            {:not_serving, %{serving: false}},
            {:ring_skew, %{ring_consistent: false}},
            {:backfill_degraded, %{backfill_degraded: true}},
            {:backfill_budget, %{backfill_budget_exhausted_peers: 2}},
            {:pods_unsampled, %{sampled_pods: 0, expected_pods: 1}},
            {:sample_stale, %{sampled_at: DateTime.add(DateTime.utc_now(), -10 * 60, :second)}}
          ] do
        assert gate_verdict(healthy_health(), healthy_health(overrides)) == :held,
               "expected #{label} to hold the wave"
      end
    end

    test "backfill merely in flight does not hold the wave" do
      # Expected work after a rollout restarts a pod, and indistinguishable
      # from a stalled node, so it is not a signal on its own.
      assert gate_verdict(healthy_health(), healthy_health(%{backfilling_peers: 3})) == :passed
    end
  end

  describe "operator verbs" do
    setup do
      stub(Tuist.Environment, :kura_rollout_pacing, fn -> "progressive" end)
      :ok
    end

    test "a server that drifts back off the target stops counting as converged" do
      # Anything that re-applies the manifest from a tag other than this
      # rollout's overwrites the image and the instance rolls back to it.
      # A latched convergence would let the wave complete, and every later
      # wave proceed, while the old image is still serving.
      %{account: canary_account, server: canary_server} = create_active_server()

      stub(Tuist.Environment, :kura_canary_account_handles, fn -> [String.downcase(canary_account.name)] end)
      stub(Provisioner, :rollout_health, fn _server -> {:ok, healthy_health()} end)

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()

      {:ok, _} = Kura.activate_server(Repo.get!(Server, canary_server.id), @target_tag)
      assert :ok = Rollouts.sync()
      assert rollout_server(Repo.get!(Rollout, rollout.id), canary_server).converged_at

      {:ok, _} = Kura.activate_server(Repo.get!(Server, canary_server.id), @baseline_tag)
      assert :ok = Rollouts.sync()
      refute rollout_server(Repo.get!(Rollout, rollout.id), canary_server).converged_at

      rollout = back_date(Repo.get!(Rollout, rollout.id), :wave_healthy_since, 16 * 60)
      assert :ok = Rollouts.sync()
      assert Repo.get!(Rollout, rollout.id).current_wave == 0

      # It counts again once the target is actually what is running.
      {:ok, _} = Kura.activate_server(Repo.get!(Server, canary_server.id), @target_tag)
      assert :ok = Rollouts.sync()
      assert rollout_server(Repo.get!(Rollout, rollout.id), canary_server).converged_at
    end

    test "a server that regresses to failed pauses even though its observed tag reverted" do
      # A failing server takes its observed tag back with it, so drift and
      # regression arrive in the same write. Clearing convergence on drift
      # would erase what the regression check matches on, turning an
      # immediate pause into a wait for the wave deadline.
      %{account: canary_account, server: canary_server} = create_active_server()

      stub(Tuist.Environment, :kura_canary_account_handles, fn -> [String.downcase(canary_account.name)] end)
      stub(Provisioner, :rollout_health, fn _server -> {:ok, healthy_health()} end)

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()

      {:ok, _} = Kura.activate_server(Repo.get!(Server, canary_server.id), @target_tag)
      assert :ok = Rollouts.sync()
      assert rollout_server(Repo.get!(Rollout, rollout.id), canary_server).converged_at

      {:ok, _} =
        Kura.record_observation(Repo.get!(Server, canary_server.id), %{
          status: :failed,
          observed_image_tag: @baseline_tag,
          last_observed_at: DateTime.truncate(DateTime.utc_now(), :second)
        })

      assert :ok = Rollouts.sync()

      rollout = Repo.get!(Rollout, rollout.id)
      assert rollout.status == :paused
      assert rollout.pause_reason == "server_regressed_to_failed"
    end

    test "a server that stays unhealthy rotates to the back of the recapture queue" do
      # The recapture runs inside the rollout's `FOR UPDATE` transaction, so
      # it is bounded per tick. Rows that stay unhealthy must not monopolise
      # the batch, or the rest of a large fleet never gets measured.
      %{account: canary_account, server: canary_server} = create_active_server()

      stub(Tuist.Environment, :kura_canary_account_handles, fn -> [String.downcase(canary_account.name)] end)
      stub(Provisioner, :rollout_health, fn _server -> {:ok, nil} end)

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()
      refute rollout_server(rollout, canary_server).soak_eligible

      stale = DateTime.utc_now() |> DateTime.add(-600, :second) |> DateTime.truncate(:second)

      {1, _} =
        RolloutServer
        |> where([rs], rs.id == ^rollout_server(rollout, canary_server).id)
        |> Repo.update_all(set: [updated_at: stale])

      assert :ok = Rollouts.sync()

      rotated = rollout_server(Repo.get!(Rollout, rollout.id), canary_server)
      refute rotated.soak_eligible
      assert DateTime.after?(rotated.updated_at, stale)
    end

    test "a wave scoped before the controller published health recovers once it does" do
      # The deploy that ships this rolls the server and the Kura controller
      # together, so a wave can be scoped while no `status.rolloutHealth`
      # exists yet. Those servers are ineligible with no baseline, and the
      # gate then refuses to pass the wave on no evidence — it must not
      # refuse forever once the aggregate shows up.
      %{account: canary_account, server: canary_server} = create_active_server()

      stub(Tuist.Environment, :kura_canary_account_handles, fn -> [String.downcase(canary_account.name)] end)
      stub(Provisioner, :rollout_health, fn _server -> {:ok, nil} end)

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()
      refute rollout_server(rollout, canary_server).soak_eligible

      {:ok, _} = Kura.activate_server(Repo.get!(Server, canary_server.id), @target_tag)
      assert :ok = Rollouts.sync()

      # Converged, but the gate holds the wave: nothing has measured it.
      rollout = back_date(Repo.get!(Rollout, rollout.id), :wave_healthy_since, 16 * 60)
      assert :ok = Rollouts.sync()
      assert Repo.get!(Rollout, rollout.id).current_wave == 0

      # The controller catches up and starts publishing.
      stub(Provisioner, :rollout_health, fn _server -> {:ok, healthy_health()} end)

      assert :ok = Rollouts.sync()
      rollout_server = rollout_server(Repo.get!(Rollout, rollout.id), canary_server)
      assert rollout_server.soak_eligible
      assert rollout_server.baseline_captured_at

      rollout = back_date(Repo.get!(Rollout, rollout.id), :wave_healthy_since, 16 * 60)
      assert :ok = Rollouts.sync()
      assert Repo.get!(Rollout, rollout.id).current_wave > 0
    end

    test "a wave scoped while the controller's last sample went stale recovers once it is fresh" do
      # `status.rolloutHealth` lives on the CR, so a controller restart leaves
      # the previous aggregate in place with a `sampled_at` that ages out.
      # The server is then scoped with a baseline but ineligible, which the
      # absent-baseline case alone would not recover.
      %{account: canary_account, server: canary_server} = create_active_server()

      stub(Tuist.Environment, :kura_canary_account_handles, fn -> [String.downcase(canary_account.name)] end)

      stub(Provisioner, :rollout_health, fn _server ->
        {:ok, healthy_health(%{sampled_at: DateTime.add(DateTime.utc_now(), -30 * 60, :second)})}
      end)

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()

      rollout_server = rollout_server(rollout, canary_server)
      refute rollout_server.soak_eligible
      assert rollout_server.baseline_captured_at

      {:ok, _} = Kura.activate_server(Repo.get!(Server, canary_server.id), @target_tag)
      assert :ok = Rollouts.sync()

      rollout = back_date(Repo.get!(Rollout, rollout.id), :wave_healthy_since, 16 * 60)
      assert :ok = Rollouts.sync()
      assert Repo.get!(Rollout, rollout.id).current_wave == 0

      stub(Provisioner, :rollout_health, fn _server -> {:ok, healthy_health()} end)

      assert :ok = Rollouts.sync()
      assert rollout_server(Repo.get!(Rollout, rollout.id), canary_server).soak_eligible

      rollout = back_date(Repo.get!(Rollout, rollout.id), :wave_healthy_since, 16 * 60)
      assert :ok = Rollouts.sync()
      assert Repo.get!(Rollout, rollout.id).current_wave > 0
    end

    test "a pre-existing ring skew makes the server soak-ineligible instead of gating its fix" do
      %{account: canary_account, server: canary_server} = create_active_server()

      stub(Tuist.Environment, :kura_canary_account_handles, fn -> [String.downcase(canary_account.name)] end)

      stub(Provisioner, :rollout_health, fn _server ->
        {:ok, healthy_health(%{ring_consistent: false})}
      end)

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()

      rollout_server = rollout_server(rollout, canary_server)
      refute rollout_server.soak_eligible
      assert rollout_server.deployment_id
    end

    test "resume re-attempts failed deployments with a fresh attempt" do
      %{account: canary_account, server: canary_server} = create_active_server()

      stub(Tuist.Environment, :kura_canary_account_handles, fn -> [String.downcase(canary_account.name)] end)

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()

      failed_deployment = Repo.get!(Deployment, rollout_server(rollout, canary_server).deployment_id)
      {:ok, failed_deployment} = Kura.mark_running(failed_deployment)
      {:ok, _} = Kura.mark_failed(failed_deployment, "bad storage class")

      assert :ok = Rollouts.sync()
      assert Repo.get!(Rollout, rollout.id).status == :paused

      {:ok, resumed} = Rollouts.resume(Repo.get!(Rollout, rollout.id), "op@tuist.dev", "storage class fixed")
      assert resumed.status == :running

      rollout_server = rollout_server(resumed, canary_server)
      assert rollout_server.attempt == 1
      assert rollout_server.deployment_id != failed_deployment.id
      assert Repo.get!(Deployment, rollout_server.deployment_id).status == :pending

      [event | _] = Rollouts.list_events(resumed)
      assert event.action == "resumed"
      assert event.actor == "op@tuist.dev"
    end

    test "expedite flips the mode, records the audit trail, and fans out the remainder" do
      %{account: canary_account, server: canary_server} = create_active_server()
      %{server: customer_server} = create_active_server()

      stub(Tuist.Environment, :kura_canary_account_handles, fn -> [String.downcase(canary_account.name)] end)

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()
      refute rollout_server(rollout, customer_server)

      {:ok, expedited} = Rollouts.expedite(rollout, "op@tuist.dev", "incident 123: outage math beats risk")
      assert expedited.mode == :expedited

      [event | _] = Rollouts.list_events(expedited)
      assert event.action == "expedited"
      assert event.actor == "op@tuist.dev"
      assert event.metadata["target_tag"] == @target_tag
      assert event.metadata["previously_completed"] == false

      assert :ok = Rollouts.sync()
      assert rollout_server(expedited, customer_server)
      assert rollout_server(expedited, canary_server)
    end

    test "abort cancels the rollout's open deployments" do
      %{account: canary_account, server: canary_server} = create_active_server()

      stub(Tuist.Environment, :kura_canary_account_handles, fn -> [String.downcase(canary_account.name)] end)

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()
      deployment = Repo.get!(Deployment, rollout_server(rollout, canary_server).deployment_id)

      {:ok, aborted} = Rollouts.abort(rollout, "op@tuist.dev", "wrong tag entirely")
      assert aborted.status == :aborted
      assert Repo.get!(Deployment, deployment.id).status == :cancelled
      assert Rollouts.active_rollout() == nil
    end

    test "manual pause requires a running rollout" do
      create_active_server()

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()

      {:ok, paused} = Rollouts.pause(rollout, "op@tuist.dev", "observed suspicious latency")
      assert paused.status == :paused
      assert {:error, {:not_pausable, :paused}} = Rollouts.pause(paused, "op@tuist.dev", "again")
    end
  end

  describe "provisioning_image_tag/2" do
    setup do
      stub(Tuist.Environment, :kura_rollout_pacing, fn -> "progressive" end)
      :ok
    end

    test "inherits the account's wave state during a progressive rollout" do
      %{account: canary_account, server: canary_server} = create_active_server()
      %{account: customer_account} = create_active_server()

      stub(Tuist.Environment, :kura_canary_account_handles, fn -> [String.downcase(canary_account.name)] end)
      stub(Tuist.FeatureFlags, :kura_rollout_orchestration_enabled?, fn -> true end)

      # No rollout yet: the configured default stands.
      assert Rollouts.provisioning_image_tag(customer_account.id, @target_tag) == @target_tag

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()

      # Rollout created from a fleet on the baseline: the first rollout has
      # no baseline recorded, so fresh servers fall back to the default.
      # Simulate a later rollout by stamping the baseline.
      {1, _} =
        Rollout
        |> where([r], r.id == ^rollout.id)
        |> Repo.update_all(set: [baseline_image_tag: @baseline_tag])

      # The customer account's wave has not completed: baseline.
      assert Rollouts.provisioning_image_tag(customer_account.id, @target_tag) == @baseline_tag

      # Complete the canary wave; the canary account's wave is now behind
      # the current wave, so its fresh servers take the target.
      {:ok, _} = Kura.activate_server(Repo.get!(Server, canary_server.id), @target_tag)
      assert :ok = Rollouts.sync()
      rollout = back_date(Repo.get!(Rollout, rollout.id), :wave_healthy_since, 16 * 60)
      assert :ok = Rollouts.sync()
      assert Repo.get!(Rollout, rollout.id).current_wave == 1

      assert Rollouts.provisioning_image_tag(canary_account.id, @target_tag) == @target_tag
      assert Rollouts.provisioning_image_tag(customer_account.id, @target_tag) == @baseline_tag
    end

    test "a superseding rollout keeps fresh servers on the account's actual tag, not the oldest baseline" do
      %{account: upgraded_account, server: upgraded_server} = create_active_server()
      %{account: pending_account} = create_active_server()

      stub(Tuist.Environment, :kura_canary_account_handles, fn -> [String.downcase(upgraded_account.name)] end)
      stub(Tuist.FeatureFlags, :kura_rollout_orchestration_enabled?, fn -> true end)

      # Rollout B (baseline A): the canary account converges and its wave
      # completes; the other account's wave never runs.
      assert :ok = Rollouts.sync()
      rollout_b = Rollouts.active_rollout()

      {1, _} =
        Rollout
        |> where([r], r.id == ^rollout_b.id)
        |> Repo.update_all(set: [baseline_image_tag: @baseline_tag])

      {:ok, _} = Kura.activate_server(Repo.get!(Server, upgraded_server.id), @target_tag)
      assert :ok = Rollouts.sync()
      back_date(Repo.get!(Rollout, rollout_b.id), :wave_healthy_since, 16 * 60)
      assert :ok = Rollouts.sync()
      assert Repo.get!(Rollout, rollout_b.id).current_wave == 1

      # Rollout C supersedes B; its global baseline chains back to A.
      stub(Tuist.Environment, :kura_runtime_image_tag, fn -> "0.7.0" end)
      assert :ok = Rollouts.sync()

      rollout_c = Rollouts.active_rollout()
      assert rollout_c.image_tag == "0.7.0"
      assert rollout_c.baseline_image_tag == @baseline_tag

      # The upgraded account's mesh runs B: a fresh server must get B, not
      # regress to A. The never-upgraded account stays on A.
      assert Rollouts.provisioning_image_tag(upgraded_account.id, "0.7.0") == @target_tag
      assert Rollouts.provisioning_image_tag(pending_account.id, "0.7.0") == @baseline_tag
    end

    test "a paused first rollout pins an account with no server to the fleet baseline" do
      # The first rollout has no previous rollout to inherit a baseline
      # from, and an account with no server has no mesh tag to match, so
      # both of the earlier fallbacks are empty. Without a fleet-derived
      # baseline this handed out the paused, suspect target.
      %{server: fleet_server} = create_active_server()
      assert Repo.get!(Server, fleet_server.id).current_image_tag == @baseline_tag

      stub(Tuist.FeatureFlags, :kura_rollout_orchestration_enabled?, fn -> true end)

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()
      {:ok, _} = Rollouts.pause(rollout, "op@tuist.dev", "target looks suspect")

      user = AccountsFixtures.user_fixture()
      fresh_account = Accounts.get_account_from_user(user)

      assert Rollouts.provisioning_image_tag(fresh_account.id, @target_tag) == @baseline_tag
    end

    test "returns the default when orchestration is disabled" do
      %{account: account} = create_active_server()

      stub(Tuist.FeatureFlags, :kura_rollout_orchestration_enabled?, fn -> false end)

      assert Rollouts.provisioning_image_tag(account.id, @target_tag) == @target_tag
    end
  end

  describe "wave assignment" do
    test "splits non-canary accounts by usage ascending into 5/25/70 waves" do
      stub(Tuist.Environment, :kura_rollout_pacing, fn -> "progressive" end)

      %{account: canary_account} = create_active_server()
      contexts = for _index <- 1..4, do: create_active_server()

      [busiest | _rest] = accounts = Enum.map(contexts, & &1.account)

      stub(Tuist.Environment, :kura_canary_account_handles, fn -> [String.downcase(canary_account.name)] end)

      stub(Usage, :recent_request_counts_by_account, fn _ids, _days ->
        %{busiest.id => 1_000_000}
      end)

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()

      assignments =
        RolloutWaveAssignment
        |> where([w], w.kura_rollout_id == ^rollout.id)
        |> Repo.all()
        |> Map.new(&{&1.account_id, &1.wave})

      assert assignments[canary_account.id] == 0
      # The busiest account lands in the last wave.
      assert assignments[busiest.id] == 3
      # 4 non-canary accounts: wave 1 takes ceil(4 * 0.05) = 1, wave 2
      # takes ceil(4 * 0.25) = 1, the remainder lands in wave 3.
      waves = accounts |> Enum.map(&assignments[&1.id]) |> Enum.sort()
      assert waves == [1, 2, 3, 3]
    end
  end

  describe "servers on an operator image hold" do
    test "a held canary server does not hold the canary wave open" do
      stub(Tuist.Environment, :kura_rollout_pacing, fn -> "progressive" end)
      %{account: held_account, server: held_server} = create_active_server()
      %{account: canary_account, server: canary_server} = create_active_server()
      %{server: customer_server} = create_active_server()
      canary_accounts([held_account, canary_account])
      stub_held([held_server.id])

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()
      assert rollout_server(rollout, held_server).held_reason == "SpreadUnplaceable"

      {:ok, _} = Kura.activate_server(Repo.get!(Server, canary_server.id), @target_tag)
      assert :ok = Rollouts.sync()
      rollout = Repo.get!(Rollout, rollout.id)
      assert rollout.wave_healthy_since

      rollout = back_date(rollout, :wave_healthy_since, 16 * 60)
      assert :ok = Rollouts.sync()

      rollout = Repo.get!(Rollout, rollout.id)
      assert rollout.current_wave == 1
      assert rollout_server(rollout, customer_server)
      assert [%{held: 1, converged: 1} | _] = Rollouts.wave_summary(rollout)

      assert Enum.any?(Rollouts.list_events(rollout), fn event ->
               event.action == "server_held" and event.metadata["server_id"] == held_server.id and
                 event.metadata["hold"] == "SpreadUnplaceable"
             end)
    end

    test "a canary wave whose only servers are held still pauses at the deadline" do
      stub(Tuist.Environment, :kura_rollout_pacing, fn -> "progressive" end)
      %{account: held_account, server: held_server} = create_active_server()
      %{server: customer_server} = create_active_server()
      canary_accounts([held_account])
      stub_held([held_server.id])

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()
      assert :ok = Rollouts.sync()
      assert Repo.get!(Rollout, rollout.id).wave_healthy_since == nil

      rollout = back_date(rollout, :wave_started_at, 61 * 60)
      assert :ok = Rollouts.sync()

      rollout = Repo.get!(Rollout, rollout.id)
      assert rollout.status == :paused
      assert rollout.pause_reason == "wave_deadline_exceeded"
      assert rollout.current_wave == 0
      refute rollout_server(rollout, customer_server)
    end

    test "a released hold rejoins convergence and holds the wave again" do
      stub(Tuist.Environment, :kura_rollout_pacing, fn -> "progressive" end)
      %{account: held_account, server: held_server} = create_active_server()
      %{account: canary_account, server: canary_server} = create_active_server()
      canary_accounts([held_account, canary_account])
      stub_held([held_server.id])

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()
      {:ok, _} = Kura.activate_server(Repo.get!(Server, canary_server.id), @target_tag)
      assert :ok = Rollouts.sync()
      assert Repo.get!(Rollout, rollout.id).wave_healthy_since

      stub_held([])
      assert :ok = Rollouts.sync()

      rollout = Repo.get!(Rollout, rollout.id)
      assert rollout_server(rollout, held_server).held_reason == nil
      assert rollout.wave_healthy_since == nil

      rollout = back_date(rollout, :wave_started_at, 30 * 60)
      assert :ok = Rollouts.sync()
      assert Repo.get!(Rollout, rollout.id).current_wave == 0

      assert Enum.any?(Rollouts.list_events(rollout), &(&1.action == "server_hold_released"))
    end

    test "an unreadable aggregate keeps the previous hold verdict" do
      %{server: held_server} = create_active_server()
      %{server: other_server} = create_active_server()
      stub_held([held_server.id])

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()
      assert rollout_server(rollout, held_server).held_reason == "SpreadUnplaceable"

      stub(Provisioner, :rollout_health, fn _server -> {:error, :timeout} end)
      assert :ok = Rollouts.sync()

      assert rollout_server(rollout, held_server).held_reason == "SpreadUnplaceable"
      assert rollout_server(rollout, other_server).held_reason == nil
    end

    test "completing an expedited rollout cancels the held server's deployment" do
      %{server: held_server} = create_active_server()
      %{server: other_server} = create_active_server()
      stub_held([held_server.id], "ReplicaMoveHeld")

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()
      held_deployment_id = rollout_server(rollout, held_server).deployment_id
      assert held_deployment_id

      {:ok, _} = Kura.activate_server(Repo.get!(Server, other_server.id), @target_tag)
      assert :ok = Rollouts.sync()

      rollout = Repo.get!(Rollout, rollout.id)
      assert rollout.status == :completed
      assert Repo.get!(Deployment, held_deployment_id).status == :cancelled
    end

    test "an expedited rollout whose only servers are held never completes" do
      %{server: held_server} = create_active_server()
      stub_held([held_server.id])

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()
      assert :ok = Rollouts.sync()
      assert Repo.get!(Rollout, rollout.id).status == :running

      rollout = back_date(rollout, :wave_started_at, 61 * 60)
      assert :ok = Rollouts.sync()

      rollout = Repo.get!(Rollout, rollout.id)
      assert rollout.status == :paused
      assert rollout.pause_reason == "wave_deadline_exceeded"
    end
  end

  describe "rollout status endpoint payloads" do
    test "previously_completed?/1 reflects completed rollouts only" do
      create_active_server()

      refute Rollouts.previously_completed?(@target_tag)

      assert :ok = Rollouts.sync()
      rollout = Rollouts.active_rollout()
      {:ok, _} = Rollouts.abort(rollout, "op@tuist.dev", "nope")

      refute Rollouts.previously_completed?(@target_tag)
    end
  end
end
