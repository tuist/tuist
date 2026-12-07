---
title: "Sandboxes for every coding agent"
category: "product"
tags: ["product", "sandboxes", "ai", "mcp", "linux", "macos"]
excerpt: "Tuist Sandboxes give coding agents a machine that deeply integrates with your stack, be it Xcode, Gradle, Rust, Elixir, or Bazel."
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
  - GA blockers (tracked from thread T-01a21880-35ee-7666-b442-95321c42dec0): the macOS create
    failure rate, and billing (the Stripe meter, and Macs at $0.05/min instead of the Linux rate card).
  - Rates checked against Tuist.Sandboxes.Pricing on main (1e0137f): $0.048/vCPU-h, $0.006/GiB-h, Mac $0.05/min.
    Sandbox usage is free early access until sandboxes_billing_starts_at is set; set it for launch.
  - Prebuilds (ready Macs) are live on production (main db8616de54): `[sandbox.macos] prebuild`/`boot`
    in tuist.toml, docs at #ready-macs, #prebuilds-from-ci and #prebuild-schedule. The feature is called
    "Prebuilds" everywhere; don't use the old "snapshot builds" name.
-->

More and more of our development now happens in remote environments, and it changes how we work. A session keeps going when you close your laptop. You can pick an idea up from any device, a teammate can join you in the same session, and you can run as many agents in parallel as the work needs, not as many as one laptop fits. It doesn't matter which agent you pick, either: someone on your team lives in Claude Code, someone else moved to Codex last month, and the environment should work for both.

When we moved our own work to remote environments, we found agents wasting a ton of time checking their work. Most providers give you a generic container, so every build, test run and dependency fetch starts from zero, disconnected from what your CI already did. But that's the problem Tuist has spent years solving: a shared build cache, selective testing, flaky test detection, and runners that sit right next to the cache.

So we built on it. Today, we're announcing [Tuist Sandboxes](https://tuist.dev/en/docs/guides/features/sandboxes): machines for your agents, built to integrate deeply with your favorite ecosystem, be it Xcode, Rust, Elixir, Gradle or Bazel.

Tuist Sandboxes support both Linux and macOS, and every account can use them today. Here's what's in them and how they're different from the sandboxes you might have come across.

## A different kind of machine

What makes our sandboxes more than just a VM is that they're wired into the rest of the Tuist platform:

