# Laws checked by Lean

This is a small adoption pilot for [Lynx](https://github.com/josevalim/lynx),
inspired by [Dashbit's introduction](https://dashbit.co/blog/formally-verifying-erlang-elixir-programs-with-lean).
It compiles the actual production source, not a duplicate implementation or a
handwritten model. It is a separate Mix project so ordinary server builds,
tests and releases do not depend on Lean or Lynx. No databases are needed.

## Run

Install [Elan](https://github.com/leanprover/elan) and the repository's Elixir/OTP
toolchain. Fetch the server dependencies and compile its structs first, from
`server/`:

```sh
mix deps.get --check-locked
MIX_ENV=test mix compile
```

With Elan's binaries on `PATH`, run from `server/laws`:

```sh
MIX_ENV=test mix deps.get --check-locked
mix test
```

Use the same `MIX_ENV` for both projects. The laws project loads the server's
compiled dependencies and structs without starting the server application.
Recompile the server after changing dependencies or structs. The pilot
recompiles the modules under proof from their production source on each
normal test run, puts those BEAMs first on the code path, and rejects compiler
warnings. It does not replace production structs with stubs.

`lean-toolchain` pins the Lean release required by Lynx 0.4.0; Elan downloads it
on first use. The first run builds Lynx's Lean runtime. Later runs reuse it.
Use `LYNX_CACHE=0 mix test` to recheck proofs without Lynx's verification cache,
or `LYNX_DEBUG=lean mix test` to inspect generated Lean under `tmp/`.

## What is proved

### Shard count

For `Tuist.Shards.BinPacker.determine_shard_count/2` with an explicit integer
`:total` and no other options:

- An empty inventory returns one shard, for every integer request.
- A nonempty proper list returns exactly `min(max(total, 1), length(units))`,
  for every integer request and every list length. This preserves an in-range
  request, raises nonpositive requests to one, and caps oversized requests at
  the number of units. Unit contents are unrestricted because this path does
  not inspect them.

The nonempty law explicitly states that the length is an integer; every proper
list satisfies that assumption. Concrete boundary checks accompany the proofs.

Duration estimation calls `Enum.map/2` and `Enum.sum/1`. They are cut off in this
law group to avoid translating the enumeration protocols on that unused path.
A cutoff does not assume a successful result:
Lean must prove it is unreachable for these inputs.

### Cache allowance

For `Tuist.Billing.UsagePricing.cache_allowance_reached?/1`:

- With integer counters, the result is true exactly when egress reaches
  100,000 MB **or** requests reach 1,000,000. Both boundaries are inclusive;
  the counters do not have to reach their limits together.
- With either counter absent (`nil`), only the other counter's threshold
  matters. Two absent counters do not reach the allowance.

Concrete checks cover one absent counter at a time and each side of the limits.
The law fixes the expected policy amounts rather than deriving them from the
implementation: an intentional pricing change needs a law review too.

### Prepaid rounding

For `Tuist.Runners.Prepaid.purchased_value/3`, credit and purchase amounts are
nonnegative integers and the granted amount is a positive integer:

- Converting the whole grant recovers exactly the purchase amount.
- Conversion rounds the proportional purchase value to the nearest cent,
  choosing the larger integer at a half-cent tie. For returned cents `r`, credit
  `c`, purchase `p` and grant `g`, the law states
  `-g < 2 * (r * g - c * p) <= g`. This bounds the error without floating-point
  arithmetic; the strict lower bound makes the tie rule explicit.

The rounding law also covers zero purchases and credit above the grant amount.
It makes no claim for negative amounts or a zero grant. Concrete checks include
odd and even grants, a half-cent tie, and values on both sides of the tie.
Neither billing law group uses cutoffs.

### Runner admission

For `Tuist.Runners.Concurrency.fits?/3`, with maps containing `vcpus` and
`memory_gb`:

- For all six integer resource values, admission succeeds exactly when usage
  is nonnegative, limits and requests are positive, and adding the request
  keeps both CPU and memory within their respective limits. Negative values,
  zero capacities and usage already above a limit cannot admit a job.
- With the other fields set to valid example values, replacing any one of the
  six fields with any noninteger term rejects the request. This includes
  floats even when their numeric value is a whole number.

Concrete checks cover each resource independently, exact-limit admission,
empty usage, invalid values in every field, and malformed input shapes. The
proofs concern the capacity predicate, not the transaction that reads usage
and inserts a claim: they do not establish safe concurrent admission across
replicas.

This group cuts off `Enumerable.reduce/3` and `Enum.predicate_range/5`.
Validation traverses literal two-element lists, so neither the general
protocol dispatch nor the range path runs.

### Large request bodies

`mix test test/large_body_limiter_test.exs` checks the production
`TuistWeb.LargeBodyLimiter` GenServer with two clients requesting 2 MB each
against a 3 MB budget. Each makes one request. Only one fits at a time, so
the second can queue and its timer can race with the holder's release or
crash. Lynx explores all modeled schedules within these bounds.

After each callback, the active and waiting byte counters must match the
number of holders and waiters times the request size. Neither counter may
exceed the budget. At least one request must succeed, and every run must end
with both counters at zero. The limiter enumerates queue lists and the active
holders map, so the proof cuts off other `Enumerable` implementations and
`Range.size/1`. Only compiled Lean computes map iteration order, so this law
uses `trust: :native` and also trusts Lean's compiler and native runtime.

The clients call the server directly. This does not check HTTP parsing,
process dictionary cleanup, wall-clock deadlines, crashes while queued,
or fairness among multiple waiters. Keep the ordinary limiter tests.

### Cache load admission

`mix test test/load_limiter_test.exs` checks `Tuist.KeyValueStore.LoadLimiter`
with one worker slot and two callers making one request each:

- For the same key, a collector counts accepted calls until the worker
  completes. Overlapping calls share a slot and the waiter count must match.
  A soft timeout clears the waiters but keeps the slot until completion.
- For distinct keys, one job succeeds and the other exits if started. The
  number of running and queued loads must match the load map, at most one
  may run, and queued work cannot sit behind an idle slot. At least one
  caller must get past admission.

Both runs must drain. The clients submit jobs directly, so ExUnit still
checks caller context, tracing, exception handling and actual cache writes.
The laws cut off non-list/non-map enumeration and exception formatting:
the server reads maps and enumerates only the load map and waiter lists.
Timer order varies, not elapsed time. These two laws use `trust: :native`
because kernel evaluation exceeded the test timeout. They also trust Lean's
compiler and native runtime.

### Timer ownership

`mix test test/timer_test.exs` checks two bounded callback scenarios:

- A holder returns while a Condukt lease is waiting for release. Whether the
  timer has fired or not, the lease must stay held, monitor the holder, clear
  the release reference and keep its renewal timer.
- With replacement timers in place, a stale release, renewal, lazy sandbox
  idle timeout or TuistCommon ingestion tick must leave state unchanged.

Lynx models cancellation with a `Process.send_after/3` timer. It does not
model `:erlang.start_timer/3`, so the second law supplies the delivered
messages directly. The callbacks must never reach the timer creation,
sandbox or flush cutoffs. ExUnit exercises real timer delivery and verifies
that current timeouts still work, including in Atlas, which builds separately.

### Atlas error windows

`mix test test/atlas_errors_test.exs` compiles the shared Atlas flush timer
and drop buckets without starting Atlas. A stale tick must preserve a pending
window without calling its drain function or starting a timer. When two
producers report 2 and 5 lost issue updates in either order, the bucket must
count 7 and retain its first and last report times. An intervening ingest
failure counts separately. Atlas tests exercise the PostgreSQL foreign key,
issue-before-account write order, real timer delivery and Slack payloads.

## Scope and adoption

This does **not** prove packing conservation, balance, duration-based sizing,
runner allowance aggregation, cache discounting, invoice totals, Stripe price
configuration, database consistency, or the distributed shard-report protocol.
Existing unit and integration tests remain necessary. Proofs also trust Lynx's translation,
its Erlang runtime model, and Lean's kernel; Lynx is early-stage software.

Extend this suite selectively to costly-to-get-wrong decisions and small
GenServer protocols where the production boundary already supports them. Do
not rewrite production code merely to make a proof easier, or substitute a
separate model for the function callers execute. Network, database and storage
semantics still need real integration and failure tests.

Review the Elixir assumptions and expected outcome before accepting each law.
Proof maintenance is part of changing the implementation or upgrading
Elixir/OTP, Lynx or Lean. Unsupported translation should fail visibly, not skip
the law or introduce an axiom. The CI workflow compiles the server first and
runs the pilot on server, local dependency, action or compiler-pin changes.
Normal server tests and releases still do not load Lynx or Lean.
