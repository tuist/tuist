defmodule Tuist.Kura.Rollouts do
  @moduledoc """
  Health-gated progressive rollout of Kura runtime image versions
  ([spec #79](https://atlas.tuist.dev/engineering/specs/79)).

  A rollout is durable control-plane state advanced one reconciler tick at
  a time (`sync/0`). When the configured runtime tag changes, the active
  rollout is superseded and a new one minted with deterministic
  account-grouped waves: wave 0 is the Tuist-owned canary accounts, waves
  1..3 split the remaining accounts by recent Kura usage ascending. Each
  wave must converge on the target image and then hold the health gate
  continuously for a soak period before the next wave schedules.

  The gate measures regression, not absolute health: per-server counters
  (file-descriptor wait timeouts, peer-connection failures) are compared against a baseline captured just before the server's wave
  scheduled, on top of the absolute conditions the standalone chart gate
  already proved (ready, serving, ring-consistent, no backfill in
  flight, no critical memory pressure, fresh sample). The health authority
  is the `KuraInstance` status aggregate the Go controller publishes from
  the per-pod `/status/rollout` reports; it never crosses the public
  gateway.

  A server whose image change waits on an operator procedure (the
  controller's `status.imageHold`: a positively fenced instance, a replica
  recovery's hold) is left out of convergence rather than holding its wave
  open, and never counts as evidence that the target is healthy.

  Scheduling is at-most-once per rollout *attempt*, deliberately replacing
  the per-server-per-tag-lifetime invariant of the interim scheduler:
  resume means re-attempt (fresh deployments for every non-converged
  server, including previously failed ones), not re-evaluate.

  Pacing applies to production only; the other environments mint their
  rollouts in `:expedited` mode, which is the all-at-once fan-out. The
  deploy pipeline gates production promotion on the canary environment's
  rollout record completing.
  """

  import Ecto.Query

  alias Phoenix.PubSub
  alias Tuist.Environment
  alias Tuist.Kura
  alias Tuist.Kura.Deployment
  alias Tuist.Kura.Provisioner
  alias Tuist.Kura.Rollout
  alias Tuist.Kura.RolloutEvent
  alias Tuist.Kura.Rollouts.Notifier
  alias Tuist.Kura.RolloutServer
  alias Tuist.Kura.RolloutWaveAssignment
  alias Tuist.Kura.Server
  alias Tuist.Kura.Usage
  alias Tuist.Repo

  require Logger

  @pubsub Tuist.PubSub
  @topic "kura:rollouts"

  # Mirrors Tuist.Kura's @version_rollout_statuses: a version rollout must
  # reach degraded servers, not only healthy ones; only terminal servers
  # are out of scope.
  @rollout_server_statuses [:provisioning, :replicating, :active, :failed]
  # Out of rollout scope, whether the row got there before or after being
  # scoped. `:destroying`/`:destroyed` are operator teardown;
  # `:drain_pending`/`:archived` are the demand-driven lifecycle reclaiming
  # an idle instance, and the reconciler cancels deployments in both (see
  # `Tuist.Kura.Reconciler.reconcile_deployment/1`). A scoped server that
  # is reclaimed mid-rollout would otherwise never converge and never
  # answer a health read, holding its wave open until the deadline paused
  # the rollout. When demand returns, the cold return leaves the row
  # `:provisioning` on the tag `provisioning_image_tag/2` picks, and it
  # re-enters convergence.
  @terminal_server_statuses [:destroying, :destroyed, :drain_pending, :archived]
  @deploy_settle_seconds 10 * 60
  @open_deployment_statuses [:pending, :running]

  # Wave sizing over the non-canary accounts, ordered by recent usage
  # ascending. Proposed by the spec; revisit after the first monitored
  # production rollout.
  @wave_one_fraction 0.05
  @wave_two_fraction 0.25
  @last_wave 3

  # Soak-reset-then-deadline gate pacing, mirroring the standalone chart
  # gate: transient blips reset the continuous-health clock instead of
  # pausing the world; a wave that cannot complete within the deadline
  # pauses the rollout.
  @canary_soak_seconds 15 * 60
  @wave_soak_seconds 5 * 60
  @wave_deadline_seconds 60 * 60

  # A health sample older than this reads as unhealthy: the controller
  # publishes the aggregate every ~30s, so three missed cycles means the
  # report is a frozen snapshot, not evidence.
  @health_sample_max_age_seconds 180

  # Tolerance floor for the cumulative failure counters (fd wait timeouts,
  # peer-connection failures), which are compared against a pre-upgrade
  # baseline the same way.
  @failure_regression_floor 25

  @usage_window_days 7

  # Bounded per tick: scoping runs inside the rollout's `FOR UPDATE`
  # transaction (so a concurrent abort or supersede cannot cancel
  # deployments while this mints them), and each server costs a health
  # read against the Kubernetes API plus an insert. A whole final wave in
  # one pass would hold the lock through hundreds of round trips — long
  # enough to block the operator verbs, exactly when someone is most
  # likely to reach for pause. The reconciler ticks every minute, so the
  # remainder is picked up promptly.
  @scope_batch_size 50

  ## Tick entrypoint

  @doc """
  Advances rollout state one tick: ensures a rollout exists for the
  configured runtime tag (superseding the active one on a tag change,
  never on a same-tag redeploy) and advances the non-terminal rollout.
  Called from `Tuist.Kura.Reconciler` when rollout orchestration is
  enabled.
  """
  def sync do
    reset_tick_health_cache()

    case configured_image_tag() do
      nil ->
        :ok

      tag ->
        tag
        |> ensure_rollout()
        |> advance()
    end
  end

  defp configured_image_tag do
    case Environment.kura_runtime_image_tag() do
      tag when is_binary(tag) ->
        with "" <- String.trim(tag), do: nil

      _ ->
        nil
    end
  end

  ## Lookups

  @doc """
  Fetches a rollout by id, or nil. A malformed id reads as absent rather
  than raising: the id comes from the URL, and `Repo.get/2` on a
  `binary_id` primary key raises `Ecto.Query.CastError` for anything that
  is not a UUID, which the ops view would surface as a 500 instead of the
  not-found page it means.
  """
  def get_rollout(id) when is_binary(id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} -> Repo.get(Rollout, uuid)
      :error -> nil
    end
  end

  def get_rollout(_id), do: nil

  @doc "The single non-terminal (running or paused) rollout, or nil."
  def active_rollout do
    Rollout
    |> where([r], r.status in [:running, :paused])
    |> Repo.one()
  end

  def latest_rollout do
    Rollout
    |> order_by([r], desc: r.inserted_at, desc: r.id)
    |> limit(1)
    |> Repo.one()
  end

  def latest_rollout_for_tag(image_tag) when is_binary(image_tag) do
    Rollout
    |> where([r], r.image_tag == ^image_tag)
    |> order_by([r], desc: r.inserted_at, desc: r.id)
    |> limit(1)
    |> Repo.one()
  end

  def list_rollouts(limit \\ 20) do
    Rollout
    |> order_by([r], desc: r.inserted_at, desc: r.id)
    |> limit(^limit)
    |> Repo.all()
  end

  def count_rollouts do
    Repo.aggregate(Rollout, :count)
  end

  @doc """
  One page of rollout history, newest first. Returns `{rollouts, meta}`
  where meta carries `total` and `total_pages` for the ops pagination.
  """
  def paginate_rollouts(page, page_size) when page > 0 do
    total = count_rollouts()

    rollouts =
      Rollout
      |> order_by([r], desc: r.inserted_at, desc: r.id)
      |> limit(^page_size)
      |> offset(^((page - 1) * page_size))
      |> Repo.all()

    {rollouts, %{total: total, total_pages: max(ceil(total / page_size), 1)}}
  end

  def list_events(%Rollout{id: id}, limit \\ 50) do
    RolloutEvent
    |> where([e], e.kura_rollout_id == ^id)
    |> order_by([e], desc: e.inserted_at, desc: e.id)
    |> limit(^limit)
    |> Repo.all()
  end

  def count_events(%Rollout{id: id}) do
    RolloutEvent
    |> where([e], e.kura_rollout_id == ^id)
    |> Repo.aggregate(:count)
  end

  @doc """
  One page of a rollout's audit trail, newest first. Returns
  `{events, meta}` with `total` and `total_pages`.
  """
  def paginate_events(%Rollout{id: id} = rollout, page, page_size) when page > 0 do
    total = count_events(rollout)

    events =
      RolloutEvent
      |> where([e], e.kura_rollout_id == ^id)
      |> order_by([e], desc: e.inserted_at, desc: e.id)
      |> limit(^page_size)
      |> offset(^((page - 1) * page_size))
      |> Repo.all()

    {events, %{total: total, total_pages: max(ceil(total / page_size), 1)}}
  end

  @doc """
  Per-wave progress for the ops view and the rollout metrics: account and
  server counts, converged, soak-eligible and operator-held servers, per
  wave.
  """
  def wave_summary(%Rollout{id: id}) do
    accounts_by_wave =
      RolloutWaveAssignment
      |> where([w], w.kura_rollout_id == ^id)
      |> group_by([w], w.wave)
      |> select([w], {w.wave, count(w.id)})
      |> Repo.all()
      |> Map.new()

    server_rows =
      RolloutServer
      |> where([rs], rs.kura_rollout_id == ^id)
      |> group_by([rs], rs.wave)
      |> select([rs], %{
        wave: rs.wave,
        servers: count(rs.id),
        converged: count(fragment("CASE WHEN ? IS NOT NULL THEN 1 END", rs.converged_at)),
        soak_eligible: count(fragment("CASE WHEN ? THEN 1 END", rs.soak_eligible)),
        held: count(fragment("CASE WHEN ? IS NULL AND ? IS NOT NULL THEN 1 END", rs.converged_at, rs.held_reason))
      })
      |> Repo.all()
      |> Map.new(&{&1.wave, &1})

    accounts_by_wave
    |> Map.keys()
    |> Enum.concat(Map.keys(server_rows))
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.map(fn wave ->
      servers = Map.get(server_rows, wave, %{servers: 0, converged: 0, soak_eligible: 0, held: 0})

      %{
        wave: wave,
        accounts: Map.get(accounts_by_wave, wave, 0),
        servers: servers.servers,
        converged: servers.converged,
        soak_eligible: servers.soak_eligible,
        held: servers.held
      }
    end)
  end

  @doc """
  The rollout's scoped servers that have not converged on its target, with
  their account, observed image and latest deployment: the servers that
  hold a wave open and, once the deadline passes, the reason it paused.
  Returns `{servers, total}`, at most `limit` servers ordered by wave.
  """
  def unconverged_servers(%Rollout{id: id}, limit \\ 50) do
    scope = where(RolloutServer, [rs], rs.kura_rollout_id == ^id and is_nil(rs.converged_at))

    servers =
      scope
      |> join(:inner, [rs], s in assoc(rs, :kura_server))
      |> join(:left, [_rs, s], a in assoc(s, :account))
      |> join(:left, [rs], d in assoc(rs, :deployment))
      |> order_by([rs, s], asc: rs.wave, asc: s.region, asc: s.id)
      |> limit(^limit)
      |> select([rs, s, a, d], %{
        server_id: s.id,
        account_id: s.account_id,
        account_handle: a.name,
        region: s.region,
        wave: rs.wave,
        attempt: rs.attempt,
        held_reason: rs.held_reason,
        status: s.status,
        observed_image_tag: s.observed_image_tag,
        last_observed_at: s.last_observed_at,
        last_ready_at: s.last_ready_at,
        drain_started_at: s.drain_started_at,
        deployment: %{
          status: d.status,
          image_tag: d.image_tag,
          error_message: d.error_message,
          started_at: d.started_at,
          finished_at: d.finished_at
        }
      })
      |> Repo.all()
      |> Enum.map(fn
        %{deployment: %{status: nil}} = server -> %{server | deployment: nil}
        server -> server
      end)

    {servers, Repo.aggregate(scope, :count)}
  end

  @doc "Whether a rollout of this tag has ever completed in this environment."
  def previously_completed?(image_tag) when is_binary(image_tag) do
    Rollout
    |> where([r], r.image_tag == ^image_tag and r.status == :completed)
    |> Repo.exists?()
  end

  @doc """
  Servers per observed image tag across the non-destroyed fleet — the
  version-distribution series behind the rollout dashboard's convergence
  curve.
  """
  def fleet_version_distribution do
    Server
    |> where([s], s.status != :destroyed)
    |> group_by([s], s.observed_image_tag)
    |> select([s], {s.observed_image_tag, count(s.id)})
    |> Repo.all()
    |> Map.new(fn {tag, count} -> {tag || "unknown", count} end)
  end

  ## Mid-rollout server provisioning

  @doc """
  The image tag a server created right now for `account_id` should
  provision on. Servers created mid-rollout inherit their account's wave
  state instead of jumping to the configured tag: until the account's
  wave has completed they provision on the rollout's baseline tag, after
  it on the target. A paused rollout — whatever its mode, including the
  expedited fan-outs the canary/staging environments run — pins every
  fresh server to the baseline: the pause marked the target as suspect,
  and new or retried runner-cache servers take traffic the moment they
  exist.
  """
  def provisioning_image_tag(account_id, default_tag) do
    if Tuist.FeatureFlags.kura_rollout_orchestration_enabled?() do
      case active_rollout() do
        nil ->
          default_tag

        %Rollout{status: :paused} = rollout ->
          # A pause stops the suspect target from spreading to meshes that
          # do not run it — it must not force skew into meshes that
          # already do, so a fresh server matches its account's mesh
          # first and only falls back to the rollout baseline.
          account_current_image_tag(account_id) || rollout.baseline_image_tag || default_tag

        %Rollout{mode: :progressive} = rollout ->
          inherited_image_tag(rollout, account_id, default_tag)

        %Rollout{mode: :expedited} ->
          default_tag
      end
    else
      default_tag
    end
  end

  defp inherited_image_tag(rollout, account_id, default_tag) do
    wave =
      RolloutWaveAssignment
      |> where([w], w.kura_rollout_id == ^rollout.id and w.account_id == ^account_id)
      |> select([w], w.wave)
      |> Repo.one()

    if not is_nil(wave) and wave < rollout.current_wave do
      rollout.image_tag
    else
      # Pre-wave, a fresh server matches what the account's mesh actually
      # runs, not the rollout's global baseline: in a supersede chain
      # (A -> B superseded by C) an account already upgraded to B would
      # otherwise get A — the exact intra-mesh skew wave grouping exists
      # to prevent.
      account_current_image_tag(account_id) || rollout.baseline_image_tag || default_tag
    end
  end

  # The tag the account's mesh is actually on: the most common
  # current_image_tag across its live servers (a mesh is homogeneous
  # outside its own wave; the mode tolerates a mid-wave snapshot).
  defp account_current_image_tag(account_id) do
    Server
    |> where([s], s.account_id == ^account_id)
    |> where([s], s.status in ^@rollout_server_statuses and s.move_phase == :none)
    |> where([s], not is_nil(s.current_image_tag))
    |> group_by([s], s.current_image_tag)
    |> order_by([s], desc: count(s.id), asc: s.current_image_tag)
    |> limit(1)
    |> select([s], s.current_image_tag)
    |> Repo.one()
  end

  ## Rollout minting and supersede

  defp ensure_rollout(tag) do
    case active_rollout() do
      %Rollout{image_tag: ^tag} = rollout ->
        # A server-only redeploy carries the same tag: an active or paused
        # rollout is left untouched, so a paused rollout cannot be
        # accidentally reset by the next unrelated merge.
        rollout

      %Rollout{} = active ->
        if supersedable?(active, tag) do
          supersede(active, tag)
          create_rollout(tag, active)
        else
          active
        end

      nil ->
        case latest_rollout() do
          %Rollout{image_tag: ^tag} = rollout ->
            rollout

          %Rollout{} = previous ->
            if held_by_expedite?(previous), do: previous, else: create_rollout(tag, previous)

          nil ->
            create_rollout(tag, nil)
        end
    end
  end

  # The desired tag is read per pod from the environment, and every replica
  # mints rollouts. A rolling deploy that changes the tag therefore runs two
  # cohorts at once, and each one sees the fleet drifting away from its own
  # tag: they supersede each other every tick, cancelling and re-minting
  # deployments, until the last old pod dies. The fleet is left on whichever
  # tag applied last, which is not necessarily the surviving rollout's, so
  # the rollout then reports a target the fleet is not running.
  #
  # An older tag cannot displace a newer one while the deploy is still
  # settling, which breaks the loop: the old cohort stops superseding and
  # cooperates on the newer rollout instead. Past that window the guard
  # lifts, so a deliberate rollback to an older tag still takes effect —
  # delayed, at most, by the remainder of the window. Tags that are not
  # comparable versions keep the previous behaviour.
  #
  # An explicit expedite (the deploy's `kura_expedite` input, a rollback to a
  # proven tag) is the operator's decision and cannot wait out that window:
  # the cohort carrying it supersedes at once, and while its rollout settles
  # no other cohort displaces it, newer tag or not. Otherwise an old pod still
  # on the tag being rolled back would supersede the rollback on its next
  # tick and hold the bad tag for the whole window.
  defp supersedable?(%Rollout{} = active, tag) do
    cond do
      held_by_expedite?(active) -> false
      expedited_by_deploy_input?(tag) -> true
      true -> settled?(active) or newer_tag?(tag, active.image_tag)
    end
  end

  # An expedited rollback can complete within its settle window, when the
  # fleet converges quickly; the old cohort must not mint a fresh rollout of
  # the tag it rolled back from either.
  defp held_by_expedite?(%Rollout{} = rollout) do
    not settled?(rollout) and expedited_by_deploy_input?(rollout)
  end

  defp settled?(%Rollout{inserted_at: inserted_at}) do
    DateTime.diff(now(), inserted_at, :second) >= @deploy_settle_seconds
  end

  # Staging tracks per-commit `sha-…` images, which no version ordering can
  # compare. Those cohorts still fight, so comparability cannot be what
  # decides: while a rollout is settling, only a tag that is provably newer
  # displaces it, and everything else waits. The first rollout of a deploy
  # therefore wins its window and the loop stops either way. In the ordinary
  # case nothing is delayed, because the rollout being superseded is the
  # previous deploy's and has long since settled.
  defp newer_tag?(tag, active_tag) do
    case {Version.parse(tag), Version.parse(active_tag)} do
      {{:ok, candidate}, {:ok, current}} -> Version.compare(candidate, current) == :gt
      _ -> false
    end
  end

  # `active` was read without the row lock, so an operator verb can have
  # ended it since: re-read it under the lock the verbs take, and leave a
  # rollout an operator aborted with the status its record and Slack carry.
  # The new rollout is created either way, as it would be for no active one.
  defp supersede(%Rollout{id: id}, tag) do
    with_locked_rollout(id, fn
      %Rollout{status: status} = rollout when status in [:running, :paused] ->
        rollout
        |> Rollout.update_changeset(%{status: :superseded})
        |> Repo.update!()

        cancel_open_rollout_deployments(rollout, "superseded by rollout of #{tag}")

        record_event(rollout, "superseded", "system", nil, %{superseded_by: tag})
        Notifier.notify(:superseded, rollout, %{superseded_by: tag})
        :ok

      %Rollout{} ->
        :ok
    end)
  end

  defp create_rollout(tag, previous) do
    mode = initial_mode(tag)
    baseline = baseline_image_tag(previous)

    metadata = %{
      mode: Atom.to_string(mode),
      source_tag: baseline,
      target_tag: tag,
      previously_completed: previously_completed?(tag)
    }

    # Wave assignments are computed before the transaction (they read
    # ClickHouse usage) and committed atomically with the rollout row:
    # a rollout must never become visible with partial assignments, or
    # the missing-account backstop would flatten the canary/5%/25%
    # ordering into the last wave.
    assignments = compute_wave_assignments(previous)

    {:ok, rollout} =
      Repo.transaction(fn ->
        {:ok, rollout} =
          %{image_tag: tag, baseline_image_tag: baseline, mode: mode}
          |> Rollout.create_changeset()
          |> Repo.insert()

        insert_wave_assignments(rollout, assignments)
        record_event(rollout, "created", "system", nil, metadata)

        if mode == :expedited and expedited_by_deploy_input?(tag) do
          record_event(rollout, "expedited", "deploy-input", "expedited at creation via deployment input", metadata)
        end

        rollout
      end)

    Notifier.notify(:started, rollout, metadata)
    rollout
  end

  # Only production paces by default. The canary and staging environments
  # exist to expose a new version to real usage as early as possible, so
  # their rollouts fan out immediately; their rollout record still gates
  # the pipeline's production promotion. An explicit deploy-input expedite
  # (rollback to a proven tag) also starts expedited — for exactly the
  # requested tag, never inferred. TUIST_KURA_ROLLOUT_PACING overrides
  # the environment default for the staging progressive-mode drills.
  defp initial_mode(tag) do
    cond do
      expedited_by_deploy_input?(tag) -> :expedited
      progressive_environment?() -> :progressive
      true -> :expedited
    end
  end

  defp progressive_environment? do
    case Environment.kura_rollout_pacing() do
      "progressive" -> true
      "expedited" -> false
      nil -> Environment.env() == :prod
    end
  end

  defp expedited_by_deploy_input?(%Rollout{id: id}) do
    RolloutEvent
    |> where([e], e.kura_rollout_id == ^id and e.action == "expedited" and e.actor == "deploy-input")
    |> Repo.exists?()
  end

  defp expedited_by_deploy_input?(tag), do: Environment.kura_rollout_expedite_tag() == tag

  # The tag the fleet was on before this rollout: the previous rollout's
  # target if it completed, else the last stable tag it was itself rolling
  # away from. Nil only before the first rollout ever, where new servers
  # simply provision on the configured tag.
  defp baseline_image_tag(nil), do: fleet_current_image_tag()
  defp baseline_image_tag(%Rollout{status: :completed, image_tag: tag}), do: tag
  defp baseline_image_tag(%Rollout{baseline_image_tag: tag}), do: tag || fleet_current_image_tag()

  # The first rollout in an environment has no previous rollout to chain a
  # baseline from, so it reads what the fleet is actually running — which,
  # at creation, is still the pre-rollout image on every server. Without
  # it `baseline_image_tag` stayed nil and a paused first rollout handed
  # the suspect target to any account with no server to infer a tag from
  # (a brand-new account, or one whose servers never completed an
  # install): the one case the paused pinning exists to prevent. Nil only
  # on a fleet with no servers at all, where there is no prior image and
  # nothing to protect.
  defp fleet_current_image_tag do
    Server
    |> where([s], s.status in ^@rollout_server_statuses and s.move_phase == :none)
    |> where([s], not is_nil(s.current_image_tag))
    |> group_by([s], s.current_image_tag)
    |> order_by([s], desc: count(s.id), asc: s.current_image_tag)
    |> limit(1)
    |> select([s], s.current_image_tag)
    |> Repo.one()
  end

  # Deterministic account-grouped wave assignment, frozen at creation.
  # Wave 0: Tuist-owned accounts only. Waves 1..3: remaining accounts by
  # recent usage ascending (lower-traffic accounts absorb earlier
  # exposure), tie-broken by account id. A superseding rollout orders
  # accounts still on the oldest image first after the canary, to collapse
  # version skew quickly.
  defp compute_wave_assignments(previous) do
    accounts = accounts_with_rollout_servers()
    canary_handles = MapSet.new(Environment.kura_canary_account_handles())

    {canary, rest} =
      Enum.split_with(accounts, fn {_id, name} ->
        MapSet.member?(canary_handles, String.downcase(name))
      end)

    usage = recent_usage_by_account(Enum.map(rest, &elem(&1, 0)))
    on_oldest = accounts_on_oldest_image(previous)

    rest =
      Enum.sort_by(rest, fn {id, _name} ->
        {if(MapSet.member?(on_oldest, id), do: 0, else: 1), Map.get(usage, id, 0), id}
      end)

    wave_one_count = fraction_count(length(rest), @wave_one_fraction)
    wave_two_count = fraction_count(length(rest), @wave_two_fraction)

    {wave_one, rest} = Enum.split(rest, wave_one_count)
    {wave_two, wave_three} = Enum.split(rest, wave_two_count)

    Enum.map(canary, &{elem(&1, 0), 0}) ++
      Enum.map(wave_one, &{elem(&1, 0), 1}) ++
      Enum.map(wave_two, &{elem(&1, 0), 2}) ++ Enum.map(wave_three, &{elem(&1, 0), @last_wave})
  end

  defp insert_wave_assignments(_rollout, []), do: :ok

  defp insert_wave_assignments(rollout, assignments) do
    timestamp = now()

    assignments
    |> Stream.map(fn {account_id, wave} ->
      %{
        id: Ecto.UUID.generate(),
        kura_rollout_id: rollout.id,
        account_id: account_id,
        wave: wave,
        inserted_at: timestamp,
        updated_at: timestamp
      }
    end)
    |> Stream.chunk_every(1_000)
    |> Enum.each(&Repo.insert_all(RolloutWaveAssignment, &1))

    :ok
  end

  # Usage only decides wave ORDERING, so ClickHouse being unavailable must
  # not stop a rollout from being minted — it would make the analytics
  # store a hard dependency of the Kura control plane. Without it the
  # accounts fall back to id order: waves still carry the canary first and
  # still gate on health, they just lose the lower-traffic-first ordering.
  defp recent_usage_by_account(account_ids) do
    Usage.recent_request_counts_by_account(account_ids, @usage_window_days)
  rescue
    error ->
      Logger.warning("[Kura.Rollouts] usage lookup failed, ordering waves by account id: #{Exception.message(error)}")

      %{}
  end

  defp fraction_count(0, _fraction), do: 0
  defp fraction_count(count, fraction), do: max(ceil(count * fraction), 1)

  defp accounts_with_rollout_servers do
    rollout_eligible_servers_query()
    |> join(:inner, [s], a in assoc(s, :account))
    |> distinct([_s, a], a.id)
    |> select([_s, a], {a.id, a.name})
    |> Repo.all()
  end

  # Rollout scope is servers the control plane can actually act on. Rows
  # in regions no longer in the region catalog (a retired region's
  # leftovers) can never receive a deployment — Regions.fetch fails — so
  # scoping them would hold every wave open until the deadline for
  # servers no fix can reach. They stay operator-cleanup concerns, not
  # rollout members.
  defp rollout_eligible_servers_query do
    Server
    |> where([s], s.status in ^@rollout_server_statuses and s.move_phase == :none)
    |> where([s], s.region in ^Environment.kura_available_region_ids())
  end

  defp accounts_on_oldest_image(%Rollout{status: status, baseline_image_tag: oldest})
       when status in [:running, :paused] and is_binary(oldest) do
    rollout_eligible_servers_query()
    |> where([s], s.current_image_tag == ^oldest)
    |> select([s], s.account_id)
    |> Repo.all()
    |> MapSet.new()
  end

  defp accounts_on_oldest_image(_previous), do: MapSet.new()

  ## Advancing

  defp advance(%Rollout{status: status}) when status not in [:running], do: :ok

  defp advance(%Rollout{} = rollout) do
    with_locked_rollout(rollout.id, fn
      %Rollout{status: :running, mode: :expedited} = rollout -> advance_expedited(rollout)
      %Rollout{status: :running, mode: :progressive} = rollout -> advance_progressive(rollout)
      _ -> :ok
    end)

    :ok
  end

  defp advance_expedited(rollout) do
    assign_missing_accounts(rollout)
    # Expedited rollouts have no waves, but they still need a clock: without
    # one a deployment that never finishes (an image that will not pull, a
    # pod that never goes Ready) leaves the rollout `:running` forever with
    # no pause and an empty `pause_reason`. Canary runs expedited and the
    # production promotion gate waits for its record to complete, so that
    # silence surfaces as a CI timeout saying "still running" while the
    # rollout record says nothing is wrong.
    rollout = stamp_wave_started(rollout)
    scope_servers(rollout, max_wave(rollout))
    mint_missing_deployments(rollout)
    mark_convergences(rollout)
    mark_operator_holds(rollout)
    recapture_ineligible_baselines(rollout)

    cond do
      failure = hard_failure(rollout) ->
        pause_rollout(rollout, failure)

      failure = critical_gate_signal(rollout) ->
        # Expedited mode skips the comparative soak, never the hard
        # signals: critical memory pressure on an updated server pauses
        # here too — the canary environment runs expedited, and its
        # rollout record gates production promotion.
        pause_rollout(rollout, failure)

      all_converged?(rollout) and not held_without_evidence?(rollout) ->
        complete_rollout(rollout)

      deadline_exceeded?(rollout) ->
        pause_rollout(rollout, {:wave_deadline_exceeded, %{wave: rollout.current_wave}})

      true ->
        :ok
    end
  end

  defp critical_gate_signal(rollout) do
    case gate_failure(rollout) do
      {:critical, details} -> {details.signal, details}
      _ -> nil
    end
  end

  defp advance_progressive(rollout) do
    assign_missing_accounts(rollout)

    case open_current_wave(rollout) do
      {:completed, _rollout} ->
        :ok

      {:open, rollout} ->
        scope_servers(rollout, rollout.current_wave)
        mint_missing_deployments(rollout)
        mark_convergences(rollout)
        mark_operator_holds(rollout)
        recapture_ineligible_baselines(rollout)

        if failure = hard_failure(rollout) do
          pause_rollout(rollout, failure)
        else
          evaluate_wave(rollout)
        end
    end
  end

  # Advances past empty waves (an environment with no Tuist-owned servers
  # has an empty canary, for example) and stamps wave_started_at when the
  # current wave first opens. Completes the rollout when every wave is
  # exhausted and everything scoped has converged.
  defp open_current_wave(rollout) do
    cond do
      rollout.current_wave > max_wave(rollout) ->
        # `unscoped_servers?` is checked before completing, not just
        # convergence of what is already scoped: an account assigned to
        # the last wave earlier in this same tick (a server created, or a
        # warm-handoff move that just returned its row to `:none` on the
        # source's older image) has no RolloutServer row yet, so
        # `all_converged?` would say yes and complete the rollout with
        # that server still on the old image.
        if all_converged?(rollout) and not held_without_evidence?(rollout) and
             not unscoped_servers?(rollout, max_wave(rollout)) and
             is_nil(gate_failure(rollout)) do
          {:completed, complete_rollout(rollout)}
        else
          # Late joiners of already-completed waves still converge under
          # the fleet-wide gate before the rollout completes.
          {:open, stamp_wave_started(rollout)}
        end

      wave_empty?(rollout, rollout.current_wave) ->
        record_event(rollout, "wave_completed", "system", nil, %{wave: rollout.current_wave, empty: true})

        rollout
        |> Rollout.update_changeset(%{
          current_wave: rollout.current_wave + 1,
          wave_started_at: nil,
          wave_healthy_since: nil
        })
        |> Repo.update!()
        |> open_current_wave()

      true ->
        {:open, stamp_wave_started(rollout)}
    end
  end

  defp stamp_wave_started(%Rollout{wave_started_at: nil} = rollout) do
    rollout |> Rollout.update_changeset(%{wave_started_at: now()}) |> Repo.update!()
  end

  defp stamp_wave_started(rollout), do: rollout

  defp max_wave(rollout) do
    RolloutWaveAssignment
    |> where([w], w.kura_rollout_id == ^rollout.id)
    |> select([w], max(w.wave))
    |> Repo.one()
    |> Kernel.||(-1)
  end

  defp wave_empty?(rollout, wave) do
    scoped? =
      RolloutServer
      |> where([rs], rs.kura_rollout_id == ^rollout.id and rs.wave == ^wave)
      |> Repo.exists?()

    not scoped? and not unscoped_servers?(rollout, wave)
  end

  # Accounts whose servers appeared after wave assignment (created
  # mid-rollout) join the last wave rather than bypassing the rollout.
  defp assign_missing_accounts(rollout) do
    assigned =
      RolloutWaveAssignment
      |> where([w], w.kura_rollout_id == ^rollout.id)
      |> select([w], w.account_id)

    missing =
      rollout_eligible_servers_query()
      |> where([s], s.account_id not in subquery(assigned))
      |> distinct([s], s.account_id)
      |> select([s], s.account_id)
      |> Repo.all()

    wave = max(max_wave(rollout), @last_wave)
    insert_wave_assignments(rollout, Enum.map(missing, &{&1, wave}))
  end

  # Servers of accounts assigned to waves <= max_open_wave that are not
  # yet in rollout scope. Runs every tick so servers created mid-rollout
  # (or healed into eligibility) join their account's wave late rather
  # than escaping the rollout.
  defp schedulable_servers_query(rollout, max_open_wave) do
    scoped =
      RolloutServer
      |> where([rs], rs.kura_rollout_id == ^rollout.id)
      |> select([rs], rs.kura_server_id)

    rollout_eligible_servers_query()
    |> where([s], s.id not in subquery(scoped))
    |> join(:inner, [s], w in RolloutWaveAssignment,
      on: w.account_id == s.account_id and w.kura_rollout_id == ^rollout.id and w.wave <= ^max_open_wave
    )
    |> select([s, w], {s, w.wave})
  end

  defp unscoped_servers?(rollout, max_open_wave) do
    rollout
    |> schedulable_servers_query(max_open_wave)
    |> Repo.exists?()
  end

  defp scope_servers(rollout, max_open_wave) do
    rollout
    |> schedulable_servers_query(max_open_wave)
    |> limit(@scope_batch_size)
    |> Repo.all()
    |> Enum.each(fn {server, wave} -> scope_server(rollout, server, wave) end)
  end

  # Brings one server into rollout scope: captures its pre-upgrade health
  # baseline (deciding soak eligibility), and mints — or adopts — the
  # deployment that will carry it to the target image. A server already
  # observed on the target converges immediately with no deployment.
  defp scope_server(rollout, %Server{} = server, wave) do
    {baseline, soak_eligible} = capture_baseline(server)

    attrs = %{
      kura_rollout_id: rollout.id,
      kura_server_id: server.id,
      wave: wave,
      soak_eligible: soak_eligible,
      baseline_fd_timeout_count: baseline[:fd_timeout_count],
      baseline_peer_connection_failures: baseline[:peer_connection_failures],
      baseline_captured_at: now()
    }

    attrs =
      if server.observed_image_tag == rollout.image_tag do
        Map.put(attrs, :converged_at, now())
      else
        Map.put(attrs, :deployment_id, mint_deployment(rollout, server))
      end

    {:ok, _} = attrs |> RolloutServer.create_changeset() |> Repo.insert()
    :ok
  end

  # Adopts a same-tag open deployment (a server created mid-rollout after
  # its wave completed provisions directly on the target) or mints a new
  # one. A server can hold only one open deployment at a time; when a
  # different-tag deployment is still open (initial install, warm-handoff
  # move), minting yields nil and `mint_missing_deployments/1` retries on
  # a later tick once that deployment closes.
  defp mint_deployment(rollout, server) do
    case adoptable_open_deployment(server, rollout.image_tag) do
      %Deployment{id: deployment_id} ->
        deployment_id

      nil ->
        case Kura.create_deployment(server, rollout.image_tag, rollout_id: rollout.id) do
          {:ok, deployment} ->
            deployment.id

          {:error, :deployment_in_progress} ->
            Logger.info("[Kura.Rollouts] server #{server.id} has an open deployment; deferring the rollout deployment")

            nil

          {:error, reason} ->
            Logger.warning("[Kura.Rollouts] could not mint deployment for server #{server.id}: #{inspect(reason)}")

            nil
        end
    end
  end

  # Scoped servers with no deployment carrying them to the target: either
  # none could be minted yet (an initial install or move deployment was
  # still open), or the one they had was cancelled out from under the
  # rollout — entering drain cancels it, and a cancelled deployment never
  # ran, so the server is still on its old image. Both need a fresh one
  # once the server frees up; without the cancelled case the attempt would
  # keep its dead deployment id and never be re-minted.
  defp mint_missing_deployments(rollout) do
    RolloutServer
    |> join(:inner, [rs], s in assoc(rs, :kura_server))
    |> join(:left, [rs], d in assoc(rs, :deployment))
    |> where([rs], rs.kura_rollout_id == ^rollout.id and is_nil(rs.converged_at))
    |> where([rs, _s, d], is_nil(rs.deployment_id) or d.status == :cancelled)
    |> where([_rs, s, _d], s.status not in ^@terminal_server_statuses and s.move_phase == :none)
    |> preload([rs, s, _d], kura_server: s)
    |> limit(@scope_batch_size)
    |> Repo.all()
    |> Enum.each(fn rollout_server ->
      case mint_deployment(rollout, rollout_server.kura_server) do
        nil ->
          :ok

        deployment_id ->
          {:ok, _} =
            rollout_server
            |> RolloutServer.update_changeset(%{deployment_id: deployment_id})
            |> Repo.update()
      end
    end)
  end

  # A server created mid-rollout after its wave completed provisions
  # directly on the target: its initial install deployment already carries
  # the tag, so the rollout adopts it instead of double-deploying.
  defp adoptable_open_deployment(server, image_tag) do
    Deployment
    |> where([d], d.kura_server_id == ^server.id and d.image_tag == ^image_tag)
    |> where([d], d.status in ^@open_deployment_statuses)
    |> order_by([d], desc: d.inserted_at, desc: d.id)
    |> limit(1)
    |> Repo.one()
  end

  # Soak eligibility is decided from a single sample taken when a server is
  # scoped, and any transient condition at that instant disqualifies it for
  # the rest of the rollout. That is too sticky: the deploy rolls the server
  # and the Kura controller together, so a wave scoped during the
  # controller's restart sees either no aggregate at all or one whose sample
  # has gone stale, and `gate_failure/1` then refuses to pass the wave on no
  # evidence — correctly, but permanently, since nothing measures those
  # servers again (`resume/3` only re-attempts servers that have not
  # converged). An ineligible server is therefore re-measured every tick and
  # becomes eligible as soon as it reads healthy, on a fresh baseline taken
  # at that moment. A server that keeps reading unhealthy keeps its original
  # baseline and stays out of the comparative soak, so pre-existing sickness
  # is still never blamed on the new image.
  defp recapture_ineligible_baselines(rollout) do
    timestamp = now()

    # Bounded and rotating for the same reason as `scope_servers/2`: this
    # runs inside the rollout's `FOR UPDATE` transaction and each server
    # costs a live health read. A fleet whose controller is down makes every
    # server ineligible at once, and re-reading all of them every tick would
    # hold the lock through hundreds of round trips while an operator is
    # trying to pause. Servers that still read unhealthy go to the back of
    # the queue so the next tick measures different ones.
    rollout_servers =
      RolloutServer
      |> join(:inner, [rs], s in assoc(rs, :kura_server))
      |> where([rs], rs.kura_rollout_id == ^rollout.id and not rs.soak_eligible)
      |> where([_rs, s], s.status not in ^@terminal_server_statuses)
      |> order_by([rs], asc: rs.updated_at)
      |> limit(@scope_batch_size)
      |> preload([rs, s], kura_server: s)
      |> Repo.all()

    deferred =
      Enum.reject(rollout_servers, fn rollout_server ->
        case capture_baseline(rollout_server.kura_server) do
          {baseline, true} ->
            {:ok, _} =
              rollout_server
              |> RolloutServer.update_changeset(%{
                soak_eligible: true,
                baseline_fd_timeout_count: baseline[:fd_timeout_count],
                baseline_peer_connection_failures: baseline[:peer_connection_failures],
                baseline_captured_at: timestamp
              })
              |> Repo.update()

            true

          _ ->
            false
        end
      end)

    if deferred != [] do
      deferred_ids = Enum.map(deferred, & &1.id)

      RolloutServer
      |> where([rs], rs.id in ^deferred_ids)
      |> Repo.update_all(set: [updated_at: timestamp])
    end

    :ok
  end

  defp capture_baseline(server) do
    case tick_rollout_health(server) do
      {:ok, health} when is_map(health) ->
        baseline = %{
          fd_timeout_count: health.fd_timeout_count,
          peer_connection_failures: health.peer_connection_failures
        }

        {baseline, baseline_healthy?(health)}

      _ ->
        # No aggregate to compare against: convergence is still required,
        # but there is no honest baseline for the comparative soak, so the
        # server is ungated. This is also what keeps the gate from
        # standing between a broken fleet and its fix.
        {%{}, false}
    end
  end

  # Mirrors every absolute condition the post-upgrade gate checks
  # (ring consistency and backfill trouble included): a server failing any
  # of them before its wave schedules would read that pre-existing sickness
  # as a regression the new image caused — a mesh whose backfill was
  # already degraded would reset the soak clock, or exhaust the wave
  # deadline, on trouble that started before the upgrade — so it is
  # excluded from the comparative soak.
  defp baseline_healthy?(health) do
    health.ready and health.serving and health.ring_consistent and
      not health.backfill_degraded and health.backfill_budget_exhausted_peers == 0 and
      health.sampled_pods >= health.expected_pods and
      health.memory_pressure_state < 2 and fresh_sample?(health)
  end

  defp fresh_sample?(%{sampled_at: %DateTime{} = sampled_at}) do
    DateTime.diff(now(), sampled_at, :second) <= @health_sample_max_age_seconds
  end

  defp fresh_sample?(_health), do: false

  # Every scheduled deployment must observe the target image before its
  # wave can complete; observation is recorded by the reconciler's
  # projection (`observed_image_tag`). Servers destroyed mid-rollout drop
  # out of both convergence and gate scope.
  defp mark_convergences(rollout) do
    timestamp = now()

    scoped =
      RolloutServer
      |> join(:inner, [rs], s in assoc(rs, :kura_server))
      |> where([rs], rs.kura_rollout_id == ^rollout.id)
      |> where([_rs, s], s.status not in ^@terminal_server_statuses)

    converged_ids =
      scoped
      |> where([rs], is_nil(rs.converged_at))
      |> where([_rs, s], s.observed_image_tag == ^rollout.image_tag)
      |> select([rs], rs.id)
      |> Repo.all()

    # Convergence is a statement about what the fleet is running now, not a
    # milestone it passed once. A server can drift back off the target after
    # it converged — anything that re-applies the manifest from a tag other
    # than this rollout's overwrites the image, and the instance rolls back
    # to it. Left latched, the rollout counts that server as converged for
    # the rest of its life: the wave completes, later waves proceed, and the
    # rollout reports success while the old image is still serving. Clearing
    # it holds the wave open instead, so the deadline surfaces an image that
    # will not stay applied.
    # A server that fails takes its observed tag back with it, so clearing on
    # drift alone would erase the very evidence `regressed_after_convergence/1`
    # needs and downgrade an immediate pause into a wait for the wave
    # deadline. Failures are the failure path's to own; drift-clearing is for
    # servers that are otherwise fine and simply stopped running the target.
    drifted_ids =
      scoped
      |> where([rs], not is_nil(rs.converged_at))
      |> where([_rs, s], s.status != :failed)
      |> where([_rs, s], is_nil(s.observed_image_tag) or s.observed_image_tag != ^rollout.image_tag)
      |> select([rs], rs.id)
      |> Repo.all()

    if converged_ids != [] do
      RolloutServer
      |> where([rs], rs.id in ^converged_ids)
      |> Repo.update_all(set: [converged_at: timestamp, updated_at: timestamp])
    end

    if drifted_ids != [] do
      RolloutServer
      |> where([rs], rs.id in ^drifted_ids)
      |> Repo.update_all(set: [converged_at: nil, updated_at: timestamp])
    end

    :ok
  end

  # A held server waits on an operator procedure (`mark_operator_holds/1`),
  # so it is left out: it would otherwise hold its wave open until the
  # deadline paused the rollout, on every rollout until someone finished
  # that procedure, and keep the whole fleet on the old image.
  defp all_converged?(rollout) do
    RolloutServer
    |> join(:inner, [rs], s in assoc(rs, :kura_server))
    |> where([rs], rs.kura_rollout_id == ^rollout.id and is_nil(rs.converged_at))
    |> where([rs], is_nil(rs.held_reason))
    |> where([_rs, s], s.status not in ^@terminal_server_statuses)
    |> Repo.exists?()
    |> Kernel.not()
  end

  # Leaving held servers out of convergence must not let a wave pass on no
  # evidence. The canary wave has to converge at least one server of its
  # own before any customer wave schedules, and a rollout whose scope is
  # entirely held proves nothing about the target. Later waves are judged
  # with the evidence already gathered, as the fleet-wide gate is.
  defp held_without_evidence?(rollout) do
    scope =
      RolloutServer
      |> join(:inner, [rs], s in assoc(rs, :kura_server))
      |> where([rs], rs.kura_rollout_id == ^rollout.id)
      |> where([_rs, s], s.status not in ^@terminal_server_statuses)

    scope =
      if rollout.mode == :progressive and rollout.current_wave == 0,
        do: where(scope, [rs], rs.wave == 0),
        else: scope

    held? = scope |> where([rs], is_nil(rs.converged_at) and not is_nil(rs.held_reason)) |> Repo.exists?()
    held? and not (scope |> where([rs], not is_nil(rs.converged_at)) |> Repo.exists?())
  end

  # The controller publishes `status.imageHold` when the requested image
  # waits on an operator procedure it never completes alone: a positively
  # fenced instance keeps its runtime pin and `OnDelete` until an operator
  # qualifies the image, replaces the standby and hands over, and a replica
  # recovery leaves its rollout hold for an operator to lift. Bounded and
  # rotating like `recapture_ineligible_baselines/1`, since each server costs
  # a live read inside the rollout lock. An unreadable aggregate keeps the
  # previous verdict rather than flipping on no evidence. A held server that
  # later converges is gated like any other from then on.
  defp mark_operator_holds(rollout) do
    timestamp = now()

    rollout_servers =
      RolloutServer
      |> join(:inner, [rs], s in assoc(rs, :kura_server))
      |> where([rs], rs.kura_rollout_id == ^rollout.id and is_nil(rs.converged_at))
      |> where([_rs, s], s.status not in ^@terminal_server_statuses)
      |> order_by([rs], asc: rs.updated_at)
      |> limit(@scope_batch_size)
      |> preload([rs, s], kura_server: s)
      |> Repo.all()

    Enum.each(rollout_servers, fn rollout_server ->
      held_reason =
        case tick_rollout_health(rollout_server.kura_server) do
          {:ok, %{image_hold: hold}} -> hold
          {:ok, health} when is_map(health) -> nil
          _ -> rollout_server.held_reason
        end

      {:ok, _} =
        rollout_server
        |> RolloutServer.update_changeset(%{held_reason: held_reason})
        |> Ecto.Changeset.force_change(:updated_at, timestamp)
        |> Repo.update()

      record_hold_change(rollout, rollout_server, held_reason)
    end)
  end

  defp record_hold_change(_rollout, %RolloutServer{held_reason: reason}, reason), do: :ok

  defp record_hold_change(rollout, rollout_server, held_reason) do
    {action, reason} =
      if held_reason,
        do: {"server_held", held_reason},
        else: {"server_hold_released", rollout_server.held_reason}

    record_event(rollout, action, "system", nil, %{
      server_id: rollout_server.kura_server_id,
      region: rollout_server.kura_server.region,
      wave: rollout_server.wave,
      hold: reason
    })
  end

  # Hard signals pause immediately, whatever the soak clock says: a
  # deployment reaching terminal failure, or a server regressing to
  # failed after it converged on the new image. (Critical memory pressure
  # is the third hard signal; it surfaces through the gate evaluation,
  # which reads the health aggregate anyway.)
  defp hard_failure(rollout) do
    failed_deployment(rollout) || regressed_after_convergence(rollout)
  end

  defp failed_deployment(rollout) do
    row =
      RolloutServer
      |> join(:inner, [rs], d in assoc(rs, :deployment))
      |> join(:inner, [rs], s in assoc(rs, :kura_server))
      |> where([rs], rs.kura_rollout_id == ^rollout.id and is_nil(rs.converged_at))
      |> where([_rs, d], d.status == :failed)
      |> where([_rs, _d, s], s.status not in ^@terminal_server_statuses)
      |> select([rs, d, s], %{server_id: s.id, region: s.region, deployment_id: d.id, error: d.error_message})
      |> limit(1)
      |> Repo.one()

    if row do
      {:deployment_failed,
       %{server_id: row.server_id, region: row.region, deployment_id: row.deployment_id, error: row.error}}
    end
  end

  defp regressed_after_convergence(rollout) do
    row =
      RolloutServer
      |> join(:inner, [rs], s in assoc(rs, :kura_server))
      |> where([rs], rs.kura_rollout_id == ^rollout.id and not is_nil(rs.converged_at))
      # Soak-eligible only: `@rollout_server_statuses` deliberately scopes
      # `:failed` servers so a fix reaches them, and one that was already
      # failed when its wave scheduled is soak-ineligible. Without this it
      # pauses the rollout the moment it converges, blaming the new image
      # for breakage that pre-dated it — and no verb clears it, since
      # `resume/3` only re-attempts servers that have not converged.
      |> where([rs], rs.soak_eligible)
      |> where([_rs, s], s.status == :failed)
      |> select([rs, s], %{server_id: s.id, region: s.region})
      |> limit(1)
      |> Repo.one()

    if row do
      {:server_regressed_to_failed, %{server_id: row.server_id, region: row.region}}
    end
  end

  # Soak, then pause rather than proceed: the wave completes when every
  # scoped deployment has converged and all soak-eligible servers have
  # passed the gate continuously for the soak period. Any failing tick
  # resets the clock; exceeding the wave deadline pauses the rollout.
  defp evaluate_wave(rollout) do
    gate = gate_failure(rollout)

    case gate do
      {:critical, details} ->
        pause_rollout(rollout, {details.signal, details})

      nil ->
        if all_converged?(rollout) and not held_without_evidence?(rollout) do
          healthy_since = rollout.wave_healthy_since || now()
          rollout = persist_healthy_since(rollout, healthy_since)

          if DateTime.diff(now(), healthy_since, :second) >= soak_seconds(rollout.current_wave) do
            complete_wave(rollout)
          else
            :ok
          end
        else
          reset_health_clock_and_check_deadline(rollout)
        end

      {:unhealthy, _failure} ->
        reset_health_clock_and_check_deadline(rollout)
    end
  end

  defp persist_healthy_since(%Rollout{wave_healthy_since: nil} = rollout, healthy_since) do
    rollout |> Rollout.update_changeset(%{wave_healthy_since: healthy_since}) |> Repo.update!()
  end

  defp persist_healthy_since(rollout, _healthy_since), do: rollout

  defp reset_health_clock_and_check_deadline(rollout) do
    rollout =
      if rollout.wave_healthy_since do
        rollout |> Rollout.update_changeset(%{wave_healthy_since: nil}) |> Repo.update!()
      else
        rollout
      end

    if deadline_exceeded?(rollout) do
      pause_rollout(rollout, {:wave_deadline_exceeded, %{wave: rollout.current_wave}})
    else
      :ok
    end
  end

  defp deadline_exceeded?(%Rollout{wave_started_at: nil}), do: false

  defp deadline_exceeded?(%Rollout{wave_started_at: started_at}) do
    DateTime.diff(now(), started_at, :second) >= @wave_deadline_seconds
  end

  defp soak_seconds(0), do: @canary_soak_seconds
  defp soak_seconds(_wave), do: @wave_soak_seconds

  # The gate is evaluated over every server updated so far in the
  # rollout — not only the current wave — so a slow-burn regression
  # surfacing in the canary still stops wave 2 from scheduling.
  # Soak-ineligible servers (unhealthy at wave-schedule time) skip only
  # the comparative and absolute soak conditions; the critical safety
  # signal (memory pressure) still applies to them. Returns nil when all
  # pass, `{:unhealthy, details}` for a soak-clock reset, or
  # `{:critical, details}` for an immediate pause.
  defp gate_failure(rollout) do
    converged =
      RolloutServer
      |> join(:inner, [rs], s in assoc(rs, :kura_server))
      |> where([rs], rs.kura_rollout_id == ^rollout.id and not is_nil(rs.converged_at))
      |> where([_rs, s], s.status not in ^@terminal_server_statuses)
      |> preload([rs, s], kura_server: s)
      |> Repo.all()

    failures =
      Enum.flat_map(converged, fn rollout_server ->
        case server_gate_failure(rollout_server) do
          nil -> []
          {severity, reason} -> [{severity, gate_failure_details(rollout_server, reason)}]
        end
      end)

    # A wave may not pass on convergence alone. Every soak-ineligible server
    # waives the comparative gate, so a fleet where the controller has never
    # published `status.rolloutHealth` — an old controller, a CRD skew —
    # makes every server ineligible and every check vacuous: the rollout
    # would report success to /ops/kura and to the CI promotion gate with
    # nothing behind it. Requiring evidence from at least one server keeps a
    # single sick server from blocking (the others still carry the gate)
    # while refusing to call a rollout healthy on no evidence at all.
    failures =
      if failures == [] and converged != [] and not Enum.any?(converged, & &1.soak_eligible) do
        [{:unhealthy, gate_failure_details(hd(converged), :health_unavailable)}]
      else
        failures
      end

    # A critical signal (memory pressure) pauses immediately even when
    # another server merely fails the soak, so scan all failures before
    # picking.
    Enum.find(failures, &match?({:critical, _}, &1)) || List.first(failures)
  end

  defp gate_failure_details(rollout_server, reason) do
    %{
      server_id: rollout_server.kura_server_id,
      region: rollout_server.kura_server.region,
      wave: rollout_server.wave,
      signal: reason
    }
  end

  defp server_gate_failure(%RolloutServer{soak_eligible: true} = rollout_server) do
    case tick_rollout_health(rollout_server.kura_server) do
      {:ok, health} when is_map(health) -> health_gate_failure(rollout_server, health)
      {:ok, nil} -> {:unhealthy, :health_unavailable}
      {:error, _reason} -> {:unhealthy, :health_unreadable}
    end
  end

  # Ungated servers were already unhealthy before their wave scheduled,
  # so absolute and comparative soak conditions would blame the new
  # image for pre-existing sickness — but critical memory pressure is a
  # safety stop, not a comparison, and an unreadable aggregate simply
  # cannot veto here (these servers are what the gate must never stand
  # in front of).
  # A soak-ineligible server was already sick when its wave scheduled, so
  # no signal it reports can be attributed to the new image — including
  # critical memory pressure, which is one of the conditions that makes a
  # server ineligible in the first place. Re-raising it here paused the
  # rollout on sickness that pre-dated it, and no verb could clear it:
  # `resume/3` only re-attempts servers that have not converged, so the
  # signal survived resume, expedite and every later tick. Memory pressure
  # on these servers is still visible on the Kura dashboards and alerts,
  # which is where pre-existing sickness belongs. Convergence is still
  # required of them; only the comparative gate is waived.
  defp server_gate_failure(%RolloutServer{soak_eligible: false}), do: nil

  defp health_gate_failure(rollout_server, health) do
    rollout_server
    |> gate_checks(health)
    |> Enum.find_value(fn {failed?, failure} -> if failed?, do: failure end)
  end

  # Ordered so the hard signal (critical memory pressure) wins over
  # soak-clock resets when several conditions fail at once.
  defp gate_checks(rollout_server, health) do
    [
      {health.memory_pressure_state >= 2, {:critical, :memory_pressure_critical}},
      {not fresh_sample?(health), {:unhealthy, :sample_stale}},
      {health.sampled_pods < health.expected_pods, {:unhealthy, :pods_unsampled}},
      {not health.ready, {:unhealthy, :not_ready}},
      {not health.serving, {:unhealthy, :not_serving}},
      {not health.ring_consistent, {:unhealthy, :ring_skew}},
      # Backfill IN FLIGHT is not a regression: a rollout restarts every pod
      # and a fresh process re-enters its initial cycle, so peers with
      # outstanding passes are the expected state right after convergence.
      # Gating on that reset the soak clock on the rollout's own work and
      # could not see the case it was meant for either — a node stalled by
      # memory admission reports outstanding passes indefinitely, exactly
      # like a healthy one. The runtime's own trouble signals say catch-up
      # is failing to progress: `degraded` is "budget exhausted through real
      # failures" and is non-terminal (retries advance it to complete), so
      # both are soak resets rather than hard stops.
      {health.backfill_degraded, {:unhealthy, :backfill_degraded}},
      {health.backfill_budget_exhausted_peers > 0, {:unhealthy, :backfill_budget_exhausted}},
      {counter_regressed?(health.fd_timeout_count, failure_threshold(rollout_server.baseline_fd_timeout_count)),
       {:unhealthy, :fd_timeouts_regressed}},
      {counter_regressed?(
         health.peer_connection_failures,
         failure_threshold(rollout_server.baseline_peer_connection_failures)
       ), {:unhealthy, :peer_connection_failures_regressed}}
    ]
  end

  # A rollout restarts every pod by definition, and peers reconnecting
  # across that restart produce a bounded handful of errors that say
  # nothing about the new image. These counters are cumulative, so
  # comparing them strictly (`current > baseline`) would read that churn
  # as a regression and reset the soak clock every tick until the wave hit
  # its deadline. The band is proportional for a server that already sees
  # failures, with a floor so a quiet baseline is not tripped by the
  # rollout's own reconnects. Sustained failure climbs past either quickly.
  defp failure_threshold(nil), do: nil
  defp failure_threshold(baseline), do: baseline + max(ceil(baseline / 10), @failure_regression_floor)

  # A nil baseline means the aggregate never reported the counter (a
  # runtime predating it), and a nil reading means it still does not:
  # neither is evidence of a regression. Counter resets (controller
  # restart, pod replacement) read as a decrease, which is never growth.
  defp counter_regressed?(_current, nil), do: false
  defp counter_regressed?(nil, _threshold), do: false
  defp counter_regressed?(current, threshold), do: current > threshold

  defp complete_wave(rollout) do
    record_event(rollout, "wave_completed", "system", nil, %{wave: rollout.current_wave})

    rollout =
      rollout
      |> Rollout.update_changeset(%{
        current_wave: rollout.current_wave + 1,
        wave_started_at: nil,
        wave_healthy_since: nil
      })
      |> Repo.update!()

    broadcast()

    # Open the next wave in the same tick: the soak already held, so
    # deferring its scheduling to the next tick would only add latency.
    # The chain is bounded — a freshly scheduled wave cannot complete
    # before its own convergence and soak.
    advance_progressive(rollout)
  end

  defp complete_rollout(rollout) do
    rollout =
      rollout
      |> Rollout.update_changeset(%{status: :completed, completed_at: now()})
      |> Repo.update!()

    cancel_held_deployments(rollout)

    record_event(rollout, "completed", "system", nil, %{})
    Notifier.notify(:completed, rollout, %{})
    rollout
  end

  defp pause_rollout(rollout, {reason, details}) do
    rollout =
      rollout
      |> Rollout.update_changeset(%{
        status: :paused,
        paused_at: now(),
        wave_healthy_since: nil,
        pause_reason: Atom.to_string(reason)
      })
      |> Repo.update!()

    metadata = Map.merge(%{wave: rollout.current_wave, signal: reason}, details)

    Logger.warning(
      "[Kura.Rollouts] paused rollout of #{rollout.image_tag} at wave #{rollout.current_wave}: #{reason} #{inspect(details)}"
    )

    record_event(rollout, "paused", "gate", nil, metadata)
    Notifier.notify(:paused, rollout, metadata)
    :ok
  end

  ## Operator verbs

  @doc """
  Manual pause, for the case where a human sees something the gate does
  not. A paused rollout schedules nothing further.
  """
  def pause(%Rollout{} = rollout, actor, reason) when is_binary(actor) do
    reset_tick_health_cache()

    with_locked_rollout(rollout.id, fn
      %Rollout{status: :running} = rollout ->
        rollout =
          rollout
          |> Rollout.update_changeset(%{
            status: :paused,
            paused_at: now(),
            wave_healthy_since: nil,
            pause_reason: "manual"
          })
          |> Repo.update!()

        record_event(rollout, "paused", actor, reason, %{wave: rollout.current_wave, manual: true})
        Notifier.notify(:paused, rollout, %{actor: actor, reason: reason, manual: true})
        {:ok, rollout}

      rollout ->
        {:error, {:not_pausable, rollout.status}}
    end)
  end

  @doc """
  Resume means re-attempt, not re-evaluate: the current attempt's open
  deployments for non-converged servers are cancelled, fresh deployments
  are minted for every non-converged server — including those whose
  previous attempt failed — baselines are re-captured, and the wave
  re-enters its gate. Without this, a wave that failed for an
  infrastructure reason would stay a dead end until an unrelated Kura
  release re-triggered scheduling.
  """
  def resume(%Rollout{} = rollout, actor, reason, opts \\ []) when is_binary(actor) do
    reset_tick_health_cache()
    expected_paused_at = Keyword.get(opts, :expected_paused_at)

    with_locked_rollout(rollout.id, fn
      # A caller that read the pause (Atlas) names it, so a resume decided
      # for one pause never lifts a later one.
      %Rollout{status: :paused, paused_at: paused_at}
      when not is_nil(expected_paused_at) and paused_at != expected_paused_at ->
        {:error, :stale_revision}

      %Rollout{status: :paused} = rollout ->
        reattempt_non_converged(rollout)

        rollout =
          rollout
          |> Rollout.update_changeset(%{
            status: :running,
            paused_at: nil,
            pause_reason: nil,
            wave_started_at: now(),
            wave_healthy_since: nil
          })
          |> Repo.update!()

        record_event(rollout, "resumed", actor, reason, %{wave: rollout.current_wave})
        Notifier.notify(:resumed, rollout, %{actor: actor, reason: reason})
        {:ok, rollout}

      rollout ->
        {:error, {:not_resumable, rollout.status}}
    end)
  end

  @doc """
  Flips the rollout to all-at-once fan-out (today's behavior), at any
  point mid-flight, so progressive pacing never stands between an
  incident and its fix. Expediting a paused rollout also resumes it,
  re-attempting failed deployments. Always an explicit act; the event
  records actor, reason, source and target tags, and whether the target
  previously completed in this environment.
  """
  def expedite(%Rollout{} = rollout, actor, reason) when is_binary(actor) do
    reset_tick_health_cache()

    with_locked_rollout(rollout.id, fn
      %Rollout{status: status} = rollout when status in [:running, :paused] ->
        if status == :paused, do: reattempt_non_converged(rollout)

        rollout =
          rollout
          |> Rollout.update_changeset(%{
            status: :running,
            mode: :expedited,
            paused_at: nil,
            pause_reason: nil,
            wave_healthy_since: nil
          })
          |> Repo.update!()

        metadata = %{
          source_tag: rollout.baseline_image_tag,
          target_tag: rollout.image_tag,
          previously_completed: previously_completed?(rollout.image_tag)
        }

        record_event(rollout, "expedited", actor, reason, metadata)
        Notifier.notify(:expedited, rollout, Map.put(metadata, :actor, actor))
        {:ok, rollout}

      rollout ->
        {:error, {:not_expeditable, rollout.status}}
    end)
  end

  @doc """
  Terminal stop: cancels the rollout's open deployments and schedules
  nothing further. Rolling back stays a separate operator decision
  (re-pin the previous tag and expedite).
  """
  def abort(%Rollout{} = rollout, actor, reason) when is_binary(actor) do
    reset_tick_health_cache()

    with_locked_rollout(rollout.id, fn
      %Rollout{status: status} = rollout when status in [:running, :paused] ->
        rollout = rollout |> Rollout.update_changeset(%{status: :aborted}) |> Repo.update!()
        cancel_open_rollout_deployments(rollout, "rollout aborted by #{actor}")
        record_event(rollout, "aborted", actor, reason, %{wave: rollout.current_wave})
        Notifier.notify(:aborted, rollout, %{actor: actor, reason: reason})
        {:ok, rollout}

      rollout ->
        {:error, {:not_abortable, rollout.status}}
    end)
  end

  defp reattempt_non_converged(rollout) do
    RolloutServer
    |> join(:inner, [rs], s in assoc(rs, :kura_server))
    |> where([rs], rs.kura_rollout_id == ^rollout.id and is_nil(rs.converged_at))
    |> where([_rs, s], s.status not in ^@terminal_server_statuses)
    |> preload([rs, s], kura_server: s)
    |> Repo.all()
    |> Enum.each(fn rollout_server ->
      cancel_open_deployment(rollout_server, "superseded by rollout resume re-attempt")

      server = rollout_server.kura_server
      {baseline, soak_eligible} = capture_baseline(server)

      # nil when another (non-rollout) deployment still holds the
      # server's open slot; mint_missing_deployments retries next tick.
      deployment_id = mint_deployment(rollout, server)

      {:ok, _} =
        rollout_server
        |> RolloutServer.update_changeset(%{
          attempt: rollout_server.attempt + 1,
          soak_eligible: soak_eligible,
          baseline_fd_timeout_count: baseline[:fd_timeout_count],
          baseline_peer_connection_failures: baseline[:peer_connection_failures],
          baseline_captured_at: now(),
          deployment_id: deployment_id
        })
        |> Repo.update()
    end)
  end

  # A server can hold one open deployment, so a held server's would
  # otherwise outlive the completed rollout and keep the next rollout from
  # minting one for its own target. Cancelling leaves the requested image
  # applied on the instance, which is what the operator qualifies.
  defp cancel_held_deployments(rollout) do
    RolloutServer
    |> where([rs], rs.kura_rollout_id == ^rollout.id and is_nil(rs.converged_at))
    |> where([rs], not is_nil(rs.held_reason))
    |> Repo.all()
    |> Enum.each(&cancel_open_deployment(&1, "rollout completed while the server waits on an operator image hold"))
  end

  defp cancel_open_deployment(%RolloutServer{deployment_id: nil}, _message), do: :ok

  defp cancel_open_deployment(%RolloutServer{deployment_id: deployment_id}, message) do
    case Repo.get(Deployment, deployment_id) do
      %Deployment{status: status} = deployment when status in @open_deployment_statuses ->
        {:ok, _} = Kura.mark_cancelled(deployment, message)
        :ok

      _ ->
        :ok
    end
  end

  # Covers both deployments this rollout minted (kura_rollout_id) and
  # open deployments it adopted (a server created mid-rollout whose
  # initial install already carried the target tag) — adopted rows keep
  # their original attribution but their lifecycle belongs to the
  # rollout, so an abort or supersede must stop them too.
  defp cancel_open_rollout_deployments(rollout, message) do
    adopted =
      RolloutServer
      |> where([rs], rs.kura_rollout_id == ^rollout.id and not is_nil(rs.deployment_id))
      |> select([rs], rs.deployment_id)

    Deployment
    |> where([d], d.status in ^@open_deployment_statuses)
    |> where([d], d.kura_rollout_id == ^rollout.id or d.id in subquery(adopted))
    |> Repo.all()
    |> Enum.each(fn deployment ->
      {:ok, _} = Kura.mark_cancelled(deployment, message)
    end)
  end

  ## Shared plumbing

  # One reading per server per tick. `gate_failure/1` runs from both
  # `open_current_wave/1` and `evaluate_wave/1`, and each reading is a live
  # Kubernetes GET taken while holding the rollout row lock — the same lock
  # `pause`/`resume`/`abort`/`expedite` need — so re-reading doubled the
  # round trips an operator waits behind. Scoped to the tick (or the verb)
  # that seeded it: a rollout's health must not be judged on a reading from
  # a previous tick.
  @tick_health_cache_key :tuist_kura_rollout_tick_health

  defp reset_tick_health_cache, do: Process.delete(@tick_health_cache_key)

  defp tick_rollout_health(server) do
    cache = Process.get(@tick_health_cache_key, %{})

    case Map.fetch(cache, server.id) do
      {:ok, cached} ->
        cached

      :error ->
        health = Provisioner.rollout_health(server)
        Process.put(@tick_health_cache_key, Map.put(cache, server.id, health))
        health
    end
  end

  defp with_locked_rollout(rollout_id, fun) do
    {:ok, result} =
      Repo.transaction(fn ->
        Rollout
        |> where([r], r.id == ^rollout_id)
        |> lock("FOR UPDATE")
        |> Repo.one!()
        |> fun.()
      end)

    result
  end

  defp record_event(rollout, action, actor, reason, metadata) do
    {:ok, _event} =
      %{
        kura_rollout_id: rollout.id,
        action: action,
        actor: actor,
        reason: reason,
        metadata: metadata
      }
      |> RolloutEvent.create_changeset()
      |> Repo.insert()

    broadcast()
    :ok
  end

  @doc """
  Subscribe to rollout state changes. Messages arrive as
  `{:kura_rollouts, :updated}`; subscribers re-read the state they need.
  """
  def subscribe do
    PubSub.subscribe(@pubsub, @topic)
  end

  defp broadcast do
    PubSub.broadcast(@pubsub, @topic, {:kura_rollouts, :updated})
  end

  defp now, do: DateTime.truncate(DateTime.utc_now(), :second)
end
