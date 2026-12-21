defmodule Tuist.Kura do
  @moduledoc """
  Per-account Kura server management.

  Identity is `(account, region)`: an account can light up Kura in as
  many regions as it needs, but only one server per region.

  This context is provisioner-agnostic. The backend resource-allocation
  decisions live behind `Tuist.Kura.Provisioner`; here we ask for an
  opaque `provisioner_node_ref`, persist the server row, and create a
  deployment row for the reconciler to apply.

  Lifecycle transitions broadcast on `"kura:account:<account_id>"` over
  Phoenix.PubSub. When a server reaches `:active` its public URL is
  mirrored into `account_cache_endpoints`; when it's destroyed the row
  is removed. `account_cache_endpoints` is now derived state — operators
  manage Kura through this module, not the endpoints table.
  """

  import Ecto.Query

  alias Phoenix.PubSub
  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AccountCacheEndpoint
  alias Tuist.DNS
  alias Tuist.Environment
  alias Tuist.Kura.AccountPolicies
  alias Tuist.Kura.AccountRegionLifecycle
  alias Tuist.Kura.Admission
  alias Tuist.Kura.ClaimProposal
  alias Tuist.Kura.ClaimProposals
  alias Tuist.Kura.Demand
  alias Tuist.Kura.Deployment
  alias Tuist.Kura.EgressLimits
  alias Tuist.Kura.OriginMap
  alias Tuist.Kura.Origins
  alias Tuist.Kura.PlacementProposal
  alias Tuist.Kura.PlacementProposals
  alias Tuist.Kura.PlacerClaims
  alias Tuist.Kura.PlacerRegions
  alias Tuist.Kura.Provisioner
  alias Tuist.Kura.Reconciler
  alias Tuist.Kura.Regions
  alias Tuist.Kura.Rollouts
  alias Tuist.Kura.Server
  alias Tuist.Kura.StorageTelemetry
  alias Tuist.Repo

  require Logger

  @pubsub Tuist.PubSub
  # Statuses in which a row holds no volumes: teardown deleted the StatefulSet
  # and every claim with it, and `:destroying` is on its way there. A claim
  # change has nothing to apply to these, and they pick up the current one when
  # they are next built.
  @volumeless_statuses [:destroying, :destroyed, :archived]

  def volumeless_statuses, do: @volumeless_statuses

  @create_server_keys %{
    "account_id" => :account_id,
    "region" => :region,
    "image_tag" => :image_tag
  }
  # `:account` is internal: a caller that already holds the account hands it
  # over so resolving the claim does not refetch it. Deliberately absent from
  # @create_server_keys, so it cannot arrive through the string-keyed params the
  # LiveViews forward.
  @create_server_atom_keys [:account | Map.values(@create_server_keys)]
  @public_endpoint_timeout 5_000
  @provisioner_node_ref_format ~r/^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$/
  @provisioner_node_ref_max_length 53
  @warm_handoffs_enabled Application.compile_env(:tuist, :kura_warm_handoffs_enabled, false)

  # A version change is a deliberate fix delivery, so it must reach
  # degraded servers, not only healthy ones. A `:failed` or `:replicating`
  # server stuck on a broken image cannot self-heal on that image; excluding
  # it from version rollouts strands the very servers the new image is meant
  # to rescue and forces manual intervention. Only terminal servers
  # (`:destroying`/`:destroyed`) are skipped.
  @version_rollout_statuses [:provisioning, :replicating, :active, :failed]
  @version_rollout_batch_size 100

  @doc "Enqueues unique reconciliation of desired Kura server rows with the observed Kubernetes state."
  def enqueue_reconcile_orphaned_deployments, do: %{} |> Reconciler.new() |> Oban.insert!()

  # How long a server that has stopped receiving new traffic keeps serving
  # before its resources are torn down, so persistent gRPC channels and
  # in-flight builds finish. Shared by the warm-handoff move (where the
  # promoted target is already caught up) and by the demand-driven lifecycle's
  # drain-pending wait (where the endpoint is already unpublished, so new
  # traffic has moved off). In both cases the work the drain protects has a
  # correct outcome without it, so this is a safety margin rather than a
  # correctness requirement.
  @drain_seconds 120

  @doc "Seconds a draining server keeps serving before teardown."
  def drain_seconds, do: @drain_seconds

  # How long a provisioning attempt may go without producing a routable
  # endpoint before the wait stops being a startup delay and starts being a
  # stall. Every wait the reconciler treats as benign (DNS that has not
  # propagated, a workload whose endpoint is not serving yet) is benign for
  # seconds, not for hours: instances reach `:active` in about two minutes, so
  # this sits far enough past that to never fire on a slow start and close
  # enough to surface a stall inside a build cycle.
  #
  # The clock is the open deployment's `inserted_at`, not the server's
  # `updated_at`. A stalled server is precisely one nothing writes to, so its
  # `updated_at` is frozen at the moment the attempt began and cannot say how
  # long the attempt has run. Exactly one deployment is open per server at a
  # time (`ensure_no_open_deployment/1`), it is inserted when the attempt
  # starts (a first provision and a cold return out of `:archived` both go
  # through `insert_initial_deployment/3`), and it closes when the server
  # activates, which makes it the one clock that measures the attempt itself.
  @provisioning_stall_seconds 900

  @doc "Seconds a provisioning attempt may run without a routable endpoint before it counts as stalled."
  def provisioning_stall_seconds, do: @provisioning_stall_seconds

  # Resolving a name before its record exists caches the negative answer at the
  # DNS provider for the zone's SOA minimum, 1800 s on tuist.dev. So a host the
  # region template has just started rendering is left unresolved for one
  # external-dns poll interval (60 s), plus the same again for the controller's
  # reconcile and the publication itself, before the endpoint probe first runs.
  @public_host_publication_seconds 120

  @doc "Seconds a newly rendered public host is left unresolved before the first probe."
  def public_host_publication_seconds, do: @public_host_publication_seconds

  # How long a client may hold an endpoint answer before it has to ask again.
  # Lives here rather than on the controller that sets the header because the
  # drain below has to outlast it, and two numbers that must agree should not
  # be written down twice.
  @endpoint_freshness_seconds 3600

  @doc "Seconds a client may keep serving from a cached endpoint answer."
  def endpoint_freshness_seconds, do: @endpoint_freshness_seconds

  @doc """
  Seconds an instance placement is leaving keeps serving before teardown.

  Longer than an ordinary drain, and for a different reason. Unpublishing an
  endpoint stops new *resolutions* returning it, but every client that
  resolved in the previous hour still holds it and keeps sending cache traffic
  there until its answer expires. Inactivity archival does not care — an
  account that has gone a full window without asking has nobody holding a
  fresh answer — but a relocation happens precisely while the account is
  building, so tearing down on the ordinary margin would break live builds
  that had no way to know the cache had moved.

  So the window is the freshness the endpoint answer was served with, plus the
  ordinary margin for what is still in flight when the last holder re-resolves.
  """
  def placement_drain_seconds, do: @endpoint_freshness_seconds + @drain_seconds

  ## Versions

  @doc """
  Returns the configured Kura runtime version.

  Managed deploys use the runtime image tag declared by deploy
  configuration. GitHub releases can be used as a discovery hint, but the
  rollout source of truth stays in Helm/CI configuration.
  """
  def latest_versions(limit \\ 20)

  def latest_versions(limit) when is_integer(limit) and limit <= 0, do: []

  def latest_versions(limit) when is_integer(limit) do
    runtime_version()
    |> case do
      nil -> []
      version -> [version]
    end
    |> Enum.take(limit)
  end

  def version_label(nil), do: nil

  def version_label("kura@" <> image_tag), do: image_tag

  def version_label(image_tag) when is_binary(image_tag), do: image_tag

  @doc """
  Creates deployments for active Kura servers that are behind the latest
  released Kura runtime image tag, a bounded batch per tick. This is the
  kill-switch fallback used when
  `Tuist.FeatureFlags.kura_rollout_orchestration_enabled?/0` is off; the
  health-gated wave machinery lives in `Tuist.Kura.Rollouts`, and it
  replaces the at-most-once invariant below with rollout-scoped attempts.

  Each `(server, image_tag)` pair is scheduled at most once. A newer image
  supersedes an open deployment for an older image so a rollout that cannot
  become ready never blocks delivery of its fix. A failed deployment for the
  configured image is intentionally not retried here; operators can inspect
  and re-trigger it manually, while the next Tuist released Kura version will
  be scheduled normally.
  """
  def schedule_runtime_image_deployments do
    case runtime_image_tag() do
      nil -> {:ok, %{scheduled: [], failures: []}}
      image_tag -> schedule_runtime_image_deployments(image_tag)
    end
  end

  defp schedule_runtime_image_deployments(image_tag) do
    schedule_version_deployments(image_tag)
  end

  defp runtime_image_tag do
    case runtime_version() do
      nil -> nil
      %{image_tag: image_tag} -> image_tag
    end
  end

  defp runtime_version do
    case Environment.kura_runtime_image_tag() do
      tag when is_binary(tag) ->
        tag = String.trim(tag)

        if tag == "" do
          nil
        else
          %{version: version_label(tag), image_tag: tag, released_at: nil}
        end

      _ ->
        nil
    end
  end

  def schedule_version_deployments(image_tag) when is_binary(image_tag) do
    {scheduled, failures} =
      image_tag
      |> servers_needing_version_query()
      |> Repo.all()
      |> Enum.reduce({[], []}, fn server, {scheduled, failures} ->
        case schedule_version_deployment(server, image_tag) do
          {:ok, nil} ->
            {scheduled, failures}

          {:ok, deployment} ->
            {[deployment | scheduled], failures}

          {:error, reason} ->
            failure = %{
              account_id: server.account_id,
              reason: reason,
              region: server.region,
              server_id: server.id
            }

            {scheduled, [failure | failures]}
        end
      end)

    {:ok, %{scheduled: Enum.reverse(scheduled), failures: Enum.reverse(failures)}}
  end

  defp servers_needing_version_query(image_tag) do
    # `:cancelled` is excluded: a cancelled deployment never ran, so it is not
    # evidence the image was delivered. Entering drain-pending cancels the open
    # rollout, and without this a server whose drain was then cancelled would
    # stay on its old image until some *newer* release came along, because the
    # cancelled row looked like the image had already been scheduled.
    # `:superseded` still counts, because a newer image deliberately replaced
    # that one and re-scheduling it would roll backwards.
    deployment_for_image_exists_query =
      from(d in Deployment,
        where:
          parent_as(:server).id == d.kura_server_id and d.image_tag == ^image_tag and
            d.status != :cancelled,
        select: 1
      )

    open_older_deployment_exists_query =
      from(d in Deployment,
        where:
          parent_as(:server).id == d.kura_server_id and d.status in [:pending, :running] and
            d.image_tag != ^image_tag,
        select: 1
      )

    from(s in Server,
      as: :server,
      # Skip rows mid warm-handoff: a `:moving_in` target must warm on the
      # source's image (matching it for mesh replication), not a newer runtime
      # tag, and a second deployment would leave the original move deployment
      # open to roll the promoted target back out of order. The promoted `:none`
      # row picks the runtime bump up normally once the move completes.
      where: s.move_phase == :none,
      where: s.status in @version_rollout_statuses,
      where: s.current_image_tag != ^image_tag or exists(open_older_deployment_exists_query),
      where: not exists(deployment_for_image_exists_query),
      order_by: [asc: s.updated_at, asc: s.id],
      limit: ^@version_rollout_batch_size
    )
  end

  @doc """
  The claim each of an instance's replicas actually holds.

  The claim pinned on the row when it carries one, which is what its volumes
  were created at rather than what its account would be sized at today. The two
  diverge for as long as an instance holds volumes built under different sizing,
  until claim sizing next applies a proposal and moves every instance to one
  claim, so an operator looking at a region's occupancy can see which instances
  account for it.

  A row that pins none holds what it resolves to instead: its account's
  effective claim where the region sizes per account, the region's own declared
  claim everywhere else. Reading the pinned column alone reported `nil` for a
  whole region that reserves a claim without ever pinning one.

  `account_claim` is `effective_storage_claim/1`, taken as an argument so a page
  listing an account's instances resolves it once rather than once per row.
  """
  def instance_storage_claim(%Server{storage_claim_size: claim}, _account_claim) when is_binary(claim) and claim != "",
    do: claim

  def instance_storage_claim(%Server{region: region_id}, account_claim) do
    case Regions.fetch(region_id) do
      {:ok, region} ->
        if Regions.storage_governed?(region),
          do: account_claim,
          else: region.provisioner_config[:storage_size]

      {:error, _reason} ->
        nil
    end
  end

  @doc """
  The claim the account's instances are built at: the largest claim its governed
  instances are pinned at, then the claim automatic sizing chose, then the claim
  its plan gives it.
  """
  defdelegate effective_storage_claim(account), to: PlacerClaims, as: :effective_claim_size

  @doc """
  The claim automatic sizing chose for the account, or `nil`.
  """
  defdelegate sized_storage_claim(account), to: PlacerClaims, as: :claim_for

  @doc """
  The Tuist-managed Kura cache endpoint URLs the CLI resolves for this account,
  nearest the caller first.

  Derived from `kura_servers`, which is the only record of them. An instance is
  resolvable exactly when it is `:active` in a public region, and `Server`
  requires a `url` to be `:active`, so the row is the endpoint: there is no
  second place for it to be missing from, and no state in which a serving
  instance is not offered to the account.

  The server's ordering is what a client that simply takes the first entry
  relies on; newer clients probe the list and refine it locally. Each server
  carries its own region, so ordering by distance reads the row rather than
  re-deriving the region from the URL.
  """
  def managed_cache_endpoint_urls(account, origin \\ nil)

  def managed_cache_endpoint_urls(%Account{} = account, origin) do
    account
    |> managed_cache_endpoints(origin)
    |> Enum.map(& &1.url)
    # A warm handoff has the draining source and the promoted target on the
    # same deterministic customer URL for the length of the drain.
    |> Enum.uniq()
  end

  @doc "Public managed endpoints with the readiness projection, nearest the caller first."
  def managed_cache_endpoints(%Account{id: account_id}, origin \\ nil) do
    Server
    |> where([s], s.account_id == ^account_id and s.status == :active)
    |> where([s], s.region not in ^private_catalog_region_ids())
    |> select([s], struct(s, [:url, :region, :move_phase, :stable_endpoint]))
    |> Repo.all()
    |> order_by_origin(origin)
  end

  defp order_by_origin(servers, nil), do: Enum.sort_by(servers, & &1.region)

  defp order_by_origin(servers, origin) do
    Enum.sort_by(servers, &{OriginMap.distance(origin, &1.region), &1.region})
  end

  # The CLI cannot reach a private region: its URL is in-cluster Service DNS,
  # and runner builds get it through `runner_cache_endpoint_url/2` instead.
  # Excluding what is known to be private, rather than including what is known
  # to be public, is what keeps an instance serving through a region rename: a
  # deploy rolls pods one at a time, so for its length the rows name a region
  # the old code has never heard of, and that instance is still the account's
  # cache. The same reading keeps an instance in a region dropped from the
  # environment's catalog serving until teardown actually removes it.
  defp private_catalog_region_ids do
    Regions.all()
    |> Enum.filter(&Regions.private?/1)
    |> Enum.map(& &1.id)
  end

  @doc """
  The account's open claim sizing proposal, or `nil`.
  """
  defdelegate claim_proposal_for(account), to: ClaimProposals, as: :open_proposal_for

  @doc """
  The account's recent claim sizing decisions, newest first.
  """
  defdelegate claim_sizing_history(account, limit), to: ClaimProposals, as: :recent_for

  @doc """
  The account's open placement proposal, or `nil`.
  """
  defdelegate placement_proposal_for(account), to: PlacementProposals, as: :open_proposal_for

  @doc """
  The account's recent placement decisions, newest first.
  """
  defdelegate placement_history(account, limit), to: PlacementProposals, as: :recent_for

  @doc """
  One page of the account's placement decisions, newest first.
  """
  defdelegate paginate_placement_history(account, options), to: PlacementProposals, as: :paginate_for

  @doc """
  Closes an open placement proposal without applying it.
  """
  defdelegate dismiss_placement_proposal(proposal, resolved_by), to: PlacementProposals, as: :dismiss

  @doc """
  Every region the account is served from, primary first.
  """
  defdelegate placement_regions(account), to: PlacerRegions, as: :all_for

  @doc """
  Where the account's cache traffic came from over the last `days`, busiest
  first.
  """
  defdelegate placement_traffic_mix(account, days), to: Origins, as: :traffic_mix

  @doc """
  The egress floor and ceiling an account's instances in `region` are shaped at,
  as `%{floor_mbps:, burst_mbps:}`.
  """
  defdelegate effective_egress_limits(account, region), to: EgressLimits, as: :effective_limits

  @doc """
  The account's egress override in `region`, or `nil` when the region decides
  both numbers there.
  """
  defdelegate egress_limits_override(account, region), to: EgressLimits, as: :override_for

  @doc """
  The egress budget the region's smallest box advertises, which is what a floor
  or ceiling has to fit inside.
  """
  defdelegate region_node_egress_budget_mbps(account, region), to: EgressLimits, as: :node_budget_mbps

  @doc """
  What the box the account's instances in a region sit on can still be asked
  for, or `nil` when they sit on none yet. Tighter than the advertised budget,
  because that box is already carrying the floor they run at.
  """
  defdelegate region_egress_headroom(account, region), to: EgressLimits, as: :node_headroom

  @doc """
  Whether an instance in this status still holds pods, and so is one an egress
  override reaches.
  """
  defdelegate kura_instance_holds_pods?(status), to: EgressLimits, as: :holds_pods?

  @doc """
  The highest floor a box can hold for an account, from its headroom.
  """
  defdelegate max_egress_floor_mbps(headroom), to: EgressLimits, as: :max_floor_mbps

  @doc """
  The ops egress form's field names, as `{floor, ceiling}`.
  """
  defdelegate egress_limits_form_fields, to: EgressLimits, as: :form_fields

  @doc """
  The pair an account gets in a region with nothing overridden, which is what
  applies to the halves it overrides nothing for.
  """
  defdelegate default_egress_limits(account, region), to: EgressLimits, as: :default_limits

  @doc """
  Builds a changeset for the ops egress-override form.
  """
  defdelegate change_egress_limits_override(account, region, attrs \\ %{}), to: EgressLimits, as: :change_override

  @doc """
  The pair a form is asking for in one region, without writing it. Lets a page
  editing several regions at once find out that one of them is wrong before it
  has applied any of the others.
  """
  defdelegate cast_egress_limits_override(account, region, attrs), to: EgressLimits, as: :cast_override

  @doc """
  One page of the account's claim sizing decisions, newest first, with meta.
  """
  defdelegate paginate_claim_sizing_history(account, options), to: ClaimProposals, as: :paginate_for

  @doc """
  Dismisses an open claim sizing proposal without acting on it.
  """
  defdelegate dismiss_claim_proposal(proposal, resolved_by), to: ClaimProposals, as: :dismiss

  @doc """
  The latest reported disk state of each of the account's Kura pods.
  """
  def latest_storage_snapshots(%Account{id: account_id}), do: StorageTelemetry.latest_snapshots(account_id)

  @doc """
  Applies an open claim sizing proposal: writes its recommendation as the
  account's sized claim and re-pins the running instances, exactly like an
  operator override write. `resolved_by` lands on the proposal's audit trail —
  an operator's handle from the ops page, or `"automatic"` from the sweep.

  Every instance that holds volumes moves to the recommendation, whatever it
  held, so an account whose instances were pinned apart comes out on one
  claim: some raised, which admission has to take, others lowered, which keep
  their caches and evict down. One transaction does all of it, so a region
  refusing a raise leaves every pin, the sized claim and the proposal as they
  were. The sized claim is written even when it does not change, which is what
  restarts the evidence window on the rings the instances now run.

  A proposal whose premises no longer hold — resolved meanwhile, or the claim
  it measured moved since it was written — is marked superseded instead of
  applied and `{:error, :stale_proposal}` comes back. The sweep writes a fresh
  proposal on its next pass if the recommendation still stands. The claim
  measured is the account's, its largest pin; a smaller pin moving meanwhile
  does not change what applying does, since every instance lands on the
  recommendation either way.
  """
  def apply_claim_proposal(%ClaimProposal{} = proposal, resolved_by) when is_binary(resolved_by) do
    account = Repo.get!(Account, proposal.account_id)

    result =
      Repo.transaction(fn ->
        # Same lock as every claim write, and the proposal is re-read under it:
        # two appliers (an operator click racing the automatic sweep) serialize
        # here, and the loser sees a proposal that is no longer open.
        lock_account(account.id)

        case Admission.lock_regions(storage_claim_region_ids(account.id)) do
          :ok ->
            proposal = Repo.get!(ClaimProposal, proposal.id)

            cond do
              proposal.status != :open ->
                {:stale, proposal}

              PlacerClaims.effective_claim_size(account) != proposal.current_claim_size ->
                {:stale, proposal |> ClaimProposal.resolve_changeset(:superseded, "stale_on_apply") |> Repo.update!()}

              true ->
                claim_size = proposal.recommended_claim_size
                :ok = PlacerClaims.put(account, claim_size)

                proposal
                |> ClaimProposal.resolve_changeset(:applied, resolved_by)
                |> Repo.update!()

                outcome =
                  account
                  |> repin_storage_claims(proposal.current_claim_size, claim_size)
                  |> Map.put(:claim_size, claim_size)

                {:applied, outcome}
            end

          {:error, reason} ->
            Repo.rollback(reason)
        end
      end)

    case result do
      {:ok, {:applied, outcome}} ->
        Enum.each(outcome.raised ++ outcome.lowered, &broadcast_server(&1, :updated))
        {:ok, outcome}

      {:ok, {:stale, _proposal}} ->
        {:error, :stale_proposal}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Applies a placement proposal: writes the placement rows the decision implies
  and lets the lifecycle converge the instances to them.

  Nothing here provisions, drains, or deletes. A relocation writes the
  destination as primary and marks the source retiring; the lifecycle
  provisions the destination on the account's next demand, and drains the
  source only once somewhere else is actually serving. That ordering is what
  makes a move safe without a move state machine: the account is never left
  with no instance, and a source is never stranded, because the row that marks
  it retiring is also what keeps it resolvable until it goes.

  Premises are re-checked under the same account lock every placement write
  takes, so an operator clicking apply while the sweep applies the same
  proposal serializes here and the loser sees a proposal that is no longer
  open.
  """
  def apply_placement_proposal(%PlacementProposal{} = proposal, resolved_by) when is_binary(resolved_by) do
    account = Repo.get!(Account, proposal.account_id)

    result =
      Repo.transaction(fn ->
        lock_account(account.id)
        proposal = Repo.get!(PlacementProposal, proposal.id)

        serving = PlacementProposals.serving_regions(account)
        claimed = PlacementProposals.claimed_regions(account)
        primary = List.first(serving)

        cond do
          proposal.status != :open ->
            {:stale, proposal}

          not placement_premises_hold?(proposal, primary, serving, claimed) ->
            {:stale, proposal |> PlacementProposal.resolve_changeset(:superseded, "stale_on_apply") |> Repo.update!()}

          true ->
            account
            |> PlacerRegions.materialize(primary, serving)
            |> apply_placement(proposal)

            proposal
            |> PlacementProposal.resolve_changeset(:applied, resolved_by)
            |> Repo.update!()

            {:applied, %{kind: proposal.kind, from_region: proposal.from_region, to_region: proposal.to_region}}
        end
      end)

    case result do
      {:ok, {:applied, outcome}} -> {:ok, outcome}
      {:ok, {:stale, _proposal}} -> {:error, :stale_proposal}
      {:error, reason} -> {:error, reason}
    end
  end

  # A proposal describes an instance set. If that set has changed since the
  # sweep read it — an operator pinned the account, another proposal landed, an
  # instance was archived — the evidence no longer describes what would happen.
  defp placement_premises_hold?(%PlacementProposal{kind: kind} = proposal, primary, serving, _claimed)
       when kind in [:relocate, :correct] do
    proposal.from_region == primary and proposal.to_region != primary and
      proposal.to_region in permitted_for(proposal, serving) and serving != []
  end

  defp placement_premises_hold?(%PlacementProposal{kind: :expand} = proposal, _primary, _serving, claimed) do
    proposal.to_region not in claimed and proposal.to_region in permitted_for(proposal, claimed)
  end

  defp placement_premises_hold?(%PlacementProposal{kind: :retire} = proposal, primary, serving, _claimed) do
    proposal.from_region in serving and proposal.from_region != primary
  end

  # Room is re-read at apply, so a proposal the sweep opened against a region
  # that has filled since is refused rather than applied into an instance that
  # stays Pending. The sweep proposes it again once the region has room.
  defp permitted_for(%PlacementProposal{account_id: account_id}, held) do
    account = Repo.get!(Account, account_id)

    AccountPolicies.placeable_regions_with_room(account, AccountPolicies.sizing_plan(account), held)
  end

  # `put_primary/3` demotes whatever held the role, so the source stays a
  # secondary unless the decision was that the account cannot hold it or its
  # own traffic does not earn it.
  defp apply_placement(account, %PlacementProposal{kind: :relocate} = proposal) do
    {:ok, _row} = PlacerRegions.put_primary(account, proposal.to_region, proposal.evidence)

    if Map.get(proposal.evidence, "retire_source", true) do
      {:ok, _row} = PlacerRegions.mark_retiring(account, proposal.from_region, proposal.evidence)
    end

    :ok
  end

  # A correction always gives the source up. It fires only while the primary is
  # young and carrying a clear minority of the traffic, so the region being left
  # cannot be one the account's own work earns — and leaving it standing would
  # spend a slot on a region chosen by a guess.
  defp apply_placement(account, %PlacementProposal{kind: :correct} = proposal) do
    {:ok, _row} = PlacerRegions.put_primary(account, proposal.to_region, proposal.evidence)
    {:ok, _row} = PlacerRegions.mark_retiring(account, proposal.from_region, proposal.evidence)

    :ok
  end

  defp apply_placement(account, %PlacementProposal{kind: :expand} = proposal) do
    {:ok, _row} = PlacerRegions.put_secondary(account, proposal.to_region, proposal.evidence)
    :ok
  end

  defp apply_placement(account, %PlacementProposal{kind: :retire} = proposal) do
    {:ok, _row} = PlacerRegions.mark_retiring(account, proposal.from_region, proposal.evidence)
    :ok
  end

  # Only the rows that still hold volumes, and only in the regions that size
  # instances from their account rather than alike. An archived or destroyed row
  # holds nothing, because teardown took the StatefulSet and every claim with it,
  # so it needs no re-pin and takes the current claim on its cold return.
  #
  # A row already rendering `claim_size` is left alone: re-pinning it would
  # produce no manifest change, and reporting it as rebuilt would tell an
  # operator a cache was dropped that never was.
  defp repin_storage_claims(%Account{id: account_id}, previous, claim_size) do
    changes =
      Server
      |> where([server], server.account_id == ^account_id)
      |> where([server], server.status not in ^@volumeless_statuses)
      |> Repo.all()
      |> Enum.filter(&storage_claim_moves?(&1, previous, claim_size))
      |> Enum.map(fn server ->
        raised? = claim_grows?(instance_storage_claim(server, previous), claim_size)
        candidate = %{server | storage_claim_size: claim_size}

        {server, candidate, raised?}
      end)

    case admit_claim_growths(changes) do
      :ok ->
        {raised, lowered} =
          changes
          |> Enum.map(fn {server, _candidate, raised?} ->
            # Cleared so the reconciler's next tick takes this row first and
            # applies the new claim, rather than in turn behind the fleet.
            {server
             |> Server.lifecycle_changeset(%{storage_claim_size: claim_size})
             |> Ecto.Changeset.put_change(:reconciled_at, nil)
             |> Repo.update!(), raised?}
          end)
          |> Enum.split_with(fn {_server, raised?} -> raised? end)

        %{raised: Enum.map(raised, &elem(&1, 0)), lowered: Enum.map(lowered, &elem(&1, 0))}

      {:error, reason} ->
        Repo.rollback(reason)
    end
  end

  # A claim is account-wide, so the refusal can come from any region the account
  # runs in, not only the one whose demand proposed it. The refusing region
  # travels with the reason.
  defp admit_claim_growths(changes) do
    changes
    |> Enum.filter(fn {_server, _candidate, raised?} -> raised? end)
    |> Enum.group_by(fn {server, _candidate, _raised?} -> server.region end)
    |> Enum.reduce_while(:ok, fn {region_id, changes}, :ok ->
      with {:ok, region} <- Regions.fetch(region_id),
           :ok <-
             Admission.admit_replacements?(
               region,
               Enum.map(changes, fn {server, candidate, _raised?} -> {server, candidate} end)
             ) do
        {:cont, :ok}
      else
        {:error, reason} -> {:halt, {:error, {region_id, reason}}}
      end
    end)
  end

  # Which way this row's claim moved, which bounds what the cluster does with it.
  # A claim above what the row previously carried may exceed what its volume was
  # built at, in which case the ring would be budgeted past the end of the disk
  # and the volumes are rebuilt. A claim below it cannot: the volume is never
  # smaller than the pin, so a smaller claim always fits what is already there
  # and the ring evicts down into it.
  #
  # An unreadable quantity is reported as the destructive reading: promising a
  # cache survives is the answer that costs something when it is wrong.
  defp claim_grows?(held, claim_size) do
    with {:ok, held_bytes} <- Regions.parse_storage_quantity(held),
         {:ok, claim_bytes} <- Regions.parse_storage_quantity(claim_size) do
      claim_bytes > held_bytes
    else
      _ -> true
    end
  end

  # Resolved exactly as the ops card resolves it, against the claim the account
  # held before this write: for a row that pins none, that is what it renders
  # today. Pinning such a row is the point rather than a side effect, since it
  # stops resolving with the account and holds what its volumes were built at,
  # which is what every row created in a governed region already does.
  defp storage_claim_moves?(%Server{} = server, previous, claim_size) do
    case Regions.fetch(server.region) do
      {:ok, region} ->
        Regions.storage_governed?(region) and instance_storage_claim(server, previous) != claim_size

      {:error, _reason} ->
        false
    end
  end

  defp storage_claim_region_ids(account_id) do
    Server
    |> where([server], server.account_id == ^account_id)
    |> where([server], server.status not in ^@volumeless_statuses)
    |> select([server], server.region)
    |> distinct(true)
    |> Repo.all()
    |> Enum.filter(fn region_id ->
      case Regions.fetch(region_id) do
        {:ok, region} -> Regions.storage_governed?(region)
        {:error, _reason} -> false
      end
    end)
  end

  @doc """
  Sets or clears an account's egress floor/ceiling override in one region and
  carries it to the instances it already has running there.

  Both halves are independent: a blank one hands that number back to the region.
  Clearing both removes the override entirely.

  Nothing is pinned on the instance rows the way a disk claim is. The manifest
  resolves the pair from the account at render time, and the override is folded
  into the manifest revision, so the reconciler re-applies the affected
  instances on its next tick. The reconciler is nudged here so that tick is the
  current one rather than up to a minute away; if the nudge is rejected because a
  tick is already queued or running, that tick applies it anyway.

  Both numbers are pod-spec state — the floor is the pod's egress request, the
  ceiling its bandwidth annotation — so applying them recreates the account's
  replicas in that region, one at a time, with the standby serving through each
  restart. The volumes are kept: a replica reopens the same warm cache it had,
  so the cost is the restart rather than a refill. See `Tuist.Kura.EgressLimits`
  for why the pair is carried there rather than beside it.

  Returns `%{floor_mbps:, burst_mbps:, region:, servers:}`, where `servers` is
  the account's instances in that region the change reaches — the ones that
  still hold pods.
  """
  def update_egress_limits_override(%Account{} = account, %Regions{} = region, attrs) when is_map(attrs) do
    with {:ok, override} <- EgressLimits.cast_override(account, region, attrs),
         {:ok, result} <- write_egress_limits_override(account, region, override) do
      Enum.each(result.servers, &broadcast_server(&1, :updated))
      nudge_reconciler()
      {:ok, result}
    end
  end

  defp write_egress_limits_override(account, region, override) do
    Repo.transaction(fn ->
      # Paired with the lock the claim override takes, so two operators retuning
      # the same account from two tabs serialize rather than interleaving a read
      # of one write with the other.
      lock_account(account.id)

      case EgressLimits.put_override(account, region, override) do
        :ok ->
          servers =
            account
            |> EgressLimits.governed_servers()
            |> Enum.filter(&(&1.region == region.id))

          override
          |> Map.put(:servers, servers)
          |> Map.put(:region, region)

        {:error, changeset} ->
          Repo.rollback(changeset)
      end
    end)
  end

  # Best-effort: the cron tick is the authority, this only shortens the wait.
  # Oban's uniqueness on the worker rejects the insert whenever a tick is
  # already queued or running, which is the case this is trying to reach anyway.
  defp nudge_reconciler do
    case Oban.insert(Reconciler.new(%{})) do
      {:ok, _job} -> :ok
      {:error, _reason} -> :ok
    end
  rescue
    error ->
      Logger.warning("[Kura] could not nudge the reconciler after an egress override: #{inspect(error)}")
      :ok
  end

  ## Servers

  @doc """
  Creates a new Kura server for an account in a region.

  Internally this asks the region's provisioner for an opaque ref,
  inserts a `Server` (status: `:provisioning`) and an initial
  `Deployment` row. The cron reconciler performs the first install.
  Returns `{:ok, server}` (deployment history preloaded) or
  `{:error, reason}`.

  `attrs` keys: `:account_id`, `:region`, `:image_tag`.
  """
  def create_server(attrs) do
    attrs =
      attrs
      |> normalize_attrs()
      |> inherit_rollout_image_tag()

    with {:ok, region} <- fetch_region(attrs[:region]),
         {:ok, account} <- sizing_account(attrs) do
      create_server_transaction(attrs, region, account)
    end
  end

  # Callers that already hold the account pass it rather than its id, because
  # resolving the claim reads the account's subscriptions and reloading it here
  # drops the preload. The archival loop holds one per account it provisions,
  # so without this every provision in a pass costs a fetch and a subscription
  # lookup it did not need.
  defp sizing_account(%{account: %Account{id: id} = account, account_id: id}), do: {:ok, account}
  defp sizing_account(attrs), do: Accounts.get_account_by_id(attrs[:account_id], preload: [:subscriptions])

  # The claim the instance's volumes are about to be created at. Resolved here,
  # at the one moment it can change, and carried on the row from then on: the
  # bare-metal regions cannot expand a claim, so an instance keeps what it was
  # built with until the volumes are built again. It is the claim sizing
  # measures the account at, so an instance added beside running ones matches
  # them rather than the plan. A region that sizes every instance alike pins
  # nothing and keeps rendering its own claim. See `Tuist.Kura.Server`.
  defp storage_claim(account, %Regions{} = region) do
    if Regions.storage_governed?(region) do
      %{storage_claim_size: PlacerClaims.effective_claim_size(account)}
    else
      %{}
    end
  end

  # Servers created mid-rollout inherit their account's wave state (the
  # rollout's baseline tag until the wave completes, the target after)
  # instead of jumping straight to whatever tag the caller resolved. See
  # `Tuist.Kura.Rollouts.provisioning_image_tag/2`.
  defp inherit_rollout_image_tag(%{account_id: account_id, image_tag: image_tag} = attrs) when is_binary(image_tag) do
    %{attrs | image_tag: Rollouts.provisioning_image_tag(account_id, image_tag)}
  end

  defp inherit_rollout_image_tag(attrs), do: attrs

  defp validate_provisioner_node_ref(account, ref) do
    cond do
      not is_binary(ref) or ref == "" ->
        {:error, account_handle_error(account, "produced an empty Kubernetes resource name for Kura")}

      String.length(ref) > @provisioner_node_ref_max_length ->
        {:error,
         account_handle_error(
           account,
           "is too long for Kura in this region; shorten it so the generated Kubernetes resource name stays under #{@provisioner_node_ref_max_length} characters"
         )}

      not Regex.match?(@provisioner_node_ref_format, ref) ->
        {:error,
         account_handle_error(
           account,
           "must contain only letters, numbers, or hyphens so Kura can create Kubernetes resources"
         )}

      true ->
        claim_provisioner_node_ref(account, ref)
    end
  end

  # An instance name belongs to one account for good: telemetry binds a managed
  # pod's eviction and snapshot ids to the account by its instances' names
  # (`Tuist.Kura.Usage.bind_managed_event_ids/3`), and destroyed rows still
  # count there. Names are `kura-<tenant>-<cluster_id>`, so two tenants could
  # only meet through a cluster id ending in `-<another cluster id>`, which
  # the regions test rules out; this refuses one anyway. Both callers run in a
  # transaction, and the lock holds a concurrent claim of the same name by
  # another account until this one commits or rolls back.
  defp claim_provisioner_node_ref(%Account{id: account_id} = account, ref) do
    Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", ["kura_provisioner_node_ref:" <> ref])

    taken? =
      Repo.exists?(from(s in Server, where: s.provisioner_node_ref == ^ref and s.account_id != ^account_id))

    if taken? do
      {:error,
       account_handle_error(account, "produces a Kura instance name another account already uses; contact Tuist support")}
    else
      :ok
    end
  end

  defp account_handle_error(_account, message) do
    %Server{}
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.add_error(:account_handle, message)
  end

  defp create_server_transaction(attrs, region, account) do
    case Repo.transaction(fn ->
           attrs = Map.merge(attrs, locked_storage_claim(account, region))

           with :ok <- Admission.lock(region),
                :ok <- Admission.admit?(region, server_candidate(attrs, account)),
                {:ok, ref} <- region.provisioner.provision(account, region, server_stub(attrs)),
                :ok <- validate_provisioner_node_ref(account, ref),
                attrs = attrs |> Map.delete(:account) |> Map.put(:provisioner_node_ref, ref),
                {:ok, server} <- insert_server_record(attrs, region) do
             server
           else
             {:error, reason} -> Repo.rollback(reason)
           end
         end) do
      {:ok, server} ->
        broadcast_server(server, :created)
        {:ok, server}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp insert_server_record(attrs, region) do
    with {:ok, server} <- attrs |> Server.create_changeset() |> Repo.insert(),
         {:ok, _deployment} <- insert_initial_deployment(server, region, attrs[:image_tag]) do
      {:ok, Repo.preload(server, :deployments)}
    end
  end

  defp insert_initial_deployment(server, region, image_tag) do
    %{
      cluster_id: deployment_cluster_id(region),
      image_tag: image_tag,
      kura_server_id: server.id
    }
    |> Deployment.create_changeset()
    |> Repo.insert()
  end

  defp normalize_attrs(attrs) do
    Enum.reduce(attrs, %{}, fn {key, value}, acc ->
      case normalize_create_server_key(key) do
        nil -> acc
        normalized -> Map.put(acc, normalized, value)
      end
    end)
  end

  defp normalize_create_server_key(key) when is_atom(key) do
    if key in @create_server_atom_keys, do: key
  end

  defp normalize_create_server_key(key) when is_binary(key) do
    Map.get(@create_server_keys, key)
  end

  defp normalize_create_server_key(_), do: nil

  defp fetch_region(nil) do
    {:error, %Ecto.Changeset{errors: [region: {"can't be blank", []}]}}
  end

  defp fetch_region(region_id) do
    cond do
      region = Regions.available_region(region_id) ->
        {:ok, region}

      Regions.exists?(region_id) ->
        {:error, %Ecto.Changeset{errors: [region: {"is not available in this environment", []}]}}

      true ->
        {:error, %Ecto.Changeset{errors: [region: {"is not a registered region", []}]}}
    end
  end

  defp server_stub(_attrs), do: %Server{}

  defp server_candidate(attrs, account) do
    %Server{
      account: account,
      account_id: attrs[:account_id],
      move_phase: Map.get(attrs, :move_phase, :none),
      region: attrs[:region],
      status: :provisioning,
      storage_claim_size: attrs[:storage_claim_size]
    }
  end

  # The deployment row stored in `kura_deployments` carries `cluster_id`
  # as an audit field — which backing cluster an install or update
  # attempt actually targeted. Filled from the
  # region's provisioner_config so operators see something concrete (e.g.
  # "eu-1") instead of the abstract region ID.
  defp deployment_cluster_id(%Regions{provisioner_config: %{cluster_id: id}}), do: id
  defp deployment_cluster_id(%Regions{id: id}), do: id

  @doc """
  Returns the non-destroyed steady-state servers for an account, one per region,
  each with its deployment history preloaded newest-first so the UI can link
  straight to the latest deployment attempt.

  Only `move_phase == :none` rows are returned: a warm handoff's transient
  `:moving_in`/`:moving_out` instances are internal rebalancing, not something
  the account owns or acts on, so they never surface in the dashboard. Through a
  move the account keeps seeing exactly the one steady-state server for the
  region (the source until the target is promoted).
  """
  def list_servers_for_account(account_id) do
    deployments_query = from(d in Deployment, order_by: [desc: d.inserted_at, desc: d.id])

    Server
    |> where([s], s.account_id == ^account_id and s.status != :destroyed and s.move_phase == :none)
    |> order_by([s], asc: s.region)
    |> preload(deployments: ^deployments_query)
    |> Repo.all()
  end

  @doc """
  The regions of the account's live steady-state servers. The slim variant for
  hot paths — mesh heartbeats run this every minute per enrolled node and only
  need the region strings, not the ever-growing deployment-history preload.

  Archived rows are excluded even though they are not destroyed: they have no
  workload behind them, so advertising their region as a mesh peer would hand
  self-hosted nodes an address nothing answers on.
  """
  def server_regions_for_account(account_id) do
    account_id
    |> live_steady_state_servers_query()
    |> select([s], s.region)
    |> Repo.all()
  end

  @doc """
  The account's live steady-state servers without their deployment history:
  the same rows `server_regions_for_account/1` reduces to regions, for the
  mesh view that has to address each region's backing resource (the peer
  roles are read off the `KuraInstance` status, so it needs the
  `provisioner_node_ref` beside the region).
  """
  def mesh_servers_for_account(account_id) do
    account_id
    |> live_steady_state_servers_query()
    |> Repo.all()
  end

  defp live_steady_state_servers_query(account_id) do
    Server
    |> where([s], s.account_id == ^account_id and s.status not in [:destroyed, :archived] and s.move_phase == :none)
    |> order_by([s], asc: s.region)
  end

  @doc "Fetches a server scoped to the given account."
  def get_server(account_id, server_id) do
    Repo.get_by(Server, id: server_id, account_id: account_id)
  end

  @doc """
  Marks a server as `:active`, mirrors its URL into
  `account_cache_endpoints`, and broadcasts. The public endpoint is
  checked first so the CLI doesn't see the URL before external-dns has
  propagated and TLS is serving a valid certificate; the reconciler
  retries on the next tick while the endpoint is not ready.
  """
  def activate_server(%Server{region: region_id} = server, image_tag) when is_binary(image_tag) do
    case Regions.fetch(region_id) do
      {:ok, region} ->
        if Regions.private?(region) do
          activate_private_server(server, image_tag)
        else
          activate_public_server(server, image_tag)
        end

      {:error, _} ->
        {:error, {:unknown_region, region_id}}
    end
  end

  defp activate_public_server(%Server{} = server, image_tag) do
    with {:ok, account} <- Accounts.get_account_by_id(server.account_id),
         url when is_binary(url) <- Provisioner.public_url(account, server),
         :ok <- ensure_public_endpoint_ready(url),
         {:ok, server} <- activate_server_transaction(server, url, image_tag) do
      broadcast_server(server, :updated)
      {:ok, server}
    else
      {:error, reason} -> {:error, reason}
      reason -> {:error, reason}
    end
  end

  # Private (runner-cache) regions have no public endpoint, so the
  # control plane skips the public DNS + HTTPS `/up` probe used for
  # public regions. The reconciler only calls `activate_server/2` once
  # it has observed the backing workload report the desired image
  # (`current_image_tag == desired`), so that observation is the
  # readiness authority here. The URL is the in-cluster Service DNS
  # form built by `Provisioner.public_url/2`. We deliberately do *not*
  # mirror it into `account_cache_endpoints`: that table is what the
  # CLI resolves, and a developer machine can't reach the in-cluster
  # endpoint. Runner builds get the URL through
  # `runner_cache_endpoint_url/2` instead.
  defp activate_private_server(%Server{} = server, image_tag) do
    with {:ok, account} <- Accounts.get_account_by_id(server.account_id),
         {:ok, %{url: url, observed_at: observed_at}} <- private_server_url(account, server),
         {:ok, server} <- activate_private_server_transaction(server, url, image_tag, observed_at) do
      broadcast_server(server, :updated)
      {:ok, server}
    else
      {:error, reason} -> {:error, reason}
      reason -> {:error, reason}
    end
  end

  # Off-cluster runners use the endpoint observed by the controller. Gateway
  # regions wait for DNS, TLS and serving readiness.
  defp private_server_url(account, %Server{region: region_id} = server) do
    with {:ok, region} <- Regions.fetch(region_id) do
      if Regions.observed_private_endpoint?(region) do
        Provisioner.external_endpoint(server)
      else
        case Provisioner.public_url(account, server) do
          url when is_binary(url) -> {:ok, %{url: url, observed_at: now_truncated()}}
          {:error, reason} -> {:error, reason}
          other -> {:error, other}
        end
      end
    end
  end

  @doc """
  Refreshes an active private server's dispatch URL and readiness heartbeat.

  Gateway regions publish a stable hostname only after the controller observes
  the entrance ready. The controller's observation time is persisted unchanged.
  While the endpoint is unready, the last URL is retained; after the freshness window, new jobs
  fall back to the public cache. Running jobs keep the URL they already received.
  """
  def refresh_private_server_url(%Server{status: :active, region: region_id} = server) do
    with {:ok, region} <- Regions.fetch(region_id),
         true <- Regions.observed_private_endpoint?(region) do
      case Provisioner.external_endpoint(server) do
        {:ok, %{url: url, observed_at: observed_at} = endpoint} ->
          mark_private_endpoint_ready(server, url, observed_at, Map.get(endpoint, :entrances, %{}))

        {:error, :private_endpoint_not_ready} ->
          :ok

        {:error, reason} ->
          {:error, reason}
      end
    else
      false -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  def refresh_private_server_url(%Server{}), do: :ok

  # Endpoint observable: heartbeat the readiness clock. Rewrite the url +
  # broadcast only when it actually moved, so a steady-state node isn't
  # re-pushed to every open settings LiveView every tick.
  # Entrances heartbeat in the same write: an entrance missing from the
  # observation is dropped, and dispatch also ignores any that went stale.
  defp mark_private_endpoint_ready(%Server{url: url} = server, url, observed_at, entrances) do
    case server
         |> Server.observation_changeset(%{last_ready_at: observed_at, gateway_entrances: entrances})
         |> Repo.update() do
      {:ok, _server} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp mark_private_endpoint_ready(%Server{} = server, url, observed_at, entrances) do
    case server
         |> Server.observation_changeset(%{url: url, last_ready_at: observed_at, gateway_entrances: entrances})
         |> Repo.update() do
      {:ok, server} ->
        broadcast_server(server, :updated)
        :ok

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp activate_private_server_transaction(server, url, image_tag, observed_at) do
    Repo.transaction(fn ->
      case lock_server(server.id, server.account_id) do
        nil ->
          Repo.rollback(:not_found)

        %Server{status: :destroying} ->
          Repo.rollback(:server_destroying)

        %Server{status: :destroyed} ->
          Repo.rollback(:server_destroyed)

        # The archival sweep runs concurrently with the reconciler, so a server
        # can enter drain-pending after the deployment loop preloaded it as
        # active. Rejecting under the lock is what makes that preloaded check an
        # optimisation rather than the guard: without this, an activation would
        # publish the endpoint and flip the row back to `:active` behind the
        # lifecycle's back, leaving its drain clock set. Only
        # `Kura.cancel_drain/1` may return a draining instance to service.
        %Server{status: status} when status in [:drain_pending, :archived] ->
          Repo.rollback(:server_reclaimed)

        %Server{} = server ->
          {:ok, server} =
            server
            |> Server.observation_changeset(%{
              status: :active,
              url: url,
              current_image_tag: image_tag,
              observed_image_tag: image_tag,
              last_observed_at: now_truncated(),
              last_ready_at: observed_at
            })
            |> Repo.update()

          server
      end
    end)
  end

  # Staleness window for a private gateway's controller observation
  # (`last_ready_at`). Larger than the reconciler's 30s tick so one slow
  # tick can't flap dispatch; small enough that a `/ready`-503 node
  # degrades to the public cache within a couple of minutes instead of
  # timing out builds.
  @runner_cache_ready_staleness_seconds Regions.private_endpoint_staleness_seconds()

  @doc """
  In-cluster Kura URL a runner-as-a-service build on a fleet of the
  given platform should use, or `nil` when nothing serves it. A runner
  claiming at a rack site (`Tuist.Runners.Sites.claim_site/2`) takes only that
  site's private regions; any other runner takes only private regions with no
  site.

  Two tiers, best first: the account's active private (runner-cache)
  node in a region serving the platform, else the in-cluster Service
  DNS form of the managed instance the CLI itself would resolve. The
  fallback exists because runner pods cannot reach the public ingress
  at all: its host resolves to a cluster node IP, which Cilium
  classifies as `remote-node` and the runner egress policy's `ipBlock`
  rules never match. Auth is identical in both tiers (same Guardian
  JWT, same authorization, same `tenantID`).

  Whether the fleet can reach in-cluster URLs at all is the caller's
  gate (`Catalog.fleet_on_cluster_network?/1`).
  """
  def runner_cache_endpoint_url(account, platform, site \\ nil)

  def runner_cache_endpoint_url(%Account{} = account, platform, site) when platform in [:linux, :macos] do
    # A runner build resolving its cache endpoint is cache demand for the
    # account just as a developer machine's resolution is, and it is recorded
    # at the same boundary. The account's service-region instance is what the
    # demand keeps warm; the private runner-cache node this call may return is
    # a separate identity rule (`Tuist.Kura.RunnerCache`).
    Demand.record(account.id)

    private_runner_cache_url(account, platform, site) || gateway_entrance_url(account, platform, site) ||
      public_in_cluster_runner_cache_url(account, platform)
  end

  def runner_cache_endpoint_url(%Account{}, _platform, _site), do: nil

  @doc """
  The public alias of an account's selected internal cache, or nil when that
  instance has no public endpoint. Other mesh regions are not interchangeable:
  replication does not guarantee immediate reads of newly uploaded inputs.
  """
  def public_cache_endpoint_url(%Account{} = account, internal_url) when is_binary(internal_url) do
    account
    |> managed_cli_endpoint_servers()
    |> Enum.find_value(fn server ->
      if in_cluster_url(server, account) == internal_url, do: server.url
    end)
  end

  defp private_runner_cache_url(%Account{id: account_id}, platform, site) do
    # `available/0`, not `all/0`: if a private region is dropped from
    # `TUIST_KURA_AVAILABLE_REGIONS` the controller stops reconciling
    # it, and gating here too means dispatch stops handing out the now
    # un-reconciled region's stale `url` — config drift self-heals
    # instead of routing jobs to an endpoint that no longer exists.
    private_region_ids =
      Regions.available()
      |> Enum.filter(
        &(Regions.private?(&1) and Regions.serves_runner_platform?(&1, platform) and Regions.site(&1) == site)
      )
      |> Enum.map(& &1.id)

    if private_region_ids == [] do
      nil
    else
      # An observed private endpoint serves only while its heartbeat is
      # fresh: a `/ready`-503 node lets `last_ready_at` go stale and we
      # fail over to the public cache instead of routing builds at a dead
      # endpoint. Cluster-DNS private servers carry no heartbeat (their
      # in-cluster Service drops a not-ready pod from its endpoints), so
      # they serve whenever active.
      observed_endpoint_region_ids = observed_endpoint_region_ids(private_region_ids)
      ready_cutoff = DateTime.add(now_truncated(), -@runner_cache_ready_staleness_seconds, :second)

      # "At most one active private node per account" is a reconciler
      # invariant, not a DB constraint, so a race could leave two rows.
      # Fetch up to two: a duplicate is logged loudly (it's a real
      # regression) but dispatch still routes deterministically rather
      # than crashing the hot path — both rows are the same account's
      # valid caches, so either URL works.
      Server
      |> where([s], s.account_id == ^account_id and s.status == :active and s.region in ^private_region_ids)
      |> order_by([s], asc: s.region)
      |> limit(2)
      |> select([s], %{url: s.url, region: s.region, last_ready_at: s.last_ready_at})
      |> Repo.all()
      |> Enum.filter(&private_cache_serving?(&1, observed_endpoint_region_ids, ready_cutoff))
      |> Enum.map(& &1.url)
      |> route_private_cache_url(account_id)
    end
  end

  # A rack site with no serving node of the account's falls back to the
  # account's node at another site, through the entrance that site's node has
  # on this site's gateway (`gatewayEntrances` in the KuraInstance). The runner
  # still reaches only its own site's gateway, which proxies to the other site
  # over the cluster network. Both the node's own heartbeat and the entrance's
  # must be fresh: a dark site stops being handed out within the same window a
  # `/ready`-503 node does. The job keeps the URL it is given for its whole run.
  defp gateway_entrance_url(_account, _platform, site) when not is_binary(site), do: nil

  defp gateway_entrance_url(%Account{id: account_id}, platform, site) do
    region_ids =
      for region <- Regions.available(),
          Regions.private?(region) and Regions.observed_private_endpoint?(region) and
            Regions.serves_runner_platform?(region, platform) and Regions.site(region) not in [nil, site],
          do: region.id

    if region_ids == [] do
      nil
    else
      ready_cutoff = DateTime.add(now_truncated(), -@runner_cache_ready_staleness_seconds, :second)

      Server
      |> where([s], s.account_id == ^account_id and s.status == :active and s.region in ^region_ids)
      |> where([s], not is_nil(s.gateway_entrances) and s.last_ready_at >= ^ready_cutoff)
      |> order_by([s], asc: s.region)
      |> select([s], {s.region, s.gateway_entrances})
      |> Repo.all()
      |> Enum.find_value(fn {region, entrances} ->
        with %{"url" => url, "observed_at" => observed_at} when is_binary(url) <- entrances[site],
             {:ok, observed_at, _} <- DateTime.from_iso8601(observed_at),
             true <- DateTime.compare(observed_at, ready_cutoff) != :lt do
          Logger.info("kura: runner cache for site #{site} served from #{region}", account_id: account_id)
          url
        else
          _ -> nil
        end
      end)
    end
  end

  # Linux jobs use the existing public-region instance directly, preferring
  # EU-West. Enrolled OVH hosts carry this traffic over vRack for every account.
  # Preserve the selected primary and move identity; macOS routing is unchanged.
  defp public_in_cluster_runner_cache_url(%Account{} = account, :linux) do
    servers = managed_cli_endpoint_servers(account)

    server = Enum.find(servers, &(&1.region == Regions.linux_compute_region())) || List.first(servers)

    in_cluster_url(server, account)
  end

  defp public_in_cluster_runner_cache_url(%Account{}, _platform), do: nil

  # The same instances the CLI resolves, on the same predicate, so selection
  # cannot drift from it. Registered self-hosted nodes are deliberately not
  # among them: their hosts are external IPs the runner egress already reaches,
  # so staging one would override the CLI's own working selection.
  defp managed_cli_endpoint_servers(%Account{id: account_id}) do
    Server
    |> where([s], s.account_id == ^account_id and s.status == :active)
    |> where([s], s.region not in ^private_catalog_region_ids())
    |> order_by(asc: :region)
    |> Repo.all()
  end

  defp in_cluster_url(nil, _account), do: nil

  # The `Server.url` column holds the public URL for these rows, so the
  # in-cluster form is rendered fresh from the region's template.
  defp in_cluster_url(%Server{} = server, account) do
    case Provisioner.internal_url(account, server) do
      url when is_binary(url) and url != "" -> url
      _ -> nil
    end
  end

  defp observed_endpoint_region_ids(private_region_ids) do
    Enum.filter(private_region_ids, fn id ->
      case Regions.fetch(id) do
        {:ok, region} -> Regions.observed_private_endpoint?(region)
        _ -> false
      end
    end)
  end

  defp private_cache_serving?(%{region: region, last_ready_at: last_ready_at}, observed_endpoint_region_ids, ready_cutoff) do
    if region in observed_endpoint_region_ids do
      not is_nil(last_ready_at) and DateTime.compare(last_ready_at, ready_cutoff) != :lt
    else
      true
    end
  end

  defp route_private_cache_url([], _account_id), do: nil
  defp route_private_cache_url([url], _account_id), do: url

  defp route_private_cache_url([url | _] = urls, account_id) do
    Logger.error("kura: account has multiple active private cache nodes; routing to the first",
      account_id: account_id,
      urls: urls
    )

    url
  end

  defp ensure_public_endpoint_ready(url) when is_binary(url) do
    case URI.parse(url) do
      %URI{scheme: scheme, host: host} = uri when scheme in ["http", "https"] and is_binary(host) and host != "" ->
        with :ok <- ensure_public_host_resolves(host) do
          ensure_public_https_up(uri)
        end

      _ ->
        {:error, :public_url_invalid}
    end
  end

  # Asked of the zone's authoritative nameservers: activation asks from before
  # the record exists, and a caching resolver would hold that answer for the
  # zone's negative TTL. See `Tuist.DNS`.
  defp ensure_public_host_resolves(host) do
    case DNS.record_published(host) do
      :ok -> :ok
      {:error, reason} -> {:error, {:public_host_not_resolvable, host, reason}}
    end
  end

  defp ensure_public_https_up(%URI{scheme: "https", host: host} = uri) do
    url =
      uri
      |> Map.put(:path, "/up")
      |> Map.put(:query, nil)
      |> Map.put(:fragment, nil)
      |> URI.to_string()

    case Req.get(url,
           receive_timeout: @public_endpoint_timeout,
           connect_options: [timeout: @public_endpoint_timeout],
           retry: false
         ) do
      {:ok, %Req.Response{status: status}} when status in 200..299 ->
        :ok

      {:ok, %Req.Response{status: status}} ->
        {:error, {:public_endpoint_not_ready, host, {:http_status, status}}}

      {:error, reason} ->
        {:error, {:public_endpoint_not_ready, host, reason}}
    end
  end

  defp ensure_public_https_up(_uri), do: :ok

  defp activate_server_transaction(server, url, image_tag) do
    Repo.transaction(fn ->
      case lock_server(server.id, server.account_id) do
        nil ->
          Repo.rollback(:not_found)

        %Server{status: :destroying} ->
          Repo.rollback(:server_destroying)

        %Server{status: :destroyed} ->
          Repo.rollback(:server_destroyed)

        # The archival sweep runs concurrently with the reconciler, so a server
        # can enter drain-pending after the deployment loop preloaded it as
        # active. Rejecting under the lock is what makes that preloaded check an
        # optimisation rather than the guard: without this, an activation would
        # publish the endpoint and flip the row back to `:active` behind the
        # lifecycle's back, leaving its drain clock set. Only
        # `Kura.cancel_drain/1` may return a draining instance to service.
        %Server{status: status} when status in [:drain_pending, :archived] ->
          Repo.rollback(:server_reclaimed)

        %Server{} = server ->
          case server
               |> Server.observation_changeset(%{
                 status: :active,
                 url: url,
                 current_image_tag: image_tag,
                 observed_image_tag: image_tag,
                 last_observed_at: now_truncated()
               })
               |> Repo.update() do
            {:ok, server} -> server
            {:error, reason} -> Repo.rollback(reason)
          end
      end
    end)
  end

  @doc """
  Fast-path hint that the latest rollout attempt failed, so the UI
  reflects the failure within the same tick instead of waiting for the
  next projection. Not authoritative: `reconcile_observed_servers`
  re-derives `status` from observed cluster state every tick and will
  heal this back to `:active` once the backing resource recovers, so
  `:failed` is never a sticky terminal sink.
  """
  def fail_server(%Server{} = server) do
    case Repo.transaction(fn ->
           case lock_server(server.id, server.account_id) do
             nil ->
               Repo.rollback(:not_found)

             %Server{status: status} = server
             when status in [:destroying, :destroyed, :drain_pending, :archived] ->
               {:ignored, server}

             %Server{} = server ->
               {:ok, server} = server |> Server.status_changeset(%{status: :failed}) |> Repo.update()
               {:updated, server}
           end
         end) do
      {:ok, {:updated, server}} ->
        broadcast_server(server, :updated)
        {:ok, server}

      {:ok, {:ignored, server}} ->
        {:ok, server}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc "Stamps when the reconciler first saw a server's rendered public host move away from its stored `url`."
  def record_public_host_drift(%Server{} = server, %DateTime{} = observed_at) do
    server
    |> Server.public_host_drift_changeset(%{public_host_drift_observed_at: observed_at})
    |> Repo.update()
  end

  @doc "Clears a server's public-host drift clock. A no-op when none is set."
  def clear_public_host_drift(%Server{public_host_drift_observed_at: nil}), do: :ok

  def clear_public_host_drift(%Server{} = server) do
    case server
         |> Server.public_host_drift_changeset(%{public_host_drift_observed_at: nil})
         |> Repo.update() do
      {:ok, _server} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Records the replication roles the reconciler read off a server's backing
  `KuraInstance` (`status.peerRoles`). The mesh view publishes roles from
  this column rather than reading each region's apiserver on the request
  path, so `/peers` is a Postgres read again and one slow regional cluster
  can no longer push a node's peer-view fetch past its own request deadline.

  An empty list is a value, not a no-op: it is how a controller that has
  published no roles yet (or an instance whose pods went away) clears the
  ones a previous tick stored. No lock and no broadcast — the reconciler is
  the only writer and no view renders the column — and an unchanged list
  writes nothing, so a steady-state fleet costs one read per tick.
  """
  def record_peer_roles(%Server{} = server, roles) when is_list(roles) do
    server
    |> Server.peer_roles_changeset(%{peer_roles: roles})
    |> Repo.update()
  end

  @doc """
  Records the reconciler's observation of a server into Postgres: the
  derived `status` plus the observed-state columns. This is the only
  writer of the projection besides `activate_server/2` (which records
  the ready observation as part of activation).

  Intent is never overridden: a server the operator is destroying or
  has destroyed is left untouched so a stale observation can't resurrect
  it. `attrs` must include `:status` and `:last_observed_at`; it may
  include `:observed_image_tag` and `:observed_ready_at`.
  """
  def record_observation(%Server{} = server, attrs) when is_map(attrs) do
    case Repo.transaction(fn ->
           case lock_server(server.id, server.account_id) do
             nil ->
               Repo.rollback(:not_found)

             %Server{status: status} = server
             when status in [:destroying, :destroyed, :drain_pending, :archived] ->
               {:ignored, server}

             %Server{} = server ->
               {:ok, server} = server |> Server.observation_changeset(attrs) |> Repo.update()
               {:updated, server}
           end
         end) do
      {:ok, {:updated, server}} ->
        broadcast_server(server, :updated)
        {:ok, server}

      {:ok, {:ignored, server}} ->
        {:ok, server}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Schedules destruction. Marks the server `:destroying` and removes the
  cache-endpoint mirror immediately so the CLI stops resolving the URL.
  The cron reconciler deletes the backing Kubernetes resource and marks
  the row `:destroyed` once the resource disappears.
  """
  def destroy_server(%Server{} = server) do
    case Repo.transaction(fn ->
           case server |> Server.status_changeset(%{status: :destroying}) |> Repo.update() do
             {:ok, server} -> server
             {:error, reason} -> Repo.rollback(reason)
           end
         end) do
      {:ok, server} ->
        broadcast_server(server, :updated)
        {:ok, server}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Tears every server an account owns out of the cluster, synchronously.

  `destroy_server/1` only marks a server `:destroying` and leaves the cluster
  call to the reconciler's next tick. That split is safe for every caller whose
  rows outlive the tick, and unsafe for exactly one: account deletion cascades
  `kura_servers` away, so the rows the reconciler needs are gone before it
  runs and the workload is left with nothing that knows to reclaim it. An
  instance stranded that way is invisible to every reclaim path we have — the
  archival sweep reads lifecycle rows, and rollouts scope live servers — so it
  runs until someone deletes it by hand.

  Best-effort per server: a provisioner failure is logged and the rest still
  run, because a cluster that cannot be reached must not block the deletion.
  Anything missed that way is caught by the orphaned-instance reaper.
  """
  def destroy_servers_for_account(account_id) do
    Server
    |> where([s], s.account_id == ^account_id and s.status != :destroyed)
    |> Repo.all()
    |> Enum.each(&destroy_server_in_cluster/1)

    :ok
  end

  # `:destroyed` is reachable only from `:destroying`, so the row passes through
  # it first; marking a `:provisioning` or `:active` row destroyed directly is
  # rejected and would abort the account's remaining servers.
  defp destroy_server_in_cluster(%Server{} = server) do
    with {:ok, server} <- destroy_server(server),
         :ok <- Provisioner.destroy(server) do
      mark_destroyed(server)
      :ok
    else
      {:error, reason} ->
        Logger.warning("[Kura] destroy failed for server #{server.id} on account deletion: #{inspect(reason)}")

        :ok
    end
  end

  @doc """
  Enters drain-pending, and leaves the workload running so in-flight work
  finishes. Only an `:active` server is offered to the account, so the status
  change is what stops new cache traffic being routed here; teardown then waits
  out `drain_seconds/0` for what is already in flight.

  The server keeps its `url`, so cancelling the drain returns it to service
  without rediscovering it.
  """
  def begin_drain(%Server{status: :active} = server) do
    case Repo.transaction(fn ->
           server = lock_with_status(server, :active, :not_drainable)

           with {:ok, server} <-
                  server
                  |> Server.lifecycle_changeset(%{status: :drain_pending, drain_started_at: now_truncated()})
                  |> Repo.update(),
                :ok <- cancel_open_deployments(server) do
             server
           else
             {:error, reason} -> Repo.rollback(reason)
           end
         end) do
      {:ok, server} ->
        broadcast_server(server, :updated)
        {:ok, server}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def begin_drain(%Server{}), do: {:error, :not_drainable}

  # An open deployment outlives the status change unless it is closed here, and
  # the rollout fast path would keep driving it: activation would flip a
  # draining server back to `:active` behind the lifecycle's back, leaving its
  # drain clock set and its endpoint republished, and a re-apply would recreate
  # the backing resource teardown had just removed. Closing them in the same
  # transaction as the status change is what makes drain-pending a state no
  # rollout can act on. It also leaves the row with no open deployment, which
  # is the precondition a cold return checks.
  defp cancel_open_deployments(%Server{id: server_id}) do
    Deployment
    |> where([d], d.kura_server_id == ^server_id and d.status in [:pending, :running])
    |> Repo.all()
    |> Enum.reduce_while(:ok, fn deployment, :ok ->
      case mark_cancelled(deployment, "server entered drain-pending; skipping rollout") do
        {:ok, _deployment} -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  @doc """
  Cancels a drain and returns the instance to service: flips the status back to
  `:active`, which is what puts its endpoint back in front of the account.

  Only valid before teardown has been issued. Once the backing resource is
  being deleted there is nothing to return to, and the next cache demand cold
  provisions instead.
  """
  def cancel_drain(%Server{status: :drain_pending} = server) do
    with {:ok, server} <- cancel_drain_transaction(server) do
      broadcast_server(server, :updated)
      {:ok, server}
    end
  end

  def cancel_drain(%Server{}), do: {:error, :not_draining}

  defp cancel_drain_transaction(server) do
    Repo.transaction(fn ->
      server = lock_with_status(server, :drain_pending, :not_draining)

      case server |> Server.lifecycle_changeset(%{status: :active, drain_started_at: nil}) |> Repo.update() do
        {:ok, server} -> server
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  # The status on a preloaded struct is what was true when it was read. A
  # destroy committing between that read and this write would be silently
  # replaced by the stale lifecycle status — and for `cancel_drain/1` that
  # would republish the endpoint of a server being torn down. Locking the row
  # and re-reading its status is what makes the transition act on the server
  # as it is now, and is the same guard activation already uses.
  defp lock_with_status(%Server{} = server, expected_status, mismatch_reason) do
    case lock_server(server.id, server.account_id) do
      %Server{status: ^expected_status} = locked_server -> locked_server
      %Server{} -> Repo.rollback(mismatch_reason)
      nil -> Repo.rollback(:not_found)
    end
  end

  @doc """
  Marks a drained server archived once its backing resource is gone.

  Archival is not destruction: the row stays, still owning `(account,
  region)`, and `return_from_archive/2` is what the next cache demand runs on
  it. Every field describing a running instance is cleared, because an
  archived instance has no pod, no endpoint, and no local directory left to
  describe.
  """
  def archive_server(%Server{status: :drain_pending} = server) do
    case Repo.transaction(fn ->
           server = lock_with_status(server, :drain_pending, :not_archivable)

           case server
                |> Server.lifecycle_changeset(%{
                  status: :archived,
                  url: nil,
                  drain_started_at: nil,
                  current_image_tag: nil,
                  observed_image_tag: nil,
                  last_ready_at: nil
                })
                |> Repo.update() do
             {:ok, server} -> server
             {:error, reason} -> Repo.rollback(reason)
           end
         end) do
      {:ok, server} ->
        broadcast_server(server, :updated)
        {:ok, server}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def archive_server(%Server{}), do: {:error, :not_archivable}

  @doc """
  Cold-provisions an archived instance back into service on the same row.

  A returning account takes exactly the path a new one takes: a fresh
  deployment onto an empty directory, with no expectation of prior content.
  `current_image_tag` is cleared so the reconciler treats this as a first
  install rather than as drift against whatever the instance ran before it
  was archived.

  Teardown took the whole StatefulSet and its volumes with it, so this is also
  the one point in a served instance's life where its disk footprint can change:
  the account's claim is resolved again, so the returning instance matches the
  account's other instances, or takes its sized or plan claim when none of them
  holds volumes.
  """
  def return_from_archive(server, image_tag, account \\ nil)

  def return_from_archive(%Server{status: :archived} = server, image_tag, account) when is_binary(image_tag) do
    with {:ok, region} <- Regions.fetch(server.region),
         {:ok, account} <- sizing_account_for(server, account),
         {:ok, server} <- return_from_archive_transaction(server, region, account, image_tag) do
      server = Repo.preload(server, :deployments, force: true)
      broadcast_server(server, :updated)
      {:ok, server}
    end
  end

  def return_from_archive(%Server{}, _image_tag, _account), do: {:error, :not_archived}

  defp sizing_account_for(%Server{account_id: id}, %Account{id: id} = account), do: {:ok, account}

  defp sizing_account_for(%Server{account_id: id}, _account),
    do: Accounts.get_account_by_id(id, preload: [:subscriptions])

  defp return_from_archive_transaction(server, region, account, image_tag) do
    Repo.transaction(fn ->
      claim = locked_storage_claim(account, region)

      with :ok <- Admission.lock(region),
           %Server{status: :archived} = locked_server <- lock_server(server.id, server.account_id),
           :ok <- Admission.admit?(region, archived_server_candidate(locked_server, account, claim)),
           :ok <- ensure_no_open_deployment(locked_server.id),
           {:ok, locked_server} <-
             locked_server
             |> Server.lifecycle_changeset(Map.merge(claim, %{status: :provisioning, current_image_tag: nil, url: nil}))
             |> Repo.update(),
           {:ok, _deployment} <- insert_initial_deployment(locked_server, region, image_tag) do
        locked_server
      else
        %Server{} -> Repo.rollback(:not_archived)
        nil -> Repo.rollback(:not_found)
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp archived_server_candidate(server, account, claim) do
    %{
      server
      | account: account,
        status: :provisioning,
        storage_claim_size: Map.get(claim, :storage_claim_size, server.storage_claim_size)
    }
  end

  @doc """
  Whether the server has anything to replicate from: another live instance of
  the same account, or an enrolled self-hosted peer.

  A cold return has neither. Projecting `:replicating` onto an instance with
  no peers would leave it waiting on a catch-up that can never complete, so
  the reconciler consults this before surfacing that status.
  """
  def replication_source?(%Server{id: id, account_id: account_id} = server) do
    peer_server_exists?(id, account_id) or self_hosted_peer_exists?(server)
  end

  defp peer_server_exists?(id, account_id) do
    Server
    |> where([s], s.account_id == ^account_id and s.id != ^id)
    |> where([s], s.status in [:active, :replicating, :drain_pending])
    |> Repo.exists?()
  end

  defp self_hosted_peer_exists?(%Server{account_id: account_id}) do
    AccountCacheEndpoint
    |> where([e], e.account_id == ^account_id and e.technology == :kura_self_hosted_peer)
    |> where([e], is_nil(e.deactivated_at))
    |> Repo.exists?()
  end

  @doc """
  Retries a failed first-time deploy in place: flips the `Server` back
  to `:provisioning` and appends a fresh `Deployment` so the
  reconciler picks the retry up on its next tick.

  Only failed servers that never reached `:active` are eligible.
  Retrying a drift failure on a previously-active server would
  trample the cache endpoint that's still serving the old image,
  so the operator has to explicitly destroy those instead.

  The server row, ID, and `provisioner_node_ref` stay the same; the
  prior failed `Deployment` rows stay attached so the failure
  history is visible in /ops alongside the retry.
  """
  def retry_server(%Server{status: :failed, current_image_tag: nil} = server, image_tag) when is_binary(image_tag) do
    # A retry re-provisions from scratch, so it inherits the account's
    # rollout wave state exactly like a fresh server does in
    # `create_server/1`: the baseline tag until the account's wave
    # completes, the target after. Resolved here rather than at each call
    # site — the dashboard's Retry actions pass the configured runtime tag,
    # which during a paused rollout is the tag flagged suspect.
    image_tag = Rollouts.provisioning_image_tag(server.account_id, image_tag)

    with {:ok, region} <- Regions.fetch(server.region),
         {:ok, server} <- retry_server_transaction(server, region, image_tag) do
      server = Repo.preload(server, :deployments, force: true)
      broadcast_server(server, :updated)
      {:ok, server}
    end
  end

  def retry_server(%Server{}, _image_tag), do: {:error, :not_retryable}

  defp retry_server_transaction(server, region, image_tag) do
    Repo.transaction(fn ->
      locked_server = lock_retryable_server_or_rollback(server)

      with :ok <- ensure_no_open_deployment(locked_server.id),
           {:ok, locked_server} <-
             locked_server |> Server.status_changeset(%{status: :provisioning}) |> Repo.update(),
           {:ok, _deployment} <- insert_initial_deployment(locked_server, region, image_tag) do
        locked_server
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp lock_retryable_server_or_rollback(server) do
    case lock_server(server.id, server.account_id) do
      %Server{status: :failed, current_image_tag: nil} = locked_server -> locked_server
      %Server{} -> Repo.rollback(:not_retryable)
      nil -> Repo.rollback(:not_found)
    end
  end

  @doc """
  Starts a warm-handoff move of a steady-state server onto `target_node`, a box
  in the server's region.

  Provisions a second `:moving_in` instance pinned to the target box; it warms
  from the source over the account peer plane (same-account mesh discovery)
  while the source keeps serving. The reconciler promotes the target once it has
  caught up (`Tuist.Kura.Reconciler`): source `:none -> :moving_out`, target
  `:moving_in -> :none`, so the account's customer host flips to the target box
  with no cold-cache dip. The source then drains and is destroyed.

  Production builds keep this transition disabled until a stable account-region
  endpoint binding can switch customer traffic atomically. Test builds enable
  the transition machinery so its invariants remain covered. Once enabled,
  only steady-state (`:none`, `:active`) servers in a host-network (multi-box
  bare-metal) region can move; there is no move in a single-endpoint cloud
  region. Returns `{:ok, moving_in_server}` or `{:error, reason}`.
  """
  def move_server(%Server{status: :active, move_phase: :none, region: region_id} = source, target_node)
      when is_binary(target_node) and target_node != "" do
    if @warm_handoffs_enabled do
      do_move_server(source, region_id, target_node)
    else
      {:error, :stable_endpoint_binding_required}
    end
  end

  def move_server(%Server{}, _target_node), do: {:error, :not_movable}

  defp do_move_server(source, region_id, target_node) do
    with {:ok, region} <- Regions.fetch(region_id),
         :ok <- ensure_movable_region(region),
         {:ok, account} <- Accounts.get_account_by_id(source.account_id),
         :ok <- ensure_no_move_in_progress(source) do
      insert_move_target(source, region, account, target_node)
    end
  end

  # Moves only apply to multi-box bare-metal (host-network) regions; a cloud LB
  # region is a single logical endpoint with nothing to move between.
  defp ensure_movable_region(%Regions{provisioner_config: %{gateway: :host_network}}), do: :ok
  defp ensure_movable_region(%Regions{}), do: {:error, :region_not_movable}

  defp ensure_no_move_in_progress(%Server{account_id: account_id, region: region}) do
    in_progress? =
      Server
      |> where([s], s.account_id == ^account_id and s.region == ^region)
      |> where([s], s.move_phase != :none and s.status != :destroyed)
      |> Repo.exists?()

    if in_progress?, do: {:error, :move_in_progress}, else: :ok
  end

  # The target instance name ping-pongs between the region's deterministic base
  # name and a `-m` suffix, so the customer host's backing instance alternates
  # across successive moves without the name growing unbounded.
  defp move_target_ref(account, region, %Server{provisioner_node_ref: current}) do
    case region.provisioner.provision(account, region, %Server{}) do
      {:ok, base} -> {:ok, if(current == base, do: base <> "-m", else: base)}
      {:error, reason} -> {:error, reason}
    end
  end

  # The target carves its own volumes on the destination box, so its claim is
  # resolved like any new instance's rather than copied from the source. The
  # source still holds volumes and counts among the account's pins, so a move
  # between boxes never builds the target below what the account runs at.
  defp insert_move_target(%Server{} = source, region, account, target_node) do
    attrs = %{
      account_id: source.account_id,
      region: source.region,
      move_phase: :moving_in,
      target_node: target_node
    }

    case Repo.transaction(fn ->
           attrs = Map.merge(attrs, locked_storage_claim(account, region))

           with :ok <- Admission.lock(region),
                :ok <- Admission.admit?(region, server_candidate(attrs, account)),
                {:ok, ref} <- move_target_ref(account, region, source),
                :ok <- validate_provisioner_node_ref(account, ref),
                attrs = Map.put(attrs, :provisioner_node_ref, ref),
                {:ok, target} <- attrs |> Server.create_changeset() |> Repo.insert(),
                {:ok, _deployment} <- insert_initial_deployment(target, region, source.current_image_tag) do
             Repo.preload(target, :deployments)
           else
             {:error, reason} -> Repo.rollback(reason)
           end
         end) do
      {:ok, target} ->
        broadcast_server(target, :created)
        {:ok, target}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Promotes a caught-up `:moving_in` target so the account's customer host moves
  to it: the source drops the host (`:none -> :moving_out`) and the target gains
  it (`:moving_in -> :none`).

  Both ownership manifests are submitted first, rendered at the phases they will
  hold, and the Postgres phase swap is committed only after both submissions are
  accepted. Submission is not cluster convergence: the controllers can observe
  the two resources in either order. The target is submitted first so the source
  is never asked to relinquish publication before target intent exists. The peer
  demultiplexer tolerates the possible overlap while the controllers converge.

  A failed submission leaves the database phases untouched, so the reconciler
  retries on the next tick. A crash between submission and the phase swap is
  likewise retried from the durable `:moving_in` row. This is idempotent
  containment, not an atomic public-endpoint cutover; strict ownership will move
  to a stable account-region endpoint resource.
  Production builds return `{:error, :stable_endpoint_binding_required}` before
  changing either manifest. Reconciler-only.
  """
  def promote_move(%Server{move_phase: :moving_in, region: region_id} = target) do
    if @warm_handoffs_enabled do
      do_promote_move(target, region_id)
    else
      {:error, :stable_endpoint_binding_required}
    end
  end

  def promote_move(%Server{}), do: {:error, :not_moving_in}

  defp do_promote_move(target, region_id) do
    with {:ok, region} <- Regions.fetch(region_id),
         {:ok, account} <- Accounts.get_account_by_id(target.account_id),
         %Server{} = source <- move_source_for(target),
         :ok <- apply_manifest(%{target | move_phase: :none, account: account}, region),
         :ok <- apply_manifest(%{source | move_phase: :moving_out, account: account}, region),
         {:ok, {promoted, demoted}} <- swap_move_phases(source, target) do
      broadcast_server(promoted, :updated)
      broadcast_server(demoted, :updated)
      {:ok, promoted}
    else
      nil -> {:error, :move_source_not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  defp swap_move_phases(source, target) do
    Repo.transaction(fn ->
      with {:ok, demoted} <- source |> Server.move_changeset(%{move_phase: :moving_out}) |> Repo.update(),
           {:ok, promoted} <- target |> Server.move_changeset(%{move_phase: :none}) |> Repo.update() do
        {promoted, demoted}
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp move_source_for(%Server{account_id: account_id, region: region}) do
    Server
    |> where([s], s.account_id == ^account_id and s.region == ^region)
    |> where([s], s.move_phase == :none and s.status != :destroyed)
    |> Repo.one()
  end

  defp apply_manifest(%Server{current_image_tag: image_tag} = server, region) do
    image_tag = image_tag || latest_deployment_image(server)

    Provisioner.rollout(server, %{image_tag: image_tag, account: server.account, server: server, region: region})
  end

  defp latest_deployment_image(%Server{id: server_id}) do
    Deployment
    |> where([d], d.kura_server_id == ^server_id)
    |> order_by([d], desc: d.inserted_at, desc: d.id)
    |> limit(1)
    |> select([d], d.image_tag)
    |> Repo.one()
  end

  @doc "Marks a server as `:destroyed` after the reconciler observes teardown."
  def mark_destroyed(%Server{} = server) do
    {:ok, server} =
      server |> Server.status_changeset(%{status: :destroyed, url: nil}) |> Repo.update()

    broadcast_server(server, :destroyed)
    {:ok, server}
  end

  # A public-region instance the account exists to be served by, that the CLI
  # cannot currently be handed. `:drain_pending`, `:archived`, `:destroying`
  # and `:destroyed` are deliberate and excluded; these three are an instance
  # that should be serving and is not.
  @unroutable_statuses [:provisioning, :replicating, :failed]

  @doc """
  Counts, per region, the instances in `region_ids` that exist but cannot be
  resolved by the CLI.

  Resolution reads `kura_servers` directly, so an instance is offered to its
  account the moment it is `:active` and there is no separate publication step
  to fall behind. What remains is an instance that never gets there: the
  account holds an allocation, builds against the legacy cache lane, and
  nothing errors. Provisioning passes through here for a minute or two, so this
  is a signal about how long a count persists rather than about any single
  sample.
  """
  def unroutable_instance_counts(region_ids) do
    Server
    |> where([s], s.status in ^@unroutable_statuses and s.region in ^region_ids)
    |> group_by([s], s.region)
    |> select([s], {s.region, count(s.id)})
    |> Repo.all()
    |> Map.new()
  end

  @open_deployment_statuses [:pending, :running]

  @doc """
  Counts, per region, the instances whose provisioning attempt has run past
  `provisioning_stall_seconds/0` without producing a routable endpoint.

  The subset of `unroutable_instance_counts/1` that is actually wrong. That
  count includes every instance still starting, so it is only readable as "how
  long did it persist"; this one excludes them by construction, because a
  healthy attempt closes its deployment in about two minutes and leaves. A
  fleet with nothing stuck reads zero, which is what makes it alertable on the
  value rather than on the duration.

  Counting the deployment rather than the server status is deliberate: it
  covers a stall in any of the non-serving states, `:replicating` included,
  without depending on which one the projection last derived.
  """
  def stalled_instance_counts(region_ids) do
    cutoff = DateTime.add(DateTime.utc_now(), -@provisioning_stall_seconds, :second)

    Server
    |> join(:inner, [s], d in Deployment, on: d.kura_server_id == s.id)
    |> where([s, d], s.status in ^@unroutable_statuses and s.region in ^region_ids)
    |> where([_s, d], d.status in ^@open_deployment_statuses and d.inserted_at <= ^cutoff)
    |> group_by([s], s.region)
    |> select([s], {s.region, count(s.id, :distinct)})
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  The 90th percentile, in seconds, of how long the new instances that started
  serving in the last `window_seconds` took, and how many there were. `nil`
  percentile with a zero count when there were none.

  A new instance is one whose deployment is the first its server has had since
  the account-region last returned from archive, which is a first provision or
  a cold return. Every later deployment is a rollout of an instance that was
  already serving, and a fleet rollout outnumbers new instances by an order of
  magnitude, so counting those would measure the rollout gate instead.

  "First" is the first deployment that *succeeded*, not the first row. A
  runtime image bump landing while an instance is still coming up supersedes
  the open deployment and schedules a second one (`schedule_runtime_rollout/0`,
  `@version_rollout_statuses` includes `:provisioning`), and that second
  deployment is the one that brings the instance into service. Disqualifying it
  on the existence of the superseded row would drop the instance from the
  measurement entirely, and it would drop it one-directionally: only instances
  that were coming up during a rollout, which is itself a reason a cold start
  is slow. The percentile would be pulled down exactly where a regression shows.

  A deployment from before the last return belongs to the instance that was
  archived, so it is never a new instance, even when it finished inside the
  window. The return is compared against with a minute of slack because
  `last_returned_at` is stamped after the return's deployment is inserted and
  truncated to the second, so the two can straddle a second boundary. Nothing
  else is deployed in that minute: an archived server is outside every rollout.

  Read from `kura_deployments` rather than from the `time_to_ready`
  distribution, which is per pod and only holds what the pod that activated the
  instance scraped.
  """
  def new_instance_readiness(window_seconds) do
    since = DateTime.add(DateTime.utc_now(), -window_seconds, :second)

    earlier_deployment =
      from(e in Deployment,
        where: e.kura_server_id == parent_as(:deployment).kura_server_id,
        where: e.status == :succeeded,
        where: e.inserted_at < parent_as(:deployment).inserted_at,
        where:
          is_nil(parent_as(:lifecycle).last_returned_at) or
            e.inserted_at >= fragment("? - interval '1 minute'", parent_as(:lifecycle).last_returned_at),
        select: 1
      )

    from(d in Deployment, as: :deployment)
    |> join(:inner, [d], s in Server, on: s.id == d.kura_server_id)
    |> join(:inner, [_d, s], l in AccountRegionLifecycle,
      as: :lifecycle,
      on: l.account_id == s.account_id and l.service_region == s.region
    )
    |> where([d], d.status == :succeeded and not is_nil(d.finished_at) and d.finished_at >= ^since)
    |> where(
      [d, _s, l],
      is_nil(l.last_returned_at) or d.inserted_at >= fragment("? - interval '1 minute'", l.last_returned_at)
    )
    |> where(not exists(earlier_deployment))
    |> select([d], %{
      count: count(d.id),
      p90_seconds:
        fragment(
          "percentile_cont(0.9) WITHIN GROUP (ORDER BY EXTRACT(EPOCH FROM (? - ?)))",
          d.finished_at,
          d.inserted_at
        )
    })
    |> Repo.one()
  end

  defp lock_server(id, account_id) do
    Server
    |> where([s], s.id == ^id and s.account_id == ^account_id)
    |> lock("FOR UPDATE")
    |> Repo.one()
  end

  # Resolving the claim and writing the row it goes on have to be one step
  # against a concurrent override, so the resolution happens here, inside the
  # caller's transaction, behind a lock on the account.
  #
  # Shared rather than exclusive because these paths do not contend with each
  # other, only with the override write, which takes the exclusive side. Both
  # take the account before touching `kura_servers`, so the order is the same in
  # either direction and they queue rather than deadlock.
  defp locked_storage_claim(account, region) do
    Account
    |> where([a], a.id == ^account.id)
    |> lock("FOR SHARE")
    |> Repo.one()

    storage_claim(account, region)
  end

  defp lock_account(account_id) do
    Account
    |> where([a], a.id == ^account_id)
    |> lock("FOR UPDATE")
    |> Repo.one()
  end

  ## Deployments

  @doc """
  Inserts a `Deployment` record for the reconciler to apply. Pass
  `rollout_id:` to attribute the deployment to the rollout that minted it
  (see `Tuist.Kura.Rollouts`).
  """
  def create_deployment(%Server{} = server, image_tag, opts \\ []) when is_binary(image_tag) do
    with {:ok, region} <- Regions.fetch(server.region) do
      # No `Repo.rollback/1` on the expected error paths, unlike the other
      # deployment writers here. Callers run this inside a transaction of
      # their own — `Tuist.Kura.Rollouts` mints deployments while holding
      # the rollout row lock — and a nested rollback is not isolated: it
      # aborts the outer transaction, so the caller's `{:error, reason}`
      # arm never runs and its next statement raises, taking the rest of
      # the reconcile tick with it. Nothing is written before the guards,
      # so returning the error leaves the caller's transaction intact and
      # releases the row lock when it commits.
      case Repo.transaction(fn -> insert_locked_deployment(server, region, image_tag, opts) end) do
        {:ok, inner} -> inner
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp insert_locked_deployment(server, region, image_tag, opts) do
    with %Server{} = locked_server <- lock_server(server.id, server.account_id),
         :ok <- ensure_no_open_deployment(locked_server.id) do
      insert_deployment(locked_server, region, image_tag, opts)
    else
      nil -> {:error, :not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  defp schedule_version_deployment(%Server{} = server, image_tag) do
    with {:ok, region} <- Regions.fetch(server.region) do
      Repo.transaction(fn ->
        server
        |> lock_server_or_rollback()
        |> insert_scheduled_deployment(region, image_tag)
      end)
    end
  end

  defp lock_server_or_rollback(server) do
    case lock_server(server.id, server.account_id) do
      %Server{} = locked_server -> locked_server
      nil -> Repo.rollback(:not_found)
    end
  end

  defp insert_scheduled_deployment(server, region, image_tag) do
    if deployment_for_image_exists?(server.id, image_tag) do
      nil
    else
      with :ok <- supersede_open_deployments(server.id, image_tag),
           {:ok, deployment} <- insert_deployment(server, region, image_tag) do
        deployment
      else
        {:error, %Ecto.Changeset{} = changeset} ->
          rollback_unless_open_deployment_conflict(changeset)

        {:error, reason} ->
          Repo.rollback(reason)
      end
    end
  end

  defp rollback_unless_open_deployment_conflict(changeset) do
    if open_deployment_conflict?(changeset), do: nil, else: Repo.rollback(changeset)
  end

  # Same rule as `servers_needing_version_query/1`: a cancelled deployment never
  # ran, so it does not count as the image having been scheduled.
  defp deployment_for_image_exists?(server_id, image_tag) do
    Repo.exists?(
      from(d in Deployment,
        where: d.kura_server_id == ^server_id and d.image_tag == ^image_tag and d.status != :cancelled
      )
    )
  end

  defp supersede_open_deployments(server_id, image_tag) do
    Deployment
    |> where([d], d.kura_server_id == ^server_id and d.status in [:pending, :running])
    |> Repo.all()
    |> Enum.reduce_while(:ok, fn deployment, :ok ->
      case mark_superseded(deployment, "superseded by Kura image #{image_tag}") do
        {:ok, _deployment} -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp open_deployment_conflict?(changeset) do
    Enum.any?(changeset.errors, fn
      {:kura_server_id, {_message, metadata}} ->
        metadata[:constraint] == :unique and
          metadata[:constraint_name] == "kura_deployments_one_open_per_server_index"

      _error ->
        false
    end)
  end

  defp insert_deployment(%Server{} = server, region, image_tag, opts \\ []) do
    %{
      cluster_id: deployment_cluster_id(region),
      image_tag: image_tag,
      kura_server_id: server.id,
      kura_rollout_id: opts[:rollout_id]
    }
    |> Deployment.create_changeset()
    |> Repo.insert()
  end

  defp open_deployment_exists?(server_id) do
    Repo.exists?(
      from(d in Deployment,
        where: d.kura_server_id == ^server_id and d.status in [:pending, :running]
      )
    )
  end

  defp ensure_no_open_deployment(server_id) do
    if open_deployment_exists?(server_id), do: {:error, :deployment_in_progress}, else: :ok
  end

  @doc "Returns deployment records for the account, newest first."
  def list_deployments_for_account(account_id, limit \\ 50) do
    Deployment
    |> join(:inner, [d], s in assoc(d, :kura_server))
    |> where([_d, s], s.account_id == ^account_id)
    |> order_by([d], desc: d.inserted_at, desc: d.id)
    |> limit(^limit)
    |> Repo.all()
  end

  @doc "Fetches a deployment record, scoped so URLs cannot enumerate."
  def get_deployment(account_id, deployment_id) do
    deployment =
      Deployment
      |> join(:inner, [d], s in assoc(d, :kura_server))
      |> where([d, s], d.id == ^deployment_id and s.account_id == ^account_id)
      |> preload([_d, s], kura_server: s)
      |> Repo.one()

    case deployment do
      nil -> {:error, :not_found}
      deployment -> {:ok, deployment}
    end
  end

  @doc "Marks a deployment record as running and stamps the start time."
  def mark_running(%Deployment{} = deployment) do
    update_deployment_status(deployment, %{
      status: :running,
      started_at: now_truncated()
    })
  end

  @doc "Marks a deployment record as succeeded."
  def mark_succeeded(%Deployment{} = deployment) do
    update_deployment_status(deployment, %{
      status: :succeeded,
      error_message: nil,
      finished_at: now_truncated()
    })
  end

  @doc "Marks a deployment record as failed."
  def mark_failed(%Deployment{} = deployment, message) when is_binary(message) do
    update_deployment_status(deployment, %{
      status: :failed,
      error_message: message,
      finished_at: now_truncated()
    })
  end

  @doc "Marks a deployment record as cancelled before the provisioner runs."
  def mark_cancelled(%Deployment{} = deployment, message) when is_binary(message) do
    update_deployment_status(deployment, %{
      status: :cancelled,
      error_message: message,
      finished_at: now_truncated()
    })
  end

  @doc "Marks an open deployment as superseded by a newer runtime image."
  def mark_superseded(%Deployment{} = deployment, message) when is_binary(message) do
    update_deployment_status(deployment, %{
      status: :superseded,
      error_message: message,
      finished_at: now_truncated()
    })
  end

  # Validates the transition against the row as it is now, not the caller's
  # copy: the reconciler holds a deployment across Kubernetes calls, and a
  # drain or a newer image may have closed it in between. A closed row stays
  # closed: closing it again keeps the first outcome, and reopening it fails.
  # A row deleted in between, with its server, is treated the same way:
  # closing it is a no-op, and reopening it fails with `:not_found`.
  defp update_deployment_status(deployment, %{status: status} = attrs) do
    Repo.transaction(fn ->
      case Repo.one(from(d in Deployment, where: d.id == ^deployment.id, lock: "FOR UPDATE")) do
        nil ->
          if status in @open_deployment_statuses, do: Repo.rollback(:not_found), else: deployment

        current ->
          transition_stored_deployment(current, attrs)
      end
    end)
  end

  defp transition_stored_deployment(current, %{status: status} = attrs) do
    if current.status == status or
         (current.status not in @open_deployment_statuses and status not in @open_deployment_statuses) do
      current
    else
      case current |> Deployment.status_changeset(attrs) |> Repo.update() do
        {:ok, updated} -> updated
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end
  end

  defp now_truncated, do: DateTime.truncate(DateTime.utc_now(), :second)

  ## PubSub

  @doc """
  Subscribe the calling process to server lifecycle events for an
  account. Messages arrive as
  `{:kura_server, :created | :updated | :destroyed, %Server{}}`.
  """
  def subscribe_to_account(account_id) do
    PubSub.subscribe(@pubsub, account_topic(account_id))
  end

  defp broadcast_server(%Server{account_id: account_id} = server, event) do
    PubSub.broadcast(@pubsub, account_topic(account_id), {:kura_server, event, server})
  end

  defp account_topic(account_id), do: "kura:account:#{account_id}"

  ## Region catalog (re-exported)

  defdelegate regions, to: Regions, as: :all
  defdelegate region(id), to: Regions, as: :get
  defdelegate egress_governed_region?(region), to: Regions, as: :egress_governed?
end
