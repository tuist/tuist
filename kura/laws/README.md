# Kura laws

Lean checks selected Kura policies and arithmetic. The standalone Cargo project
loads the Rust modules Kura calls and the bookkeeping used by the shared-ring
benchmark prototype by path. hax, Charon and Aeneas extract those functions to
Lean on every run. Ordinary Kura builds and releases do not need Lean.

## Run the checks

Use Bash 4 or later. Install Rustup with Cargo, [hax 0.4.2](https://github.com/cryspen/hax/releases/tag/cargo-hax-v0.4.2),
and [Elan](https://github.com/leanprover/elan). From the repository root:

```sh
bash kura/laws/check.sh
```

hax installs its pinned extraction tools, and Elan installs the Lean version
chosen by that toolchain. The first run downloads those tools and the Lean
dependencies. The GitHub Actions job runs the same script. Do not commit the
generated Lean or hand-edit it to make a law pass.

## What the laws cover

- For every `u64` limit, recovery multiplies the limit by nine with saturation
  at `u64::MAX`, then divides by ten and rounds down.
- For positive soft limits strictly below the hard limit, the transition
  always returns the tier specified by the sample and the current tier. On
  rising pressure the soft and hard boundaries are inclusive; on recovery the
  corresponding lower thresholds are inclusive. Critical pressure can return
  straight to normal when the sample reaches the soft recovery threshold or lower.
- With the same byte sample and limits, a second application leaves the
  resulting tier unchanged, for any starting tier.
- The shared-ring prototype takes the exact minimum of ready work and available
  submission queue slots, or of remaining bytes and the pipe chunk limit.
- A valid partial drain moves exactly the completed byte count from pending to
  sent without overflowing, underflowing, or crossing the end of the range.
  Reaching the end leaves no bytes pending for that transfer.
- For parsed HTTP ranges, start and end bounds resolve to an exact inclusive
  range clamped to the artifact. A start at or past EOF or an inverted range
  is refused. A positive suffix of a nonempty artifact ends exactly at EOF.
- A ByteStream staging step consumes precisely the input prefix that fits in
  the buffer. It makes progress when there is data and room, and taking that
  prefix and keeping the remainder preserves the original byte order and count.
- Splitting a reply charge or shrinking a reservation takes at most what the
  first pool holds and sends exactly the remainder to the second pool. Replies
  split from floor-backed bytes; shrinking releases elastic bytes first.
- An empty or underfilled backfill ring imposes no age horizon from its segment
  stats. The separate capacity rule stops only when the ring is full and the
  next evictee is at least as new as the incoming entry.
- The ascending replication seek includes exactly the versions at or above a
  nonzero watermark. Zero uses the whole index prefix. A resumed scan accepts a
  raw key only if its comparison with the previous cursor is strictly less.
- Accelerated sendfile and splice translate a served range to exact backing-file
  offsets or reject it if the end does not fit `off_t`. The initial cast
  preserves the offset. A completion no larger than the requested chunk stays
  inside the range, including when it is a short transfer.
- In a full ring, every configured margin selects a valid age-ordered slot,
  without overflowing the percentage calculation. A margin that rounds to zero
  selects the newest slot. The effective cutoff keeps the greater of the age
  horizon and peer watermark, or the sole bound when only one exists.
- Within one eviction chunk, the action-cache cascade reads an entry it keeps
  for on-demand backfill at most once, however many of its reverse rows the chunk
  visits; before that memo it read the entry once per row. It removes exactly
  the entries it removed before, given that a read returns the same result
  for the whole chunk.

The laws trust Rust extraction, the toolchain's standard-library models and
Lean's kernel. They reject unproved dependencies outside Lean's standard
axioms. They do not prove that memory accounting measures the right bytes,
that concurrent samples are serialized, or that the controller prevents OOM.
The laws do not cover HTTP parsing or file I/O, the ByteStream copy and flush
loop, semaphore acquisition or cancellation, RocksDB iteration, or replication
convergence. Runtime tests cover raw key encoding and cursor advancement even
on pages with no matching rows. The transfer laws do not cover completion
routing, descriptor lifetime, kernel behavior, or performance. The shared ring
is a benchmark prototype, not a production transport. Keep runtime tests and
benchmarks for those behaviors.
