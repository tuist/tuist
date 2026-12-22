---
{
  "title": "T3 Code",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "Run T3 Code on a persistent Tuist Linux sandbox that sleeps when idle and wakes when T3 Code reconnects."
}
---
# T3 Code {#t3-code}

Run [T3 Code](https://t3.codes) on a <.localized_link href="/guides/features/sandboxes#persistent">persistent</.localized_link> Tuist Linux <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link>, so your agents and their threads live on a machine you keep instead of your computer. The sandbox sleeps while no T3 Code window is connected, and wakes when you open T3 Code again.

## Requirements {#requirements}

- Node.js 22.19 or later on your computer.
- The T3 Code app, or any browser.
- A Tuist account with sandboxes. Sign in with `tuist auth login`, or set `TUIST_TOKEN` to an <.localized_link href="/guides/server/authentication#account-tokens">account token</.localized_link> with the `account:sandboxes:write` scope.

## Open T3 Code in a sandbox {#open}

```bash
npx --yes @tuist/t3-sandbox open
```

The first time, this creates a persistent sandbox named `t3-code`, installs T3 Code in it and starts its server, which takes about half a minute. Then it opens the T3 Code app paired with the sandbox. It also prints a link to pair a browser instead. Each pairing link works once.

Run it again on another device, or after you remove a pairing, to pair again. It reuses the same sandbox and server and takes a second or two.

If you belong to more than one Tuist account, add `--account <handle>` or set `TUIST_ACCOUNT_HANDLE`. Other options:

- `--name <name>` uses another sandbox, such as one per project.
- `--retention-days <days>` deletes the sandbox once it has slept that many days without waking.
- `--no-open` only prints the links, and `--json` prints them as one object.

## Sleeping and waking {#sleep}

- **Closing T3 Code lets the sandbox sleep.** While any T3 Code window is connected, the sandbox stays awake and you pay for it. Once every window is closed, it pauses, and after a few hours its memory and files move to storage.
- **Opening T3 Code wakes it.** A paused sandbox answers in under a second; one in storage in about 15 seconds. The T3 Code server keeps running across both, with its threads and agents where you left them.
- **It runs at most 24 hours at a time.** After 24 hours without a pause, the sandbox pauses even with T3 Code open, and the next request wakes it.

## Security {#security}

The sandbox's T3 Code URL is public, because the T3 Code app can't sign in to Tuist, and it accepts requests from other origins, because the T3 Code app connects from its own window. Anyone with the URL can wake the sandbox, which you pay for, but T3 Code lets in only clients paired with a one-time link. Keep pairing links private, and remove pairings you no longer use in T3 Code's settings. T3 Code shows every paired client's address as `127.0.0.1`, because Tuist connects to it from inside the sandbox.

## Delete the sandbox {#delete}

```bash
npx --yes @tuist/t3-sandbox delete
```

This deletes the sandbox, with T3 Code's threads and everything you cloned into it.
