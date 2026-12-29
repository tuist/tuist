defmodule Tuist.Kura.Lifecycle do
  @moduledoc """
  Converges account-region Kura instances with cache demand.

  Every plan that is archived at all follows the same default 90-day lifecycle
  (`Tuist.Environment.kura_inactive_days/0`, shortened outside production so
  the archival half is exercised rather than first running for real against
  customers), and the identity rule converges in both directions:

    * an account with cache demand inside its inactivity window should have
      exactly one live instance in its service region, and
    * an account with no cache demand for a complete inactivity window should
      have none.

  Two entry points, split by cadence rather than by concern. `reconcile/0`
  runs on every reconciler tick and does everything an account can feel:
  provisioning, cancelling a drain, finishing a teardown. `sweep/0` runs hourly
  and decides which instances have gone inactive or remained unused, without
  scanning the fleet on every reconciler tick.

  Five states, one instance:

      archived → provisioning → active → drain_pending → archived
                                  ↑            │
                                  └────────────┘

  `archived` is the resting state, not a failure, but it is not free either.
  Kura is terminal storage for what it holds: there is no object store behind
  it, and a miss is a 404 rather than an origin fetch. Archiving an
  account-region therefore *discards* that account's cache content in that
  region; the only other copy is a peer instance in another region, if the
  account has one.

  What makes that safe is not a second copy, it is that a cache miss is always
  safe. The client rebuilds what it cannot fetch and re-uploads it, so an
  account with no instance builds correctly and slowly rather than incorrectly.
  The same property covers every other gap in this loop: an instance that is
  provisioning, recovering, or refused for capacity is an account paying cold
  build times, not one that is broken.

  That cost is the whole trade. An account that has not built in a full
  inactivity window is one for which a cold rebuild on return is cheaper than
  holding its quota-enforced directory the entire time.

  The first cache demand cold-provisions. Demand while active only refreshes
  `last_cache_demand_at`. A complete inactivity window enters drain-pending,
  which unpublishes the endpoint and waits out `Kura.drain_seconds/0` before
  issuing teardown; demand arriving in that window cancels archival and the
  instance goes straight back to active. A returning account on any plan takes
  the cold-provision path, on the same row, with no expectation of prior
  content.

  An instance, a first one or a return, starts from the request that asks for
  it (`provision_account/2`) rather than from the reconciler tick, and its
  activation is checked twice a second (`Tuist.Kura.Workers.AwaitActivationWorker`)
  rather than every minute.

  ## Why archival cannot run on empty demand data

  An archival sweep against an unseeded `last_cache_demand_at` reads every
  provisioned instance as inactive and archives the fleet on its first run.
  Three things stand between this loop and that:

    * an account-region with no lifecycle row is never archived. Absence of
      demand data is not evidence of absence of demand.
    * a lifecycle row younger than the tracking grace period is never
      archived for inactivity, so the backfill has a full window to land
      before its demand history can be acted on.
    * `keep_warm` holds a named account-region out of archival entirely, for
      the cases where a directory must survive inactivity.

  ## Never-used instances

  An active instance whose storage telemetry shows nothing stored since it
  entered service is drained after 24 hours on Air and seven days on Pro and
  Enterprise by default, whatever its demand. The hourly sweep reads
  `Tuist.Environment.kura_air_unused_hours/0` and `kura_unused_days/0`.
  Air's unused-instance tracking grace is capped at its unused window; the
  inactivity path retains the full tracking grace. Every plan requires
  snapshots on every full service day and at least 90% of the expected
  per-replica snapshot count, with each date capped at the time in service. Partial boundary days need not have a row: provisioning and
  rollup delivery can cross midnight. Insufficient telemetry is left to the
  inactivity window.
  Resolution demand and reads do not cancel that drain; a cache write through
  the activation gateway after it began does, and restarts the unused window as
  a return would (`activation_hold/1`). Once archived the
  account-region is provisioned again only by demand recorded after the
  archival.

  ## Plans

  Enterprise is never archived for inactivity, only for never being used. Pro
  follows the 90-day window. Air follows a 7-day window
  (`Tuist.Environment.kura_air_inactive_days/0`) measured on traffic
  (`last_cache_traffic_at`) rather than demand, and only traffic cancels its
  drain: an older CLI resolves the endpoint on every command whether or not it
  uses the cache, so on the demand clock an instance that served nothing stayed
  in service for as long as anybody ran a command. An Air account that used its
  cache and stopped is archived as `:inactive` and returns on its next demand.
  One whose service period carried no traffic at all is archived as `:idle`,
  and for `Tuist.Kura.Demand.idle_hold_days/0` after that only traffic returns
  it; resolution and dispatch do once the hold runs out, or as soon as the
  account leaves Air. A returned instance gets a full window from its return,
  whatever its traffic clock says. Every other archival
  for inactivity returns on demand recorded after it. Open-source accounts are
  outside the lifecycle entirely: `Tuist.Kura.AccountPolicies` resolves no
  service region for them, so they are never provisioned and never archived.

  ## Air pressure

  Air may enter drain-pending at the pressure window (60 days by default)
  instead of its own, but only while the region's admission headroom can no
  longer take a new enterprise instance (`Tuist.Kura.Capacity.under_pressure?/1`).
  It only matters where Air's own window is the longer of the two. Under
  pressure, the least-recently-demanded Air instances go first, and only as many
  as it takes to fit. Once archived, the account-region is provisioned again
  only by demand recorded after the archival.
  """

  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Billing
  alias Tuist.Billing.Subscription
  alias Tuist.Environment
  alias Tuist.Kura
  alias Tuist.Kura.AccountPolicies
  alias Tuist.Kura.AccountRegionLifecycle
  alias Tuist.Kura.Capacity
  alias Tuist.Kura.Demand
  alias Tuist.Kura.Deployment
  alias Tuist.Kura.PlacerRegion
  alias Tuist.Kura.PlacerRegions
  alias Tuist.Kura.Provisioner
  alias Tuist.Kura.Regions
  alias Tuist.Kura.Server
  alias Tuist.Kura.StableEndpoint
  alias Tuist.Kura.StorageRollups
  alias Tuist.Kura.Telemetry
  alias Tuist.Repo

  require Logger

  # Ceilings on how much converge work one pass does, matching the rest of the
  # reconciler. Provisioning is the tighter of the two because each one starts
  # a rollout. Anything over the ceiling is picked up by the next pass.
  @max_provisions_per_pass 20
  @max_archival_transitions_per_pass 100

  # Kura emits one snapshot per replica every 15 minutes. A region without
  # an explicit replica count uses the controller's three-replica default.
  @storage_snapshot_interval_seconds 900
  @default_storage_replicas 3

  # Under capacity pressure, eligibility depends on each account's plan and so
  # is decided after the query. These bound the scan that looks past ineligible
  # rows for eligible ones: at most 1000 rows examined per region per pass.
  @provision_scan_page_size 100
  @max_provision_scan_pages 10

  @doc """
  Converges account-region instances with cache demand: provisions where
  demand has no instance, resolves drains that are due, and finishes
  teardowns. Runs on every reconciler tick, because an account waiting for its
  cache should not wait a day for it, and a drain that demand has cancelled
  should come back within a tick.

  Deciding that an instance has become inactive is not here — see `sweep/0`.
  """
  def reconcile do
    each_region(&reconcile_region/1)
    reconcile_placement_retirements()
  end

  @doc """
  Provisions what one account's cache demand asks for, now, instead of on the
  next reconciler tick: demand is written through at `requested_at` rather than
  left in this node's buffer, and every region that needs an instance for the
  account gets one, a return from archive included. The same eligibility rules
  as the tick apply, so the two can never disagree about whether an instance is
  due.

  Returns the account's instances that are coming up, whether this call started
  them or not, so the caller can apply and await each one.
  """
  def provision_account(account_id, %DateTime{} = requested_at, opts \\ []) do
    {:ok, _count} = Demand.persist_now(account_id, requested_at, traffic: Keyword.get(opts, :traffic, false))

    case image_tag() do
      nil ->
        {:ok, []}

      image_tag ->
        lifecycle_region_ids = Enum.map(lifecycle_regions(), & &1.id)

        account_id
        |> account_lifecycles_needing_instance(lifecycle_region_ids)
        |> Enum.filter(&demand_inside_window?(&1, Capacity.under_pressure?(&1.service_region)))
        |> Enum.each(&provision(&1, &1.service_region, image_tag))

        {:ok, coming_up(account_id, lifecycle_region_ids)}
    end
  end

  defp coming_up(account_id, region_ids) do
    Repo.all(
      from(s in Server,
        where: s.account_id == ^account_id and s.region in ^region_ids,
        where: s.status == :provisioning and s.move_phase == :none,
        order_by: [asc: s.region]
      )
    )
  end

  @doc """
  What holds back an account that has no instance serving, for the activation
  gateway: `:unused` while an instance drains as never used and teardown has
  not begun, `:teardown` once every draining instance is past teardown, or
  `nil` when nothing does (no drain, or one that demand can still cancel).

  Either hold means nothing provisions for the account until the drain
  resolves, an hour or more once teardown waits out the stable DNS barrier.
  Only a write cancels an `:unused` drain (`record_unused_drain_upload/1`).
  """
  def activation_hold(account_id) do
    drains =
      Repo.all(
        from(l in AccountRegionLifecycle,
          join: s in Server,
          on: s.account_id == l.account_id and s.region == l.service_region,
          where: l.account_id == ^account_id and s.status == :drain_pending,
          select: {l.drain_reason, l.teardown_started_at}
        )
      )

    cond do
      drains == [] -> nil
      Enum.any?(drains, fn {reason, teardown} -> is_nil(teardown) and reason != :unused end) -> nil
      Enum.any?(drains, fn {_reason, teardown} -> is_nil(teardown) end) -> :unused
      true -> :teardown
    end
  end

  @doc """
  Records a cache write for an account whose instance drains as `:unused`, so
  the next reconciler tick cancels the drain. Written through, not buffered: the
  tick may run on another node, and teardown follows within minutes.
  """
  def record_unused_drain_upload(account_id) do
    Repo.update_all(
      from(l in AccountRegionLifecycle,
        where: l.account_id == ^account_id and l.drain_reason == :unused and is_nil(l.teardown_started_at)
      ),
      set: [last_cache_upload_at: now()]
    )

    :ok
  end

  @doc """
  Decides which instances have gone a complete inactive window without cache
  demand or have remained unused, and moves them into drain-pending.

  Runs hourly by default so never-used Air instances are considered promptly
  after their 24-hour window, separately from the per-minute reconciler.
  """
  def sweep do
    each_region(&sweep_region/1)
  end

  @doc """
  Drains the instances placement has decided to retire, one account-region at
  a time and never the last one an account has.

  Not part of the per-region loop, because the safety condition is about the
  account rather than the region: a region may only be drained once the
  account is actually being served from somewhere else. That is what turns a
  relocation into a move rather than an outage — the destination is
  provisioned by the ordinary demand path, and the source leaves only after it
  is up.

  On the reconciler's cadence rather than the archival sweep's, because what
  it is waiting for is the destination coming up, which happens on that same
  cadence. On a daily one a relocation would sit finished-but-not-cleaned-up
  for most of a day, holding a slot in a region it has already left.
  """
  def reconcile_placement_retirements do
    @max_archival_transitions_per_pass
    |> PlacerRegions.retiring()
    |> Enum.each(&retire_placement/1)

    :ok
  end

  defp each_region(fun) do
    case lifecycle_regions() do
      [] ->
        :ok

      regions ->
        # Persist buffered demand first: an account that asked for cache
        # seconds ago must not be read as inactive, and a drain must not be
        # torn down against a stale clock.
        Demand.flush()

        Enum.each(regions, fun)
    end

    :ok
  end

  # Public regions only. The private runner-cache regions are an identity rule
  # of their own (`Tuist.Kura.RunnerCache`, keyed on runner availability), and
  # archiving a node that rule wants would put the two loops in a fight.
  defp lifecycle_regions do
    Enum.reject(Regions.available(), &Regions.private?/1)
  end

  # One pressure snapshot per region per pass. Recomputing it between
  # transitions would let a single archival that relieves pressure change the
  # rule the rest of the pass runs under, which is how a loop like this
  # oscillates.
  defp reconcile_region(%Regions{id: region_id} = region) do
    pressure? = Capacity.under_pressure?(region_id)

    reconcile_drain_pending(region)
    reconcile_teardowns(region)

    case image_tag() do
      nil -> :ok
      image_tag -> reconcile_provisions(region_id, pressure?, image_tag)
    end

    :ok
  end

  defp sweep_region(%Regions{id: region_id} = region) do
    reconcile_drain_entries(region, Capacity.under_pressure?(region_id))
  end

  ## Placement retirements

  defp retire_placement(%PlacerRegion{account: %Account{} = account, region: region_id} = placer_region) do
    servers = live_servers(account.id)

    cond do
      # The rows can name a region this code has never heard of for the length
      # of a deploy that renames one. The instance there is still serving, and
      # a drain scheduled now would outlive the window that made it look wrong.
      not Regions.exists?(region_id) ->
        :ok

      # Nothing left to drain: the instance is already gone, so the row has
      # done its job and the region is free to be chosen again on its merits.
      is_nil(Enum.find(servers, &(&1.region == region_id))) ->
        PlacerRegions.remove(account, region_id)

      # Somewhere else has to be serving first. Until then the retiring
      # instance is the account's cache, and taking it would be an outage
      # rather than a move.
      not Enum.any?(
        servers,
        &(&1.region != region_id and &1.status == :active and StableEndpoint.retirement_ready?(&1, account))
      ) ->
        :ok

      true ->
        drain_retiring(account, Enum.find(servers, &(&1.region == region_id)), placer_region)
    end
  end

  defp drain_retiring(account, %Server{status: :active} = server, _placer_region) do
    # The drain resolution reaches an instance by joining its lifecycle row, so
    # an account-region without one would go into drain-pending, lose its
    # endpoint, and never be looked at again — holding its volume and its slot
    # forever. A region can lack one: only the regions an account is *served*
    # from get demand rows, and a region placement is leaving has already
    # stopped being one of those.
    ensure_lifecycle_row(account, server.region)

    case Kura.begin_drain(server) do
      {:ok, _server} ->
        stamp_drain_started(account.id, server.region)
        Telemetry.drain_pending(Billing.effective_plan(account), server.region, :placement_retirement)

        Logger.info("[Kura.Lifecycle] draining account #{account.id} out of #{server.region} for a placement retirement")

        :ok

      {:error, reason} ->
        Logger.warning(
          "[Kura.Lifecycle] could not drain account #{account.id} out of #{server.region}: #{inspect(reason)}"
        )

        :ok
    end
  end

  # Already draining or tearing down: the ordinary drain resolution carries it
  # the rest of the way, and the row is removed once the instance is gone.
  defp drain_retiring(_account, %Server{}, _placer_region), do: :ok

  # Public regions only. A private runner-cache instance is in-cluster and
  # never CLI-facing, so counting it as "somewhere else is serving" would
  # drain the account's only developer-facing cache and leave every machine on
  # the fallback lane until the destination came up.
  defp live_servers(account_id) do
    private_region_ids = Regions.all() |> Enum.filter(&Regions.private?/1) |> Enum.map(& &1.id)

    Repo.all(
      from(s in Server,
        where: s.account_id == ^account_id and s.status not in [:destroyed, :archived] and s.move_phase == :none,
        where: s.region not in ^private_region_ids
      )
    )
  end

  defp ensure_lifecycle_row(%Account{id: account_id}, region_id) do
    case Demand.get(account_id, region_id) do
      nil -> Demand.upsert(account_id, region_id, now())
      %AccountRegionLifecycle{} -> {:ok, 0}
    end
  end

  defp stamp_drain_started(account_id, region_id) do
    case Demand.get(account_id, region_id) do
      nil ->
        :ok

      lifecycle ->
        {:ok, _lifecycle} =
          lifecycle
          |> AccountRegionLifecycle.phase_changeset(%{drain_started_at: now(), drain_reason: :placement_retirement})
          |> Repo.update()

        :ok
    end
  end

  ## Provisioning

  # Demand inside the account's inactivity window with no live instance behind
  # it. Both shapes converge here: an account that has never had one (no
  # server row) and one returning from archive (an archived row that is reused
  # rather than replaced, because the partial uniqueness index still counts it
  # as owning the region).
  #
  # The window is the same one archival uses, which is what keeps the rule an
  # identity rather than a cycle: an instance archived for inactivity is not
  # immediately re-provisioned by the demand that failed to save it.
  defp reconcile_provisions(region_id, pressure?, image_tag) do
    region_id
    |> eligible_account_regions(pressure?)
    |> Enum.each(&provision(&1, region_id, image_tag))
  end

  # Without pressure the query returns only eligible rows, so one page fills
  # the pass. Under pressure the Air rows between 60 and 90 days are dropped
  # after the query, by a rule that needs each account's plan, and taking the
  # page limit before that filter would let a page of those rows consume the
  # whole pass on every tick, indefinitely hiding an older paid account that is
  # still inside its own 90-day window. So keep paging until the pass is full.
  defp eligible_account_regions(region_id, false = _pressure?) do
    account_regions_needing_instance(region_id, @max_provisions_per_pass, 0)
  end

  defp eligible_account_regions(region_id, true = _pressure?) do
    collect_eligible(region_id, 0, [])
  end

  defp collect_eligible(region_id, page, acc) when page < @max_provision_scan_pages do
    candidates = account_regions_needing_instance(region_id, @provision_scan_page_size, page * @provision_scan_page_size)
    acc = acc ++ Enum.filter(candidates, &demand_inside_window?(&1, true))

    cond do
      length(acc) >= @max_provisions_per_pass -> Enum.take(acc, @max_provisions_per_pass)
      length(candidates) < @provision_scan_page_size -> acc
      true -> collect_eligible(region_id, page + 1, acc)
    end
  end

  defp collect_eligible(region_id, _page, acc) do
    Logger.info(
      "[Kura.Lifecycle] provisioning scan for #{region_id} hit the page ceiling with #{length(acc)} eligible account-regions; the rest wait for the next pass"
    )

    Enum.take(acc, @max_provisions_per_pass)
  end

  # `id` breaks ties so paging is a total order: without it, rows sharing a
  # demand second could repeat or be skipped across pages.
  defp account_regions_needing_instance(region_id, limit, offset) do
    Repo.all(
      from(l in needing_instance_query(),
        where: l.service_region == ^region_id,
        order_by: [desc: l.last_cache_demand_at, asc: l.id],
        limit: ^limit,
        offset: ^offset,
        preload: [account: :subscriptions]
      )
    )
  end

  defp account_lifecycles_needing_instance(account_id, region_ids) do
    Repo.all(
      from(l in needing_instance_query(),
        where: l.account_id == ^account_id and l.service_region in ^region_ids,
        order_by: [asc: l.service_region],
        preload: [account: :subscriptions]
      )
    )
  end

  defp needing_instance_query do
    live_server_exists =
      from(s in Server,
        where: s.account_id == parent_as(:lifecycle).account_id,
        where: s.region == parent_as(:lifecycle).service_region,
        where: s.status not in [:destroyed, :archived],
        select: 1
      )

    # A destroy is an instruction, not a fault, so the demand that predates it
    # does not get to undo it. Without this the identity rule would recreate
    # the instance on the next tick and the destroy control would do nothing.
    # Demand recorded *after* the destroy is a different matter: that is a new
    # request for a cache, and it provisions like any other.
    destroyed_since_demand_exists =
      from(s in Server,
        where: s.account_id == parent_as(:lifecycle).account_id,
        where: s.region == parent_as(:lifecycle).service_region,
        where: s.status == :destroyed,
        where: s.updated_at >= parent_as(:lifecycle).last_cache_demand_at,
        select: 1
      )

    default_cutoff = DateTime.add(now(), -Environment.kura_inactive_days() * 86_400, :second)

    from(l in AccountRegionLifecycle,
      as: :lifecycle,
      where: l.last_cache_demand_at >= ^default_cutoff,
      where: not exists(live_server_exists),
      where: not exists(destroyed_since_demand_exists),
      where: ^returnable_after_archival()
    )
  end

  # An instance reclaimed for inactivity, for never storing anything or under
  # pressure comes back only for demand recorded after its archival, not for
  # the demand it already had: Air's window is far shorter than the window
  # `needing_instance_query/0` provisions within.
  #
  # An `:idle` one served no traffic at all in the period that ended, and the
  # demand that kept it warm was resolution or dispatch that moved no bytes.
  # Returning it for more of the same would cycle it straight back into
  # service, so until its hold runs out only traffic returns it. The hold is an
  # Air rule: an account that has since moved to a paid plan returns on demand
  # like any other archival. Any live paid subscription counts, which can only
  # release a hold `Billing.effective_plan/1` would have kept, never keep one
  # it would have released.
  defp returnable_after_archival do
    dynamic(
      [lifecycle: l],
      ^not_held_by_archival() or (l.drain_reason != :idle and l.last_cache_demand_at > l.archived_at) or
        (l.drain_reason == :idle and ^idle_returnable())
    )
  end

  defp not_held_by_archival do
    dynamic(
      [lifecycle: l],
      is_nil(l.drain_reason) or l.drain_reason not in [:inactive, :idle, :unused, :capacity_pressure] or
        is_nil(l.archived_at)
    )
  end

  defp idle_returnable do
    idle_hold_cutoff = DateTime.add(now(), -Demand.idle_hold_days() * 86_400, :second)

    left_air =
      from(sub in Subscription,
        where: sub.account_id == parent_as(:lifecycle).account_id,
        where: sub.status in ^Billing.live_subscription_statuses(),
        where: sub.plan != :air,
        select: 1
      )

    dynamic(
      [lifecycle: l],
      l.last_cache_traffic_at > l.archived_at or
        (l.last_cache_demand_at > l.archived_at and (l.archived_at <= ^idle_hold_cutoff or exists(left_air)))
    )
  end

  # Air's window shortens to 60 days under pressure, so its provisioning
  # window has to shorten with it. Without that, an Air instance archived
  # under pressure would be re-provisioned on the next tick by demand the
  # pressure rule had already judged too old to keep warm.
  defp demand_inside_window?(%AccountRegionLifecycle{} = lifecycle, pressure?) do
    if pressure? and Billing.effective_plan(lifecycle.account) == :air do
      cutoff = DateTime.add(now(), -Environment.kura_pressure_inactive_days() * 86_400, :second)
      DateTime.compare(lifecycle.last_cache_demand_at, cutoff) != :lt
    else
      true
    end
  end

  # Nothing here decides whether the region has room. `Tuist.Kura.Admission`
  # refuses inside `Kura.create_server/1` and `Kura.return_from_archive/3`
  # once the region's reservations reach its pressure line, and the scheduler
  # declines to place a pod that does not fit its node. Room is also read one
  # step earlier, where the region is chosen: `AccountPolicies` steers a first
  # placement away from a region the cluster says is full when the account's
  # residency admits another. What reaches here is an account whose region is
  # decided, so a refusal is counted and retried on the next pass, and a full
  # region is then something to buy a box for.
  defp provision(%AccountRegionLifecycle{account: %Account{} = account} = lifecycle, region_id, image_tag) do
    # The lifecycle row records where demand *was* served; placement decides
    # where the account belongs *now*. They diverge when an account changes
    # plan or storage region while it has no instance — a downgrade to Open
    # Source, a reassignment away from this region, a relocation that has
    # already flipped — and provisioning from the stored row would resurrect
    # the account in a region it no longer belongs to.
    if region_id in AccountPolicies.serving_regions(account) do
      do_provision(lifecycle, account, Billing.effective_plan(account), region_id, image_tag)
    else
      :ok
    end
  end

  defp do_provision(lifecycle, account, plan, region_id, image_tag) do
    case archived_server(account.id, region_id) do
      %Server{} = server -> return_from_archive(lifecycle, server, account, plan, image_tag)
      nil -> cold_provision(account, plan, region_id, image_tag)
    end
  end

  # `account` carries its subscriptions from the batch query, and the claim the
  # instance is built at is resolved from them, so it is handed over rather than
  # left to be re-fetched per provision.
  defp cold_provision(account, plan, region_id, image_tag) do
    case Kura.create_server(%{
           account_id: account.id,
           account: account,
           region: region_id,
           image_tag: image_tag
         }) do
      {:ok, _server} ->
        Telemetry.provisioned(plan, region_id, false)
        Logger.info("[Kura.Lifecycle] provisioned instance for account #{account.id} in #{region_id}")
        :ok

      {:error, reason} ->
        report_capacity_refusal(plan, region_id, reason, false)

        Logger.warning(
          "[Kura.Lifecycle] could not provision instance for account #{account.id} in #{region_id}: #{inspect(reason)}"
        )

        :ok
    end
  end

  defp return_from_archive(lifecycle, server, account, plan, image_tag) do
    case Kura.return_from_archive(server, image_tag, account) do
      {:ok, _server} ->
        mark_returned(lifecycle)
        Telemetry.provisioned(plan, server.region, true)
        Logger.info("[Kura.Lifecycle] returned account #{account.id} from archive in #{server.region}")
        :ok

      {:error, reason} ->
        report_capacity_refusal(plan, server.region, reason, true)

        Logger.warning(
          "[Kura.Lifecycle] could not return account #{account.id} from archive in #{server.region}: #{inspect(reason)}"
        )

        :ok
    end
  end

  defp report_capacity_refusal(plan, region_id, reason, cold_return?)
       when reason in [:capacity_exhausted, :capacity_unknown] do
    Telemetry.provision_refused(plan, region_id, reason, cold_return?)
  end

  defp report_capacity_refusal(_plan, _region_id, _reason, _cold_return?), do: :ok

  defp mark_returned(%AccountRegionLifecycle{} = lifecycle) do
    lifecycle
    |> AccountRegionLifecycle.phase_changeset(%{
      drain_started_at: nil,
      teardown_started_at: nil,
      drain_reason: nil,
      last_returned_at: now()
    })
    |> Repo.update()
  end

  defp archived_server(account_id, region_id) do
    Repo.one(
      from(s in Server,
        where: s.account_id == ^account_id and s.region == ^region_id and s.status == :archived
      )
    )
  end

  ## Entering drain-pending

  defp reconcile_drain_entries(%Regions{id: region_id}, pressure?) do
    region_id
    |> archival_candidates(pressure?)
    |> Enum.take(@max_archival_transitions_per_pass)
    |> Enum.each(fn {server, lifecycle, plan, reason} -> enter_drain(server, lifecycle, plan, reason) end)
  end

  # Ordered by least-recent demand, which is both what the pressure rule
  # requires and the right order for the default rule: the coldest instance is
  # the one whose reclamation costs least.
  defp archival_candidates(region_id, pressure?) do
    now = now()
    default_cutoff = DateTime.add(now, -Environment.kura_inactive_days() * 86_400, :second)
    air_cutoff = DateTime.add(now, -air_inactive_days() * 86_400, :second)
    pressure_cutoff = DateTime.add(now, -Environment.kura_pressure_inactive_days() * 86_400, :second)
    tracking_cutoff = DateTime.add(now, -Environment.kura_demand_tracking_grace_days() * 86_400, :second)

    unused = unused_candidates(region_id, now, tracking_cutoff)
    unused_ids = MapSet.new(unused, fn {server, _lifecycle, _plan, _reason} -> server.id end)

    inactive =
      region_id
      |> active_instances_with_lifecycle(Enum.max([air_cutoff, pressure_cutoff], DateTime), tracking_cutoff)
      |> Enum.reject(fn {server, _lifecycle} -> MapSet.member?(unused_ids, server.id) end)
      |> Enum.flat_map(&classify_candidate(&1, pressure?, %{default: default_cutoff, air: air_cutoff}))

    take_pressure_candidates(unused ++ inactive, region_id)
  end

  # Instances that have stored nothing since they entered service. Only
  # snapshots covering the service life count as evidence: a pod restart
  # empties a ring without an eviction, so a day without snapshots
  # could hide use. An eviction on any day is use.
  defp unused_candidates(region_id, now, tracking_cutoff) do
    air_window_seconds = Environment.kura_air_unused_hours() * 3600
    default_window_seconds = Environment.kura_unused_days() * 86_400
    earliest_cutoff = DateTime.add(now, -min(air_window_seconds, default_window_seconds), :second)
    air_cutoff = DateTime.add(now, -air_window_seconds, :second)
    air_tracking_cutoff = Enum.max([tracking_cutoff, air_cutoff], DateTime)
    region = Regions.get(region_id)
    replicas = region.provisioner_config[:replicas] || @default_storage_replicas

    instances =
      region_id
      |> active_instances_in_service_before(earliest_cutoff, air_tracking_cutoff)
      |> Enum.filter(fn {server, lifecycle} ->
        plan = Billing.effective_plan(server.account)
        cutoff = if plan == :air, do: air_cutoff, else: DateTime.add(now, -default_window_seconds, :second)
        tracked_before = if plan == :air, do: air_tracking_cutoff, else: tracking_cutoff

        DateTime.before?(service_started_at(server, lifecycle), cutoff) and
          DateTime.before?(lifecycle.inserted_at, tracked_before)
      end)

    rollups = storage_rollups_by_account(instances, region_id)

    Enum.flat_map(instances, fn {server, lifecycle} ->
      plan = Billing.effective_plan(server.account)
      started_at = service_started_at(server, lifecycle)

      if never_stored?(Map.get(rollups, server.account_id, []), started_at, now, replicas) do
        [{server, lifecycle, plan, :unused}]
      else
        []
      end
    end)
  end

  # A cold return reuses the server row, so the service life starts at the
  # return rather than at the row's insertion.
  defp active_instances_in_service_before(region_id, unused_cutoff, tracking_cutoff) do
    Repo.all(
      from(s in Server,
        join: l in AccountRegionLifecycle,
        on: l.account_id == s.account_id and l.service_region == s.region,
        where: s.region == ^region_id,
        where: s.status == :active,
        where: s.move_phase == :none,
        where: l.keep_warm == false,
        where: s.inserted_at < ^unused_cutoff,
        where: is_nil(l.last_returned_at) or l.last_returned_at < ^unused_cutoff,
        where: l.inserted_at < ^tracking_cutoff,
        order_by: [asc: s.inserted_at],
        preload: [account: :subscriptions],
        select: {s, l}
      )
    )
  end

  defp storage_rollups_by_account([], _region_id), do: %{}

  defp storage_rollups_by_account(instances, region_id) do
    since =
      instances
      |> Enum.map(fn {server, lifecycle} -> DateTime.to_date(service_started_at(server, lifecycle)) end)
      |> Enum.min(Date)

    account_ids = Enum.map(instances, fn {server, _lifecycle} -> server.account_id end)

    region_id
    |> StorageRollups.for_region(account_ids, since)
    |> Enum.group_by(& &1.account_id)
  end

  defp service_started_at(%Server{inserted_at: inserted_at}, %AccountRegionLifecycle{last_returned_at: nil}),
    do: inserted_at

  defp service_started_at(%Server{inserted_at: inserted_at}, %AccountRegionLifecycle{last_returned_at: returned_at}),
    do: Enum.max([inserted_at, returned_at], DateTime)

  defp never_stored?(rollups, started_at, now, replicas) do
    started_on = DateTime.to_date(started_at)
    today = DateTime.to_date(now)

    in_service =
      Enum.filter(rollups, &(Date.compare(&1.date, started_on) != :lt and Date.compare(&1.date, today) != :gt))

    snapshot_dates = MapSet.new(for rollup <- in_service, rollup.snapshot_count > 0, do: rollup.date)
    expected = div(DateTime.diff(now, started_at), @storage_snapshot_interval_seconds) * replicas

    # Boundary days can lack a row when provisioning crosses midnight or the
    # current day's rollup has not landed. Cap each day's credit at the time
    # actually in service so old return-day samples or extra pods cannot fill
    # another day's gap. Counts alone cannot establish full-day continuity.
    observed =
      Enum.reduce(in_service, 0, fn rollup, total ->
        day_start = DateTime.new!(rollup.date, ~T[00:00:00], "Etc/UTC")
        day_end = DateTime.add(day_start, 1, :day)
        first = Enum.max([day_start, started_at], DateTime)
        last = Enum.min([day_end, now], DateTime)
        day_expected = div(DateTime.diff(last, first), @storage_snapshot_interval_seconds) * replicas
        total + min(rollup.snapshot_count, day_expected)
      end)

    expected > 0 and observed * 10 >= expected * 9 and
      Enum.all?(full_days_in_service(started_on, today), &MapSet.member?(snapshot_dates, &1)) and
      not Enum.any?(in_service, &stored?/1)
  end

  defp full_days_in_service(started_on, today) do
    first = Date.add(started_on, 1)
    last = Date.add(today, -1)

    if Date.after?(first, last), do: [], else: Date.range(first, last)
  end

  defp stored?(rollup) do
    (rollup.max_live_segment_bytes || 0) > 0 or rollup.eviction_count > 0 or rollup.evicted_bytes > 0
  end

  # One row per active instance whose account-region has demand tracking older
  # than the grace period and demand, or for Air traffic, older than the
  # shortest window any plan can use. Keep-warm instances never appear: they
  # hold their allocation while inactive by definition.
  defp active_instances_with_lifecycle(region_id, shortest_cutoff, tracking_cutoff) do
    Repo.all(
      from(s in Server,
        join: l in AccountRegionLifecycle,
        on: l.account_id == s.account_id and l.service_region == s.region,
        where: s.region == ^region_id,
        where: s.status == :active,
        where: s.move_phase == :none,
        where: l.keep_warm == false,
        where:
          fragment("LEAST(?, COALESCE(?, ?))", l.last_cache_demand_at, l.last_cache_traffic_at, l.inserted_at) <
            ^shortest_cutoff,
        where: l.inserted_at < ^tracking_cutoff,
        where: s.inserted_at < ^tracking_cutoff,
        order_by: [asc: l.last_cache_demand_at],
        preload: [account: :subscriptions],
        select: {s, l}
      )
    )
  end

  defp classify_candidate({%Server{} = server, %AccountRegionLifecycle{} = lifecycle}, pressure?, cutoffs) do
    plan = Billing.effective_plan(server.account)

    cond do
      not archivable_plan?(plan) ->
        []

      plan == :air and DateTime.before?(air_clock(server, lifecycle), cutoffs.air) ->
        [{server, lifecycle, plan, air_inactivity_reason(server, lifecycle)}]

      DateTime.before?(lifecycle.last_cache_demand_at, cutoffs.default) ->
        [{server, lifecycle, plan, :inactive}]

      # Between the pressure window and the full window. Only Air is eligible,
      # and only while the region is under pressure; with Air's own window
      # shorter than the pressure window, its instances never reach here.
      plan == :air and pressure? ->
        [{server, lifecycle, plan, :capacity_pressure}]

      true ->
        []
    end
  end

  # Air's window runs on traffic, not demand: an older CLI resolves the endpoint
  # on every command whether or not it then uses the cache, which on the demand
  # clock kept instances that served nothing in service indefinitely. A row
  # without traffic yet has gone without it since it was created.
  #
  # Never earlier than the current service period's start. A return brought
  # about by demand alone keeps the traffic stamp from before the archival and
  # reuses the server row, and reading that stamp as-is would drain the
  # returned instance on the next sweep instead of giving it its window.
  # Classification still compares the raw stamp (`air_inactivity_reason/2`).
  defp air_clock(%Server{} = server, %AccountRegionLifecycle{} = lifecycle) do
    Enum.max([lifecycle.last_cache_traffic_at || lifecycle.inserted_at, service_started_at(server, lifecycle)], DateTime)
  end

  # `:idle` when the service period ending now carried no traffic at all, so
  # what kept it warm was demand that moved no bytes and resolution alone should
  # not bring it straight back. An instance that was used and then went quiet is
  # `:inactive`, and returns on its next request like before.
  defp air_inactivity_reason(server, %AccountRegionLifecycle{last_cache_traffic_at: traffic_at} = lifecycle) do
    if is_nil(traffic_at) or DateTime.before?(traffic_at, service_started_at(server, lifecycle)),
      do: :idle,
      else: :inactive
  end

  # Pressure archival reclaims only as much as it takes to fit. Instances past
  # the full 90-day window are unconditional and are not counted against that
  # budget; the 60-day ones are taken in least-recent-demand order until the
  # region is out of pressure.
  #
  # Each candidate frees its own reservation, not an average: instances in a
  # region are sized from their accounts' plans, so archiving the same number of
  # them frees different amounts depending on which ones they are.
  defp take_pressure_candidates(candidates, region_id) do
    {pressured, unconditional} = Enum.split_with(candidates, fn {_s, _l, _p, reason} -> reason == :capacity_pressure end)

    with deficit when is_integer(deficit) <- Capacity.pressure_deficit_gib(region_id),
         {:ok, region} <- Regions.fetch(region_id) do
      freed = fn {server, _lifecycle, _plan, _reason} -> Capacity.resident_gib(region, server) end

      # The unconditional archivals happen regardless, so the room they free
      # counts before deciding how many more the pressure rule has to take.
      after_unconditional = deficit - Enum.sum(Enum.map(unconditional, freed))

      {_final, needed} =
        Enum.reduce(pressured, {after_unconditional, []}, fn candidate, {gib, taken} ->
          if gib > 0 do
            {gib - freed.(candidate), [candidate | taken]}
          else
            {gib, taken}
          end
        end)

      unconditional ++ Enum.reverse(needed)
    else
      _ -> unconditional
    end
  end

  # The status change and the drain clock are committed together. Split across
  # two transactions, a crash between them would leave a drain-pending row with
  # no clock, and the drain window it is supposed to wait out would have no
  # start to be measured from.
  defp enter_drain(%Server{} = server, %AccountRegionLifecycle{} = lifecycle, plan, reason) do
    case Repo.transaction(fn ->
           with {:ok, drained} <- Kura.begin_drain(server),
                {:ok, _lifecycle} <-
                  lifecycle
                  |> AccountRegionLifecycle.phase_changeset(%{
                    drain_started_at: now(),
                    teardown_started_at: nil,
                    drain_reason: reason
                  })
                  |> Repo.update() do
             drained
           else
             {:error, reason} -> Repo.rollback(reason)
           end
         end) do
      {:ok, _server} ->
        Telemetry.drain_pending(plan, server.region, reason)
        Logger.info("[Kura.Lifecycle] draining instance #{server.id} (#{reason})")
        :ok

      {:error, error} ->
        Logger.warning("[Kura.Lifecycle] could not drain instance #{server.id}: #{inspect(error)}")
        :ok
    end
  end

  ## Draining and archiving

  # Drain-pending instances that have not had teardown issued yet: either
  # demand came back (cancel) or the drain window elapsed (issue teardown).
  defp reconcile_drain_pending(%Regions{id: region_id}) do
    cutoffs = %{
      inactivity: DateTime.add(now(), -Kura.drain_seconds(), :second),
      placement: DateTime.add(now(), -Kura.placement_drain_seconds(), :second)
    }

    draining = region_id |> draining_instances() |> Enum.take(@max_archival_transitions_per_pass)
    retiring = placement_retirements(region_id, Enum.map(draining, fn {server, _lifecycle} -> server.account_id end))

    Enum.each(draining, &resolve_drain(&1, cutoffs, retiring))
  end

  # Accounts whose instance in this region is draining because placement
  # decided to leave it, rather than because the region went quiet.
  defp placement_retirements(region_id, account_ids) do
    PlacerRegion
    |> where([placer], placer.region == ^region_id and placer.status == :retiring)
    |> where([placer], placer.account_id in ^account_ids)
    |> select([placer], placer.account_id)
    |> Repo.all()
    |> MapSet.new()
  end

  defp draining_instances(region_id) do
    Repo.all(
      from(s in Server,
        join: l in AccountRegionLifecycle,
        on: l.account_id == s.account_id and l.service_region == s.region,
        where: s.region == ^region_id,
        where: s.status == :drain_pending,
        where: is_nil(l.teardown_started_at),
        order_by: [asc: l.drain_started_at],
        preload: [account: :subscriptions],
        select: {s, l}
      )
    )
  end

  # Two drains reach here with different owners. The inactivity rules get no
  # say in one they did not start: their cancels both answer "has this account
  # gone quiet?", and placement left a region for a different reason — its
  # traffic no longer earns a slot there, which is a judgement about one region
  # rather than about the account. Enterprise is where the difference bites,
  # because it is never archived for inactivity and would otherwise cancel
  # every retirement it was given on the next tick.
  defp resolve_drain({%Server{} = server, %AccountRegionLifecycle{} = lifecycle}, cutoffs, retiring) do
    if MapSet.member?(retiring, server.account_id) do
      resolve_placement_retirement(server, lifecycle, cutoffs.placement)
    else
      resolve_inactivity_drain(server, lifecycle, cutoffs.inactivity)
    end
  end

  defp resolve_placement_retirement(server, lifecycle, drain_cutoff) do
    cond do
      is_nil(lifecycle.drain_started_at) -> start_drain_clock(lifecycle)
      drain_window_elapsed?(lifecycle, drain_cutoff) -> start_teardown(server, lifecycle)
      true -> :ok
    end
  end

  defp resolve_inactivity_drain(%Server{} = server, %AccountRegionLifecycle{} = lifecycle, drain_cutoff) do
    plan = Billing.effective_plan(server.account)

    cond do
      # Re-read at resolution, not only at selection: an account that upgrades
      # to a plan that is never archived while its instance is mid-drain gets
      # it back, rather than being reclaimed under the plan it just left. A
      # never-used instance holds nothing the plan protects, so it drains on
      # every plan.
      lifecycle.drain_reason != :unused and not archivable_plan?(plan) ->
        Logger.info("[Kura.Lifecycle] instance #{server.id} is on a plan that is never archived; returning it to service")

        cancel_drain(server, lifecycle, plan)

      lifecycle.keep_warm or demand_returned?(lifecycle, plan) ->
        cancel_drain(server, lifecycle, plan)

      # A drain-pending row with no clock cannot have waited out its window,
      # whatever the reason the clock is missing. Start it and wait: the
      # alternative reading destroys a workload that never got its safety
      # margin.
      is_nil(lifecycle.drain_started_at) ->
        start_drain_clock(lifecycle)

      drain_window_elapsed?(lifecycle, drain_cutoff) ->
        start_teardown(server, lifecycle)

      true ->
        :ok
    end
  end

  defp start_drain_clock(%AccountRegionLifecycle{} = lifecycle) do
    {:ok, _lifecycle} =
      lifecycle
      |> AccountRegionLifecycle.phase_changeset(%{drain_started_at: now()})
      |> Repo.update()

    :ok
  end

  # Any cache demand recorded after the drain began cancels archival. Entering
  # the drain required demand older than a full inactivity window, so a
  # timestamp newer than the drain start can only be a client that came back.
  defp demand_returned?(%AccountRegionLifecycle{drain_started_at: nil}, _plan), do: false

  # A never-used instance holds no cache to keep, so neither resolution nor
  # reads cancel its drain: a client that only reads gets misses either way
  # (activation answers its reads `404` while the drain runs). A write does,
  # because it is the client starting to use the instance, and the drain
  # would otherwise make it wait out the teardown's hour-long DNS barrier.
  # `cancel_drain/3` restarts the unused window.
  defp demand_returned?(%AccountRegionLifecycle{drain_reason: :unused} = lifecycle, _plan) do
    is_struct(lifecycle.last_cache_upload_at, DateTime) and
      DateTime.compare(lifecycle.last_cache_upload_at, lifecycle.drain_started_at) != :lt
  end

  # Air entered the drain on its traffic clock, so only traffic cancels it. The
  # resolution that failed to keep it warm would otherwise cancel every drain
  # on the next tick.
  defp demand_returned?(%AccountRegionLifecycle{drain_reason: reason} = lifecycle, :air)
       when reason in [:inactive, :idle] do
    is_struct(lifecycle.last_cache_traffic_at, DateTime) and
      DateTime.compare(lifecycle.last_cache_traffic_at, lifecycle.drain_started_at) != :lt
  end

  defp demand_returned?(%AccountRegionLifecycle{drain_started_at: started_at, last_cache_demand_at: demand_at}, _plan) do
    # At-or-after, not strictly after: both clocks are second-resolution, and
    # a request arriving in the same second the drain started is a client that
    # came back. Entering the drain required demand at least a full inactivity
    # window old, so equality can only mean new demand.
    DateTime.compare(demand_at, started_at) != :lt
  end

  # `resolve_drain/2` starts the clock before reaching here, so the drain start
  # is always set by this point.
  defp drain_window_elapsed?(%AccountRegionLifecycle{drain_started_at: started_at}, cutoff) do
    DateTime.compare(started_at, cutoff) != :gt
  end

  defp cancel_drain(%Server{} = server, %AccountRegionLifecycle{} = lifecycle, plan) do
    case Kura.cancel_drain(server) do
      {:ok, _server} ->
        {:ok, _lifecycle} =
          lifecycle
          |> AccountRegionLifecycle.phase_changeset(
            Map.merge(
              %{drain_started_at: nil, teardown_started_at: nil, drain_reason: nil},
              # A cancelled unused drain stands in for the return its archival
              # would have led to, so it gets the same fresh window instead of
              # draining again on the next hourly sweep, before the write that
              # cancelled it shows up in storage telemetry.
              if(lifecycle.drain_reason == :unused, do: %{last_returned_at: now()}, else: %{})
            )
          )
          |> Repo.update()

        Telemetry.archive_cancelled(plan, server.region)
        Logger.info("[Kura.Lifecycle] cancelled archival of instance #{server.id}; demand returned")
        :ok

      {:error, reason} ->
        Logger.warning("[Kura.Lifecycle] could not cancel archival of instance #{server.id}: #{inspect(reason)}")

        :ok
    end
  end

  # Past the drain window with no returning demand. Stamping
  # `teardown_started_at` before the delete is what makes this the point of no
  # return: from here new demand cold-provisions instead of cancelling, so a
  # half-deleted instance is never handed back to an account.
  defp start_teardown(%Server{} = server, %AccountRegionLifecycle{} = lifecycle) do
    {:ok, _lifecycle} =
      lifecycle
      |> AccountRegionLifecycle.phase_changeset(%{teardown_started_at: now()})
      |> Repo.update()

    destroy_backing_resource(server)
  end

  # Instances whose teardown has been issued. The delete is idempotent, so a
  # tick that finds the resource still present simply re-issues it; the row
  # only becomes archived once the resource is observably gone, which is what
  # makes "delete the pod and directory only after the drain succeeds" true
  # rather than assumed.
  #
  # The archival flag is deliberately not consulted here. Past `teardown_started_at`
  # the resource is already being deleted, and abandoning the row mid-delete
  # would strand it in drain-pending with no workload behind it. The kill
  # switch stops everything up to that point, so what it cannot stop is bounded
  # by the instances that crossed it within one tick.
  defp reconcile_teardowns(%Regions{id: region_id} = region) do
    region_id
    |> tearing_down_instances()
    |> Enum.take(@max_archival_transitions_per_pass)
    |> Enum.each(&finish_teardown(&1, region))
  end

  defp tearing_down_instances(region_id) do
    Repo.all(
      from(s in Server,
        join: l in AccountRegionLifecycle,
        on: l.account_id == s.account_id and l.service_region == s.region,
        where: s.region == ^region_id,
        where: s.status == :drain_pending,
        where: not is_nil(l.teardown_started_at),
        order_by: [asc: l.teardown_started_at],
        preload: [account: :subscriptions],
        select: {s, l}
      )
    )
  end

  defp finish_teardown({%Server{} = server, %AccountRegionLifecycle{} = lifecycle}, region) do
    case Provisioner.current_image_tag(server) do
      {:error, :not_found} ->
        complete_archival(server, lifecycle, region)

      {:ok, _image_tag} ->
        destroy_backing_resource(server)

      {:error, reason} ->
        Logger.warning("[Kura.Lifecycle] could not observe tearing-down instance #{server.id}: #{inspect(reason)}")

        :ok
    end
  end

  defp destroy_backing_resource(%Server{} = server) do
    case Provisioner.destroy(server) do
      :ok ->
        :ok

      {:error, reason} ->
        Logger.warning("[Kura.Lifecycle] teardown failed for instance #{server.id}: #{inspect(reason)}")
        :ok
    end
  end

  # Reclaimed bytes are what the region gets back: the quota every replica of
  # the instance held, not the bytes that happened to be resident, which the
  # account could refill at any time up to that quota. Archival deletes the
  # whole StatefulSet, so every replica's directory goes with it.
  defp complete_archival(%Server{} = server, %AccountRegionLifecycle{} = lifecycle, region) do
    plan = Billing.effective_plan(server.account)
    reclaimed_bytes = Capacity.resident_bytes(region, server)
    drain_duration_ms = drain_duration_ms(lifecycle)

    # The server's :archived status and the lifecycle's `archived_at` commit
    # together: between them an archived row would look returnable without
    # the archival's hold (`not_held_by_archival/0`), and an on-demand
    # provision could bring it straight back.
    case Repo.transaction(fn ->
           with {:ok, archived} <- Kura.archive_server(server),
                {:ok, _lifecycle} <-
                  lifecycle
                  |> AccountRegionLifecycle.phase_changeset(%{
                    archived_at: now(),
                    last_reclaimed_bytes: reclaimed_bytes,
                    last_drain_duration_ms: drain_duration_ms
                  })
                  |> Repo.update() do
             archived
           else
             {:error, reason} -> Repo.rollback(reason)
           end
         end) do
      {:ok, _server} ->
        Telemetry.archived(plan, server.region, lifecycle.drain_reason || :inactive, reclaimed_bytes, drain_duration_ms)

        Logger.info(
          "[Kura.Lifecycle] archived instance #{server.id}: reclaimed #{reclaimed_bytes} bytes after #{drain_duration_ms}ms"
        )

        :ok

      {:error, reason} ->
        Logger.warning("[Kura.Lifecycle] could not archive instance #{server.id}: #{inspect(reason)}")
        :ok
    end
  end

  defp drain_duration_ms(%AccountRegionLifecycle{drain_started_at: nil}), do: 0

  defp drain_duration_ms(%AccountRegionLifecycle{drain_started_at: started_at}) do
    DateTime.diff(now(), started_at, :millisecond)
  end

  @doc """
  Records that an instance reached `:active`, with the wall-clock it took from
  the deployment that produced it.

  Called by the reconciler when activation succeeds, because that is where the
  end-to-end readiness gate lives — the endpoint answering, not the workload
  being up. A cold return is told apart from a first provision by
  `last_returned_at`, which `return_from_archive/5` stamps: on a cold return
  this is the latency an archived account pays to come back, which is exactly
  what the inactivity windows are being traded against.
  """
  def record_ready(%Server{} = server, %Deployment{inserted_at: started_at}) do
    case Repo.get_by(AccountRegionLifecycle, account_id: server.account_id, service_region: server.region) do
      nil ->
        :ok

      %AccountRegionLifecycle{} = lifecycle ->
        account = Repo.preload(server, account: :subscriptions).account

        Telemetry.ready(
          Billing.effective_plan(account),
          server.region,
          cold_return?(lifecycle, started_at),
          DateTime.diff(DateTime.utc_now(), started_at, :millisecond)
        )

        :ok
    end
  end

  defp cold_return?(%AccountRegionLifecycle{last_returned_at: nil}, _started_at), do: false

  # `last_returned_at` is stamped after the return's deployment is inserted and
  # truncated to the second, so the deployment can read as up to a second later
  # than the return. The minute of slack before it mirrors
  # `Kura.new_instance_readiness/1`: an archived server is outside every
  # rollout, so nothing else is deployed in that minute.
  defp cold_return?(%AccountRegionLifecycle{last_returned_at: returned_at}, started_at) do
    DateTime.compare(started_at, DateTime.add(returned_at, -1, :minute)) != :lt and
      DateTime.before?(started_at, DateTime.add(returned_at, 1, :second))
  end

  ## Gates

  # Enterprise instances are never reclaimed. The population makes the trade
  # one-sided: paid accounts are almost entirely active (58 with cache demand
  # at 90 days against 55 at 30), so archiving them frees a fraction of a
  # machine while handing the accounts with the highest support expectations
  # two cold builds on their return. A policy rather than a setting, so it does
  # not depend on anyone remembering to configure it.
  defp archivable_plan?(:enterprise), do: false
  defp archivable_plan?(_plan), do: true

  # Capped at the window every plan uses, so an environment that shortens the
  # lifecycle for everyone shortens it for Air too.
  defp air_inactive_days, do: min(Environment.kura_air_inactive_days(), Environment.kura_inactive_days())

  defp image_tag do
    case Environment.kura_runtime_image_tag() do
      tag when is_binary(tag) ->
        case String.trim(tag) do
          "" -> nil
          trimmed -> trimmed
        end

      _ ->
        nil
    end
  end

  defp now, do: DateTime.truncate(DateTime.utc_now(), :second)
end
