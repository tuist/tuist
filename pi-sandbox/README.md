# Tuist sandboxes for Pi

Run Pi's `read`, `write`, `edit`, and `bash` tools in a Linux or macOS Tuist sandbox. On a Mac, Pi can run Xcode and build and test Apple-platform code. Pi itself, its conversation storage, and its model credentials stay on the host.

Requires Node.js 22.19 or later, Pi 1.9, and `python3` inside the sandbox (included in the standard Tuist images). No SSH or inbound sandbox port is needed.

## Run Pi with the package

Sign in with `/tuist-login` in Pi or `pi --tuist-login`. The session lives with the Tuist CLI's (`~/.config/tuist/credentials/<host>.json`) and refreshes under the same lock (`~/.local/state/tuist/auth-locks/`), so `tuist auth login` works too. Pi asks which account to use and remembers it per conversation. For CI or Pi Durable, set `TUIST_TOKEN` to an account token with `account:sandboxes:write` and `TUIST_ACCOUNT_HANDLE` to its account; `TUIST_TOKEN` wins over the stored session. `TUIST_URL` can point to a different Tuist server. Without a `token` option, `createTuistPiSandbox` uses the same lookup.

Install the Pi package once, then opt in when you want a sandbox:

```sh
pi install npm:@tuist/pi-sandbox
pi --tuist-sandbox macos
```

For a new conversation, plain `pi` leaves the adapter inactive until you pick a sandbox. To try it from a checkout, run `aube install --frozen-lockfile` and `aube run build` in `pi-sandbox/`, then run `pi install .` from that directory instead.

Ask Pi to run `xcodebuild -version`. For Linux, use `--tuist-sandbox linux`. Use `TUIST_SANDBOX_XCODE_VERSION` to select an exact Xcode version on macOS. Use `TUIST_SANDBOX_ID` to attach to an existing sandbox and `TUIST_SANDBOX_CWD` to set the remote working directory. Pi's `!` and `!!` commands use the same sandbox as its coding tools.

Run `/tuist-sandbox` in Pi to create a Mac or Linux sandbox, reconnect to the current selection, or attach to a recent sandbox from your account or by ID. Pi saves the selected ID and working directory in the conversation and reconnects on first use when you reopen it. The plugin pauses sandboxes it creates when you switch or quit and leaves attached sandboxes alone. If the sandbox is no longer available, pick another one with `/tuist-sandbox`.

Other extensions and MCP tools can run on the host. To load only this extension and disable MCP, use `pi --no-extensions --no-mcp -e npm:@tuist/pi-sandbox --tuist-sandbox macos`. Pi still discovers local resources such as skills. The adapter does not mount the local checkout. Clone your repo in the sandbox or attach to one that already contains it.

## Simulators

In a macOS sandbox, the agent drives iOS, iPadOS, tvOS, watchOS and visionOS simulators with `sim_boot`, `sim_screenshot`, `sim_describe` (the accessibility tree), `sim_tap` (by accessibility identifier, label, or point), `sim_swipe`, `sim_type`, `sim_button`, and `sim_launch` (a bundle ID, or an `.app` path in the sandbox, which it installs first). `sim_boot` takes a device name, such as `Apple TV 4K (3rd generation)` or `Apple Vision Pro`, and boots it on the newest runtime of its platform. Screenshots reach the model as images. Input uses AXe at `/opt/axe/axe` on the sandbox image.

In a terminal with the Kitty graphics protocol, such as Ghostty, kitty, or WezTerm, the simulator also shows live beside the conversation. The view opens by itself once a simulator is booted, after a `sim_*` tool or a bash command that mentions `simctl`, `xcodebuild`, `xcrun`, or `tuist`. It leaves the keyboard with Pi: click the view to tap and type into the simulator, and press Esc to return to Pi. The view closes when the simulator shuts down.

- `/sim [device] [--fps N]` opens the view, or focuses it, on a booted simulator, or boots the device (default: the newest Pro iPhone). Esc closes a view opened this way. The default frame cap is 30 fps.
- `/sim close` closes the view. It stays closed for that simulator until it shuts down or you run `/sim`.
- `/sim auto off` and `/sim auto on` turn opening by itself off and on for this Pi session. `TUIST_SIM_AUTO_OPEN=0` starts with it off.

