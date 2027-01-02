# Tuist Sandboxes: Linux and macOS machines for coding agents

Tuist Sandboxes are persistent Linux and macOS virtual machines for coding agents, available to every Tuist account. Each agent session gets its own sandbox, which keeps its checkout, installed tools, and build products, pauses when the agent goes idle, and resumes where it left off. Sandboxes run on the same fleet as [Tuist Runners](/marketing-markdown/runners), next to your team's [build cache](/marketing-markdown/cache). They are distinct from CI runners: runners execute pipeline jobs, sandboxes hold an agent's working session.

## Why teams run agents in Tuist Sandboxes

- **The cache and the history your CI already has.** Every session signs in to your Tuist account without a token to paste, so compatible builds can reuse outputs your CI, teammates, and other sandboxes already produced, across Xcode, Gradle, Bazel, Rust, and Elixir. Through the [Tuist MCP server](/en/docs-markdown/guides/features/agentic-coding/mcp), an agent can ask which tests are flaky or why the last CI build failed, from the same data as the dashboard. When your account has a cache in the same rack, cache requests stay on the private network. Supported caching differs by build system; see the [cache guide](/en/docs-markdown/guides/features/cache). Other providers also run agent environments next to their CI caches; Tuist's position is that it combines a shared cache across these build systems with build and test history agents can query.
- **Paused when idle, billed for use.** Linux sandboxes run Ubuntu 24.04, boot with 16 vCPUs, burst into idle CPU and memory, and are billed for the larger of their guarantee and what they used. Paused and archived sandboxes cost nothing. See [sandbox billing terms](/en/docs-markdown/guides/features/sandboxes#pricing).
- **Macs for Apple platforms.** macOS sandboxes run on Apple silicon with the same Xcode and macOS images as Tuist Runners. An agent can run its whole session on macOS, or stay on Linux and use a [Mac sidecar](/en/docs-markdown/guides/features/sandboxes#coding-agents) only to build, test, and screenshot the app in the Simulator.
- **Ready Macs.** A repository can name a prebuild script in its `tuist.toml`, so each Mac created for it starts from the default branch with dependencies installed and products built. See [Ready Macs](/en/docs-markdown/guides/features/sandboxes#ready-macs); snapshot preparation also uses billed compute.

## Works with your agent

- [Amp](/en/docs-markdown/guides/features/sandboxes/amp): run Amp orbs on Tuist, or add a Mac to any thread with the Tuist Mac plugin.
- [Claude](/en/docs-markdown/guides/features/sandboxes/claude): Claude Managed Agents sessions and Claude Code cloud sessions.
- [Devin](/en/docs-markdown/guides/features/sandboxes/devin): Devin sessions through Devin Outposts.
- [Gemini](/en/docs-markdown/guides/features/sandboxes/gemini): Gemini Managed Agents self-hosted environments.
- [OpenCode](/en/docs-markdown/guides/features/sandboxes/opencode), [Pi](/en/docs-markdown/guides/features/sandboxes/pi), and SDK adapters such as the [OpenAI Agents SDK](/en/docs-markdown/guides/features/sandboxes/openai-agents).
- Any other harness through the [Tuist CLI](/en/docs-markdown/guides/features/sandboxes#cli), the API, MCP, or `ssh tuist.run`.

## One sandbox. Many ways to work.

- **Run your coding agent.** From a configured Tuist project, `tuist exec -- claude -p "Fix the failing tests"` syncs your checkout to a new Linux sandbox and runs Claude Code there.
- **Give your agent a Mac.** From a configured Tuist project, `tuist sandbox create --platform macos` starts a Mac. The [agent on Linux](/en/docs-markdown/guides/features/sandboxes#coding-agents) can sync changes and run Xcode builds and simulator tests there.
- **Run your own code.** With an [SSH key on your profile](/en/docs-markdown/guides/features/sandboxes#ssh), `ssh my-org+my-app@tuist.run make test` runs the test target in the `my-app` sandbox owned by the `my-org` organization with the project set up.

## Your agent starts where CI left off

An agent in a sandbox reuses builds your team and CI already produced, and can ask Tuist why a test failed: whether it also fails on the default branch, how often it has failed recently, and whether it is flaky. It reads that history through the [Tuist MCP server](/en/docs-markdown/guides/features/agentic-coding/mcp) or the Tuist CLI, then reruns the test in a sandbox against the cached build.

## How much will it cost?

You pay while a sandbox runs; paused and archived sandboxes are free. macOS costs $0.05 a minute ($3 an hour) whatever its shape. Linux is billed for the CPU and memory it uses: $0.048 per vCPU-hour, never less than its guaranteed CPU (a quarter vCPU per GB of memory), plus $0.006 per GB-hour, never less than its shape's memory: an 8 GB sandbox with 2 guaranteed vCPUs costs at least $0.144 an hour. Each month, sandboxes share the account's free runner minutes, 100 macOS and 2,500 Linux, credited by their value ($5 and $6). For example, 100 hours on that 8 GB Linux sandbox is $14.40, or $8.40 after the free minutes. See [sandbox billing terms](/en/docs-markdown/guides/features/sandboxes#pricing).

## Choose an approach

| Approach | Good fit | Tradeoff |
| --- | --- | --- |
| Tuist Sandboxes | Agents that build and test Xcode, Gradle, Bazel, Rust, or Elixir projects and benefit from a shared cache and macOS. | Account and per-member limits apply; build-system support differs by feature. |
| General-purpose agent sandboxes, such as E2B or Daytona | Agents that run generated code, start many environments from an SDK, or need features such as GPUs. | Check how your build cache and CI history reach the sandbox. |
| CI platforms with agent machines, such as Namespace Devboxes | Teams that want agent machines and CI runners from one provider. | Check which build systems the cache supports and what test history agents can read. |
| Developer laptops | One agent at a time on a machine you already have. | Sessions stop when the laptop sleeps, and parallel agents compete for one machine. |

## How Tuist Sandboxes compare with E2B, Daytona, and Namespace Devboxes

All four give an agent an isolated cloud machine that can keep its files between tasks. They differ in the operating systems they run and in what the machine already knows about your builds. Each entry comes from the provider's own documentation, checked on **2026-12-27**; it is written by Tuist and is not a ranking.

| Option | Operating systems | What survives when idle | What it documents for reusing work |
| --- | --- | --- | --- |
| [Daytona](https://www.daytona.com/docs/en/sandboxes) | Linux, Windows, and macOS, with GPUs on Linux | [Files, and memory after a pause](https://www.daytona.com/docs/en/persistence), for persistent sandboxes | [Volumes](https://www.daytona.com/docs/en/volumes) share files between sandboxes |
| [E2B](https://docs.e2b.dev/sandbox) | Linux | [Files and memory](https://docs.e2b.dev/sandbox/persistence) when paused | [Templates](https://docs.e2b.dev/template/quickstart) start sandboxes from a prepared environment |
| [Namespace Devboxes](https://namespace.so/docs/devbox) | Linux and macOS, with Windows in early access | [Files](https://namespace.so/docs/devbox/persistence), not memory | [Remote caches](https://namespace.so/docs/devbox/caching) for Bazel, Gradle, Turborepo, Pants, sccache, and Buck2 |
| [Tuist Sandboxes](/en/docs-markdown/guides/features/sandboxes) | Linux and macOS | Files, and memory while paused on its machine | [Shared cache](/en/docs-markdown/guides/features/cache) for Xcode, Gradle, Bazel, Rust, and Elixir, used by CI and laptops too |

Choose Tuist when an agent has to build and test a real project, especially one with Xcode, and should reuse what CI already built and see why a test failed. For more detail, read [Tuist vs Namespace](/marketing-markdown/compare/namespace) and the [macOS sandbox options](/marketing-markdown/compare/macos-agent-sandboxes).

## Start with one repository

Sign up at [tuist.dev](/users/register), then follow the [Sandboxes guide](/en/docs-markdown/guides/features/sandboxes) for your harness. Agents can create and drive sandboxes through MCP with `create_sandbox`; creating a Mac counts toward the account's limits, so agents ask before calling it.

Measure request-to-first-successful-build time, repeat-build time, and total charges, including prebuilds, before calling an environment faster or cheaper. See the [measurement guide](/en/docs-markdown/guides/features/sandboxes#measure-value).

## Questions before you start

### Who can use sandboxes?

Every Tuist account. Free-plan accounts share their monthly free runner minutes with sandboxes.

### How are sandboxes secured?

Each session runs in a separate virtual machine with its own kernel, filesystem, and encrypted disks. Organization admins can cap running sandboxes per member and limit access to each sandbox's creator. See [Security](/en/docs-markdown/guides/features/sandboxes#security).

### Can a coding agent build and test iOS apps in a sandbox?

Yes. A macOS sandbox runs on Apple silicon with the Xcode version you choose and the iOS Simulator. An agent can work entirely on the Mac, or stay on Linux and use a Mac only to build, test, and take screenshots.

### What happens to an idle sandbox?

It pauses and keeps its checkout, tools, and build products for the next message. A sandbox paused for 30 days is deleted with its disks, unless you created it as a [persistent sandbox](/en/docs-markdown/guides/features/sandboxes#persistent).
