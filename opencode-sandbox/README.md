# Tuist sandboxes for OpenCode

Run [OpenCode](https://opencode.ai)'s coding tools in a Linux or macOS Tuist sandbox. New sessions get a Linux sandbox unless you set `platform` to `macos`, where OpenCode can run Xcode and simulators. OpenCode itself, its sessions and its model credentials stay on your machine.

Works with OpenCode 1.18.29 or later and OpenCode 2. Requires Node.js 22.15 or later where OpenCode loads plugins with Node.

## Install

Add the plugin to `~/.config/opencode/opencode.json`, or to a project's `opencode.json`.

OpenCode 2:

```json
{ "plugins": [{ "package": "@tuist/opencode-sandbox" }] }
```

OpenCode 1:

```json
{ "plugin": ["@tuist/opencode-sandbox"] }
```

For macOS sandboxes by default, use `{ "package": "@tuist/opencode-sandbox", "options": { "platform": "macos" } }` on 2 or `["@tuist/opencode-sandbox", { "platform": "macos" }]` on 1.

The first tool call of a session creates its sandbox. If you ran `tuist auth login`, the plugin uses that session; otherwise it opens your browser to sign in and shows the code in the tool's title, plus a sign-in form on OpenCode 2 (dismissing it cancels) or a toast on OpenCode 1. With several accounts, OpenCode 2 asks which one to use. It shares the CLI's credential files and refresh lock (`~/.config/tuist/credentials/`, `~/.local/state/tuist/auth-locks/`). For CI, set `TUIST_TOKEN` to an account token with `account:sandboxes:write` and `TUIST_ACCOUNT_HANDLE` to its account.

The full guide, with every option, is at [docs.tuist.dev](https://docs.tuist.dev/en/guides/features/sandboxes/opencode).

## How it works

- **Tools.** The plugin registers tools with the built-in names, which replace them: `read`, `write`, `edit`, `glob`, `grep`, the shell (`shell` on 2, `bash` on 1), `patch` on 2, and `apply_patch`, `multiedit` and `list` on 1. On OpenCode 2 it keeps the built-ins' schemas, descriptions and permissions and replaces only `execute`. On OpenCode 1 it asks for the `edit` and `bash` permissions as the built-ins do. Files move through `@tuist/ai-sdk-sandbox`; `glob` and `grep` run a short Python script in the sandbox that lists files with `git ls-files` where it can.
- **Sessions.** Each root session has one sandbox; subagents use their root's. The selection is kept in plugin storage on OpenCode 2 and in `~/.local/state/tuist/opencode-sandboxes/` on OpenCode 1, so a continued session resumes the same sandbox. Sandboxes the plugin created pause after `idleMinutes` (15) without tool calls and when OpenCode quits; attached ones are only disconnected.
- **Switching.** `/tuist-sandbox macos|linux|<id>` and the `tuist_sandbox` tool move the session to another sandbox. Without an argument, the command opens a picker form on OpenCode 2 (current, new macOS or Linux, the account's recent sandboxes, or a typed ID). On OpenCode 1 the command is a prompt template that asks the model to list the choices and ask the user.
- **Simulators.** In a macOS sandbox, `sim_boot`, `sim_screenshot`, `sim_describe`, `sim_tap`, `sim_swipe`, `sim_type`, `sim_button` and `sim_launch` drive iOS, iPadOS, tvOS, watchOS and visionOS simulators with the device scripts of `@tuist/pi-sandbox`. OpenCode's terminal can only draw text, so `sim_boot` starts [serve-sim](https://www.npmjs.com/package/serve-sim) and returns a browser link to a loopback port that the Tuist API forwards to the sandbox. The token travels in the link's fragment. `/tuist-sim` (OpenCode 2) or the `tuist-sim` prompt (OpenCode 1) gets the link.

## Development

```sh
aube install --frozen-lockfile
aube run typecheck
aube run test
aube run build
```

To try a checkout, point the plugin entry at this directory on OpenCode 2, or at `dist/index.js` on OpenCode 1.

## Releases

The release workflow uses git-cliff to version `feat(opencode-sandbox)` and `fix(opencode-sandbox)` commits, runs CI, stamps the npm tarball version and tags the tested commit. Keep `package.json` at `0.0.0`.

Before the first release, publish an empty `0.0.0` placeholder of `@tuist/opencode-sandbox` with `--tag stage`, then add a GitHub Actions trusted publisher in the npm package settings: owner `tuist`, repository `tuist`, workflow `opencode-sandbox-release.yml`, environment `npm-publish`. The `@tuist/pi-sandbox` README shows the placeholder command.
