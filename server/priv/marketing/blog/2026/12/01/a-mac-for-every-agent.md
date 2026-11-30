---
title: "A Mac for every coding agent"
category: "product"
tags: ["product", "sandboxes", "ai", "mcp", "macos", "linux"]
excerpt: "Tuist Sandboxes give every coding agent a Mac: run the whole session on macOS, or keep the agent on Linux and hand it a Mac, ready with your repository already built, only for the work that needs one. Both are open to every account today."
author: fortmarek
og_image_path: /marketing/images/blog/2026/12/01/a-mac-for-every-agent/og.png
cta_title: "Give your agent a Mac."
live: true
---

<!--
  BEFORE PUBLISHING, resolve every **[TBD: …]** marker below and in the Sandboxes docs:
  - Launch date: the folder date (2026/12/01) is a placeholder. Move this file and the image
    folder to the real date, and update og_image_path.
  - og.png is a crop of the simulated demo, not a real capture.
  - Limits for new accounts.
  - GA blockers (tracked from thread T-01a21880-35ee-7666-b442-95321c42dec0): the macOS create
    failure rate, and billing (the Stripe meter, and Macs at $0.05/min instead of the Linux rate card).
  - Confirm the Linux rate card ($0.048 per vCPU-hour, $0.006 per GiB-hour) is the launch price.
  - How an account outside Claude Code sets up a repository's ready Macs (today: a Tuist Linux
    environment's macos_setup_script).
  - Re-measure the performance numbers right before launch.
-->

Ask a team which coding agent they use, and you'll rarely get one answer. Someone lives in Claude Code, someone else moved to Codex last month, a third person runs a few cloud sessions from their phone while they're away from their desk. This might settle down eventually, but for now, using several harnesses is normal, and we don't think tools around agents should pick one for you.

Most of these agents work in the same kind of place: a Linux machine, either a container in the cloud or a remote box. That's fine for most software. It isn't fine for anyone building for Apple platforms. `xcodebuild`, the iOS Simulator, and Swift for iOS only run on macOS, so an agent on Linux can write your SwiftUI view, but it can't build it, run its tests, or look at it.

Today we're opening [Tuist Sandboxes](https://tuist.dev/en/docs/guides/features/sandboxes) to give those agents a Mac, in the two ways teams work with them: **run the whole session on a Mac**, or **keep the agent on Linux and give it a Mac only when the work needs one**. And for everything that doesn't need macOS, a Linux machine.

## Run the whole session on a Mac

Sometimes the simplest setup is the right one: the agent lives on a Mac, with Xcode and the simulators right where it edits. Tuist can run your agents' whole sessions on macOS:

