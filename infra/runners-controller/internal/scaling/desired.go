// Package scaling holds the autoscaler's pure-policy helpers and
// the HTTP client that fetches load signals from the Tuist server.
//
// The split keeps `DesiredReplicas` table-testable without spinning
// up an HTTP server in unit tests; the reconciler composes the
// HTTP client + pure computation.
package scaling

// Signals is the body returned by the Tuist server's
// /api/internal/runners/desired_replicas endpoint. The server is
// the source of these signals; this package is the policy
// engine that combines them with per-pool knobs.
type Signals struct {
	Fleet                 string `json:"fleet"`
	Claimed               int32  `json:"claimed"`
	Occupied              int32  `json:"occupied"`
	Queued                int32  `json:"queued"`
	Withheld              int32  `json:"withheld"`
	P95ConcurrentLastHour int32  `json:"p95_concurrent_last_hour"`
	// LearnedWarmFloor is the burst the pool's jobs arrive in (the 90th
	// percentile of jobs enqueued within 30 s of each other over two
	// weeks), or 0 when the pool had no job in the last day. An older
	// server omits it and it decodes as 0.
	LearnedWarmFloor int32 `json:"learned_warm_floor"`
	// HoursWithJobs is how many hours of the last two weeks had one of the
	// pool's jobs, or 0 when the pool had no job in the last day. The
	// floors of pools not in use are funded most used first. An older
	// server omits it and it decodes as 0, which leaves recency to decide.
	HoursWithJobs int32 `json:"hours_with_jobs"`
	// ColdJobs is how many of the pool's jobs of the last two weeks arrived
	// with another of its jobs in the 30 s before them: the jobs one warm
	// runner does not cover, which boot cold unless the learned floor above
	// it is funded. 0 when the pool had no job in the last day. Warm floors
	// are funded most cold jobs first. An older server omits it and it
	// decodes as 0, which leaves HoursWithJobs to decide, as before.
	ColdJobs int32 `json:"cold_jobs"`
	// RemoteExecutionFloorSlots is the remote execution floor the server
	// learned from the first wave of the accounts' recent builds, in VM
	// slots, or 0 when no account started a build in the last 30 minutes.
	// Fleet-wide: every pool gets the same value. An older server omits it
	// and it decodes as 0, which leaves the fixed floor.
	RemoteExecutionFloorSlots int32 `json:"remote_execution_floor_slots"`
	// PreferredNodes holds one Node per oldest queued job, in queue order: a
	// host that holds the custom cache volumes the job is predicted to attach
	// and has cache disk room for them. A Node repeats once per job it fits.
	PreferredNodes []string `json:"preferred_nodes,omitempty"`
	// RecentPreferredNodes supplies bounded recent-demand placement for macOS
	// warm spares only when there are no queued candidates. Older servers omit
	// it, leaving the existing golden-only placement unchanged.
	RecentPreferredNodes []string `json:"recent_preferred_nodes,omitempty"`
	// Images is an image pool's dispatchable queued jobs counted by the
	// account image they run, oldest job first. Other pools omit it.
	Images []ImageDemand `json:"images,omitempty"`
}

// ImageDemand is how many dispatchable jobs of an image pool run Image.
type ImageDemand struct {
	Image  string `json:"image"`
	Queued int32  `json:"queued"`
}

// CurrentOccupancy returns the server's complete capacity-held signal.
// During a rolling deployment, an older server omits Occupied and it
// decodes as zero, so Claimed remains the safe fallback. The max also
// protects against a read racing between the server's two source queries.
func (s Signals) CurrentOccupancy() int32 {
	if s.Occupied > s.Claimed {
		return s.Occupied
	}
	return s.Claimed
}

// BlockedDemand is the single warm Pod a pool is owed when it has queued
// work the server withheld from `Queued` because the owning account is at
// its concurrency limit.
//
// The server withholds that work on purpose: sizing on raw queue depth
// provisions Pods for jobs dispatch will refuse, and those Pods then idle
// on hosts that pools with claimable work cannot get. But withholding all
// of it reports `Load == 0`, so a pool whose only work is blocked looks
// idle and competes solely in the discretionary tiers. On a saturated
// fleet those tiers are empty, so it never gets a Pod — and without a Pod
// polling dispatch it cannot claim the instant headroom frees, while
// siblings with warm Pods take it within seconds. That is a livelock, and
// it does not self-heal.
//
// One Pod is the whole fix: it is enough to enter the race for freed
// headroom, and it enters tier 1 of AllocateCompute, which is granted even
// past capacity. Sizing for the full withheld count instead would recreate
// exactly the idle-Pod squatting the withholding exists to prevent, which
// is why this saturates at 1 rather than scaling with `Withheld`.
//
// During a rolling deployment an older server omits Withheld, it decodes
// as zero, and this returns zero — Load is then byte-for-byte today's.
func (s Signals) BlockedDemand() int32 {
	if s.Withheld > 0 {
		return 1
	}
	return 0
}

// Load is capacity currently held, plus work that can be dispatched now,
// plus one Pod for work that is real but currently unservable.
func (s Signals) Load() int32 {
	return s.CurrentOccupancy() + s.Queued + s.BlockedDemand()
}

// InUse reports dispatchable/occupied work or a session in the last hour.
// Withheld-only work keeps its tier-1 contender, not priority warm spare.
func (s Signals) InUse() bool {
	return s.CurrentOccupancy()+s.Queued > 0 || s.P95ConcurrentLastHour > 0
}

