# Tuist: build infrastructure for engineering teams and coding agents

Tuist is build infrastructure for engineering teams and coding agents using Xcode, Gradle, Bazel, Cargo (Rust), Mix (Elixir), and Struo. It offers managed CI runners, agent sandboxes, shared caching, build and test insights, and app previews. Support and prerequisites differ by feature.

[Tuist Wrapped 2026](/marketing-markdown/wrapped) summarizes build, cache, and test activity across teams from January through November.

## Problem

The same code is compiled again on laptops, CI machines, and agent sandboxes. Dependency graphs invalidate too much work, task inputs prevent reuse, and slow or flaky tests consume execution through repeated runs. Without shared build and test data, teams buy more compute before understanding why the project needs it.

## Two ways to start, one platform to grow into

Choose the first step that fits your team's bottleneck. Neither path requires restructuring the project or replacing the CI provider.

1. **Start with compute.** Move one representative CI job to [Tuist Runners](/marketing-markdown/runners). Keep your pipeline and compare queue time, job duration, total charges, and fleet-maintenance effort before expanding. Runners are available to every account; GitHub Actions integration requires a GitHub organization.
2. **Start with caching.** Add [Tuist Cache](/marketing-markdown/cache) to the machines you already use. Verify compatible reuse and transfer overhead, then evaluate a CI job on Tuist Runners next to the shared cache. Moving jobs remains optional. Cache scope varies: Elixir caches supported compiled dependencies, not application sources; [Cargo caching](/en/docs-markdown/guides/features/cache/rust) currently supports same-machine reuse.

Use [Build Insights](/en/docs-markdown/guides/features/build-insights) and [Test Insights](/en/docs-markdown/guides/features/test-insights) to investigate unnecessary work alongside either path. These tools inform project changes; they do not automatically optimize it. Compare [total workflow costs](/marketing-markdown/solutions/ci-costs), including execution and Tuist's own charges, rather than assuming a faster job means a smaller bill.

