---
title: "Run iOS end-to-end tests on remote simulators with e2e and Tuist"
category: "product"
tags: ["product", "sandboxes", "testing", "e2e", "ios", "macos", "mcp", "ai"]
excerpt: "With @tuist/e2e, you can run e2e iOS test suites and agent-driven simulator checks from Linux, macOS, or CI against remote iOS simulators in Tuist sandboxes."
author: pepicrft
cta_title: "Run iOS end-to-end tests without managing Macs."
live: true
---

When you run iOS end-to-end tests, one Mac sets a ceiling on how much you can do at once. Simulators share its CPU and memory, so adding more parallel CI jobs or coding agents eventually means waiting for capacity or managing more Macs.

To run at higher concurrency, your CI workflows and coding agents need access to a shared pool of resources across Macs, without your team having to manage the fleet. We built [Tuist Sandboxes](/blog/2026/12/08/sandboxes-for-every-coding-agent) to give those workflows access to Macs on demand. We're working toward making simulators a platform building block too, with a ready-to-use API and warm sessions that keep the time between requesting a simulator and using it to a minimum.

We thought this would be a great fit for [e2e](https://e2e.com), which is making UI tests easier to write and run. Engineers can describe flows and assertions in TypeScript, and coding agents can inspect the screen, tap controls, and verify changes through MCP. Tuist provides the remote Macs and simulators those tests run on.

With [`@tuist/e2e`](https://www.npmjs.com/package/@tuist/e2e), you can connect your e2e iOS target to Tuist and run against remote simulators from macOS, Linux, or CI. Your team can run more test sessions at once without operating its own Mac fleet.

That also separates where you run the test from where you run the app. A Linux CI worker can execute the TypeScript suite while the app runs on a remote iOS simulator. A coding agent can keep its checkout and tools in its existing environment and request an iOS session when it needs to check a change.

## Walkthrough

<iframe title="Test iOS apps with e2e and Tuist Sandboxes" width="560" height="315" src="https://www.youtube-nocookie.com/embed/gsHQuR7jYpg" loading="lazy" referrerpolicy="strict-origin-when-cross-origin" allow="fullscreen" allowfullscreen style="display: block; width: 100%; height: auto; aspect-ratio: 16 / 9; border: 0;"></iframe>

## One config change for remote iOS simulators

An e2e project declares its targets in `e2e.config.ts`. To run against Tuist instead of a local simulator, install `@tuist/e2e` alongside `e2e` and `@e2e-dev/mobile`, authenticate with `tuist auth login` (or `TUIST_TOKEN` in CI), and pass `tuistSimulators()` as the mobile engine's device provider:

```ts
import { defineConfig } from "e2e"
import { mobile } from "@e2e-dev/mobile"
import { tuistSimulators } from "@tuist/e2e"

export default defineConfig({
  workers: 1,
  cleanupTimeout: 60_000,
  targets: [
    {
      name: "ios",
      engine: mobile({
        platform: "ios",
        device: tuistSimulators(),
      }),
      app: { appPath: "./artifacts/Tasks.app" },
    },
  ],
})
```

Your tests stay in TypeScript. If you've used Vitest or Playwright, you'll recognize the test and assertion structure:

```ts
import { test } from "@e2e-dev/mobile"
import { expect } from "e2e"

test("adds a release task and marks it complete", async ({ app, screen }) => {
  await app.restart()
  await screen.getByTestId("new-task-input").fill("Publish release notes")
  await screen.getByTestId("add-task-button").tap()
  await expect(screen.getByRole("button", "Publish release notes")).toBeVisible()
  await app.screenshot("tasks-completed")
})
```

Run `npx e2e run --target ios` from any Linux or macOS machine. `@tuist/e2e` handles the remote simulator session, installs your simulator `.app` bundle, and brings screenshots back locally. Tuist manages the infrastructure and cleanup.

Build your app for an Apple silicon iOS simulator before running the suite, then point `appPath` at that `.app` bundle. You can use the same build across test sessions; the adapter installs it on the remote simulator. Keep the flows and assertions in your test files, with the simulator provider in the target configuration.

## Same target for CI suites and coding agents

Because the simulator provider lives in `e2e.config.ts`, CI suites and coding agents use the same iOS target. Your team keeps the choice of app and simulator in the repository alongside the tests.

In CI, build the simulator `.app` bundle once and make it available to the workers running `npx e2e run --target ios`. Authenticate with an account token scoped to `account:sandboxes:write`. As you add test workers, Tuist provides the Macs they need, so your team doesn't have to assign jobs to machines or maintain the fleet.

For coding agents, register `npx e2e mcp --target ios` as a stdio MCP server in Claude Code, Codex, Amp, or another MCP-capable agent. The agent can open a session, inspect the screen, and interact with your app even when the agent itself runs on Linux.

For example, after changing the task-entry screen shown in the walkthrough, an agent can open the app, add a task, and check that it appears in the list. It can take a screenshot for you to review as well. You can keep a repeatable check of that flow in your TypeScript suite and run it in CI, using the same remote simulator provider.

## Simulators as a platform building block

We're working toward making a simulator something your tools can request through an API whenever they need to run an app. A CI job needs enough sessions to run its tests in parallel. An agent might need one for a short check after an edit. Both should be able to ask for the capacity they need and release it when they're done, without managing the Macs underneath.

We're focusing on warm availability and efficient use of the fleet, so more of a session goes toward testing and less toward getting the environment ready. For your team, that means a shorter wait to interact with the app and less infrastructure to operate. The e2e integration brings that work into the test configuration and agent tools you already use.

## Try it

Tuist Sandboxes are available on demand to every Tuist account. Each e2e worker or MCP session requests a billable Mac sandbox, and the adapter releases it when the session ends. Your team can use remote simulators as needed without keeping its own Macs running between test sessions.

Follow the [e2e guide](/en/docs/guides/features/sandboxes/e2e) to install the packages, authenticate, and run your first iOS test. The guide also covers Xcode and runtime options. For other ways to use a Mac from your tools, see the [Tuist Sandboxes documentation](/en/docs/guides/features/sandboxes).

If you're bringing an existing e2e suite or connecting an agent, we'd like to hear how it goes. Share your setup with us on [X](https://x.com/tuistdev) or [LinkedIn](https://www.linkedin.com/company/tuistio), or email [contact@tuist.dev](mailto:contact@tuist.dev).
