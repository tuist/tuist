---
{
  "title": "Pi",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "Run Pi and Pi Durable coding tools in Tuist Sandboxes on Linux or on macOS with Xcode."
}
---
# Pi {#pi}

Use a Tuist <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link> as the workspace for [Pi](https://github.com/earendil-works/pi) or [Pi Durable](https://github.com/earendil-works/pi/tree/main/packages/durable). Pi keeps its conversation and model credentials on your machine or worker. The coding tools read and edit files and run commands in the sandbox. A macOS sandbox includes Xcode, so Pi can build and test Apple-platform code from a Linux host.

## Set up the adapter {#setup}

The adapter requires Node.js 22.19 or later. It authenticates the same way as the Tuist CLI:

- **Sign in from Pi.** Run `/tuist-login` in a session, or start Pi with `--tuist-login`. Pi shows a short code to approve in the browser. The session is stored with the Tuist CLI's, so signing in with Pi, `tuist auth login`, or `mix tuist.login` signs in all of them, and they refresh it without conflicting. The first time you use a sandbox, Pi asks which of your accounts to use and remembers the choice for the conversation.
- **Use an account token.** For CI or a Pi Durable worker, create an <.localized_link href="/guides/server/authentication#account-tokens">account token</.localized_link> with the `account:sandboxes:write` scope and set `TUIST_TOKEN` to it and `TUIST_ACCOUNT_HANDLE` to its account. `TUIST_TOKEN` takes precedence over a stored session.

The adapter does not pass the host's environment variables or credentials to Pi's remote shell.

## Run Pi on a Mac sandbox {#cli}

With Pi 1.9 installed and `@tuist/pi-sandbox` 0.1.0 or later available on npm, install the Pi package once, then start a sandbox session:

```bash
pi install npm:@tuist/pi-sandbox
pi --tuist-login --tuist-sandbox macos
```

Leave out `--tuist-login` once you're signed in. Ask Pi to run `xcodebuild -version`. Its `bash`, `read`, `write`, and `edit` tools, as well as `!` and `!!` shell commands, use the sandbox. Use `--tuist-sandbox linux` for Linux, or start plain `pi` and use `/tuist-sandbox` to choose a sandbox at runtime. When the model reads a PNG, JPEG, GIF, or WebP file from the sandbox, such as a simulator screenshot, Pi passes it to the model as an image and shows it inline in terminals that support images.

Other extensions and MCP tools can still run on the host. To load only this extension and disable MCP, run:

```bash
pi --no-extensions --no-mcp -e npm:@tuist/pi-sandbox \
  --tuist-sandbox macos
```

## Switch or resume a sandbox {#switch}

Run `/tuist-sandbox` to create a new Mac or Linux sandbox, reconnect to the remembered sandbox, or attach to a recent sandbox from your account or by ID. Pi saves the sandbox ID and working directory with the conversation. When you reopen the conversation, Pi reconnects on the first tool call. If the sandbox is no longer available, use `/tuist-sandbox` to pick another.

The extension pauses sandboxes it creates when you switch or quit, preserving their files. It only disconnects from sandboxes you attach to. You can also set `TUIST_SANDBOX_ID` and `TUIST_SANDBOX_CWD` before starting Pi. Your local checkout is not mounted; use a sandbox with your repository already checked out or have Pi clone it there.

## Run Pi Durable tools in a sandbox {#durable}

Run `npm install @tuist/pi-sandbox` in your Pi Durable app once 0.1.0 is available. To try from source, run `npm pack` in the adapter directory and install the tarball instead. Pass the sandbox's `env` to `Harness.open` along with your model catalog and Durable storage:

```ts
import { BACKGROUND_CONTEXT } from "@earendil-works/chord/context"
import { createRegistry, Harness } from "@earendil-works/pi-durable"
import { CodingTools } from "@earendil-works/pi-durable/tools"
import { createTuistPiSandbox } from "@tuist/pi-sandbox"

const sandbox = await createTuistPiSandbox({ platform: "darwin" })
const registry = createRegistry()
registry.install(CodingTools)

const harness = await Harness.open(storage, {
  models,
  registry,
  env: () => sandbox.env,
}, BACKGROUND_CONTEXT)
```

The example shares the sandbox across all conversations in the harness. To give each conversation its own sandbox, save the sandbox ID and working directory with that conversation and have `env` look them up. Use `resumeTuistPiSandbox({ sandboxId, cwd })` to reconnect to the same files after a worker restart. Commands that were running on the old connection do not resume.

When the worker shuts down, close the harness first. Call `sandbox.close()` to disconnect, `sandbox.stop()` to pause the VM and keep its disk, or `sandbox.destroy()` to delete it when the conversation no longer needs it.
