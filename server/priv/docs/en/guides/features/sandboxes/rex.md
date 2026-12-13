---
{
  "title": "Rex",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "Open Tuist Mac and Linux sandboxes, and a live iOS simulator, in a Rex pane beside your coding agent."
}
---
# Rex {#rex}

Open a Tuist <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link> in a pane of the [Rex](https://www.superlogical.com/rex) terminal, next to your coding agent: a shell on a Mac with Xcode, a shell on Linux, or a live iOS simulator you can tap and type into.

## Install {#install}

You need Rex, Node.js 22.19 or later, and the <.localized_link href="/guides/install-tuist">Tuist CLI</.localized_link> signed in with `tuist auth login`. Then run:

```bash
curl -fsSL https://raw.githubusercontent.com/tuist/tuist/main/rex/install.sh | sh
```

The installer adds the `@tuist/rex` package, one line to your Rex `init.lua`, and a skill that teaches your agent to use it.

## Open a pane {#open}

Press <.shortcut_key size="small">⇧</.shortcut_key><.shortcut_key size="small">⌘</.shortcut_key><.shortcut_key size="small">U</.shortcut_key>, then <.shortcut_key size="small">O</.shortcut_key>, and pick a Mac, a Linux machine or the simulator. <.shortcut_key size="small">⇧</.shortcut_key><.shortcut_key size="small">⌘</.shortcut_key><.shortcut_key size="small">U</.shortcut_key> then <.shortcut_key size="small">M</.shortcut_key>, <.shortcut_key size="small">L</.shortcut_key> or <.shortcut_key size="small">S</.shortcut_key> opens one directly.

In the simulator pane, click to tap, drag to swipe, press <.shortcut_key size="small">I</.shortcut_key> to type (<.shortcut_key size="small">Esc</.shortcut_key> stops), <.shortcut_key size="small">H</.shortcut_key> for Home and <.shortcut_key size="small">Q</.shortcut_key> to close. It redraws about four times a second.

Your agent can open the same panes with `tuist-rex open mac` and `tuist-rex open sim`.

## Pausing {#pausing}

When you close the last pane that uses a sandbox, the plugin pauses it and keeps its files. The next pane resumes it. Run `tuist-rex pause` to pause them all now, or `tuist-rex delete <id>` to delete one.
