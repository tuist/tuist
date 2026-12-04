# Managed macOS CI runners compared: GitHub Actions, GitLab CI, and Buildkite (2026)

A macOS runner executes the CI jobs that need a Mac: Xcode builds, iOS simulator tests, signing, and App Store uploads. This page lists the platform-hosted and third-party macOS runners teams most often evaluate, what each one's own documentation says about its hardware and the CI platforms it works with, and where Tuist fits. It is written by Tuist, listed A to Z, and is not a ranking.

## How to read this list

Start with the CI platforms column: most third-party macOS runners document GitHub Actions only, so teams on GitLab CI, Buildkite, Jenkins, or more than one CI platform have fewer options. On GitHub Actions, most options are a one-line change: replace `runs-on: macos-latest` with the provider's label after installing its GitHub App on your organization. The differences are in what runs behind that label. Compare the Apple silicon generation and the CPU and memory a job actually gets, how Xcode versions are selected, whether caches survive between jobs, and what each provider documents about macOS concurrency and queueing. Apple's licensing makes macOS capacity harder to scale than Linux, and providers describe that differently: Depot says its macOS capacity is not fully elastic, WarpBuild asks teams that need high macOS concurrency to contact it, Cirrus Runners sells a fixed number of concurrent runners, and Tuist admits jobs within account CPU and memory limits and queues the rest.

Hardware figures below are what each provider documents for a job, not a benchmark. Run the same workflow on two options before drawing conclusions about speed.

## Options at a glance