- **Amp:** connect Tuist as your workspace's [orb provider](https://tuist.dev/en/docs/guides/features/sandboxes/amp), and pick the `macos` orb type, or `macos-xcode-26-1-1` for a specific Xcode, for threads that should run on a Mac.
- **Claude Code:** add a [Tuist macOS environment](https://tuist.dev/en/docs/guides/features/sandboxes/claude#claude-code), and developers pick it for cloud sessions from claude.ai, the desktop and mobile apps, or `claude --cloud`.
- **Claude Managed Agents:** start a session with `tuist_platform` set to `macos` in its metadata.

We've tuned these sessions to start fast and cost nothing while they wait:

- **The session pauses when the agent does.** After each turn the Mac pauses, and your next message resumes it with its files intact, so you pay for the minutes the agent works, not the hours it waits for you.
- **It starts from what you already have.** A Claude Code session starts from the same cached checkout as your Tuist runners and fetches only the commits it lacks, and the Mac already carries the Claude Code build it runs. <!-- TODO: confirm the macOS setup-script snapshot for Claude Code environments before mentioning it here. -->
- **It builds with your CI's toolchain and cache.** Each environment or orb type picks one of five Xcodes from the same images as your CI, and every command signs in to your account's cache on its own.
- **It knows where it is.** Every Mac carries a guide for coding agents, generated from its image, with its Xcode and simulators and where the repository is. Claude Code, Codex and Amp find it on their own.

## Or keep the agent on Linux and give it a Mac

For many sessions, though, a Mac for the whole session is more than the work needs. Apple's macOS license allows at most two macOS virtual machines per physical Mac. A Linux server can pack dozens of small microVMs; a Mac mini hosts two. We own our hardware and keep pushing the price per Mac down, as we wrote about when we [went down to the bare metal](/blog/2026/11/04/runners), but we can't move that limit.

And much of an agent's session doesn't need macOS. It reads files, edits them, searches the codebase, calls MCP tools, or thinks. Your team also uses several harnesses, and not all of them can run on a machine you provide.

So the other option splits the work: **the agent runs on Linux, wherever its harness puts it, and reaches for a Mac only for the work that actually needs one**, such as building, running tests, and launching the app in the simulator to take screenshots. If you use Amp, this will sound familiar: it's the same idea as Amp's macOS satellites. We wanted it for every harness.

### How it works

Connect your agent to the [Tuist MCP server](https://tuist.dev/en/docs/guides/features/agentic-coding/mcp) and install the Tuist CLI next to it. When the agent needs a Mac, it:

1. Creates one with `create_sandbox`, passing your repository and the Xcode your project pins.
2. Syncs your working copy with `tuist sandbox sync`, uncommitted changes included.
3. Runs `xcodebuild` or the simulator with `tuist sandbox exec`.
4. Copies results back, such as a simulator screenshot, with `tuist sandbox cp`.
5. Deletes the Mac when it's done.

The agent keeps editing files where it is. The Mac only ever gets a copy, so there's nothing to merge back and nothing to lose if it goes away.

<.live_component module={TuistWeb.Marketing.Components.Posts.Sandboxes.MacSession} id="mac-session" />

*A simulated session: the agent works on Linux and only uses the Mac to build, test and take a screenshot.*

You don't have to explain any of this to the agent. The `create_sandbox` tool tells it how to drive the Mac: when to sync, how to install your project's Tuist on it, how to run long builds in the background, and how to get files back. <!-- TODO: confirm after e2e testing --> In our testing, a plain "build this and show me how the onboarding screen looks" was enough.

### A Mac that's already built your project

A fresh Mac that has to clone your repository, install its tools and build it from scratch makes the agent wait before it learns anything. So when `create_sandbox` gets your repository, the Mac boots from a **ready snapshot** of it: the default branch is cloned, your setup script has run, and the build products are in place. The first sync sends only the files that differ, so Xcode rebuilds only what the agent changed. The snapshot also starts booting the newest Pro iPhone simulator, so it's ready by the time the first build ends. **[TBD: how an account sets up a repository's ready Macs outside Claude Code]**

On our own repository, that took a session from creating the Mac to its last test from about **12.5 minutes to about 5.6**, and the agent's warm build after its first edit takes **10 seconds**. Snapshots refresh from the default branch every six hours, so they don't fall behind. <!-- TODO: re-measure right before launch. -->

## Built for how agents work

Agents don't sit in a terminal, and their tool calls have time limits. The sandbox commands are built around that:

- **Long builds don't break a tool call.** `tuist sandbox exec --wait <seconds>` hands control back to the agent when the time is up, leaves the build running on the Mac, and prints the command that picks up its output where it stopped.
- **A busy fleet waits instead of failing.** When every Mac is taken, the server waits 25 seconds for one before it refuses, and `tuist sandbox create --wait-timeout 5m` keeps trying for longer. Agents pass a wait of their own.
- **Forgotten Macs clean up after themselves.** A Mac stays running for ten minutes after the agent's last command, so the next build starts right away, then pauses. Each sandbox has a lifetime, two hours by default and up to a day, renewed on every resume; when it ends, the sandbox is archived with its files, and a Mac left behind is deleted after 14 days.
- **The Xcode your project pins.** Macs offer Xcode 26.6 (the default), 26.1.1, 27.0, 27.1 and 27.2, from the same images as [Tuist Runners](/blog/2026/11/04/runners), so the agent builds with the same toolchain and simulators as your CI.

<!-- TODO: no claim that agents can tap or interact with the simulator; there's no tap tool. -->

## Close to your cache

The Macs run in the same racks as Tuist Runners, next to your team's cache. Every command the agent runs on a Mac gets a short-lived token for your account, so the project's pinned Tuist uses the same cache as your CI and your teammates without the agent handling any credentials.

## And a Linux machine for everything else

The rest of the session needs a machine too, and that machine doesn't have to be a laptop. **Linux sandboxes are open to every account too.** Run your Amp workspace's orbs or your Claude Code cloud sessions on Tuist, and every session gets its own Linux VM that keeps its checkout, build products and tools for the life of the session. When the agent goes idle, the sandbox pauses; its next message resumes it where it left off, running processes included.

Agents start and stop all day, so the time to get a machine back matters as much as the time to build on it. Over a day in production: <!-- TODO: re-measure right before launch. -->

- A new sandbox boots in **0.25 s** and a paused one resumes in **0.10 s** (medians).
- A sandbox restored from archive storage is back in **14.5 s** (median), 32 s at the 90th percentile.
- Pausing writes only what changed since the last pause, in **7.5 s** (median).

An agent mostly reads, thinks and waits, then builds in bursts. Every Linux sandbox has 16 vCPUs and bursts into its machine's idle cores. It's guaranteed a quarter of a vCPU per GiB of memory, and you can [guarantee it more](https://tuist.dev/en/docs/guides/features/sandboxes#guaranteed-cpu) for steady builds. Like the Macs, Linux sandboxes run next to your cache, so `tuist`, Gradle, Bazel and Cargo builds reuse what your CI already built.

## Set it up

For Claude Code:

```bash
claude mcp add --transport http tuist https://tuist.dev/mcp
```

For Codex:

```bash
codex mcp add tuist --url https://tuist.dev/mcp
codex mcp login tuist
```

Then install the Tuist CLI where the agent runs, for example in your cloud environment's setup script, and authenticate it with `tuist auth login` or a `TUIST_TOKEN` [account token](https://tuist.dev/en/docs/guides/server/authentication#account-tokens) with the `account:sandboxes:write` scope. The [sandboxes guide](https://tuist.dev/en/docs/guides/features/sandboxes#coding-agents) has the details, including which domain to allow when your environment restricts network access.

Agents ask before creating or deleting a Mac. To let Claude Code do both without asking, allow them in `.claude/settings.json`:

```json
{
  "permissions": {
    "allow": ["mcp__tuist__create_sandbox", "mcp__tuist__delete_sandbox"]
  }
}
```

Using Amp? The [Tuist Mac plugin](https://tuist.dev/en/docs/guides/features/sandboxes/amp#remote-mac) does the same with dedicated tools, and Tuist can be your workspace's [orb provider](https://tuist.dev/en/docs/guides/features/sandboxes/amp) for Linux and macOS orbs. For Claude Code cloud sessions and Claude Managed Agents, see the [Claude guide](https://tuist.dev/en/docs/guides/features/sandboxes/claude).

## Pricing

Sandboxes cost the same as [Tuist Runners](/blog/2026/11/04/runners), and you pay only while one runs. Paused and archived sandboxes cost nothing.

- **A Mac** costs **$0.05 a minute** ($3 an hour), the price of a macOS runner.
- **A Linux sandbox** is priced on the Linux runners' rate card: **$0.048 per vCPU-hour** and **$0.006 per GiB-hour of memory**. A running 8 GiB sandbox, the size of Amp's default orb, costs at least $0.14 an hour, and more only while it bursts.

The free minutes every account gets for runners each month, **100 macOS minutes** and **2,500 Linux minutes**, cover sandboxes too, shared between both. New accounts can run **[TBD: limits for new accounts]** at once.

## Try it

Sign up at [tuist.dev](https://tuist.dev), follow the [Sandboxes guide](https://tuist.dev/en/docs/guides/features/sandboxes), and give your agents a Mac. We'd love to hear which harnesses you use and where the Mac still gets in your agent's way, in the [community Slack](https://slack.tuist.dev).
