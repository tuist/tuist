---
{
  "title": "T3 Code",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "Run T3 Code on Tuist Linux and macOS sandboxes, which show up in T3 Code as Tuist Linux and Tuist macOS."
}
---
# T3 Code {#t3-code}

Run [T3 Code](https://t3.codes) on Tuist <.localized_link href="/guides/features/sandboxes">sandboxes</.localized_link>, so your agents and their threads live on machines you keep instead of your computer. In T3 Code they show up as **Tuist Linux** and **Tuist macOS**, next to your own computer, and you pick one when you start a thread. The Linux sandbox is <.localized_link href="/guides/features/sandboxes#persistent">persistent</.localized_link>: it sleeps while no T3 Code window is connected and wakes when you open T3 Code again. The Mac is for work that needs Xcode.

## Requirements {#requirements}

- Node.js 22.19 or later on your computer.
- The T3 Code desktop app, or any browser.
- A Tuist account with sandboxes. Sign in with `tuist auth login`, or set `TUIST_TOKEN` to an <.localized_link href="/guides/server/authentication#account-tokens">account token</.localized_link> with the `account:sandboxes:write` scope.

## Add sandboxes to the desktop app {#ssh}

The desktop app connects to other machines over SSH, and Tuist sandboxes work as such machines. Run this once:

```bash
npx --yes @tuist/t3-sandbox ssh --platform all
```

It creates a persistent Linux sandbox named `t3-code-<your handle>` and a Mac named `t3-code-<your handle>-macos`, adds the hosts `tuist-linux` and `tuist-macos` to your `~/.ssh/config`, and connects to each to check that it works. The first time, `ssh` asks you to accept the host key, and shows a link to add your SSH key if it isn't on your Tuist profile yet; <.localized_link href="/guides/features/sandboxes#ssh">Connect with SSH</.localized_link> has the fingerprint to compare.

Then, in T3 Code, open **Settings > Environments**, choose **Add environment > SSH** and pick `tuist-linux` or `tuist-macos`. T3 Code installs and starts its server in the sandbox and reaches it through the SSH connection, so nothing is public and there is no pairing link.

- **The sandbox stays awake while T3 Code is connected**, and you pay for it. After you disconnect, it pauses when idle.
- **T3 Code wakes it when it connects**, on both Linux and macOS. A Mac that has been asleep for a while can take a few minutes to restore.
- **Quitting T3 Code stops its server in the sandbox**, and the agents running there with it. Threads and files stay. To keep agents working after you quit, open T3 Code with a link instead, as below.

`--platform`, `--name`, `--retention-days` and `--account` work as they do for `open`. A sandbox with another name gets a host such as `tuist-linux-my-app`.

## Open T3 Code with a link {#open}

For a browser, a phone, or agents that keep working after you quit T3 Code, run the server in the sandbox and pair with it:

```bash
npx --yes @tuist/t3-sandbox open --platform all
```

The first time, this creates a persistent Linux sandbox named `t3-code-<your handle>` and a Mac named `t3-code-<your handle>-macos`, installs T3 Code in both and starts their servers, which takes about half a minute. Then it opens the T3 Code app paired with each. It also prints links to pair a browser instead. Each pairing link works once. `--platform linux`, the default, or `--platform macos` opens just one.

Run it again on another device, or after you remove a pairing, to pair again. It reuses the same sandboxes and servers and takes a second or two.

If you belong to more than one Tuist account, add `--account <handle>` or set `TUIST_ACCOUNT_HANDLE`. Other options:

- `--name <name>` uses another sandbox, such as one per project. With `--platform all`, the Mac gets the name with `-macos` added. Versions up to 0.4.1 named the sandboxes `t3-code` and `t3-code-macos`; pass that name to keep using or delete one you created.
- `--retention-days <days>` deletes the Linux sandbox once it has slept that many days without waking.
- `--restart` restarts a running T3 Code server, for example to give it new agent credentials. Paired clients stay paired.
- `--no-open` only prints the links, and `--json` prints them as JSON.

## Sign in your agents {#agents}

A new sandbox has no agent signed in, so T3 Code asks you to set one up. Choose **Set up** next to Claude, Codex or another agent in T3 Code's settings, and sign in from there; it works on a sandbox the same as on your computer.

To skip that for Claude with `open`, set `ANTHROPIC_API_KEY`, or the `CLAUDE_CODE_OAUTH_TOKEN` that `claude setup-token` prints for a Claude subscription, before you run `open`. Tuist hands it to the T3 Code server it starts and doesn't store it, but [other members of your organization can read it in the sandbox](#security) by default. Add `--restart` to hand it to a server that is already running. T3 Code runs its own copy of Codex, which ignores `OPENAI_API_KEY`, so sign Codex in from T3 Code.

## Sleeping and waking with a link {#sleep}

On Linux:

- **Closing T3 Code lets the sandbox sleep.** While any T3 Code window is connected, the sandbox stays awake and you pay for it. Once every window is closed, it pauses, and after a few hours its memory and files move to storage.
- **Opening T3 Code wakes it.** A paused sandbox answers in under a second; one in storage in about 15 seconds. The T3 Code server keeps running across both, with its threads and agents where you left them.
- **It runs at most 24 hours at a time.** After 24 hours without a pause, the sandbox pauses even with T3 Code open, and the next request wakes it.

On macOS:

- **The Mac runs T3 Code for 6 hours** from when `open` starts its server, and you pay for it all that time, whether T3 Code is open or not.
- **Then it sleeps with its files.** Its repositories and T3 Code's threads are kept for 30 days; Macs share their hosts with CI, so its running processes are not.
- **Run `open --platform macos` to resume it.** That takes about a minute or two and starts the T3 Code server again. T3 Code stays paired, so the app reconnects without a new link. Until then, T3 Code shows Tuist macOS as offline: opening T3 Code doesn't wake a Mac.

## Security {#security}

**By default, every member of your organization who can use its sandboxes can run commands in yours**, and so read what's in it: the Claude credentials `open` hands the server, the ones you sign in with from T3 Code, your repositories and your threads. They can also change what runs there. Before you put personal credentials in a sandbox, ask an organization admin to turn on <.localized_link href="/guides/features/sandboxes#creator-only">Limit sandbox access to their creator</.localized_link>, or use your personal account. If you already used one on an organization without that setting, treat the credentials as shared and replace them.

`open` and `ssh` use only sandboxes you created and refuse one with the same name that someone else did. A sandbox created with an account token counts as created by everyone who holds that token, so sign in with `tuist auth login` rather than share one. Before it starts a server, `open` installs a fresh copy of T3 Code, checked against the release's checksums.

Over [SSH](#ssh), only members who can reach the sandbox connect, and T3 Code has no URL.

With `open`, each sandbox's T3 Code URL is public, because the T3 Code app can't sign in to Tuist, and it accepts requests from other origins, because the T3 Code app connects from its own window. Anyone with the Linux URL can wake the sandbox, which you pay for, but T3 Code lets in only clients paired with a one-time link. Keep pairing links private, and remove pairings you no longer use in T3 Code's settings. T3 Code shows every paired client's address as `127.0.0.1`, because Tuist connects to it from inside the sandbox.

## Delete the sandbox {#delete}

```bash
npx --yes @tuist/t3-sandbox delete --platform all
```

This deletes the sandboxes, with T3 Code's threads and everything you cloned into them, and their hosts in `~/.ssh/config`. `--platform` and `--name` pick them as they do for `open`.
