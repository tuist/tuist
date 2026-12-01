---
title: "Sandboxes for every coding agent"
category: "product"
tags: ["product", "sandboxes", "ai", "mcp", "linux", "macos"]
excerpt: "Tuist Sandboxes give coding agents a machine that knows your stack: Linux sandboxes wired into your Rust, Elixir, Gradle and Bazel builds and your team's cache, and Macs for anyone building for Apple platforms. Both are open to every account today."
author: fortmarek
og_image_path: /marketing/images/blog/2026/12/01/sandboxes-for-every-coding-agent/og.png
cta_title: "Give your agents a machine that knows your stack."
live: true
---

<!--
  BEFORE PUBLISHING, resolve every **[TBD: …]** marker below and in the Sandboxes docs:
  - Launch date: the folder date (2026/12/01) is a placeholder. Move this file and the image
    folder to the real date, and update og_image_path.
  - og.png is a crop of the old simulated demo, not a real capture.
  - Limits for new accounts.
  - GA blockers (tracked from thread T-01a21880-35ee-7666-b442-95321c42dec0): the macOS create
    failure rate, and billing (the Stripe meter, and Macs at $0.05/min instead of the Linux rate card).
  - Rates checked against Tuist.Sandboxes.Pricing on main (1e0137f): $0.048/vCPU-h, $0.006/GiB-h, Mac $0.05/min.
    Sandbox usage is free early access until sandboxes_billing_starts_at is set; set it for launch.
  - How an account outside Claude Code sets up a repository's ready Macs (today: a Tuist Linux
    environment's macos_setup_script).
  - Re-measure the performance numbers right before launch.
-->

Ask a team which coding agent they use, and you'll rarely get one answer. Someone lives in Claude Code, someone else moved to Codex last month, a third person runs a few cloud sessions from their phone while they're away from their desk. This might settle down eventually, but for now, using several harnesses is normal, and we think a platform like Tuist should embrace that diversity.

What every one of those agents needs is a machine. It can be a local one, but as we run more and more agents in parallel, we hit the ceiling of a machine really quickly. We strongly believe more and more development will move to remote environments. The benefits of running sessions remotely span beyond just having access to more parallel compute. We shouldn't be worried to close a laptop. We should be able to start working on an idea from anywhere, from _any_ device, not be strapped to our laptops.

Once you've decided you want to move to remote sessions, it's time to choose a provider for your compute. There are many, many solutions out there, but they are typically a generic container in the cloud, and doesn't deeply integrate with your tech stack. The agent can edit your code there, but every build, test run and dependency fetch typically starts from zero and is not shared with the work your CI does.

Today, we're announcing [Tuist Sandboxes](https://tuist.dev/en/docs/guides/features/sandboxes): machines for your agents, deeply integrated with your stack. **Linux sandboxes** for Rust, Elixir, Gradle, Bazel and everything else that builds on Linux, and **macOS sandboxes** for anyone building for Apple platforms. All with build caching, selective testing, flaky test detection, and more out-of-the-box.

## A machine that knows your stack

Run your Amp workspace's orbs, your Claude Code cloud sessions or your Claude Managed Agents on Tuist, and every session gets its own Linux VM that keeps its checkout, build products and tools for the life of the session.

What makes it more than a VM is that it's wired into the same Tuist your team and CI already use:

