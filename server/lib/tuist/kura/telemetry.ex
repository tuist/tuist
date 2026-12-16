defmodule Tuist.Kura.Telemetry do
  @moduledoc """
  Telemetry contract for the demand-driven Kura lifecycle.

  These are the inputs for deciding whether the 60-day Air pressure policy is
  acceptable and whether another machine is needed, so they are emitted from
  the transitions themselves rather than reconstructed later:

    * `provisioned` separates cold returns from first provisions, which is the
      cold-return rate.
    * `ready` carries the wall-clock from provisioning to serving, which on a
      cold return is the latency an archived account pays to come back.
    * `drain_pending`, `archive_cancelled`, and `archived` bracket the
      reclamation, with reclaimed bytes and drain duration on the last.
    * `seed_declined` counts the accounts a speculative seed left alone,
      because the region it would have landed in has no room for it.
    * `placement_capacity_spill` counts the first placements that skipped the
      region nearest the traffic because it had no room for the instance.
    * `resolution_refused` counts the accounts that never reach any of the
      above, because their plan or storage region resolved to no pool.
    * `claim_apply_refused` counts the storage-claim applies capacity admission
      turned down, tagged with the region that refused. The proposal stays open
      and every later pass retries it, so without this the only trace of a
      region refusing every claim is a resize that never happens.
    * `provision_refused` counts the provisions and cold returns capacity
      admission turned down, tagged with the region that refused. The account
      keeps asking and every later pass retries it, so a full region reads as a
      steady rate on this counter rather than as a single event.

    * `claim_clamped_at_ceiling` counts the sizing passes in which an account's
      ring asked for more claim than its plan's ceiling allows while the claim
      already sat at it, tagged with the region that asked. Sizing writes no
      proposal then, so this is the only trace of a growth it cannot make.
      `customer` is `"false"` for Tuist's own tenants, whose claims stay at
      the ceiling on purpose, so alerts can leave them out.

  The two refusal counters are the only signal a refusal produces. A refused account keeps
  being served by whatever lane it is already on, raises nothing, and appears
  in none of the transition counters precisely because it has no instance to
  transition, so an entire class of accounts can sit unprovisioned for months
  without it.

  `plan` and `region` are both bounded (four plans, a handful of regions), so
  tagging by them is safe, as are `reason` and the boolean `customer`. Account
  is never a tag.
  """

  @prefix [:tuist, :kura, :lifecycle]
  # Tuist's own Kura tenants. Their claims stay at the plan ceiling by choice.
  @internal_tenants ~w(tuist tuistdev)

  def event_name_provisioned, do: @prefix ++ [:provisioned]
  def event_name_ready, do: @prefix ++ [:ready]
  def event_name_drain_pending, do: @prefix ++ [:drain_pending]
  def event_name_archive_cancelled, do: @prefix ++ [:archive_cancelled]
  def event_name_archived, do: @prefix ++ [:archived]
  def event_name_resolution_refused, do: @prefix ++ [:resolution_refused]
  def event_name_seed_declined, do: @prefix ++ [:seed_declined]
  def event_name_placement_preference_unmet, do: @prefix ++ [:placement_preference_unmet]
  def event_name_placement_capacity_spill, do: @prefix ++ [:placement_capacity_spill]
  def event_name_origin_attribution, do: @prefix ++ [:origin_attribution]
  def event_name_claim_apply_refused, do: @prefix ++ [:claim_apply_refused]
  def event_name_provision_refused, do: @prefix ++ [:provision_refused]
  def event_name_claim_clamped_at_ceiling, do: @prefix ++ [:claim_clamped_at_ceiling]

  # Every capacity refusal carries an atom reason (`:capacity_exhausted`,
  # `:capacity_unplaceable`, `:capacity_unknown`). Anything else is bucketed
  # rather than tagged, so a surprise cannot unbound the label.
  def claim_apply_refused(region, reason) do
    :telemetry.execute(event_name_claim_apply_refused(), %{count: 1}, %{
      region: region,
      reason: if(is_atom(reason), do: to_string(reason), else: "unknown")
    })
  end

  def claim_clamped_at_ceiling(plan, region, tenant) do
    :telemetry.execute(event_name_claim_clamped_at_ceiling(), %{count: 1}, %{
      plan: to_string(plan),
      region: region,
      customer: to_string(tenant not in @internal_tenants)
    })
  end

  def provision_refused(plan, region, reason, cold_return?) when is_atom(reason) do
    :telemetry.execute(event_name_provision_refused(), %{count: 1}, %{
      plan: to_string(plan),
      region: region,
      reason: to_string(reason),
      cold_return: to_string(cold_return?)
    })
  end

  def provisioned(plan, region, cold_return?) do
    :telemetry.execute(event_name_provisioned(), %{count: 1}, %{
      plan: to_string(plan),
      region: region,
      cold_return: to_string(cold_return?)
    })
  end

  def ready(plan, region, cold_return?, time_to_ready_ms) do
    :telemetry.execute(
      event_name_ready(),
      %{count: 1, time_to_ready_ms: time_to_ready_ms},
      %{plan: to_string(plan), region: region, cold_return: to_string(cold_return?)}
    )
  end

  def drain_pending(plan, region, reason) do
    :telemetry.execute(event_name_drain_pending(), %{count: 1}, %{
      plan: to_string(plan),
      region: region,
      reason: to_string(reason)
    })
  end

  def archive_cancelled(plan, region) do
    :telemetry.execute(event_name_archive_cancelled(), %{count: 1}, %{
      plan: to_string(plan),
      region: region
    })
  end

  def archived(plan, region, reason, reclaimed_bytes, drain_duration_ms) do
    :telemetry.execute(
      event_name_archived(),
      %{count: 1, reclaimed_bytes: reclaimed_bytes, drain_duration_ms: drain_duration_ms},
      %{plan: to_string(plan), region: region, reason: to_string(reason)}
    )
  end

  # No region tag: a refusal is the absence of one.
  def resolution_refused(plan, reason) do
    :telemetry.execute(event_name_resolution_refused(), %{count: 1}, %{
      plan: to_string(plan),
      reason: to_string(reason)
    })
  end

  @doc """
  Counts an account whose cache instance was not seeded ahead of its first
  cache request: `capacity_pressure` when the region it resolves to is under
  capacity pressure, `unused` when the account's instance was reclaimed for
  never storing anything and has not been asked for since.

  Distinct from `resolution_refused`, which is about an account that has no
  region at all. This one has a region and will still be provisioned the
  moment it actually asks for the cache; what it lost is the head start. A
  region that declines these steadily is a region that needs another machine
  before anything else built on top of the head start is worth having.
  """
  def seed_declined(plan, region, reason) do
    :telemetry.execute(event_name_seed_declined(), %{count: 1}, %{
      plan: to_string(plan),
      region: region,
      reason: to_string(reason)
    })
  end

  @doc """
  Counts a placement that could not use the region nearest the traffic, with
  the region it wanted and the one it settled for (`"none"` when nothing was
  available at all).

  This is the procurement signal: an account served further away than it could
  be, because the nearest region is unserved or carries no budget for its
  plan. Sustained counts on one pair are the quantified case for funding that
  region, which is how the Air-in-Europe question gets answered by measurement
  rather than by argument.

  `origin` is tagged because it is a coarse label the mapping table already
  enumerates, so the series is bounded by the table rather than by traffic.
  """
  def placement_preference_unmet(origin, wanted, served) do
    :telemetry.execute(event_name_placement_preference_unmet(), %{count: 1}, %{
      origin: origin,
      wanted: wanted,
      served: served || "none"
    })
  end

  @doc """
  Counts a first placement that skipped the region nearest the traffic because
  it had no room for the instance, with the region it wanted and the one it
  went to.

  The other procurement signal, next to `placement_preference_unmet/3`: that
  one counts a region that is missing, this one a region that is full. Both
  answer the same question, which region to buy a box in, and sustained counts
  on one `wanted` are the case for buying it there. An account that spills is
  served further from its traffic than the catalog could serve it, and stays
  there: the spill is recorded as its placement, so it does not move back when
  the box arrives.

  `plan` is tagged because room is read per plan. The instance a region has no
  room for is a plan's instance, and a region full for Enterprise may still
  take Air.
  """
  def placement_capacity_spill(plan, wanted, served) do
    :telemetry.execute(event_name_placement_capacity_spill(), %{count: 1}, %{
      plan: to_string(plan),
      wanted: wanted,
      served: served
    })
  end

  @doc """
  Counts one request placement tried to attribute, by whether the edge could
  place it and which signal it was.

  Whether the origin signal is working at all is otherwise unobservable: an
  unattributed request is counted nowhere by design, so a deployment whose
  edge stopped sending the location header would look exactly like a quiet
  fleet, and placement would silently fall back to the default region for
  everyone. The ratio of these two is the health of the signal.

  `reason` says which fix an unattributed request needs: `untrusted_hop` for
  one that did not arrive through a hop allowed to speak for the client, and
  `no_location` for one that did and carried no location, which on a
  Cloudflare zone means the visitor location headers are off for it. Without
  it the two are indistinguishable from outside the request.

  Deliberately not tagged by origin or account. This counts requests rather
  than aggregating them, so a tag with any breadth would put per-request
  geography into a metrics series, which is the thing the design keeps out of
  everything downstream.
  """
  def origin_attribution(signal, reason) do
    :telemetry.execute(event_name_origin_attribution(), %{count: 1}, %{
      signal: to_string(signal),
      attributed: to_string(reason == :ok),
      reason: to_string(reason)
    })
  end
end
