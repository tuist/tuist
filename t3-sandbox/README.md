# T3 Code on Tuist sandboxes

Runs [T3 Code](https://t3.codes) on Tuist sandboxes and pairs the T3 Code app with them, where they show up as "Tuist Linux" and "Tuist macOS". The Linux sandbox is persistent: it sleeps while no T3 Code window is connected and wakes when one reconnects. The Mac runs T3 Code for 6 hours per `open`, then sleeps with its files until the next `open` resumes it. User guide: https://docs.tuist.dev/en/guides/features/sandboxes/t3-code

Requires Node.js 22.19 or later. Sign in with `tuist auth login`, or set `TUIST_TOKEN` to an account token with `account:sandboxes:write`. `TUIST_ACCOUNT_HANDLE` or `--account` picks the account when you belong to several, and `TUIST_URL` points to another Tuist server.

## In the desktop app, over SSH

```sh
npx --yes @tuist/t3-sandbox ssh --platform all
```

It creates the sandboxes, adds the hosts `tuist-linux` and `tuist-macos` to `~/.ssh/config` and checks the connection. Then add them in the T3 Code app under Settings > Environments > Add environment > SSH. T3 Code starts its server there and forwards its port over `ssh tuist.run`, so nothing is public; it also stops that server, with its agents, when you quit the app. `--ssh-host` names the SSH host of a Tuist server other than tuist.dev.

## With a link, for browsers, phones and agents that outlive the app

```sh
npx --yes @tuist/t3-sandbox open --platform all
```

It prints each sandbox's T3 Code URL, a one-time browser pairing link and a `t3code://pair` link, and opens that link so the installed T3 Code app pairs. Run it again to pair another device; it reuses the sandboxes. `--platform` takes `linux` (the default), `macos` or `all`. `--name` picks another sandbox (default `t3-code-<user>` and `t3-code-<user>-macos`, after your Tuist handle, or your local username with a token that names no user; with `all`, the Mac gets the name plus `-macos`), `--retention-days` deletes the Linux sandbox after that many days asleep, `--restart` restarts a running server, `--no-open` only prints the links, and `--json` prints them as JSON. `npx --yes @tuist/t3-sandbox delete --platform all` deletes the sandboxes, everything in them and their SSH hosts.

`ANTHROPIC_API_KEY` or `CLAUDE_CODE_OAUTH_TOKEN` (from `claude setup-token`), when set, goes to the T3 server as a command variable, which Tuist doesn't store, so Claude needs no sign-in. Other members can read it in the sandbox by default; see [Who can reach your sandbox](#who-can-reach-your-sandbox). Codex signs in from T3 Code: T3 runs its own Codex, which drops `OPENAI_API_KEY`.

## Who can reach your sandbox

By default every member of a Tuist organization who can use its sandboxes can run commands in any of them, so they can read the credentials, repositories and threads in yours, and change what runs there. Before you put personal credentials in one, have an organization admin limit sandbox access to their creator (Settings > Sandboxes, or `tuist sandbox settings update --creator-only on`), or use your personal account.

`open` and `ssh` refuse a sandbox you didn't create, going by the `created_by_me` the Tuist server returns, so they also refuse to reuse one on a server that predates it. A sandbox created with an account token counts as created by everyone who holds the token.

Versions up to 0.4.1 named the sandboxes `t3-code` and `t3-code-macos`. Pass `--name t3-code` to keep using, or delete, one you created.

## How it works

- `ssh` names the machine (`/etc/machine-info`, or the Mac's ComputerName) "Tuist Linux" or "Tuist macOS", which T3 Code shows for a server it starts itself. It makes the first connection in your terminal, because accepting the host key and adding an SSH key to your Tuist profile need one. When `open`'s server already runs in the sandbox, T3 Code starts a second one on another port.
- `open` finds your sandbox with the name, or creates a persistent Linux one (`persistent: true`) or a Mac with a 6-hour lifetime. It refuses a sandbox of that name of the other kind.
- Before it starts a server it installs a fresh copy of T3 Code in `~/.tuist-t3` with the `t3.codes` installer, which checks the release's checksums, and runs that copy by its path, never a `t3` from `PATH`. T3 Code's data stays in `~/.t3`. It starts `t3 serve --host 0.0.0.0 --port 3773` with `T3CODE_ENVIRONMENT_LABEL` set to "Tuist Linux" or "Tuist macOS" (plus the sandbox name when it isn't the default), which T3 Code shows as the environment's name. A server already running is reused. The Linux image runs commands as root, so it sets `T3CODE_SERVER_BROWSER_SANDBOX=0` for T3 Code's browser and `IS_SANDBOX=1`, without which Claude Code refuses T3 Code's full access mode. `ssh` sets both in `/etc/profile.d/t3-code.sh`.
- On Linux the server is a background command (`background: true`): it has no timeout, gets no Tuist credentials, and doesn't keep the sandbox awake, so the sandbox sleeps around it and the server carries on when it wakes. Macs can't be persistent and lose their processes when they sleep, so there it is an ordinary 6-hour command that keeps the Mac awake, with the Mac's lifetime extended to match. Then the Mac pauses and archives with its files, kept 30 days, and the next `open` resumes it and starts the server again. T3 Code keeps its pairings on disk, so paired clients reconnect without a new link.
- It exposes port 3773 as `public`, on Linux with `wake=true`, so a request from T3 Code wakes the sleeping sandbox: in under a second when paused, about 15 seconds once archived. A sleeping Mac doesn't wake on a request. Both get `cross_origin=true`, because the T3 Code app connects from its own window, another origin, which Tuist otherwise refuses. The URL is public because the T3 Code app can't sign in to Tuist; T3 Code's pairing guards the server: bound to `0.0.0.0`, it runs its `remote-reachable` auth policy, which signs clients in only with a one-time pairing token.
- It mints a token with `t3 pair` and builds the pairing URL on the sandbox's HTTPS URL, with the token in the fragment, so it never reaches Tuist's gateway.

## Limits

- An open T3 Code window keeps its WebSocket connected, so the sandbox stays awake, and bills, until every window is closed or it has run for 24 hours.
- T3 Code sees every client as `127.0.0.1`, since Tuist's gateway connects from inside the sandbox.
- Anyone with the Linux URL can wake the sandbox, though not use T3 Code without pairing.
- The sandboxes start empty: clone repositories from T3 Code.
- The Mac runs, and bills, for the whole 6 hours, T3 Code open or not.

## Develop

```sh
mise install
aube install --frozen-lockfile
aube run typecheck
aube run test
aube run build
```

To try a checkout, run `node <path>/t3-sandbox/dist/cli.js open`.
