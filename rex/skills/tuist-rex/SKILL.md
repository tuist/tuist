---
name: tuist-rex
description: Use in a Rex terminal when you build, run, show or check an iOS app, or need a Mac or Linux machine. Opens a Tuist Mac or Linux sandbox and the Mac's live iOS simulator in panes beside you, so the person watches what you do.
---

# Tuist sandboxes in Rex

You are in a Rex terminal when `REX_BLOCK` is set. `tuist-rex` opens Tuist sandboxes in panes
beside your own: a shell on a Mac with Xcode or on Linux, and the Mac's iOS simulator, live,
which the person can click, swipe and type on. Use it whenever you run or show an iOS app,
so the person sees it.

## Before you start

- `tuist-rex doctor` checks the Tuist CLI, its sign-in, ssh and Rex.
- Sign-in is the Tuist CLI's. If `tuist sandbox list` fails, ask the person to run
  `tuist auth login`. Never print a token.
- Commands use the account of the Tuist project in the current folder. Elsewhere, pass
  `--account HANDLE`.

## Open panes beside you

```sh
tuist-rex open mac          # a new Mac sandbox, with a shell in a pane to your right; focus stays with you
tuist-rex open sim          # the newest Mac's simulator, live (it boots the newest Pro iPhone if none is)
tuist-rex open linux        # a new Linux sandbox
tuist-rex list              # the sandboxes tuist-rex created: id, platform, status, name
```

## Build and run on the Mac

Work through the Tuist CLI with the Mac's ID from `tuist-rex list`:

```sh
tuist sandbox sync <id>                                   # mirror this worktree to ~/work/<name> on the Mac
tuist sandbox exec <id> --wait 600 -- 'cd ~/work/<name> && xcodebuild -scheme App -destination "platform=iOS Simulator,name=iPhone 18 Pro" -derivedDataPath build build'
tuist sandbox exec <id> -- 'xcrun simctl install booted ~/work/<name>/build/Build/Products/Debug-iphonesimulator/App.app && xcrun simctl launch booted <bundle id>'
tuist sandbox screenshot <id> -o /tmp/sim.png             # then read the PNG
```

`exec --wait` returns after that many seconds and prints how to continue with `--attach`,
so a long build fits your tool calls. The person sees the app in the simulator pane as soon
as it launches. Look at the screenshot yourself before you say a change works.

## Finish

- Closing a pane pauses its sandbox once no other tuist-rex pane uses it; files and installed
  apps stay, and the next pane resumes it.
- `tuist-rex pause` pauses everything tuist-rex started; `tuist-rex delete <id>` deletes one.
  It never touches sandboxes it did not create.
- Report what you changed and what you saw in the simulator, with the screenshot.
