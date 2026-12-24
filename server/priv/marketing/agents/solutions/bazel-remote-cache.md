# Bazel remote cache: share builds between developers and CI

Tuist provides a managed Bazel remote cache that developers, CI runners, and coding agents share, so work one machine has done is not repeated on the next.

This guide explains how a Bazel cache works, how to share one between laptops and CI, and how to find out why it misses. The [worked example](#why-our-own-hit-rate-fell-from-92-to-69) follows a real drop in hit rate on Kura, our open-source cache server, from the symptom to the cause.

Improve the project first and the environment second. A remote cache only helps when the same action produces the same key on every machine, so measure hit rates and fix the inputs that differ before adding cache capacity, larger runners, or more parallelism.

## How a Bazel remote cache works

Bazel breaks a build into actions, such as compiling a file or running a test. Each action has declared inputs, a command line, and environment variables, and Bazel hashes them into an action key. Bazel's [remote caching guide](https://bazel.build/remote/caching) describes two stores:

- The **action cache** maps action keys to action results: the output names and the hashes of their contents.
- The **content-addressable store (CAS)** holds the output files, keyed by the hash of their contents.

Before running an action, Bazel looks up its key in the action cache. On a hit it downloads the result, or only the outputs it needs, and skips the action. On a miss it runs the action and, when allowed, uploads the result. Hits only happen when the inputs match exactly, so an absolute path, timestamp, or environment variable that differs between machines gives every machine its own keys.

Bazel speaks two protocols to a cache. The **HTTP protocol** stores action results under `/ac/` and files under `/cas/` with plain `GET` and `PUT` requests, so any HTTP server that supports both can serve as a basic cache. The **gRPC protocol** is the cache part of the [Remote Execution API](https://github.com/bazelbuild/remote-apis) (REAPI), which adds batched lookups, streamed uploads, and compressed transfers.

Three related ideas are often confused:

- **Disk cache versus remote cache.** `--disk_cache` keeps action results in a directory on one machine, which helps when switching branches or working in several checkouts. A remote cache shares results between machines. Bazel can use both together.
- **Remote cache versus remote execution.** A remote cache reuses results that already exist. Remote execution runs cache misses on other machines. Configuring a cache does not run anything remotely.
- **Remote cache versus saving Bazel directories in CI.** Restoring an output base or disk cache from a CI cache moves a whole archive in and out of each job. A remote cache transfers only the results of matching actions. [Bazel on GitHub Actions](/marketing-markdown/solutions/bazel-github-actions) compares the two on ephemeral runners.

## Share a Bazel cache between developers and CI

Pointing every machine at the same `--remote_cache` is the easy part. Results are shared only when a laptop and a CI job compute the same action key, so check these four things:

1. **The same cache and project.** Every machine must read from the same endpoint and instance name. With Tuist, that means running `tuist bazel setup` against the same project on each one.
2. **The same flags.** Commit shared flags to `.bazelrc`. A different `--compilation_mode`, `--config`, or `--action_env` value changes the key. `--incompatible_strict_action_env` stops each shell's `PATH` from leaking into actions.
3. **The same tools.** Let Bazel download pinned toolchains instead of using the compiler installed on each machine. A macOS laptop and a Linux runner still produce different keys for most compile actions, so expect sharing between machines of the same platform.
4. **A deliberate write policy.** Decide whether laptops may upload results or only read what CI produced. The [question below](#should-developers-write-to-the-shared-cache-or-only-ci) explains the trade-off.

For a complete workflow file, authentication without stored secrets, and what to do with the Actions cache, see [Bazel on GitHub Actions](/marketing-markdown/solutions/bazel-github-actions).

## How Tuist addresses it

- **A managed REAPI cache.** The [Tuist Bazel cache](/en/docs-markdown/guides/features/cache/bazel-cache) serves Bazel's remote cache over gRPC from the cache region closest to the machine that ran setup. Developers, CI, and agents in the same project read and write the same action results.
- **Authentication without stored passwords.** Setup configures a credential helper that exchanges the machine's Tuist session for short-lived, project-scoped cache tokens. On GitHub Actions, CircleCI, and Bitrise, the CLI can exchange the job's [OIDC token](/en/docs-markdown/guides/server/authentication) instead of a long-lived secret.
- **Smaller transfers.** Setup turns on `--remote_cache_compression`, so blobs travel zstd-compressed. It also routes dependency archive downloads through the cache's Remote Asset API with local fallback, so a fetched archive is served from the cache on later builds; `--no-remote-downloader` opts out.
- **Evidence for every invocation.** The project's **Bazel Cache** page shows transfer volume, read and write latency, throughput, and the action-cache hit rate. Each invocation separates action-cache lookups from CAS downloads, so a cold action cache looks different from a slow download. With [Bazel build insights](/en/docs-markdown/guides/features/build-insights/bazel), which setup also enables, the same invocation shows its critical path and the actions that dominated it. Pass `--no-build-insights` for a cache-only configuration.
- **One platform across build systems.** The same account serves the [Gradle](/en/docs-markdown/guides/features/cache/gradle-cache) and [Xcode](/en/docs-markdown/guides/features/cache/xcode-cache) caches, so organizations running several build systems manage one cache and one set of insights.

## Set up a Bazel remote cache with Tuist

[Install the Tuist CLI](/en/docs-markdown/guides/install-tuist) on macOS or Linux, then run this from the root of the Bazel workspace:

```sh
tuist init      # or: tuist auth login && tuist bazel setup
bazel build //...
```

Setup writes `.bazelrc.tuist` with the remote cache, credential helper, compression, and Build Event Service settings, and adds `try-import %workspace%/.bazelrc.tuist` to `.bazelrc`. Commit the `try-import` line and `tuist.toml`, and add `.bazelrc.tuist` to `.gitignore`: it holds a machine-local credential-helper path and the nearest cache region, so every developer machine and CI job runs `tuist bazel setup` itself. Setup leaves a `.bazelrc` alone when it already configures a remote cache. The [Bazel getting-started guide](/en/docs-markdown/guides/get-started/bazel-project) covers the full flow, and the [CI guide](/en/docs-markdown/guides/integrations/continuous-integration) covers authentication per provider.

These Bazel flags shape how any remote cache behaves, including Tuist's:

| Flag or tag | What it does |
| --- | --- |
| `--remote_cache=grpcs://…` or `https://…` | Points Bazel at the cache and selects gRPC or HTTP. |
| `--credential_helper`, `--remote_header` | Supplies credentials or headers to the cache. Tuist setup writes both. |
| `--remote_cache_compression` | Sends blobs zstd-compressed when the server supports it. |
| `--remote_download_toplevel` | Downloads only top-level outputs (Build without the Bytes), the default since [Bazel 7](https://blog.bazel.build/2023/12/11/bazel-7-release.html). |
| `--remote_upload_local_results=false` | Reads from the cache without writing to it. |
| `--disk_cache` | Adds a local cache directory in front of the remote cache. |
| `no-remote-cache` tag | Keeps a target's actions out of the remote cache. |

## Diagnose

Build one commit on two machines of the same platform, for example a CI runner and a developer machine, with local results out of the way:

```sh
bazel clean
bazel build //... --disk_cache= --execution_log_compact_file=/tmp/exec.log
```

Bazel ends with a line such as `INFO: 11 processes: 6 remote cache hit, 3 internal, 2 remote`. On the second machine, almost every process should be a `remote cache hit` or `internal`. If not, pick one action that missed and compare its arguments, environment, input files, and platform properties in the two logs. Bazel's [cache debugging guide](https://bazel.build/remote/cache-remote) shows how to convert the logs to text and line them up. The first field that differs is where to look.

| Symptom | First investigation | Reference |
| --- | --- | --- |
| Hit rate stays low on repeat builds | Inputs that differ between machines: absolute paths, timestamps, stamped version info, environment variables passed with `--action_env`, or different toolchains. | [Bazel cache](/en/docs-markdown/guides/features/cache/bazel-cache) |
| Hit rate drops suddenly while the code barely changes | Group the misses by commit, then compare one unchanged action before and after the drop, including its platform properties. | [Worked example](#why-our-own-hit-rate-fell-from-92-to-69) |
| CI hits but laptops miss | Flags that change between environments, such as `--config`, `--compilation_mode`, or the host platform; actions built for different platforms have different keys. | [Bazel build insights](/en/docs-markdown/guides/features/build-insights/bazel) |
| Hits are high but builds stay slow | Download volume and latency on the invocation page, then the critical path; consider `--remote_download_toplevel` and compression. | [Bazel build insights](/en/docs-markdown/guides/features/build-insights/bazel) |
| Builds stall before the first action | Dependency fetching and analysis; check whether the remote downloader is serving archives. | [Bazel cache](/en/docs-markdown/guides/features/cache/bazel-cache) |
| Authentication errors | Whether this machine ran `tuist bazel setup` itself, and whether CI authenticated before setup. | [Authentication](/en/docs-markdown/guides/server/authentication) |

## Why our own hit rate fell from 92% to 69%

[Kura](https://github.com/tuist/tuist/tree/main/kura), the server behind the Tuist cache, builds with Bazel, and its [Tuist dashboard is public](https://tuist.dev/tuist/kura). Its CI uses the shared cache and runs the actions that miss on Tuist's remote executors.

**The symptom.** On `main`, the action-cache hit rate was 92.0% from 27 October to 23 November and 68.7% from 24 November to 23 December. Misses rose from about 11,600 to about 71,000. The headline rate on the public dashboard covers every branch, so it differs from these figures.

**The pattern.** An average hides how misses are spread, so we split them by commit. Most commits were fine. Nineteen had hit rates of 65% or less, and they held 97% of the misses. That pointed to something specific to those commits, not a cache that was slow or failing overall.

**The comparison.** We took five third-party build scripts that ran in two builds on 23 December. Between the two commits, only Dockerfiles had changed in Kura. For each script, the arguments, environment, output paths, working directory, and timeout matched. One platform property did not:

| Field | First build | Second build |
| --- | --- | --- |
| Arguments, environment, outputs, timeout | Same | Same |
| `tuist-image` property | `sha-14be2ccbc21a` | `sha-8046fee55efd` |
| Action digest for `zstd-sys` | `be91fec48c63…` | `66cdf6a70884…` |

**The cause.** `tuist-image` names the image that remote executors boot. The [Remote Execution API](https://github.com/bazelbuild/remote-apis/blob/main/build/bazel/remote/execution/v2/remote_execution.proto) makes platform properties part of the action digest, so a new image gives every remote action a new key, even when the code is the same. We then read the image used by each commit and compared it with the previous commit we could check:

| Image | Commits | Hit rate |
| --- | --- | --- |
| Reused | 20 | 94% or more |
| New | 19 | 65% or less |
| New | 5 | 96% or more |

Every low commit had a new image, and no commit that reused an image was low. We have not established why five commits with a new image still hit.

**The change.** The property used to carry the image's release tag, which changed even when a release left the build environment alone. Since 22 December it can identify the image's root filesystem instead, an option we are rolling out. Releases that leave that filesystem alone should then keep existing keys. Real image changes still reset them, as they should, and that happened twice on 23 December. We do not have a before and after hit rate for this change yet.

**What we do not know.** We read the image from one action per commit, and seven of the 51 commits had no image or no earlier one to compare. We compared the recorded fields but not the input file digests directly. Smaller dips on `main` between 5 and 18 November came before the remote actions we could find, and they remain unexplained.

**What to check in your build.** A cache-only `tuist bazel setup` does not set this property. If you use remote execution from any provider, look for an image tag in `exec_properties` or `--remote_default_exec_properties`, and find out how often it changes. In any setup, look for the same shape: a value that changes on every release and reaches every action, such as a version number passed with `--action_env`.

## Investigate with an agent

Connect the [Tuist MCP server](/en/docs-markdown/guides/features/agentic-coding/mcp) to your coding agent and ask it why a build missed the cache. `list_bazel_invocations` finds invocations by branch, commit, or CI, `get_bazel_invocation` returns build metrics, remote-cache totals, and critical-path diagnostics, and `list_bazel_cache_events` shows the cache traffic behind one invocation. For builds that use remote execution, `get_bazel_remote_action` returns an action's arguments, environment, and platform properties, which is how we compared the Kura builds. Ask for the actions that missed, the input that most likely differed, and one fix with a before/after measurement.

The MCP credential is separate from Bazel's cache credentials; the agent should read `get_bazel_integration_guide` before changing the Bazel configuration. Reading evidence does not authorize changes, so review proposed edits before applying them.

## Self-hosted or managed

A remote cache stores your build outputs, so the choice is mostly about who operates it and where the bytes live:

| Option | What you operate | Notes |
| --- | --- | --- |
| HTTP server or object storage, such as nginx with WebDAV or Google Cloud Storage | Storage, eviction, TLS, and credentials | The [Bazel guide](https://bazel.build/remote/caching) documents both. HTTP only, without gRPC batching. |
| An open-source cache server, such as [bazel-remote](https://github.com/buchgr/bazel-remote) | Servers, disks, upgrades, authentication, and monitoring | bazel-remote serves HTTP and gRPC from a size-limited disk cache, can proxy to S3, GCS, or Azure, and supports htpasswd and mTLS authentication. |
| Tuist managed cache | Nothing beyond `tuist bazel setup` | Regional endpoints, token-based access, per-invocation evidence, and the same account for Gradle and Xcode caches. |
| Tuist with [self-hosted cache nodes](/en/docs-markdown/guides/features/cache/self-hosting) | Cache nodes on your Kubernetes cluster or hosts | Artifacts stay on your disks, near your runners or offices, and nodes replicate to each other. Nodes run [Kura](https://github.com/tuist/tuist/tree/main/kura), Tuist's AGPL-licensed cache server, from a Helm chart or container image. Connecting nodes to Tuist is available on the Enterprise plan; you can also run Kura yourself, for example locally. |

Teams that must keep everything on their own infrastructure can also self-host the Tuist server on the Enterprise plan. Compare total cost, not only storage: include the hours spent on upgrades, capacity, and incident response, the network egress your provider charges, and Tuist's metered cache downloads on the live [pricing table](/pricing).

## First experiment

1. Run `tuist bazel setup` on a branch, keeping the current configuration as the baseline.
2. Build one commit on two machines of the same platform, following the steps in [Diagnose](#diagnose).
3. Compare the misses on the second machine, along with wall-clock time and download volume, on the **Bazel Cache** page and in [build insights](/en/docs-markdown/guides/features/build-insights/bazel).
4. Fix the largest source of misses, then measure again before changing runners or adding capacity.

## Further reading

- [Bazel with Tuist](/marketing-markdown/build-systems/bazel) on what Tuist adds to Bazel.
- [Bazel on GitHub Actions](/marketing-markdown/solutions/bazel-github-actions) for ephemeral runners and OIDC.
- [Remote caching for Bazel](/blog/2026/09/09/bazel) on how the Tuist cache works.
- [BuildBuddy](/marketing-markdown/compare/buildbuddy) and [EngFlow](/marketing-markdown/compare/engflow) comparisons, and the [slow builds](/marketing-markdown/solutions/slow-builds) guide.

## Frequently asked questions

### Is there a free Bazel remote cache?

Tuist's Air plan is free within its tier limits, includes the Bazel cache, and needs no credit card. The live [pricing table](/pricing) lists the current allowances; under the newer billing model, cache downloads are metered and uploads and storage are free. Open-source servers such as bazel-remote, or Tuist's own [Kura](https://github.com/tuist/tuist/tree/main/kura), are free to run yourself, and you pay for the machines, storage, and time to operate them.

### Can I use S3 as a Bazel remote cache?

Bazel talks to a cache over HTTP or gRPC, not the S3 API. You can put a server in front of a bucket, such as bazel-remote with its S3 proxy backend, or use a managed cache such as Tuist's, which needs no bucket or server.

### How does Bazel authenticate to a remote cache?

Bazel supports credentials in the cache URL, headers with `--remote_header`, mTLS, Google credentials, and external credential helpers with `--credential_helper`. Tuist setup configures a credential helper that issues short-lived, project-scoped tokens, and CI can authenticate with OIDC on GitHub Actions, CircleCI, and Bitrise instead of a stored secret.

### Why does Bazel miss the cache when the code has not changed?

Because the action key covers more than source files. It also includes the command line, environment variables, tools, and platform properties. Common causes are a flag that differs between CI and laptops, a compiler taken from the machine, a timestamp or absolute path in an input, and an image tag that changes with every release. Compare one missed action in two execution logs to find which one applies.

### Does a remote cache give me remote execution?

No. A remote cache reuses results that already exist; every cache miss still runs on the machine that ran Bazel. Remote execution is a separate service that runs those misses elsewhere. Every Tuist account can use it on Linux executors with `tuist bazel setup --remote-execution`, as the [Bazel cache guide](/en/docs-markdown/guides/features/cache/bazel-cache#remote-execution) describes. Measure your hit rate and critical path first, because avoided actions help on any machine.

### Should developers write to the shared cache, or only CI?

Bazel's [remote caching guide](https://bazel.build/remote/caching) recommends limiting who can write to a shared cache, for example to CI only, because anyone who can write can change what others download. Developers can read with `--remote_upload_local_results=false`. Decide based on who can change the code that runs in each environment.

## Sources and review

Sources checked on **2026-12-24**: [Bazel remote caching](https://bazel.build/remote/caching), [Bazel cache debugging](https://bazel.build/remote/cache-remote), the [Remote Execution API](https://github.com/bazelbuild/remote-apis), the [Bazel 7 release notes](https://blog.bazel.build/2023/12/11/bazel-7-release.html), and the [bazel-remote README](https://github.com/buchgr/bazel-remote). Kura figures come from its Tuist project, for builds of `main` between 27 October and 23 December 2026. Written by Tuist.