For a team-level evaluation of migration, capacity, security, or commercial fit, [talk to us](https://cal.tuist.dev/team/tuist/tuist?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=agents-home). A call is optional; both adoption paths remain self-serve.

## Sandboxes for coding agents

[Tuist Sandboxes](/marketing-markdown/sandboxes) give each coding agent an isolated Linux or macOS virtual machine. Sessions keep their checkout, tools, and build products across pauses. Every Tuist account can start with [Amp](/en/docs-markdown/guides/features/sandboxes/amp), [Claude](/en/docs-markdown/guides/features/sandboxes/claude), or the [CLI](/en/docs-markdown/guides/features/sandboxes).

Choose [memory and workspace size](/en/docs-markdown/guides/features/sandboxes#platforms) per sandbox. Agents can review code on Linux, build iOS apps on macOS, or split tests across several machines.

For Apple-platform work, choose a macOS sandbox with the project's Xcode version. [Ready Macs](/en/docs-markdown/guides/features/sandboxes#ready-macs) can start from a repository snapshot containing dependencies and build products prepared by your prebuild script. The first Mac without a matching snapshot prepares the project itself; snapshot preparation also uses billed compute. Keep secrets out of snapshots and use the boot script for session-specific credentials.

Sandboxes share Tuist's fleet and supported build cache with CI, so compatible builds can reuse outputs. Agents can query build and test history through the [Tuist MCP server](/en/docs-markdown/guides/features/agentic-coding/mcp). Support varies by build system. Compare time to first successful build, repeat-build time, and total charges, including snapshot preparation. See the [sandbox measurement guide](/en/docs-markdown/guides/features/sandboxes#measure-value) and [current sandbox billing terms](/en/docs-markdown/guides/features/sandboxes#pricing).

## One productivity platform, native build-system depth

Build-system diversity is a strength, not a migration problem. An organization should be able to keep Bazel for one codebase, Gradle for another, Xcode for Apple apps, and Mix for services without buying and operating a different productivity solution for each. Tuist's shared platform meets teams inside their native workflows; it does not require one build system or flatten every integration into the same feature set.

CI execution alone is a shallow integration: launching a command, collecting logs, and timing a job does not by itself reveal Gradle task invalidation, Bazel action behavior, Xcode compilation work, or Mix compile-time dependencies. Tuist goes into those models so developers and agents can investigate and reduce the work executed inside the build/test runtime, not just move it to a faster machine.

The distinction is **less necessary work and the capacity to run it**. Teams can adopt managed compute directly, share compatible outputs, and use native evidence to improve the workload over time. Some providers also offer deep build-system features, and Tuist meters feature usage too. Compare documented depth, total costs, and workflow fit, not an unsupported claim that all CI products are the same. The [build-system guides](/marketing-markdown/build-systems) explain where each integration's support stops.

## Solve a problem

| Question | Decision guide |
| --- | --- |
| My builds are slow | [Diagnose build work, reduce duplication, and evaluate caching](/marketing-markdown/solutions/slow-builds) |
| My tests are flaky | [Investigate failures, contain known flakes, and restore reliability](/marketing-markdown/solutions/flaky-tests) |
| My iOS CI is slow | [Cache compilation, select and shard tests, contain flaky tests, then add faster runners](/marketing-markdown/solutions/speed-up-ios-ci) |
| My Gradle or Android CI is slow | [Share a remote build cache, shard tests, contain flaky tests, then add faster Linux runners](/marketing-markdown/solutions/speed-up-gradle-ci) |
| My tests take too long | [Find slow tests, avoid unchanged targets, or balance shards](/marketing-markdown/solutions/slow-tests) |
| I want to split tests across CI machines | [Shard Xcode and Gradle tests by recorded timings](/marketing-markdown/solutions/test-sharding) |
| My CI costs are going up | [Measure duplicate work, retries, and total execution cost](/marketing-markdown/solutions/ci-costs) |
| I need a Bazel remote cache | [Set up a shared cache, measure hits, and choose self-hosted or managed](/marketing-markdown/solutions/bazel-remote-cache) |
| Bazel is slow on GitHub Actions | [Share a remote cache across ephemeral runners and see where each job spends time](/marketing-markdown/solutions/bazel-github-actions) |
| Should we self-host Mac runners? | [Compare running your own Mac minis with managed macOS runners](/marketing-markdown/solutions/self-hosted-mac-runners) |
| Which provider or approach fits? | [Compare Tuist with runner, CI/CD, and build-acceleration providers](/marketing-markdown/compare) |

## Build systems and Tuist infrastructure

Keep the build systems that fit the organization and use one productivity platform with native depth across them. [Build-system guides](/marketing-markdown/build-systems) explain what each tool already does, what Tuist adds, a first experiment, and the boundaries:

- [Xcode](/marketing-markdown/build-systems/xcode): shared compilation outputs and build/test evidence; generated-project features remain a separate path.
- [Gradle](/marketing-markdown/build-systems/gradle): shared cacheable task outputs and task/test insights.
- [Bazel](/marketing-markdown/build-systems/bazel): remote action caching, Linux remote execution for enabled accounts ([email us](mailto:contact@tuist.dev) or [book a call](https://cal.tuist.dev/team/tuist/tuist?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=agents-home) to enable it), and build/test reporting.
- [Mix / Elixir](/marketing-markdown/build-systems/elixir): compiled dependency caching, compilation insights, ExUnit history, flaky detection, and test sharding.
- [Rust / Cargo](/en/docs-markdown/guides/get-started/rust-project): native Cargo build/test reporting, flaky detection and quarantine, target-level sharding, and [compilation caching](/en/docs-markdown/guides/features/cache/rust) with same-machine reuse. The cache guide covers platform requirements and supported compilations.
- [Bazel vs Gradle](/marketing-markdown/build-systems/bazel-vs-gradle): how the two differ, where each fits, and how teams run both.
- [Struo](/marketing-markdown/build-systems/struo): make scripts cacheable and add caching without rewriting project sources or native build definitions, even without a native cache integration; Tuist support is in canary, with eligible Linux remote execution for enabled accounts.

## Why Tuist

- **One platform without a build-system monoculture.** Give diverse engineering teams a shared productivity solution with toolchain-native depth rather than a separate Bazel, Gradle, or Xcode product.
- **Understand the work, not just the machine.** Toolchain-aware insights give developers and agents evidence for graph, task, and test changes before paying for more compute. Insights do not automatically optimize a project.
- **Reuse outputs across environments.** Regional cache endpoints and replicated outputs let local, CI, and agent builds share work without requiring Tuist Runners. On Tuist Runners, builds access that shared cache on the same private network, reducing network overhead for lookups and restores. Compare those timings alongside compute and cache charges when evaluating total build cost.
- **Inspect and contribute.** Public [source](https://github.com/tuist/tuist), [issues](https://github.com/tuist/tuist/issues), and [pull requests](https://github.com/tuist/tuist/pulls) make implementation and fixes visible; component licenses and deployment terms differ.
- **Adopt toolchain-native integrations and agent access.** Documented integrations and authorized [MCP tools](/en/docs-markdown/guides/features/agentic-coding/mcp) let agents investigate real project data, not just guess from source code.

## Choose an area by bottleneck

| Bottleneck | Area | What it does |
| --- | --- | --- |
| Rebuilding code another machine already built | [Cache](/marketing-markdown/cache) | Shares compatible module, Xcode compilation, Gradle task, Bazel action, and Elixir dependency outputs. Cargo compilation caching currently supports same-machine reuse; Struo support is in canary. |
| Slow, queued, or self-maintained CI machines | [Runners](/marketing-markdown/runners) | Tuist Runners: managed macOS and Linux CI runners next to the same cache. |
| Slow, flaky, or opaque test suites | [Tests](/marketing-markdown/tests) | Test insights, flaky-test detection and quarantine, test sharding, selective testing. |
| Sharing development builds for review | [Previews](/marketing-markdown/previews) | Shares supported mobile apps, macOS apps, and macOS/Linux command-line distributions through a link. |
| Not knowing why builds are slow | [Build Insights](/en/docs-markdown/guides/features/build-insights) | Records local and CI build durations, cache behavior, and failures. |
| App size growing unnoticed | [Bundle Insights](/en/docs-markdown/guides/features/bundle-insights) | Tracks Apple and Android bundle size over time and can fail checks on regressions. |
| Slow Swift package resolution | [Swift package registry](/en/docs-markdown/guides/features/package-registries/swift) | Serves Swift Package Index packages through the registry protocol instead of Git clones. |
| Hard-to-maintain modular Xcode projects | [Generated projects](/en/docs-markdown/guides/features/projects) | Defines Xcode projects in Swift manifests (`Project.swift`) and generates them with the CLI. |

## Distinctions that matter

- **Build-output reuse vs directory persistence.** Gradle task keys and Bazel action keys reuse compatible outputs; restoring an arbitrary dependency directory is a separate mechanism. Elixir's cache reuses supported compiled dependencies, not application source files.
- **Avoid work vs distribute work.** Improving task inputs, removing unnecessary retries, and reusing outputs reduce execution. Sharding distributes remaining test work and can increase total machine-minutes. Selective testing skips unchanged targets in generated Xcode projects; account-enabled early-access coverage selection also supports Gradle tests. Bazel does not support Tuist selective testing.
- **Cache vs Compute.** Supported cache integrations work independently of Tuist Runners. Adopt either directly, then evaluate moving more CI jobs to managed machines next to that cache. Project optimization can accompany either path.
- **Generated projects are optional and Xcode-specific.** Project generation describes Xcode projects in Swift. Module caching and Xcode selective testing require it; ordinary Xcode compilation caching does not and requires Xcode 26+. Those requirements do not apply to Gradle, Bazel, or Elixir integrations.

## Toolchain support

| Capability | Xcode project | Generated Xcode project | Gradle | Bazel | Elixir |
| --- | --- | --- | --- | --- | --- |
| Remote cache | Xcode cache | Module cache and Xcode cache | Gradle cache | Bazel remote cache | Compiled dependencies |
| Build insights | Yes | Yes | Yes | Yes | Yes |
| Test insights and flaky tests | Yes | Yes | Yes | Yes | Yes |
| Test sharding | Yes | Yes | Yes | No | Yes |
| Selective testing | No | Yes | Early-access coverage strategy | No | No |

The matrix covers these five workflows; [Rust](/en/docs-markdown/guides/get-started/rust-project) also has build/test insights, flaky detection and quarantine, target-level sharding within one package, and compilation caching with same-machine reuse. [Struo](/en/docs-markdown/guides/get-started/struo-project) has canary caching, build/test reporting, and hosted sharding with compatible releases, but does not enforce Tuist quarantine. Neither offers Tuist selective testing.

Check the linked guides for version requirements. Previews support mobile apps, macOS apps, and macOS/Linux command-line distributions; Bundle Insights supports Apple and Android bundles. Eligibility depends on the artifact and publishing workflow. Default Xcode selective testing skips whole targets; an account-enabled early-access coverage strategy can additionally select individual XCTest/XCUITest tests in generated Xcode projects. [Gradle coverage selection](/en/docs-markdown/guides/features/selective-testing/gradle) requires account enablement, uploaded coverage, JUnit Platform tests, Git, and regular full-test baselines; without enablement, every test runs.

## How to get started

Agents can start through Tuist's [MCP endpoint](https://tuist.dev/mcp), without installing the Tuist CLI for account or project creation:

1. Authenticate as the user through the [MCP connection flow](/en/docs-markdown/guides/features/agentic-coding/mcp#configuration); supported headless claims still require user consent and organizational authorization.
2. Call `list_accounts` and choose the intended account with `can_create_projects: true`. If a new team account is needed, `create_organization` creates it with the agreed `handle`. This does not register a new user.
3. Call `list_projects`, reuse the intended project, or call `create_project` with `account_handle`, `project_handle` and an explicit `build_system`: `xcode`, `gradle`, `bazel`, `mix`, `cargo`, or `once` (Struo). Read it back with `get_project`.
4. Follow the matching [native setup](/en/docs-markdown/guides/get-started), edit the repository, and run its build tools. Mix uses only the Hex package; integrations that use the Tuist CLI still need it. MCP access does not authenticate local builds: supply an authorized workload identity or scoped build token separately.
5. Verify the resulting build and test reports through MCP. For Mix, use `list_mix_builds`, `get_mix_build` and `list_test_runs` for the selected account/project. A passing local command alone does not prove report delivery.

For direct compute adoption, start with the [Runners guide](/marketing-markdown/runners) and move one CI job after provider authorization. For caching and native reporting on existing machines, [Get started](/en/docs-markdown/guides/get-started) covers Gradle, Bazel, Cargo, Mix/Elixir, Xcode, generated Xcode projects, and canary Struo. Enable one capability for the current bottleneck and compare a representative workload before and after.

[Customer stories](/marketing-markdown/customers) report teams' own before-and-after figures and how long they have used Tuist; pick one with a comparable toolchain and bottleneck rather than projecting its numbers onto a different project.

Coding agents can connect to Tuist's hosted [MCP server](/en/docs-markdown/guides/features/agentic-coding/mcp) to read project data such as test insights, or use the [Tuist skills](/en/docs-markdown/guides/features/agentic-coding/skills) for multi-step tasks like migrating to generated projects.

## Pricing, deployment, and licensing

- Hosted plans start free; see [Pricing](/marketing-markdown/pricing) and the live [pricing table](/pricing). Tuist Runners are billed per minute at the macOS and Linux rates listed there.
- [Self-hosting the Tuist server](/en/docs-markdown/guides/server/self-host/server) requires a paid Enterprise license. [Self-hosted cache nodes](/en/docs-markdown/guides/features/cache/self-hosting) are a separate option, also on the Enterprise plan, and can connect to the hosted server.
- The [source code](https://github.com/tuist/tuist) is public, but not under one license: see [Openness](/marketing-markdown/openness).