The view runs [serve-sim](https://www.npmjs.com/package/serve-sim) in the sandbox through `npx`. When opening by itself is on, Pi downloads it in the background as soon as it connects to a macOS sandbox, so the first view doesn't wait the 3 seconds that takes. Pi reaches serve-sim through a loopback port on your machine that the Tuist API forwards to the sandbox. A random token guards the stream and input. Pi converts each frame to PNG for the terminal, which takes about 100 ms of CPU per frame at the view's size, so the view shows about 20 to 30 frames per second while the screen moves. Keyboard input works headless on Xcode 26; on Xcode 27, serve-sim needs Device Hub in front, which a headless sandbox does not have.

## Pi Roam

The package is also a Pi Roam plugin that adds Tuist sandboxes as machines. See [roam/README.md](roam/README.md).

## Pi Durable

Install Pi Durable in your app, then install the locally built adapter tarball (`npm pack` from this directory). Use the adapter's `env` with `Harness.open`:

```ts
import { BACKGROUND_CONTEXT } from '@earendil-works/chord/context';
import { createRegistry, Harness } from '@earendil-works/pi-durable';
import { CodingTools } from '@earendil-works/pi-durable/tools';
import { createTuistPiSandbox } from '@tuist/pi-sandbox';

// Supply your application's Durable storage and model catalog.
const sandbox = await createTuistPiSandbox({ platform: 'darwin' });
const registry = createRegistry();
registry.install(CodingTools);
const harness = await Harness.open(storage, { models, registry, env: () => sandbox.env }, BACKGROUND_CONTEXT);
```

The example gives every conversation the same sandbox. To isolate conversations, store each conversation's `sandbox.id` and `sandbox.env.cwd` in application storage. Resolve the saved ID in the `env` callback using `resumeTuistPiSandbox({ sandboxId, cwd })`, and reuse that connection for the conversation for as long as the worker owns it. A resumed connection sees the same disk. A shell command already running in the old worker's connection does not continue on the new one.

After closing the harness, call `sandbox.close()` to disconnect and leave the VM running, `sandbox.stop()` to pause it and keep its disk, or `sandbox.destroy()` to delete it. `await using` also deletes the sandbox when the scope ends.

## Live checks

CI runs `aube run test` without credentials. Run `aube run test:live` with the Tuist credentials above to create and delete real Linux and macOS sandboxes and drive both Pi runtimes with scripted model responses. Set `TUIST_TEST_PLATFORMS=darwin` or `linux` to run just one platform.

## Releases

The release workflow uses git-cliff to version `feat(pi-sandbox)` and `fix(pi-sandbox)` commits. It runs CI before publishing, stamps the version of the npm tarball and `roam/plugin.json`, and tags the tested commit. Keep both at `0.0.0` in the checkout.

To create the npm package before its first release, publish an empty `0.0.0` placeholder. This needs an npm login with permission to publish under `@tuist`, but no repository checkout:

```sh
(
  set -eu
  dir=$(mktemp -d)
  trap 'rm -rf "$dir"' 0
  cd "$dir"
  printf '%s\n' '{"name":"@tuist/pi-sandbox","version":"0.0.0","description":"Release bootstrap placeholder. Wait for 0.1.0 before installing."}' > package.json
  npm publish --registry=https://registry.npmjs.org/ --access public --tag stage --provenance=false
)
```

Once `.github/workflows/pi-sandbox-release.yml` is on `main`, add a GitHub Actions trusted publisher in the npm package settings: owner `tuist`, repository `tuist`, workflow `pi-sandbox-release.yml`, environment `npm-publish`, with direct publishing enabled. Keep the GitHub environment restricted to `main`.

Rerun the original release run's failed jobs if it already tried to publish, or dispatch **Pi Sandbox Release** from `main`. CI publishes `0.1.0` with provenance, then creates the GitHub tag and release notes. npm may point `latest` at the placeholder until CI publishes `0.1.0`, even though the placeholder was published with `--tag stage`.
