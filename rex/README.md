# tuist-rex

Tuist Mac and Linux sandboxes, and a live iOS simulator, in a [Rex](https://www.superlogical.com/rex) pane beside your agent.

- **Tuist: Sandbox…** (Shift-Cmd-U, then O if enabled) opens a pane to the right of the focused one. That pane can hold a new Mac with Xcode, a new Linux machine, a shell in a sandbox you already have, or the Mac's iOS simulator.
- **The simulator is live and touchable.** Click to tap, drag to swipe, `i` to type (Esc stops), `h` for Home, `q` to quit. The Mac streams frames into the pane as Kitty images.
- **Agents open the same panes.** The bundled skill tells an agent in Rex to run `tuist-rex open sim` before it builds and launches an app, so you watch the app as it runs.
- **Closing a pane pauses its sandbox** once no other tuist-rex pane uses it. Files and installed apps stay, and the next pane resumes the sandbox. tuist-rex refuses to pause or delete a sandbox it did not create.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/tuist/tuist/main/rex/install.sh | sh
```

The installer needs Node.js 22.19 or newer. It installs the `@tuist/rex` npm package and copies it to `~/.local/share/tuist-rex`, so a Node upgrade can't break your Rex config. Then it adds one line to the `init.lua` your Rex server reads and checks that config with `rex config check`. If the check fails, it restores the file, and it leaves a config that already has an error alone. It also copies the agent skill into `~/.claude/skills` and `~/.agents/skills` when those agents are set up.

Sign-in is the Tuist CLI's: run `tuist auth login` once, or set `TUIST_TOKEN`. Shell panes reach sandboxes over `ssh <name>@tuist.run`, so run `ssh tuist.run` once to add your SSH key to your Tuist profile.

With [rexd](https://github.com/tornikegomareli/rexd), `rexd install ./rex` from a checkout uses `rex-plugin.toml` as the manifest. `tuist-rex update` reinstalls the newest release.

By default, the actions are available in the command palette without binding any keys. Set `keys = true` to enable Shift-Cmd-U followed by O, M, L, S, or P. This replaces the Mac client’s Install Update shortcut.

To load the actions yourself:

```lua
dofile(os.getenv("HOME") .. "/.local/share/tuist-rex/app/lua/tuist-rex/init.lua").setup{
  account = "my-org",   -- default: the Tuist project in the pane's folder
  xcode = "26.1.1",     -- the Xcode a new Mac boots
  width = 0.42,         -- the new pane's share of the row
  -- keys = { sim = "ctrl+alt+s" }, -- enable shortcuts and override the simulator binding
}
```

## Command line

```text
tuist-rex open mac|linux|sim [ID]|shell ID   open a pane beside this one (what agents run)
tuist-rex mac|linux [--xcode X]              create a sandbox and open a shell in it, in this pane
tuist-rex shell ID                           a shell in an existing sandbox, in this pane
tuist-rex sim [ID] [--device NAME] [--fps N] the simulator, live, in this pane
tuist-rex list | pause [ID|--all] | delete ID | doctor | version
```

`--account HANDLE` or `TUIST_REX_ACCOUNT` picks the account. `TUIST_REX_PAUSE_ON_CLOSE=0` keeps sandboxes running after their panes close.

## How the simulator pane works

`tuist-rex sim` runs [serve-sim](https://www.npmjs.com/package/serve-sim) on the Mac with `tuist sandbox exec`, forwards its port with `tuist sandbox port-forward`, and reads its MJPEG stream. Worker threads convert each frame to PNG, and the pane draws it with the Kitty graphics protocol. Taps, swipes, keys and Home go back over serve-sim's WebSocket.

serve-sim sends full-resolution frames of about 240 KB, so through the port tunnel the pane shows about 4 frames a second, and a tap appears about a second later.

## Develop

```sh
npm install
npm test
sh install.sh --from .    # install this checkout
```
