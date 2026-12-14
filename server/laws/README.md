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
recompiles the four modules under proof from their production source on each
normal test run, puts those BEAMs first on the code path, and rejects compiler
warnings. It does not replace production structs with stubs.

`lean-toolchain` pins the Lean release required by Lynx 0.2.0; Elan downloads it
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
law group because Lynx 0.2.0 encounters a cyclic protocol dependency while
translating that unused path. A cutoff does not assume a successful result:
Lean must prove it is unreachable for these inputs.

### Cache allowance

For `Tuist.Billing.UsagePricing.cache_allowance_reached?/1`:

- With integer counters, the result is true exactly when egress reaches
  100,000 MB **or** requests reach 1,000,000. Both boundaries are inclusive;
  the counters do not have to reach their limits together.
- Two absent (`nil`) counters do not reach the allowance.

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

This group cuts off `:elixir_erl_pass.no_parens_remote/2`, which handles
non-map field access, and `Enumerable.reduce/3` and `Enum.predicate_range/5`,
which handle non-list enumeration. The function accesses complete resource
maps and validates literal two-element lists. Successful proofs establish
that these cutoffs are unreachable; they do not replace validation or assume
that a request is accepted. The range implementation also needs a termination
proof Lynx cannot infer, despite being unreachable here.

## Scope and adoption

This does **not** prove packing conservation, balance, duration-based sizing,
runner allowance aggregation, cache discounting, invoice totals, Stripe price
configuration, database consistency, or the distributed shard-report protocol.
Existing unit and integration tests remain necessary. Proofs also trust Lynx's translation,
its Erlang runtime model, and Lean's kernel; Lynx is early-stage software.

Extend this suite selectively to pure, costly-to-get-wrong decisions: further
billing arithmetic, shard inventory conservation, and extracted
lifecycle decisions where the production boundary already supports them. Do
not rewrite production code merely to make a proof easier, or substitute a
separate model for the function callers execute. Network, database and storage
semantics still need real integration and failure tests.

Review the Elixir assumptions and expected outcome before accepting each law.
Proof maintenance is part of changing the implementation or upgrading
Elixir/OTP, Lynx or Lean. Unsupported translation should fail visibly, not skip
the law or introduce an axiom. The CI workflow compiles the server first and
runs the pilot on server, local dependency, action or compiler-pin changes.
Normal server tests and releases still do not load Lynx or Lean.