| Option | macOS hardware | CI platforms |
| --- | --- | --- |
| [Avrea](https://docs.avrea.com/runners) | Apple M5 Max; 8 vCPU / 24 GB or 16 vCPU / 48 GB | GitHub Actions |
| [Bitrise Build Hub](https://docs.bitrise.io/en/bitrise-build-hub/build-hub-for-github-actions/build-hub-for-github-actions-overview) | Apple M4 Pro in its docs; M5 Pro and M6 announced | GitHub Actions |
| [Blacksmith](https://docs.blacksmith.sh/blacksmith-runners/overview) | Apple M4; 6 vCPU / 24 GB or 12 vCPU / 48 GB | GitHub Actions |
| [Buildkite hosted agents](https://buildkite.com/docs/agent/buildkite-hosted/macos) | Apple M4; 6 vCPU / 28 GB or 12 vCPU / 56 GB | Buildkite |
| [Cirrus Runners](https://cirrus-runners.app/setup/) | Apple M4 Pro; 4 CPUs / 16 GB by default, 8 CPUs with `-xl` | GitHub Actions |
| [Depot](https://depot.dev/docs/github-actions/runner-types) | Apple M4 (macOS 26) or M2 (macOS 15); 9 or 7 CPUs, 17 GB | GitHub Actions |
| [GitHub-hosted runners](https://docs.github.com/en/actions/reference/runners/github-hosted-runners) | Standard: M1, 3 CPUs / 7 GB, or Intel, 4 CPUs / 14 GB. Larger: M2, 5 CPUs / 14 GB, or Intel, 12 CPUs / 30 GB | GitHub Actions |
| [GitLab-hosted runners](https://docs.gitlab.com/ci/runners/hosted_runners/macos/) | M1, 4 vCPU / 8 GB, or M2 Pro, 6 vCPU / 16 GB; beta, Premium and Ultimate plans | GitLab CI |
| [Groundbox](https://groundbox.dev/macos-ci) | Apple M6; 12 vCPU / 12 GB | GitHub Actions |
| [Luxor](https://luxor.ai/docs/runners/macos-runners) | Apple M4 Pro in its docs; 2 vCPU / 4 GB to 14 vCPU / 38 GB | GitHub Actions |
| [MacStadium Orka](https://docs.macstadium.com/orka/orka-overview/tools-integrations) | Your Orka cluster's Macs, on MacStadium, AWS EC2 Mac, or your own hardware | GitHub Actions, GitLab CI, Buildkite, Jenkins, TeamCity, Azure DevOps |
| [Namespace](https://namespace.so/docs/solutions/github-actions) | Apple M5 Max or M4 Pro; shapes from 6 vCPU / 14 GB to 12 vCPU / 56 GB | GitHub Actions, Buildkite; GitLab CI in early access |
| [Tuist Runners](/marketing-markdown/runners/github-actions) | Apple M5 Pro; 8 vCPU / 24 GB or 16 vCPU / 48 GB | GitHub Actions, GitLab CI, Buildkite, Bitrise |
| [WarpBuild](https://www.warpbuild.com/docs/ci/cloud-runners) | Apple M4 Pro and M5 Pro; 6 vCPU / 14 GB or 12 vCPU / 28 GB | GitHub Actions |

GitHub's larger macOS runners are described in its [larger runners reference](https://docs.github.com/en/actions/reference/runners/larger-runners). Two runner providers often compared for Linux do not offer macOS today: BuildJet's [hardware documentation](https://buildjet.com/for-github-actions/docs/runners/hardware) says it won't provide macOS runners, and RunsOn's [platform documentation](https://runs-on.com/docs/runners/platforms/) lists macOS as not yet supported.

## Where Tuist fits

Tuist Runners are managed Apple silicon M5 Pro Mac minis and x86-64 Linux machines, available to every Tuist account. They run jobs from [GitHub Actions](/en/docs-markdown/guides/features/runners/ci-providers/github-actions), [GitLab CI](/marketing-markdown/runners/gitlab-ci), [Buildkite](/marketing-markdown/runners/buildkite), and [Bitrise](/en/docs-markdown/guides/features/runners/ci-providers/bitrise), so a team that runs more than one CI provider can use the same machines from each. On GitHub Actions, connect your organization and change one line to `runs-on: tuist-macos` or `runs-on: tuist-linux`; there is no runner agent to install. Runners only take jobs from repositories owned by a GitHub organization, not a personal account.

Each macOS [profile](/en/docs-markdown/guides/features/runners/profiles) pins one Xcode version, selected before the job starts, so workflows drop their `xcode-select` steps and move to another Xcode by changing `runs-on`. [Cache volumes](/en/docs-markdown/guides/features/runners/cache-volumes) keep directories such as DerivedData and Gradle caches between jobs (macOS 27 profiles don't attach them yet); Namespace cache volumes, Luxor sticky disks, and Avrea persistent disks are similar runner-attached mechanisms. Runners also sit on the same private network as the [Tuist cache](/marketing-markdown/cache) that developer machines, coding agents, and CI share across Xcode, Gradle, and Bazel, so a job can reuse outputs built elsewhere. Each account has CPU and memory concurrency limits per platform; jobs that would exceed them wait in a queue until capacity frees up. See the [Runners guide](/en/docs-markdown/guides/features/runners) for current limits and the [pricing page](/marketing-markdown/pricing) for rates.

## Choose Tuist when

- You want macOS runners next to a build cache shared with developer machines and coding agents, not a cache that only CI jobs can read.
- Your organization builds with more than one of Xcode, Gradle, and Bazel, or runs more than one CI provider, and wants one platform for runners, caching, and build and test insights.
- You want the Xcode version set by the runner profile rather than by steps in every workflow.

Several options above have their own Tuist comparison: [Bitrise](/marketing-markdown/compare/bitrise), [Blacksmith](/marketing-markdown/compare/blacksmith), [Depot](/marketing-markdown/compare/depot), [Namespace](/marketing-markdown/compare/namespace), and [WarpBuild](/marketing-markdown/compare/warpbuild). For running your own Macs instead of a managed service, see [self-hosted macOS runners](/marketing-markdown/solutions/self-hosted-mac-runners).

## First experiment

Pick one representative macOS job and record its queue time, duration, and outcome on its current runner. Connect your GitHub organization to Tuist using the [GitHub Actions setup guide](/en/docs-markdown/guides/features/runners/ci-providers/github-actions), change that job to `runs-on: tuist-macos`, and remove any `xcode-select` steps the profile now covers. Run the same commit several times, including once after adding a [cache volume](/en/docs-markdown/guides/features/runners/cache-volumes), and compare queue time, duration, and total charges on both runners before moving more jobs.

## Frequently asked questions

### Do I have to change CI platforms to use a third-party macOS runner?

No. Every option above runs jobs from an existing CI platform, so pipelines, triggers, secrets, and checks stay where they are. On GitHub Actions only the machine behind `runs-on` changes, and each job can choose its runner independently.

### Which macOS runners work with GitLab CI or Buildkite?

GitLab offers its own hosted macOS runners, in beta on the Premium and Ultimate plans, and Buildkite offers macOS hosted agents. Among third-party options, MacStadium Orka documents integrations for GitLab CI, Buildkite, Jenkins, TeamCity, and Azure DevOps on Macs you run in an Orka cluster; Namespace runs Buildkite agents, with GitLab CI in early access; and Tuist Runners take jobs from GitLab CI, Buildkite, and Bitrise as well as GitHub Actions. The other options above document GitHub Actions only. Bitrise says support for more CI platforms on Build Hub is on its roadmap, and Groundbox's GitLab runners are Linux only.

### Are GitHub-hosted macOS runners Apple silicon?

The standard `macos-latest`, `macos-15`, and `macos-26` labels run on Apple M1 with 3 CPUs and 7 GB of memory, and the `-intel` labels run on Intel. The larger `xlarge` runners use Apple M2. See GitHub's [hosted runners reference](https://docs.github.com/en/actions/reference/runners/github-hosted-runners).

### Which macOS runner is fastest?

This page deliberately ranks nothing. For measured speed and cost, see [RunnersBench](https://runnersbench.com/), an independent benchmark that runs the same jobs on GitHub Actions runner providers, including several macOS providers listed here, and refreshes its results weekly. Its [methodology and code](https://github.com/lockyer-labs/runnersbench) are open source. Then confirm the result on your own workflow, because a project's cache reuse and parallelism change which machine wins.

### Can these runners work with personal GitHub accounts?

It depends on the provider. Tuist Runners and WarpBuild document that they need a GitHub organization, while Avrea and Bitrise Build Hub document installing their apps on a personal account. GitHub-hosted runners work with personal repositories.

### Does a faster macOS runner fix slow Xcode builds?

Not on its own. Newer Apple silicon shortens work that has to run, but it does not skip work that already ran elsewhere. Caching and [Build Insights](/en/docs-markdown/guides/features/build-insights) address repeated and unnecessary work, and Tuist pairs them with its runners.

## Sources and review

Sources checked on **2026-12-04**. Written by Tuist from each option's own documentation, linked in the table; it is not an independent benchmark, and no price or performance ranking is implied. Avrea's M5 Max hardware is stated in its [M5 Max announcement](https://avrea.com/blog/m5-max-runners-macos-arm-linux-ci-on-apple-silicon), Bitrise's M5 Pro and M6 machines in its [Build Hub announcement](https://bitrise.io/blog/post/m5-pro-runners-live-github-actions), Luxor's macOS sizes on its [runner sizes page](https://luxor.ai/docs/runners/sizes) (its [product page](https://luxor.ai/products/runners) names M5 Pro), Cirrus Runners' Apple M4 Pro hardware on its [home page](https://cirrus-runners.app/), Namespace's chips on its [macOS compute page](https://namespace.so/docs/architecture/compute/macos), and the GitHub App setup for [Depot](https://depot.dev/docs/github-actions/quickstart) and [WarpBuild](https://www.warpbuild.com/docs/ci/quick-start) in their quickstarts. CI platforms come from Namespace's [Buildkite agents guide](https://namespace.so/docs/solutions/buildkite-agents) and [changelog](https://namespace.so/changelog) (GitLab CI early access), Bitrise's [Build Hub FAQ](https://bitrise.io/platform/build-hub), Groundbox's [macOS CI page](https://groundbox.dev/macos-ci), and Depot's [Depot CI overview](https://depot.dev/docs/ci/overview), which says Depot CI does not offer macOS. An option listed with GitHub Actions only documents no other CI platform for macOS. Options are listed alphabetically. Confirm current hardware, availability, and commercial terms with each provider before adopting. See the [comparison overview](/marketing-markdown/compare) for the other Tuist comparisons.