- **Your cache, signed in.** Every session signs in to your account on its own, without a token to paste. Rust builds through `tuist cargo` reuse the crates your CI compiled, Mix with `tuist_ex` restores compiled Hex and Git dependencies, and Gradle and Bazel builds read the same remote cache. <!-- TODO: confirm the Gradle plugin and Bazel sign in on their own in Amp orbs and Claude Code sessions, not only the Tuist CLI and tuist_ex. -->
- **Next to the cache.** Sandboxes run on the same fleet as [Tuist Runners](/blog/2026/11/04/runners), next to your team's cache. <!-- TODO: Linux sandboxes don't get the in-rack TUIST_CACHE_ENDPOINT today (docs: "such as on macOS"); confirm before claiming they're faster than over the internet. -->
- **Your insights, as tools.** Through the [Tuist MCP server](https://tuist.dev/en/docs/guides/features/agentic-coding/mcp), the agent can ask which tests are flaky, why the last CI build failed, or which crate holds a build back, from the same build and test insights you see in the dashboard.
- **A warm start.** A Claude Code session starts from the same cached checkout as your Tuist runners and fetches only the commits it lacks.

Agents start and stop all day, so the time to get a machine back matters as much as the time to build on it. Over a day in production: <!-- TODO: re-measure right before launch. -->

- A new sandbox boots in **0.25 s** and a paused one resumes in **0.10 s** (medians).
- A sandbox restored from archive storage is back in **14.5 s** (median), 32 s at the 90th percentile.
- Pausing writes only what changed since the last pause, in **7.5 s** (median).

When the agent goes idle, the sandbox pauses; its next message resumes it where it left off, running processes included.

### Sized for bursts, billed for use

An agent mostly reads, thinks and waits, then builds in bursts. A machine sized for its peak sits idle most of the session, and one sized for its average runs out of room at the first link step. So Linux sandboxes burst, in CPU and in memory, and you pay for what they use:

- **CPU.** Every Linux sandbox boots with 16 vCPUs and uses its machine's idle cores. It's guaranteed a quarter of a vCPU per GiB of memory, or 1, 2, 4 or 8 vCPUs if you [guarantee it more](https://tuist.dev/en/docs/guides/features/sandboxes#guaranteed-cpu) for steady builds. It's billed for the larger of its guarantee and the CPU it actually used, never for the 16 vCPUs it can reach.
- **[Memory](https://tuist.dev/en/docs/guides/features/sandboxes#memory-bursting).** The size you pick is the memory the sandbox is guaranteed. When a build needs more, the sandbox grows up to 16 GiB while its machine has room, and hands the memory back within about half a minute of the burst ending. It's billed for the larger of its size and what it actually held, and idle file cache doesn't count. <!-- TODO: confirm how shapes of 16 GiB and more (32, 44 GiB in the docs) burst before launch; the 16 GiB ceiling is ours, not user-set. -->
- **A running command is never killed to make room.** When a machine runs short, idle sandboxes above their size are paused first.

## And a Mac, when you build for Apple

`xcodebuild`, the iOS Simulator, and Swift for iOS only run on macOS. An agent on a generic Linux machine can write your SwiftUI view, but it can't build it, run its tests, or look at it. That's the part almost nobody else offers, and it comes in the two ways teams work with agents.

### Run the whole session on a Mac

Sometimes the simplest setup is the right one: the agent lives on a Mac, with Xcode and the simulators right where it edits.

- **Amp:** pick the `macos` orb type, or `macos-xcode-26-1-1` for a specific Xcode, for threads that should run on a Mac.
- **Claude Code:** add a [Tuist macOS environment](https://tuist.dev/en/docs/guides/features/sandboxes/claude#claude-code), and developers pick it for cloud sessions from claude.ai, the desktop and mobile apps, or `claude --cloud`.
- **Claude Managed Agents:** start a session with `tuist_platform` set to `macos` in its metadata.

We've tuned these sessions like the Linux ones: the Mac pauses after each turn so you pay for the minutes the agent works, it builds with one of five Xcodes from the same images as your CI, and it carries a guide for coding agents with its Xcode, simulators and where the repository is, which Claude Code, Codex and Amp find on their own. <!-- TODO: confirm the macOS setup-script snapshot for Claude Code environments before mentioning it here. -->

### Or keep the agent on Linux and give it a Mac

Much of an agent's session doesn't need macOS, and Apple's license allows at most two macOS VMs per physical Mac, so a Mac is the scarcer machine. The other option splits the work: **the agent runs on Linux, wherever its harness puts it, and reaches for a Mac only to build, test and launch the app in the simulator**.

Connect your agent to the [Tuist MCP server](https://tuist.dev/en/docs/guides/features/agentic-coding/mcp) and install the Tuist CLI next to it. When the agent needs a Mac, it creates one with `create_sandbox`, syncs your working copy with `tuist sandbox sync`, runs `xcodebuild` or the simulator with `tuist sandbox exec`, copies results back with `tuist sandbox cp`, and deletes the Mac when it's done. The Mac only ever gets a copy, so there's nothing to merge back.

<.live_component module={TuistWeb.Marketing.Components.Posts.Sandboxes.MacSession} id="mac-session" />

*A simulated session: the agent works on Linux and only uses the Mac to build, test and take a screenshot.*

You don't have to explain any of this to the agent; the `create_sandbox` tool tells it how to drive the Mac. <!-- TODO: confirm after e2e testing --> In our testing, a plain "build this and show me how the onboarding screen looks" was enough.

When `create_sandbox` gets your repository, the Mac boots from a **ready snapshot** of it: the default branch cloned, your setup script run, and the build products in place, so Xcode rebuilds only what the agent changed. **[TBD: how an account sets up a repository's ready Macs outside Claude Code]** On our own repository, that took a session from creating the Mac to its last test from about **12.5 minutes to about 5.6**, with a **10-second** warm build after the agent's first edit. <!-- TODO: re-measure right before launch. -->

## Built for how agents work

Agents don't sit in a terminal, and their tool calls have time limits. On both platforms:

- **Long builds don't break a tool call.** `tuist sandbox exec --wait <seconds>` hands control back to the agent when the time is up, leaves the build running, and prints the command that picks up its output where it stopped.
- **A busy fleet waits instead of failing.** When every machine is taken, the server waits before it refuses, and `tuist sandbox create --wait-timeout 5m` keeps trying for longer.
- **Forgotten sandboxes clean up after themselves.** A sandbox pauses when it's idle, is archived with its files when its lifetime ends, and is deleted after 14 days if nobody comes back to it.
- **No long-lived credentials.** Every command gets a short-lived token for your account, so the agent never handles a cache or API credential.

<!-- TODO: no claim that agents can tap or interact with the simulator; there's no tap tool. -->

## Set it up

- **Amp:** connect Tuist as your workspace's [orb provider](https://tuist.dev/en/docs/guides/features/sandboxes/amp) for Linux and macOS orbs. The [Tuist Mac plugin](https://tuist.dev/en/docs/guides/features/sandboxes/amp#remote-mac) gives any thread a Mac.
- **Claude Code cloud sessions and Claude Managed Agents:** see the [Claude guide](https://tuist.dev/en/docs/guides/features/sandboxes/claude).
- **Any other agent that should reach for a Mac:** add the MCP server.

```bash
claude mcp add --transport http tuist https://tuist.dev/mcp
codex mcp add tuist --url https://tuist.dev/mcp
```

Then install the Tuist CLI where the agent runs and authenticate it with `tuist auth login` or a `TUIST_TOKEN` [account token](https://tuist.dev/en/docs/guides/server/authentication#account-tokens) with the `account:sandboxes:write` scope. The [sandboxes guide](https://tuist.dev/en/docs/guides/features/sandboxes#coding-agents) has the details, including which domain to allow when your environment restricts network access.

## Pricing

Sandboxes cost the same as [Tuist Runners](/blog/2026/11/04/runners), and you pay only while one runs. Paused and archived sandboxes cost nothing.

- **A Linux sandbox** is priced on the Linux runners' rate card: **$0.048 per vCPU-hour** and **$0.006 per GiB-hour of memory**, billed on the larger of what it's guaranteed and what it used. A running 8 GiB sandbox, the size of Amp's default orb, costs $0.144 an hour (2 vCPUs and 8 GiB), the price of the same Linux runner, and more only for the CPU and memory it bursts into, while it uses them.
- **A Mac** costs **$0.05 a minute** ($3 an hour), the price of a macOS runner.

The free minutes every account gets for runners each month, **2,500 Linux minutes** and **100 macOS minutes**, cover sandboxes too, shared between both. New accounts can run **[TBD: limits for new accounts]** at once.

## Try it

Sign up at [tuist.dev](https://tuist.dev), follow the [Sandboxes guide](https://tuist.dev/en/docs/guides/features/sandboxes), and give your agents a machine that knows your stack. We'd love to hear which harnesses and ecosystems you use, in the [community Slack](https://slack.tuist.dev).