// PolicyKnobs are the per-pool autoscaling parameters from the
// RunnerPool CRD's `spec.autoscaling` block.
type PolicyKnobs struct {
	MinWarmPoolFloor        int32
	MaxLearnedWarmPoolFloor int32
	MinLearnedWarmPoolFloor int32
	MaxReplicas             int32
	// IgnoreRecentPeak is `!autoscaling.holdRecentPeak`, inverted so the
	// zero value keeps the default.
	IgnoreRecentPeak bool
	// HoldLearnedSpare keeps the whole learned spare on a quiet pool: the
	// pool had work within `learnedSpareHoldMinutes`, or the time is inside
	// its daily `learnedSpareFromHourUTC`..`learnedSpareUntilHourUTC`.
	HoldLearnedSpare bool
}

// LearnedSpare is the idle runners the pool keeps above its load for the
// next burst: the server's learned floor, capped by the pool's
// `maxLearnedWarmPoolFloor`.
//
// The whole burst is kept only while the pool is in use (`InUse`: work now
// or a job in the last hour). A quiet pool keeps one: the server learns the
// floor for any pool with a job in the last day, so a pool that ran one
// fan-out held its burst for the next 24 hours. On 2026-11-27 that was 8
// runners on 26.3 (no job after 21:56 the day before), 7 on 27.0 and, from
// 23:00, 7 on 27.2 with macOS 27, about half the 46-seat rack, while the
// warm runners of 26.0.1 and 26.5, pools with a job every few hours, sat
// Pending for six to nine hours. A burst on a quiet pool now boots cold
// past its first runner, on seats left free rather than ones preemption has
// to retire first.
//
// While the pool is in use the spare is at least `minLearnedWarmPoolFloor`.
// The learned value is a 90th percentile over every account's jobs on the
// pool, so one account's larger fan-outs fall in the 10% it leaves cold: on
// bundle-27's 16 vCPU pool N26's 6-job fan-outs were 35 of 308 jobs, the
// pool learned 4, and half of N26's jobs from 2026-12-01 to 12-03 waited
// over 10 s for a whole host each. A pool the server learned nothing for
// (no job in the last day, or no account that can claim) keeps none.
//
// `HoldLearnedSpare` counts the pool as in use past that hour. On the Linux
// 16 vCPU 64 GB pool one account's 5-job bursts come one to four hours apart:
// the 20:12 burst on 2026-12-05, 180 minutes after the pool's previous job,
// found 2 warm runners and its last jobs waited 42 and 135 s.
func LearnedSpare(s Signals, k PolicyKnobs) int32 {
	inUse := s.InUse() || k.HoldLearnedSpare
	spare := s.LearnedWarmFloor
	if spare > 0 && spare < k.MinLearnedWarmPoolFloor && inUse {
		spare = k.MinLearnedWarmPoolFloor
	}
	if spare > k.MaxLearnedWarmPoolFloor {
		spare = k.MaxLearnedWarmPoolFloor
	}
	if spare > 1 && !inUse {
		spare = 1
	}
	if spare < 0 {
		return 0
	}
	return spare
}

// WarmFloor is the pool's floor tier for the compute allocator: the
// replicas it keeps before any p95 headroom. That is `minWarmPoolFloor`,
// or load plus the learned spare when that is higher.
func WarmFloor(s Signals, k PolicyKnobs) int32 {
	floor := k.MinWarmPoolFloor
	if spare := LearnedSpare(s, k); spare > 0 && s.Load()+spare > floor {
		floor = s.Load() + spare
	}
	return floor
}

// DesiredReplicas computes the autoscaler's target replica count
// from server signals and CRD knobs:
//
//	desired  = max(max(Load, P95ConcurrentLastHour) + MinWarmPoolFloor,
//	               Load + LearnedSpare)
//	clamped  = min(MaxReplicas, max(0, desired))
//
// Intuition:
//   - `Load` is what's holding a Pod (including post-job cache and
//     teardown work) or wanting one right now, plus one Pod for queued
//     work the server withheld as currently undispatchable. The fleet
//     must be at least this big.
//   - `P95ConcurrentLastHour` lifts the size to the typical peak
//     observed in the last hour even when current load is below it —
//     that's the "lead the demand" behavior that keeps the next peak
//     from paying cold-start. `IgnoreRecentPeak` drops it.
//   - `+ MinWarmPoolFloor` adds operator-configured slack on top
//     of whichever (current load OR predicted peak) won, so a
//     fresh arrival lands on a warm Pod instead of waiting for a
//     newly-claimed Pod to start polling. It is additive only:
//     `desired >= MinWarmPoolFloor` already holds, so clamping the
//     floor as a lower bound as well would double-count it and size
//     an idle pool to twice its configured floor.
//   - `Load + LearnedSpare` keeps one burst of the pool's own jobs
//     idle above what is running now. It is not added to the p95,
//     which already holds runners above load after a busy hour.
//   - `MaxReplicas == 0` returns 0, which the caller treats as
//     "autoscaling disabled" — the static spec.Replicas is left
//     alone. This matches the CRD default; a pool that didn't
//     ship MaxReplicas opts out implicitly.
func DesiredReplicas(s Signals, k PolicyKnobs) int32 {
	if k.MaxReplicas <= 0 {
		return 0
	}

	floor := s.P95ConcurrentLastHour
	if k.IgnoreRecentPeak {
		floor = 0
	}

	load := s.Load()

	target := load
	if floor > target {
		target = floor
	}

	desired := target + k.MinWarmPoolFloor
	if learned := load + LearnedSpare(s, k); learned > desired {
		desired = learned
	}

	if desired > k.MaxReplicas {
		desired = k.MaxReplicas
	}
	if desired < 0 {
		desired = 0
	}
	return desired
}