- **Seamless access to your cache.** Every session signs in to your account on its own, without a token to paste, so you get access to your remote cache out of the box.
- **Next to the cache.** Sandboxes run on the same fleet as [Tuist Runners](/blog/2026/11/04/runners). When your account has a cache in the same rack, sessions reach it directly, so those hits don't cross the internet.
- **Your insights, as tools.** Through the [Tuist MCP server](https://tuist.dev/en/docs/guides/features/agentic-coding/mcp), the agent can ask which tests are flaky, why the last CI build failed, or which crate holds a build back, from the same build and test insights you see in the dashboard.
- **A warm start.** Your sessions share prewarmed setup steps and checkouts, so they can start doing actual work as soon as possible.

### Sized for bursts, billed for use

An agent mostly reads, thinks and waits, then builds in bursts. A machine sized for its peak sits idle most of the session, and one sized for its average runs out of room at the first link step. So Linux sandboxes burst, in CPU and in memory, and you pay for what they use:

- **CPU.** Every Linux sandbox boots with 16 vCPUs and uses its machine's idle cores. It's guaranteed a quarter of a vCPU per GiB of memory, or 1, 2, 4 or 8 vCPUs if you [guarantee it more](https://tuist.dev/en/docs/guides/features/sandboxes#guaranteed-cpu) for steady builds. It's billed for the larger of its guarantee and the CPU it actually used, never for the 16 vCPUs it can reach.
- **[Memory](https://tuist.dev/en/docs/guides/features/sandboxes#memory-bursting).** The size you pick is the memory the sandbox is guaranteed. When a build needs more, the sandbox grows up to 16 GiB while its machine has room, and hands the memory back within about half a minute of the burst ending. It's billed for the larger of its size and what it actually held, and idle file cache doesn't count.
- **A running command is never killed to make room.** When a machine runs short, idle sandboxes above their size are paused first.

### Yes, we have macOS sandboxes, too

Tuist's roots are in the Apple ecosystem, so of course we have macOS sandboxes, too. If you need to build on Apple platforms, you can start your session in a macOS sandbox and get access to all the tools you need in your day-to-day, like Xcode and simulators. They run exclusively on M5 Pros, with remote caching and selective testing out of the box, so you can make the most of your macOS minutes.

A Mac doesn't have to start from zero, either. Add a prebuild script to your repository's `tuist.toml`, and Tuist keeps a [prebuild](https://tuist.dev/en/docs/guides/features/sandboxes#ready-macs) of it: your default branch, cloned, with its dependencies installed and already built. Every Mac created for the repository boots from it, whether it runs the whole session or serves as a sidecar, so the first build only compiles what changed. A boot script then handles what can't be shared, such as starting services or signing in with the developer's own credentials. Refresh the prebuild from CI or on a schedule.

We additionally integrate with harnesses like [Amp](https://tuist.dev/en/docs/guides/features/sandboxes/amp), [Claude Code](https://tuist.dev/en/docs/guides/features/sandboxes/claude#claude-code) and [Claude Managed Agents](https://tuist.dev/en/docs/guides/features/sandboxes/claude#managed-agents). And you (or your agent) can create and drive a Mac through the [Tuist CLI](https://tuist.dev/en/docs/guides/features/sandboxes#cli), API or [MCP server](https://tuist.dev/en/docs/guides/features/agentic-coding/mcp). The [Sandboxes guide](https://tuist.dev/en/docs/guides/features/sandboxes) has the setup for each.

### Or keep the agent on Linux with a Mac sidecar

While you can run whole sessions on macOS, a lot of an agent's session doesn't need macOS. And since Apple's license allows at most two macOS VMs per physical Mac, a Mac will always be the scarcer machine compared to Linux and optimizations like CPU and memory bursting, which we do for Linux, don't make sense on macOS. Instead, give it a **Mac sidecar**: **your agent can run on Linux, wherever its harness puts it, and reaches for a Mac only to check its own work**: build the app, run the tests, and look at it in the simulator.

Connect your agent to the [Tuist MCP server](https://tuist.dev/en/docs/guides/features/agentic-coding/mcp) and give it the Tuist CLI. When it needs to build, test or look at the app, it asks for a Mac, runs the work there on a copy of its changes, validates them, takes a screenshot, and hands the result back to the agent running on Linux. There's nothing to merge back, and several agents can each check their own change on their own Mac at once.

<.live_component module={TuistWeb.Marketing.Components.Posts.Sandboxes.MacSession} id="mac-session" />

*A real Claude session: the agent edits on Linux, then builds and screenshots the app on a Mac sidecar. Cropped, with idle time removed. Playback is at normal speed.*

You don't have to explain any of this to the agent; the MCP server tells it how to drive the Mac. In our testing, a plain "build this and show me how the onboarding screen looks" was enough.

And next, we're bringing remote execution to the Mac too. Building things that only build on a Mac, such as iOS apps, will become even more seamless and faster.

## Pricing

Sandboxes cost the same as [Tuist Runners](/blog/2026/11/04/runners), and you pay only while one runs. Paused and archived sandboxes cost nothing.

- **A Linux sandbox** is priced on the Linux runners' rate card: **$0.048 per vCPU-hour** and **$0.006 per GiB-hour of memory**, billed on the larger of what it's guaranteed and what it used.
- **A Mac** starts at **$0.05 a minute** ($3 an hour), the price of a macOS runner.

## Try it

Sign up at [tuist.dev](https://tuist.dev), then paste this into your coding agent:

```text
Set up Tuist Sandboxes for this repository. Follow the guide at
https://tuist.dev/en/docs/guides/features/sandboxes
```

The [Sandboxes guide](https://tuist.dev/en/docs/guides/features/sandboxes) covers Amp, Claude Code, Claude Managed Agents and every other harness. We'd love to hear which harnesses and ecosystems you use. Tell us on [X](https://x.com/tuistdev) or [LinkedIn](https://www.linkedin.com/company/tuistio), or email us at [contact@tuist.dev](mailto:contact@tuist.dev).
