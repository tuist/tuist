# Kura REAPI gRPC Benchmark

Reproducible local harness for measuring Kura's Bazel Remote Execution API (REAPI)
latency, throughput, and four-axis resource footprint (memory, CPU, disk, egress).

## What it measures

- **Single-stream TTFB (`c=1, conns=1`)**: `GetCapabilities`, `GetActionResult` (hit with 10 output files and `NOT_FOUND`), `FindMissingBlobs` (50 digests: 40 hits, 10 misses), `ByteStream.Read` (identity and ZSTD, reporting both first-chunk TTFB and full stream drain), and `BatchReadBlobs` (8 blobs, identity and ZSTD).
- **Sustained concurrent load (`c=16, conns=4`)**: mixed and per-RPC RPS, p50/p90/p99 latency, payload egress, and CPU ms per 10,000 requests.
- **Resource budgets**: 1 Hz peak sampling during mixed load and post-load settled idle readings for anonymous RSS, jemalloc allocated/resident bytes, memory pressure tier, capacity sheds, disk read/write bytes, and data directory size.

## Usage

Run against a freshly built release binary:

```bash
./kura/test/bench/reapi/run.sh
```

Run against a prebuilt binary:

```bash
./kura/test/bench/reapi/run.sh --bin /path/to/kura
```

Compare two Kura builds sequentially against an identical seeded corpus:

```bash
./kura/test/bench/reapi/run.sh --compare /path/to/kura-main /path/to/kura-candidate
```

Compare Kura side by side against Buildbarn (`bb_storage`) with auth disabled on both and Buildbarn's `local` + `existenceCaching` + `completenessChecking` config:

```bash
./kura/test/bench/reapi/run.sh --bin /path/to/kura --buildbarn /path/to/bb_storage --no-auth
```

Common flags: `--replay-ops 25000`, `--duration 4s`, `--mixed-duration 8s`, `--ttfb-duration 3s`, `--settle-seconds 12`, `--blobs 2000`, `--actions 400`, `--no-auth`, `--seed-dir DIR --manifest PATH`.
