---
{
  "title": "OpenCode",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "Run OpenCode's coding tools in Tuist Sandboxes on Linux or on macOS with Xcode."
}
---
# OpenCode {#opencode}

Use a Tuist <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link> as the workspace for [OpenCode](https://opencode.ai). OpenCode keeps its interface, conversations and model credentials on your machine. Its coding tools read, edit and search files and run commands in the sandbox, on Linux or on macOS. Use a Linux sandbox for most projects, and a macOS sandbox, which includes Xcode and simulators, to build, test and run Apple-platform apps from any machine.

## Install the plugin {#install}

The plugin works with OpenCode 1.18.29 or later and OpenCode 2. Add `@tuist/opencode-sandbox` to the plugins in your global `~/.config/opencode/opencode.json`, or in a project's `opencode.json` to use sandboxes only in that project.

On OpenCode 2:

```json
{
  "plugins": [{ "package": "@tuist/opencode-sandbox" }]
}
```

On OpenCode 1:

```json
{
  "plugin": ["@tuist/opencode-sandbox"]
}
```

Start OpenCode and ask it to run `uname -a`. The first tool call creates a Linux sandbox, which takes a few seconds.

To use macOS sandboxes by default, set the `platform` option. They take up to a minute to start.

```json
{
  "plugins": [
    { "package": "@tuist/opencode-sandbox", "options": { "platform": "macos" } }
  ]
}
```

On OpenCode 1, the entry is `["@tuist/opencode-sandbox", { "platform": "macos" }]`. Either way, `/tuist-sandbox macos` or `/tuist-sandbox linux` switches a single session.

## Sign in {#sign-in}

The plugin authenticates the same way as the Tuist CLI:

- **Sign in from OpenCode.** If you ran `tuist auth login`, OpenCode uses that session and refreshes it without conflicting with the CLI. Otherwise, the first tool call opens your browser to sign in. OpenCode 2 shows a sign-in prompt in the session with the link and the code to check, and dismissing it cancels signing in. OpenCode 1 shows the code in a notification and in the tool's title. On OpenCode 2, `/tuist-login` signs in ahead of time. The session is shared with the Tuist CLI, so you sign in once for both.
- **Use an account token.** For CI, create an <.localized_link href="/guides/server/authentication#account-tokens">account token</.localized_link> with the `account:sandboxes:write` scope and set `TUIST_TOKEN` to it and `TUIST_ACCOUNT_HANDLE` to its account. `TUIST_TOKEN` takes precedence over a stored session.

If you belong to several organizations, OpenCode 2 asks which account owns the session's sandboxes. On OpenCode 1, or to skip the question, set the `account` option or `TUIST_ACCOUNT_HANDLE`.

## What runs in the sandbox {#tools}

The plugin replaces OpenCode's built-in tools with versions that use the sandbox: `read`, `write`, `edit`, `glob`, `grep` and the shell everywhere, plus `patch` on OpenCode 2, and `apply_patch`, `multiedit` and `list` on OpenCode 1. Subagents use their parent session's sandbox. OpenCode itself, web fetches, skills and MCP servers still run on your machine.

Your local checkout is not mounted. Use the `repository` option to boot a macOS sandbox with a connected GitHub repository checked out, or have OpenCode clone it in the sandbox.

## Switch or resume a sandbox {#switch}

Each OpenCode session keeps its own sandbox. When you continue a session later, the plugin reconnects to the same sandbox and resumes it if it was paused. The plugin pauses a sandbox it created after 15 minutes without tool calls and when OpenCode quits, which keeps its files.

Run `/tuist-sandbox` to pick the session's sandbox. On OpenCode 2 it opens a picker with the current sandbox, a new macOS or Linux sandbox, your account's recent sandboxes, and a field for any sandbox ID. On OpenCode 1 the agent lists the same choices and asks you which one to use. You can also skip the picker with `/tuist-sandbox macos`, `/tuist-sandbox linux` or `/tuist-sandbox <id>`. The plugin only disconnects from sandboxes you attach to and never pauses them.

## Simulators {#simulators}

In a macOS sandbox, the agent drives iOS, iPadOS, tvOS, watchOS and visionOS simulators with `sim_boot`, `sim_screenshot`, `sim_describe` (the accessibility tree), `sim_tap`, `sim_swipe`, `sim_type`, `sim_button` and `sim_launch`. `sim_boot` takes a device name, such as `Apple TV 4K (3rd generation)` or `Apple Vision Pro`, and boots it on the newest runtime of its platform. Without one, it boots the newest Pro iPhone. Screenshots reach the model as images. The simulator tools need a macOS sandbox; in a Linux sandbox they ask you to switch.

OpenCode's terminal interface can't draw the simulator, so `sim_boot` returns a link that shows it live in your browser, where you can also tap and type. The link points to a port on your machine that the Tuist API forwards to the sandbox, and works while OpenCode runs. Run `/tuist-sim` to boot a simulator and get its link. Set the `simulatorView` option to `false` to turn the link off.

## Options {#options}

| Option | Environment variable | Purpose |
| --- | --- | --- |
| `platform` | `TUIST_SANDBOX_PLATFORM` | `macos` or `linux` for new sandboxes. Defaults to Linux. |
| `account` | `TUIST_ACCOUNT_HANDLE` | The Tuist account that owns the sandboxes. |
| `xcodeVersion` | `TUIST_SANDBOX_XCODE_VERSION` | The exact Xcode version of a macOS sandbox, such as `26.1.1`. |
| `repository` | | A connected GitHub repository, such as `acme/app`, checked out at `~/work/app` in a macOS sandbox. |
| `sandboxId` | `TUIST_SANDBOX_ID` | Attach new sessions to this sandbox instead of creating one. |
| `cwd` | `TUIST_SANDBOX_CWD` | The working directory in the sandbox. |
| `idleMinutes` | | Minutes without tool calls before a created sandbox pauses. Defaults to 15; `0` keeps it running. |
| `simulatorView` | | Whether `sim_boot` returns a live view link. Defaults to `true`. |

Environment variables take precedence over options.
