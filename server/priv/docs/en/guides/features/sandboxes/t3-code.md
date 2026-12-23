---
{
  "title": "T3 Code",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "Run T3 Code on Tuist Linux and macOS sandboxes, which show up in T3 Code as Tuist Linux and Tuist macOS."
}
---
# T3 Code {#t3-code}

Run [T3 Code](https://t3.codes) on Tuist <.localized_link href="/guides/features/sandboxes">sandboxes</.localized_link>, so your agents and their threads live on machines you keep instead of your computer. In T3 Code they show up as **Tuist Linux** and **Tuist macOS**, next to your own computer, and you pick one when you start a thread. The Linux sandbox is <.localized_link href="/guides/features/sandboxes#persistent">persistent</.localized_link>: it sleeps while no T3 Code window is connected and wakes when you open T3 Code again. The Mac runs for 6 hours at a time, for work that needs Xcode.

## Requirements {#requirements}

- Node.js 22.19 or later on your computer.
- The T3 Code app, or any browser.
- A Tuist account with sandboxes. Sign in with `tuist auth login`, or set `TUIST_TOKEN` to an <.localized_link href="/guides/server/authentication#account-tokens">account token</.localized_link> with the `account:sandboxes:write` scope.

## Open T3 Code in a sandbox {#open}

```bash
npx --yes @tuist/t3-sandbox open --platform all
```

The first time, this creates a persistent Linux sandbox named `t3-code` and a Mac named `t3-code-macos`, installs T3 Code in both and starts their servers, which takes about half a minute. Then it opens the T3 Code app paired with each. It also prints links to pair a browser instead. Each pairing link works once. `--platform linux`, the default, or `--platform macos` opens just one.

Run it again on another device, or after you remove a pairing, to pair again. It reuses the same sandboxes and servers and takes a second or two.

If you belong to more than one Tuist account, add `--account <handle>` or set `TUIST_ACCOUNT_HANDLE`. Other options:

- `--name <name>` uses another sandbox, such as one per project. With `--platform all`, the Mac gets the name with `-macos` added.
- `--retention-days <days>` deletes the Linux sandbox once it has slept that many days without waking.
- `--restart` restarts a running T3 Code server, for example to give it new agent credentials. Paired clients stay paired.
- `--no-open` only prints the links, and `--json` prints them as JSON.

## Sign in your agents {#agents}

A new sandbox has no agent signed in, so T3 Code asks you to set one up. Choose **Set up** next to Claude, Codex or another agent in T3 Code's settings, and sign in from there; it works on a sandbox the same as on your computer.

To skip that for Claude, set `ANTHROPIC_API_KEY`, or the `CLAUDE_CODE_OAUTH_TOKEN` that `claude setup-token` prints for a Claude subscription, before you run `open`. Tuist hands it to the T3 Code server it starts and doesn't store it. Add `--restart` to hand it to a server that is already running. T3 Code runs its own copy of Codex, which ignores `OPENAI_API_KEY`, so sign Codex in from T3 Code.

## Sleeping and waking {#sleep}

On Linux:

- **Closing T3 Code lets the sandbox sleep.** While any T3 Code window is connected, the sandbox stays awake and you pay for it. Once every window is closed, it pauses, and after a few hours its memory and files move to storage.
- **Opening T3 Code wakes it.** A paused sandbox answers in under a second; one in storage in about 15 seconds. The T3 Code server keeps running across both, with its threads and agents where you left them.
- **It runs at most 24 hours at a time.** After 24 hours without a pause, the sandbox pauses even with T3 Code open, and the next request wakes it.

On macOS:

- **The Mac runs T3 Code for 6 hours** from when `open` starts its server, and you pay for it all that time, whether T3 Code is open or not.
- **Then it sleeps with its files.** Its repositories and T3 Code's threads are kept for 30 days; Macs share their hosts with CI, so its running processes are not.
- **Run `open --platform macos` to resume it.** That takes about a minute or two and starts the T3 Code server again. T3 Code stays paired, so the app reconnects without a new link. Until then, T3 Code shows Tuist macOS as offline: opening T3 Code doesn't wake a Mac.

## Security {#security}

Each sandbox's T3 Code URL is public, because the T3 Code app can't sign in to Tuist, and it accepts requests from other origins, because the T3 Code app connects from its own window. Anyone with the Linux URL can wake the sandbox, which you pay for, but T3 Code lets in only clients paired with a one-time link. Keep pairing links private, and remove pairings you no longer use in T3 Code's settings. T3 Code shows every paired client's address as `127.0.0.1`, because Tuist connects to it from inside the sandbox.

## Delete the sandbox {#delete}

```bash
npx --yes @tuist/t3-sandbox delete --platform all
```

This deletes the sandboxes, with T3 Code's threads and everything you cloned into them. `--platform` and `--name` pick them as they do for `open`.
