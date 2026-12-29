# Tuist Runners for GitHub Actions: macOS and Linux

Tuist Runners are managed M5 Pro Mac mini and Linux runners for GitHub Actions. Change `runs-on`, keep your workflows, and build next to a shared cache.

Tuist Runners run GitHub Actions jobs on Tuist's fleet of Apple silicon Mac minis and x86-64 Linux machines, billed per minute, with no runner agent to install. Your workflows and triggers stay on GitHub. Runners only run jobs from repositories owned by a GitHub organization, not a personal account.

Tuist has runner capacity in Europe: macOS in Berlin, Germany, and Linux in Gravelines, France. These locations describe where jobs run and do not guarantee data residency.

## Switch a job with one line

Connect your GitHub organization to Tuist, then point `runs-on` at a Tuist [profile](/en/docs-markdown/guides/features/runners/profiles):

```diff
 jobs:
   build:
-    runs-on: macos-latest
+    runs-on: tuist-macos
     steps:
       - uses: actions/checkout@v4
       - run: tuist test
```

No runner agent to install. Accounts start with `tuist-macos` and `tuist-linux` profiles; see the [GitHub Actions guide](/en/docs-markdown/guides/features/runners/ci-providers/github-actions) for the full setup.

The example uses an Xcode workflow, but runners do not require Xcode or Tuist-generated projects. Keep your existing Gradle, Bazel, Cargo/Rust or Mix/Elixir build commands and choose a compatible Linux or macOS profile. Install the toolchain and dependencies your workflow needs; changing `runs-on` does not configure them or enable remote caching automatically. The [build-system guides](/marketing-markdown/build-systems) describe the separate cache, build-reporting and test integrations.

## How it differs from GitHub-hosted runners

- **A build cache shared beyond CI.** Runners share the [Tuist cache](/marketing-markdown/cache) with developer machines and coding agents.
- **Directories that survive between jobs.** [Cache volumes](/en/docs-markdown/guides/features/runners/cache-volumes) keep DerivedData and other caches between jobs.
- **Xcode selected by the profile.** Each profile pins one Xcode version, so workflows drop `xcode-select` steps.

## macOS runner rates compared

Rates checked on **2026-12-27** from GitHub's [runner pricing](https://docs.github.com/en/billing/reference/actions-runner-pricing) and [larger runner](https://docs.github.com/en/actions/reference/runners/larger-runners) references and Tuist's [pricing page](/pricing). The pricing page has the current Tuist rates.

| Runner | CPU and memory | Per minute |
| --- | --- | --- |
| GitHub `macos-latest`, `macos-15`, `macos-26` | 3 cores (M1), 7 GB | $0.062 |
| GitHub `macos-latest-large` | 12 cores (Intel), 30 GB | $0.077 |
| GitHub `macos-latest-xlarge` | 5 cores (M2 Pro), 14 GB | $0.102 |
| Tuist macOS | 9 vCPU (M5 Pro), 24 GB | $0.05 |
| Tuist macOS | 16 vCPU (M5 Pro), 48 GB | $0.10 |

A per-minute rate is only part of the bill. A job that reuses cached outputs runs fewer minutes, so compare what whole jobs cost before and after you switch.

## Linux runner rates compared

Rates checked on **2026-12-27** from the same GitHub references and Tuist's [pricing page](/pricing). All are x64.

| Runner | CPU and memory | Per minute |
| --- | --- | --- |
| GitHub `ubuntu-latest`, `ubuntu-24.04` in private repositories | 2 vCPU, 8 GB | $0.006 |
| GitHub 4-core larger runner | 4 vCPU, 16 GB | $0.012 |
| Tuist Linux | 2 vCPU, 8 GB | $0.0024 |
| Tuist Linux | 4 vCPU, 16 GB | $0.0048 |

GitHub rounds each job up to a whole minute; Tuist does not. GitHub's standard runners are free in public repositories, where `ubuntu-latest` has 4 vCPUs and 16 GB.

## Independent benchmark results

