---
{
  "title": "e2e",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "Run e2e tests and agent-driven iOS checks from Linux or macOS on remote iOS simulators in Tuist Mac sandboxes."
}
---
# e2e {#e2e}

Run [e2e](https://e2e.com/docs) from a Linux or macOS workstation or CI runner while your iOS app runs on a simulator in a Tuist <.localized_link href="/guides/features/sandboxes">Mac sandbox</.localized_link>. Use the same target for automated tests and for an agent that needs to inspect, tap, or capture the app through e2e's MCP server.

> [!IMPORTANT]
> **Invite-only**
>
> [Contact us](mailto:contact@tuist.dev) to request macOS sandbox access for your Tuist account.

## Install and authenticate {#install}

You need Node.js 22.22.3 or later on the 22.x line, or Node.js 24.8 or later, and a Tuist CLI with `tuist sandbox port-forward` available on your `PATH`.

```bash
npm install -D @tuist/e2e@^0.1.0 @e2e-dev/mobile@^0.13.1 e2e@^0.26.1

tuist auth login
export TUIST_ACCOUNT_HANDLE=my-account
```

In CI, set `TUIST_TOKEN` from a stored <.localized_link href="/guides/server/authentication#account-tokens">account token</.localized_link> with the `account:sandboxes:write` scope instead of signing in interactively.

## Run a test on iOS {#test}

Create `e2e.config.ts` with an iOS target that opens the simulator's Settings app:

```ts
import { mobile } from "@e2e-dev/mobile"
import { tuistSimulators } from "@tuist/e2e"

export default {
  workers: 1,
  cleanupTimeout: 60_000,
  targets: [{
    name: "ios",
    engine: mobile({ platform: "ios", device: tuistSimulators() }),
    app: { bundleId: "com.apple.Preferences" },
  }],
}
```

Save this smoke test as `tests/settings.e2e.ts`:

```ts
import { test } from "@e2e-dev/mobile"
import { expect } from "e2e"

test("opens iOS Settings", async ({ app, device }) => {
  await app.open()
  expect((await device.foregroundApp()).bundleId).toBe("com.apple.Preferences")
  await app.screenshot()
})
```

```bash
npx e2e run --target ios
```

To test your own app, replace `app` with `{ appPath: "./artifacts/MyApp.app" }`. Build the app for an Apple silicon iOS simulator first. The adapter installs the `.app` bundle; it doesn't compile the app or install an `.ipa` built for a physical device.

## Give an agent access to the simulator {#mcp}

Register `npx e2e mcp --target ios` as a stdio MCP server in your agent, with its working directory set to the folder containing `e2e.config.ts`. Ask the agent to open an `ios` session, observe the app, tap a visible control, and take a screenshot. Close the session when finished.

## Simulator and sandbox lifecycle {#lifecycle}

The adapter defaults to Xcode 26.6, iOS 26.5, and iPhone 17 Pro. To change them, pass `xcode`, `runtime`, and `device` to `tuistSimulators()` with a compatible Xcode version and CoreSimulator runtime and device type identifiers.

Each worker or MCP session allocates a billable Mac sandbox and connects through an authenticated tunnel. The adapter deletes the sandbox on teardown. If the client exits before cleanup, the sandbox has a 30-minute runtime limit. The adapter supports iOS simulators only.
