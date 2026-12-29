defmodule Tuist.Kura.PlacementProposals do
  @moduledoc """
  Runs the placement sweep and keeps its proposal records: a fresh
  recommendation opens a proposal, a changed one supersedes it, a withdrawn
  one closes it. Applying is `Tuist.Kura.apply_placement_proposal/2`.

  An account an operator has pinned is invisible here. The pin is this
  feature's per-account rollback, so it has to mean the placer stops looking
  at the account rather than that its proposals stop being applied.
  """

  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Billing
  alias Tuist.Billing.Subscription
  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias Tuist.Kura.AccountPolicies
  alias Tuist.Kura.AccountRegionPolicy
  alias Tuist.Kura.Capacity
  alias Tuist.Kura.OriginRollup
  alias Tuist.Kura.Placement
  alias Tuist.Kura.PlacementProposal
  alias Tuist.Kura.PlacerClaim
  alias Tuist.Kura.PlacerClaims
  alias Tuist.Kura.PlacerRegion
  alias Tuist.Kura.PlacerRegions
  alias Tuist.Kura.Regions
  alias Tuist.Kura.Server
  alias Tuist.Kura.StorageRollup
  alias Tuist.RemoteExecution.Usage, as: RemoteExecutionUsage
  alias Tuist.Repo
  alias Tuist.Runners.WorkflowJob

  @doc """
  Evaluates every placeable account and converges its proposal. Returns
  `{:ok, %{evaluated: n, open: n}}`.
  """
  def sweep(today \\ Date.utc_today(), policy \\ Placement.default_policy(), served_policy \\ Placement.served_policy()) do
    accounts = placeable_accounts()
    inputs = sweep_inputs(accounts, today, policy, served_policy)

    open =
      accounts
      |> Enum.map(&converge_account(&1, inputs, today, {policy, served_policy}))
      |> Enum.count(&(&1 == :open))

    {:ok, %{evaluated: length(accounts), open: open}}
  end

  @doc """
  Converges one account's proposal as the sweep would, counting it as a user
  of the Linux compute whether or not it has run anything there yet. Remote
  execution calls this when an account first asks for it, so its first builds
  read a cache beside the compute instead of waiting for the hourly sweep to
  see their usage. Returns the account's open proposal, or nil.
  """
  def sweep_compute_account(account_id, today \\ Date.utc_today()) do
    case placeable_accounts(account_id) do
      [account] ->
        {policy, served_policy} = {Placement.default_policy(), Placement.served_policy()}
        inputs = sweep_inputs([account], today, policy, served_policy)
        inputs = %{inputs | linux_compute: MapSet.put(inputs.linux_compute, account.id)}
        converge_account(account, inputs, today, {policy, served_policy})
        open_proposal_for(account)

      [] ->
        nil
    end
  end

  @doc """
  Where the account is served from right now, as the placer reads it: its
  placement rows when it has them, and otherwise the regions its live
  instances are in.

  The fallback is what lets the sweep evaluate an account the pin-the-present
  backfill has not reached, and it is the same set `serving_regions/1` would
  return once it has.
  """
  def serving_regions(%Account{} = account) do
    fall_back_to_live(account, PlacerRegions.serving_regions(account))
  end

  @doc """
  Every region the account holds, retiring ones included. What an apply checks
  its premises against, so a decision cannot be taken twice about a region
  already on its way out.
  """
  def claimed_regions(%Account{} = account) do
    fall_back_to_live(account, PlacerRegions.claimed_regions(account))
  end

  defp fall_back_to_live(account, []), do: account.id |> List.wrap() |> live_regions() |> Map.get(account.id, [])
  defp fall_back_to_live(_account, regions), do: regions

  def open_proposal_for(%Account{id: account_id}) do
    Repo.get_by(PlacementProposal, account_id: account_id, status: :open)
  end

  @doc """
  How many proposals of each kind the sweep may apply on its own in a day, with
  every kind present. A count, or `:unlimited` for a kind with no fleet-wide
  ceiling.

  A kind the configuration does not name stays at zero, so a bare number turns
  nothing on: every kind has to be named to run unattended, and one that has to
  be named cannot be enabled by a value written for the others. Zero is also
  the stop, which is why it stays the default rather than `:unlimited`.
  """
  def automatic_apply_budgets do
    configured = Environment.kura_placement_automatic_applies_per_day()

    Map.new(PlacementProposal.kinds(), &{&1, Map.get(configured, to_string(&1), 0)})
  end

  @doc """
  Open proposals of one kind, oldest first, capped at `limit` or every one of
  them for `:unlimited`. What automatic mode drains.

  Oldest first, so a backlog is drained in the order it accumulated and no
  proposal can be starved by a steady arrival of newer ones. Age is not
  staleness here: the sweep rewrites an open proposal's evidence every pass
  its verdict still holds, so the oldest proposal is reasoned from the same
  hour's rollups as the newest.
  """
  def open_proposals(kind, :unlimited) do
    kind
    |> open_proposals_query()
    |> Repo.all()
  end

  def open_proposals(kind, limit) do
    kind
    |> open_proposals_query()
    |> limit(^limit)
    |> Repo.all()
  end

  defp open_proposals_query(kind) do
    PlacementProposal
    |> where([proposal], proposal.status == :open and proposal.kind == ^kind)
    |> order_by([proposal], asc: proposal.inserted_at)
  end

  @doc """
  One page of the account's placement decisions, newest first, with the Flop
  meta the pagination component reads.
  """
  def paginate_for(%Account{id: account_id}, options) do
    PlacementProposal
    |> where([proposal], proposal.account_id == ^account_id)
    |> Flop.validate_and_run!(options, for: PlacementProposal)
  end

  @doc """
  The account's recent placement decisions, newest first, whatever became of
  them.
  """
  def recent_for(%Account{id: account_id}, limit) do
    PlacementProposal
    |> where([proposal], proposal.account_id == ^account_id)
    |> order_by([proposal], desc: proposal.inserted_at)
    |> limit(^limit)
    |> Repo.all()
  end

  @doc """
  How many proposals of each kind the sweep applied on its own since
  `datetime`, as a count per kind with every kind present. Operator applies
  are excluded: the budget guards what happens unattended.
  """
  def automatic_applies_since(%DateTime{} = datetime) do
    spent =
      PlacementProposal
      |> where([proposal], proposal.status == :applied and proposal.resolved_by == "automatic")
      |> where([proposal], proposal.resolved_at >= ^datetime)
      |> group_by([proposal], proposal.kind)
      |> select([proposal], {proposal.kind, count(proposal.id)})
      |> Repo.all()
      |> Map.new()

    Map.merge(Map.new(PlacementProposal.kinds(), &{&1, 0}), spent)
  end

  def dismiss(%PlacementProposal{} = proposal, resolved_by) do
    case resolve_if_open(proposal, :dismissed, resolved_by) do
      {:ok, dismissed} -> {:ok, dismissed}
      :not_open -> {:error, :not_open}
    end
  end

  def supersede(%PlacementProposal{} = proposal, resolved_by) do
    resolve_if_open(proposal, :superseded, resolved_by)
  end

  defp sweep_inputs(accounts, today, policy, served_policy) do
    account_ids = Enum.map(accounts, & &1.id)

    served_account_ids =
      for account <- accounts, FeatureFlags.kura_placement_served_signal_enabled?(account), do: account.id

    since = Date.add(today, -(Placement.window_days(policy) + 1))

    rollups =
      OriginRollup
      |> where([rollup], rollup.account_id in ^account_ids and rollup.date >= ^since)
      |> order_by([rollup], asc: rollup.date)
      |> Repo.all()
      |> Enum.group_by(& &1.account_id)

    placer_regions =
      PlacerRegion
      |> where([placer], placer.account_id in ^account_ids)
      |> Repo.all()
      |> Enum.group_by(& &1.account_id)

    open_proposals =
      PlacementProposal
      |> where([proposal], proposal.account_id in ^account_ids and proposal.status == :open)
      |> Repo.all()
      |> Map.new(&{&1.account_id, &1})

    %{
      rollups: rollups,
      placer_regions: placer_regions,
      open_proposals: open_proposals,
      live_regions: live_regions(account_ids),
      instance_ages: instance_ages(account_ids),
      relocations: relocation_counts(account_ids, today, policy),
      served: served_inputs(accounts, served_account_ids, today, served_policy),
      linux_compute: linux_compute_account_ids(accounts, today)
    }
  end

  # How far back a Linux runner job keeps an account placed beside the Linux
  # compute. A fortnight, like the hits windows, so a team that pauses CI over
  # a holiday keeps its cache there.
  @linux_compute_window_days 14

  # The accounts that use the Linux compute in Gravelines: a remote action or
  # a Linux runner job claimed in the window. Read from use rather than the
  # remote execution flag, which every account has once it is generally
  # available.
  defp linux_compute_account_ids(accounts, today) do
    since = today |> Date.add(-@linux_compute_window_days) |> DateTime.new!(~T[00:00:00])
    account_ids = Enum.map(accounts, & &1.id)

    runners =
      WorkflowJob
      |> where([job], job.account_id in ^account_ids and job.platform == "linux" and job.claimed_at >= ^since)
      |> distinct(true)
      |> select([job], job.account_id)
      |> Repo.all()

    MapSet.new(runners ++ RemoteExecutionUsage.active_account_ids(account_ids, since))
  end

  # What placement reads about what the account's public regions served. Only
  # for accounts opted into it, so an account outside the rollout is evaluated
  # exactly as before.
  defp served_inputs(_accounts, [], _today, _served_policy), do: %{}

  defp served_inputs(accounts, account_ids, today, served_policy) do
    since = Date.add(today, -(Placement.served_window_days(served_policy) - 1))

    rollups =
      StorageRollup
      |> where([rollup], rollup.account_id in ^account_ids and rollup.date >= ^since and rollup.date <= ^today)
      |> where([rollup], rollup.region in ^public_region_ids())
      |> Repo.all()
      |> Enum.group_by(& &1.account_id)

    reserved = reserved_gib(accounts, account_ids)
    given_up = given_up(account_ids, today, served_policy)
    projected = projected_gib(accounts, account_ids)

    Map.new(account_ids, fn account_id ->
      account_rollups = Map.get(rollups, account_id, [])

      {account_id,
       %{
         served:
           account_rollups
           |> Enum.filter(&(&1.hit_count > 0))
           |> Enum.group_by(& &1.region, &{&1.date, &1.hit_count}),
         reported:
           account_rollups
           |> Enum.filter(&(&1.snapshot_count > 0))
           |> Enum.group_by(& &1.region, & &1.date),
         reserved_gib: Map.get(reserved, account_id, %{}),
         projected_gib: Map.fetch!(projected, account_id),
         given_up: Map.get(given_up, account_id, %{})
       }}
    end)
  end

  # What each public region would reserve for the account at its current claim,
  # which is what opening a secondary there would cost.
  defp projected_gib(accounts, account_ids) do
    pinned = PlacerClaims.pinned_claims(account_ids)

    sized =
      PlacerClaim
      |> where([claim], claim.account_id in ^account_ids)
      |> select([claim], {claim.account_id, claim.claim_size})
      |> Repo.all()
      |> Map.new()

    public_regions = Enum.reject(Regions.all(), &Regions.private?/1)

    accounts
    |> Enum.filter(&(&1.id in account_ids))
    |> Map.new(fn account ->
      claim = PlacerClaims.resolve_claim_size(account, Map.get(pinned, account.id), Map.get(sized, account.id))

      {account.id,
       Map.new(public_regions, fn region ->
         {region.id,
          Capacity.resident_gib(region, %Server{region: region.id, storage_claim_size: claim, account: account})}
       end)}
    end)
  end

  # What each public region the account holds reserves on its disk, which is
  # what a secondary costs.
  defp reserved_gib(accounts, account_ids) do
    accounts_by_id = Map.new(accounts, &{&1.id, &1})

    Server
    |> where([server], server.account_id in ^account_ids)
    |> where([server], server.region in ^public_region_ids())
    |> where([server], server.status not in ^Tuist.Kura.volumeless_statuses() and server.move_phase == :none)
    |> Repo.all()
    |> Enum.group_by(& &1.account_id)
    |> Map.new(fn {account_id, servers} ->
      {account_id,
       servers
       |> Enum.group_by(& &1.region)
       |> Map.new(fn {region, region_servers} ->
         {region,
          region_servers
          |> Enum.map(
            &Capacity.resident_gib(Regions.get(region), %{&1 | account: Map.fetch!(accounts_by_id, account_id)})
          )
          |> Enum.sum()}
       end)}
    end)
  end

  # The regions each account gave up inside the reopening window, with the day
  # it did: a retirement, or the source a relocation or correction left behind.
  defp given_up(account_ids, today, served_policy) do
    since = today |> Date.add(-served_policy.expand.reopen_after_days) |> DateTime.new!(~T[00:00:00])

    PlacementProposal
    |> where([proposal], proposal.account_id in ^account_ids and proposal.status == :applied)
    |> where([proposal], proposal.kind in [:retire, :relocate, :correct] and proposal.resolved_at >= ^since)
    |> Repo.all()
    |> Enum.filter(&(&1.kind != :relocate or Map.get(&1.evidence, "retire_source", true)))
    |> Enum.group_by(& &1.account_id, &{&1.from_region, DateTime.to_date(&1.resolved_at)})
    |> Map.new(fn {account_id, entries} ->
      {account_id,
       Enum.reduce(entries, %{}, fn {region, date}, acc -> Map.update(acc, region, date, &Enum.max([&1, date], Date)) end)}
    end)
  end

  # The oldest live instance per account-region, which is how long the account
  # has actually been served from there.
  defp instance_ages(account_ids) do
    Server
    |> where([server], server.account_id in ^account_ids)
    |> where([server], server.region in ^public_region_ids())
    |> where([server], server.status not in ^Tuist.Kura.volumeless_statuses() and server.move_phase == :none)
    |> group_by([server], [server.account_id, server.region])
    |> select([server], {server.account_id, server.region, min(server.inserted_at)})
    |> Repo.all()
    |> Enum.group_by(&elem(&1, 0), fn {_account_id, region, inserted_at} ->
      {region, DateTime.to_date(inserted_at)}
    end)
    |> Map.new(fn {account_id, entries} -> {account_id, Map.new(entries)} end)
  end

  defp converge_account(account, inputs, today, policies) do
    open = Map.get(inputs.open_proposals, account.id)
    plan = AccountPolicies.sizing_plan(account)

    if placeable?(account) and known_regions?(account, inputs) do
      converge_placeable_account(account, open, plan, inputs, today, policies)
    else
      # An account resolution refuses has nowhere to be placed, and the
      # lifecycle will never provision for it. Deciding anything for one would
      # be acting on an instance set that cannot be converged: a relocation
      # would retire its source and leave it with strictly fewer instances
      # every time, ending at none. An account holding a region the catalog
      # does not name is left alone for the same reason: the rows can name one
      # for the length of a deploy that renames a region, and read as a
      # misplacement that would move the account off an instance serving it.
      if open, do: supersede(open, "sweep")
      :none
    end
  end

  defp placeable?(account) do
    match?({:ok, _resolution}, AccountPolicies.resolve(account))
  end

  defp known_regions?(account, inputs) do
    placer_rows = Map.get(inputs.placer_regions, account.id, [])
    live = Map.get(inputs.live_regions, account.id, [])

    placer_rows |> serving_from(live) |> Enum.all?(&Regions.exists?/1)
  end

  defp converge_placeable_account(account, open, plan, inputs, today, policies) do
    placer_rows = Map.get(inputs.placer_regions, account.id, [])
    live = Map.get(inputs.live_regions, account.id, [])
    serving = serving_from(placer_rows, live)

    context = %{
      plan: plan,
      rollups: Map.get(inputs.rollups, account.id, []),
      # Regions with room, plus the ones the account already holds. Traffic
      # mapped onto a full region would propose an instance the scheduler
      # cannot place; mapped onto the region already serving it, it proposes
      # nothing, which is right for exactly as long as the region is full.
      permitted: AccountPolicies.placeable_regions_with_room(account, plan, serving),
      primary: primary_from(placer_rows, live),
      # A primary with no placement row behind it was never decided: it came
      # from the resolution chain, which is a guess. So is one first placement
      # steered off a full region, or one the project-creation seed placed
      # where the project was created (`PlacerRegion.guess?/1`): its row holds
      # the account against a reading that moves, not against evidence.
      # Applying anything records a decision, so this flips once and stays
      # flipped.
      primary_decided?: Enum.any?(placer_rows, &(&1.role == :primary and not PlacerRegion.guess?(&1))),
      serving: serving,
      retiring: for(row <- placer_rows, row.status == :retiring, do: row.region),
      held_since: held_since(placer_rows, Map.get(inputs.instance_ages, account.id, %{})),
      relocations_in_window: Map.get(inputs.relocations, account.id, 0),
      today: today,
      compute_region: if(MapSet.member?(inputs.linux_compute, account.id), do: Regions.linux_compute_region())
    }

    context = Map.merge(context, Map.get(inputs.served, account.id, %{}))
    {policy, served_policy} = policies

    case Placement.evaluate(context, policy, served_policy) do
      :none ->
        if open, do: supersede(open, "sweep")
        :none

      verdict ->
        record(account, open, verdict)
        :open
    end
  end

  defp record(account, open, verdict) do
    attrs = attrs_for(verdict)

    if open && open.kind == attrs.kind && open.from_region == attrs.from_region &&
         open.to_region == attrs.to_region do
      # Conditional on the row rather than on the struct the batch read: an
      # operator can apply or dismiss between the two, and rewriting the
      # evidence then would record against a resolved decision the reasoning
      # it was not taken on.
      PlacementProposal
      |> where([proposal], proposal.id == ^open.id and proposal.status == :open)
      |> Repo.update_all(set: [evidence: attrs.evidence, updated_at: DateTime.truncate(DateTime.utc_now(), :second)])
    else
      if open, do: supersede(open, "sweep")

      %PlacementProposal{}
      |> PlacementProposal.changeset(Map.put(attrs, :account_id, account.id))
      |> Repo.insert!()
    end
  end

  defp attrs_for({:relocate, from, to, evidence}),
    do: %{kind: :relocate, from_region: from, to_region: to, evidence: evidence}

  defp attrs_for({:correct, from, to, evidence}),
    do: %{kind: :correct, from_region: from, to_region: to, evidence: evidence}

  defp attrs_for({:expand, to, evidence}), do: %{kind: :expand, from_region: nil, to_region: to, evidence: evidence}

  defp attrs_for({:retire, from, evidence}), do: %{kind: :retire, from_region: from, to_region: nil, evidence: evidence}

  # The caller's struct can be stale, so resolution is conditional on the row.
  defp resolve_if_open(%PlacementProposal{id: id}, status, resolved_by) do
    now = DateTime.truncate(DateTime.utc_now(), :second)

    PlacementProposal
    |> where([proposal], proposal.id == ^id and proposal.status == :open)
    |> select([proposal], proposal)
    |> Repo.update_all(set: [status: status, resolved_at: now, resolved_by: resolved_by, updated_at: now])
    |> case do
      {1, [resolved]} -> {:ok, resolved}
      {0, _none} -> :not_open
    end
  end

  # Accounts with a live public instance, minus the ones an operator pinned.
  defp placeable_accounts(account_id \\ nil) do
    pinned =
      AccountRegionPolicy
      |> where([policy], is_nil(policy.superseded_at))
      |> select([policy], policy.account_id)

    Server
    |> where([server], server.region in ^public_region_ids())
    |> then(&if(account_id, do: where(&1, [server], server.account_id == ^account_id), else: &1))
    |> where([server], server.status not in ^Tuist.Kura.volumeless_statuses())
    |> where([server], server.account_id not in subquery(pinned))
    |> join(:inner, [server], account in Account, on: account.id == server.account_id)
    |> select([server, account], account)
    |> distinct(true)
    |> Repo.all()
    # `Billing.effective_plan/1` queries per account without this.
    |> Repo.preload(subscriptions: active_subscriptions())
  end

  # Excludes what is known to be private rather than including what is known
  # to be public, so a live region the catalog does not name still counts as
  # held; `known_regions?/2` is what reads it.
  defp live_regions(account_ids) do
    Server
    |> where([server], server.account_id in ^account_ids)
    |> where([server], server.region not in ^private_region_ids())
    |> where([server], server.status not in ^Tuist.Kura.volumeless_statuses() and server.move_phase == :none)
    |> order_by([server], asc: server.inserted_at, asc: server.id)
    |> select([server], {server.account_id, server.region})
    |> Repo.all()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {account_id, regions} -> {account_id, Enum.uniq(regions)} end)
  end

  defp relocation_counts(account_ids, today, policy) do
    since =
      policy
      |> Map.values()
      |> Enum.map(& &1.relocation_window_days)
      |> Enum.max()
      |> then(&Date.add(today, -&1))
      |> DateTime.new!(~T[00:00:00])

    PlacementProposal
    |> where([proposal], proposal.account_id in ^account_ids)
    |> where([proposal], proposal.kind == :relocate and proposal.status == :applied)
    |> where([proposal], proposal.resolved_at >= ^since)
    |> group_by([proposal], proposal.account_id)
    |> select([proposal], {proposal.account_id, count(proposal.id)})
    |> Repo.all()
    |> Map.new()
  end

  # Placement rows are the answer once they exist; live instances are what an
  # account not yet reached by the backfill is read from.
  defp serving_from([], live), do: live
  defp serving_from(rows, _live), do: Enum.map(rows, & &1.region)

  # When the account started holding each region. The placement row is the
  # answer once one exists, and the instance's own age is what an account the
  # backfill never reached is read from.
  defp held_since(placer_rows, instance_ages) do
    Map.merge(instance_ages, Map.new(placer_rows, &{&1.region, DateTime.to_date(&1.inserted_at)}))
  end

  defp primary_from([], live), do: List.first(live)

  defp primary_from(rows, live) do
    case Enum.find(rows, &(&1.role == :primary)) do
      nil -> List.first(live)
      row -> row.region
    end
  end

  defp active_subscriptions do
    from(subscription in Subscription, where: subscription.status in ^Billing.live_subscription_statuses())
  end

  defp public_region_ids do
    Regions.all()
    |> Enum.reject(&Regions.private?/1)
    |> Enum.map(& &1.id)
  end

  defp private_region_ids do
    Regions.all()
    |> Enum.filter(&Regions.private?/1)
    |> Enum.map(& &1.id)
  end
end
