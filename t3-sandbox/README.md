# T3 Code on Tuist sandboxes

Runs [T3 Code](https://t3.codes) on a persistent Tuist Linux sandbox and pairs the T3 Code app with it. The sandbox sleeps while no T3 Code window is connected and wakes when one reconnects. User guide: https://docs.tuist.dev/en/guides/features/sandboxes/t3-code

Requires Node.js 22.19 or later. Sign in with `tuist auth login`, or set `TUIST_TOKEN` to an account token with `account:sandboxes:write`. `TUIST_ACCOUNT_HANDLE` or `--account` picks the account when you belong to several, and `TUIST_URL` points to another Tuist server.

## Use it

```sh
npx --yes @tuist/t3-sandbox open
```

It prints the sandbox's T3 Code URL, a one-time browser pairing link and a `t3code://pair` link, and opens that link so the installed T3 Code app pairs. Run it again to pair another device; it reuses the sandbox. `--name` picks another sandbox (default `t3-code`), `--retention-days` deletes it after that many days asleep, `--no-open` only prints the links, and `--json` prints them as one object. `npx --yes @tuist/t3-sandbox delete` deletes the sandbox and everything in it.

## How it works

- `open` finds the account's sandbox with the name, or creates a persistent Linux one (`persistent: true`). It refuses a sandbox of that name that isn't persistent and Linux.
- It installs T3 Code with the `t3.codes` installer and starts `t3 serve --host 0.0.0.0 --port 3773` as a background command (`background: true`): it has no timeout, gets no Tuist credentials, and doesn't keep the sandbox awake, so the sandbox sleeps around it and the server carries on when it wakes. A server already running is reused. The image runs commands as root, so it sets `T3CODE_SERVER_BROWSER_SANDBOX=0`.
- It exposes port 3773 as `public` with `wake=true`, so a request from T3 Code wakes the sleeping sandbox: in under a second when paused, about 15 seconds once archived, and `cross_origin=true`, because the T3 Code app connects from its own window, another origin, which Tuist otherwise refuses. The URL is public because the T3 Code app can't sign in to Tuist; T3 Code's pairing guards the server: bound to `0.0.0.0`, it runs its `remote-reachable` auth policy, which signs clients in only with a one-time pairing token.
- It mints a token with `t3 pair` and builds the pairing URL on the sandbox's HTTPS URL, with the token in the fragment, so it never reaches Tuist's gateway.

## Limits

- An open T3 Code window keeps its WebSocket connected, so the sandbox stays awake, and bills, until every window is closed or it has run for 24 hours.
- T3 Code sees every client as `127.0.0.1`, since Tuist's gateway connects from inside the sandbox.
- Anyone with the URL can wake the sandbox, though not use T3 Code without pairing.
- The sandbox starts empty: clone repositories and sign agents in from T3 Code.

## Develop

```sh
mise install
aube install --frozen-lockfile
aube run typecheck
aube run test
aube run build
```

To try a checkout, run `node <path>/t3-sandbox/dist/cli.js open`.