[RunnersBench](https://runnersbench.com/about) runs the same script on many GitHub Actions runner providers and publishes its code and raw results. These are its medians from **2026-12-23**, from up to [three runs per runner](https://github.com/lockyer-labs/runnersbench/actions/runs/51334474671):

| Platform | Tuist | GitHub-hosted | Tuist's place |
| --- | --- | --- | --- |
| Linux x64, 4 vCPU | 216 s | 612 s | 3rd of 28 |
| macOS, smallest Apple silicon | 36 s | 179 s | 7th of 10 |

The time covers a Redis build, PostHog's lint, and Zod's tests; Linux adds PostHog's type check and two Docker builds.

**Results move.** In the daily results from December 14 to 23, Tuist's Mac took 31 to 38 seconds and GitHub's 141 to 179. Linux totals start on December 19 and are missing for both on December 22: Tuist took 216 to 234 seconds and GitHub 430 to 612, so December 23 was GitHub's slowest day. Its Mac result that day comes from a single run.

**The machines are not identical.** The Mac test uses each provider's smallest size: 9 vCPUs and 24 GB on Tuist, 3 cores and 7 GB on GitHub. The GitHub Linux runner is the 4 vCPU one that public repositories get, not the 2 vCPU one in private repositories.

**It is not your workflow.** The benchmark does not measure Xcode builds or a shared build cache. Time your own slowest job on both before you move.

## Sources and review

Sources checked on **2026-12-27**. Written by Tuist from its own documentation and the provider's public documentation; not an independent benchmark. Primary sources: [GitHub-hosted runners](https://docs.github.com/en/actions/concepts/runners/github-hosted-runners), [larger runners](https://docs.github.com/en/actions/reference/runners/larger-runners), [Actions runner pricing](https://docs.github.com/en/billing/reference/actions-runner-pricing), [dependency caching](https://docs.github.com/en/actions/reference/workflows-and-actions/dependency-caching), RunnersBench's [results](https://runnersbench.com/data.json) and [daily history](https://runnersbench.com/history.json), and the Tuist [GitHub Actions setup guide](/en/docs-markdown/guides/features/runners/ci-providers/github-actions).

## Further reading

- [Self-hosted macOS runners](/marketing-markdown/solutions/self-hosted-mac-runners) on running your own Mac minis compared with managed runners.
- [Tuist Runners](/marketing-markdown/runners) for all supported CI providers, machine profiles, and how runners fit with the rest of Tuist.
- Tuist Runners for [GitLab CI](/marketing-markdown/runners/gitlab-ci) and [Buildkite](/marketing-markdown/runners/buildkite).
- [Rising CI costs](/marketing-markdown/solutions/ci-costs) on measuring total cost before and after moving jobs.

## Frequently asked questions

### Do we have to leave GitHub Actions?

No. Workflows, triggers, secrets, and checks stay in GitHub Actions. Only the machine that runs the job changes.

### Which runner labels can we use?

The `tuist-` prefix plus a profile name, such as `tuist-macos`, `tuist-linux`, or `tuist-xcode-26-4` for a profile you create. Matching is case-insensitive.

### Can we keep some jobs on GitHub-hosted runners?

Yes. Each job chooses its runner through `runs-on`, so you can move one job at a time.

### How should we evaluate a move?

Run the same commit and commands on the existing runner and a compatible Tuist profile. Record queue time, setup, build and test duration, failures and retries, and the total charges for all jobs. Include cache warming, transfers, Tuist usage and remaining GitHub costs under your actual allowances; the rate table alone does not establish a saving. See the [CI cost guide](/marketing-markdown/solutions/ci-costs) for the full measurement method.

### Do Linux runners support Android emulators?

Yes. Linux runners expose `/dev/kvm`, so x86_64 Android emulators and Gradle Managed Devices run without a special profile. See [Android emulators](/en/docs-markdown/guides/features/runners).

### Why not stay on GitHub-hosted runners?

[GitHub-hosted runners](https://docs.github.com/en/actions/concepts/runners/github-hosted-runners) give each job a fresh VM, and [`actions/cache`](https://docs.github.com/en/actions/reference/workflows-and-actions/dependency-caching) keeps per-repository archives (10 GB by default, evicted after 7 days unused). Tuist Runners add a build cache shared with developer machines and coding agents, cache volumes that keep directories between jobs, and Xcode selected by the profile. If you are weighing your own Mac minis instead, see the guide to [self-hosted macOS runners](/marketing-markdown/solutions/self-hosted-mac-runners).

### How is it priced?

Runners are billed per minute by machine shape. Common macOS and Linux rates are compared with GitHub's in the tables above, and the [pricing page](/pricing) lists current rates for every macOS and Linux machine. Compare what whole jobs cost, not only the per-minute price.
