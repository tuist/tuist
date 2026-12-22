---
{
  "title": "Cloud simulators",
  "titleTemplate": ":title · Features · Guides · Tuist",
  "description": "Boot iOS simulators and Android emulators on Tuist's machines, drive them from the dashboard, the CLI, the API or an agent through MCP, and install your Previews on them."
}
---
# Cloud simulators {#cloud-simulators}

A cloud simulator is an iOS simulator or an Android emulator that runs on Tuist's machines instead of yours. You ask for a device, Tuist boots it, and you or a coding agent drive it from anywhere: tap, type and swipe, read its accessibility tree, take screenshots, record the screen, read the app's logs, or watch it live in the browser.

You don't create or manage the machine it runs on. Tuist puts up to four of your account's iOS simulators on one Mac, gives each Android emulator a Linux machine of its own, and deletes them when you're done. You pay for each simulator by the minute.

Cloud simulators run your app as a <.localized_link href="/guides/features/previews">Preview</.localized_link> or as an app you built yourself. Use them to try a pull request's build without a Mac, to let an agent check its own changes, or to show a teammate a bug.

## Create a simulator {#create}

Any member of the account can create simulators. Viewers can see them but not create or use them.

| | iOS simulator | Android emulator |
| --- | --- | --- |
| Runs on | A Mac, up to 4 per Mac | Its own Linux machine |
| Devices | iPhones and iPads | `pixel_7` |
| Default device | `iPhone 18 Pro` | `pixel_7` |
| OS | iOS 27.3 (default), 27.2, 27.0 | Android 14 (API 34) |
| Time to ready | Up to about a minute | About 25 seconds |

Tuist keeps a few default devices (`iPhone 18 Pro` and `pixel_7`) booted ahead of time, so a create often takes one of them and answers in about a second. A new iOS simulator on a Mac your account already runs takes seconds. When the hosts are busy, a create can take minutes.

### From the dashboard {#create-dashboard}

Open **Simulators** in your account's sidebar and click **Create simulator**. Pick the platform, the device and, for iOS, the runtime, then click **Create**. The simulator's page opens and shows the device as soon as it boots.

To run a Preview, open it and click **Run**, then **In the browser**. Tuist uses the newest simulator of that platform you created that's still running, or creates one, then installs and launches the Preview on it.

### From the CLI {#create-cli}

The `tuist simulator` commands need Tuist 4.221 or later. Log in, then create a simulator:

```bash
tuist auth login
tuist simulator create --account <account-handle>
```

The command prints the simulator's ID once it's ready. Pass `--platform android` for an Android emulator, `--device` for another device, such as `--device "iPad Air 11-inch (M4)"`, and `--runtime "iOS 27.2"` for another iOS runtime. `--preview <id-or-link>` installs and launches a Preview once the simulator boots, and `--open` shows it in a window on your Mac.

Every other command takes the simulator's ID as its first argument. Set `TUIST_SIMULATOR_ID` to leave it out:

```bash
export TUIST_SIMULATOR_ID=<simulator-id>
tuist simulator list
tuist simulator delete
```

### From the API {#create-api}

Create a simulator with `POST /api/accounts/{account_handle}/sandboxes/simulators`, using an account token with sandbox write access. The body takes `platform` (`ios` or `android`), `device`, `runtime` (iOS only) and `wait_seconds`. The other simulator endpoints are under `/api/accounts/{account_handle}/sandboxes/simulators/{simulator_id}`; the [API reference](https://tuist.dev/api/docs) lists them under **Sandbox simulators**.

Without `wait_seconds`, the request waits until the simulator is ready, which can take minutes when the hosts are busy. With it, a simulator that isn't ready by then is answered with the status `creating` and keeps booting. List the simulators with `GET .../sandboxes/simulators` until it's `ready`, or `failed` with an `error_code` and `error_message`.

### From an agent through MCP {#create-mcp}

Agents connected to the <.localized_link href="/guides/features/agentic-coding/mcp">Tuist MCP server</.localized_link> create a simulator with `create_simulator` and get back its `sandbox_id`, `session` and `device_id`. They drive it with the sandbox device tools, such as `send_sandbox_device_input`, `get_sandbox_device_ui` and `get_sandbox_screenshot`, passing those three values. `list_simulators` and `delete_simulator` list and delete them.

## Install your app {#install}

A simulator runs an app from one of two sources:

- **A Preview** of one of the account's projects that you can read. An iOS simulator installs its simulator build, built with `-sdk iphonesimulator`, and an Android emulator its APK. See <.localized_link href="/guides/features/previews">Previews</.localized_link> to share one.
- **An app on your machine**: a simulator `.app` (or a `.zip` holding one) or an `.apk`. The CLI uploads it, so Tuist never reads a path on your machine.

To install one:

- **Dashboard**: click **Launch preview** on the simulator's page, then pick the project and the Preview.
- **CLI**: `tuist simulator install --preview <id-or-link> --launch`, or `tuist simulator install MyApp.app --launch`.
- **API**: `POST .../simulators/{simulator_id}/install` with `preview_id`, or with the `upload_id` of a `POST .../simulators/{simulator_id}/uploads` you put the zipped app to. `launch: true` launches it.
- **MCP**: `install_simulator_app` with `preview_id` and `launch: true`.

Installing returns the app's bundle identifier, which `tuist simulator launch --app-id` and the `launch_sandbox_app` tool take to launch it again.

## Drive a simulator {#drive}

The CLI, the API and MCP offer the same actions. An input can find an element by its accessibility identifier or label, so an agent doesn't need to work out coordinates from a screenshot, and it can wait until the screen stops changing and answer what's on it.

| Task | CLI (`tuist simulator …`) |
| --- | --- |
| Read the screen as an accessibility tree | `describe-ui`, or `describe-ui --short` for only what to act on |
| Tap an element or a point | `tap --label "Sign in"`, `tap --id login-button`, `tap --x 120 --y 400` |
| Replace a text field's text | `fill "jane@example.com" --label Email` |
| Type into the focused field | `type "hello"` |
| Swipe, pinch or rotate | `swipe --x 200 --y 600 --end-x 200 --end-y 200`, `pinch --scale 2`, `rotate left` |
| Press a key or a hardware button | `key 40` (Return), `button home` |
| Open a web page or a deep link | `open-url myapp://settings` |
| Take a screenshot | `screenshot -o screen.png` |
| Record the screen | `record start`, then `record stop -o demo.mp4`; recordings stop after 5 minutes |
| Read the app's log and crashes | `logs --app-id com.example.app`, `crashes` |
| Set the location, send a push notification | `location --latitude 52.52 --longitude 13.405`, `push --app-id com.example.app --title Hi` |
| Change appearance, status bar, clipboard and permissions | `settings --appearance dark`, `status-bar --time 9:41`, `clipboard --set text`, `privacy --grant photos --app-id com.example.app` |
| List installed apps | `apps` |

Add `--then-describe-ui` to any input to wait for the screen to settle and print it, instead of sleeping and calling `describe-ui`. Run `tuist simulator --help` for every command and option. The <.localized_link href="/guides/features/agentic-coding/mcp#sandboxes">MCP tool list</.localized_link> has the matching tools.

## Watch a simulator live {#view}

Every simulator has a page on the dashboard, at **Simulators** in your account's sidebar. It streams the device in the browser, and you use it with your mouse and keyboard. Beside the device, the **Activity** timeline shows what agents and people did to it, who did it, and when. The page also offers **Launch preview**, the app's live **Logs**, full screen, and **Delete simulator**.

- **CLI**: `tuist simulator open` shows the simulator in a window on your Mac. Clicks are touches, Option adds a second finger, and Cmd+V pastes your Mac's clipboard.
- **API and MCP**: `POST .../simulators/{simulator_id}/view` and `open_simulator_view` return a WebSocket URL that streams the screen for your own program, and `dashboard_url`, the simulator's page. An agent can hand that link to a person who's signed in to Tuist.

Watching a simulator counts as using it, so it isn't deleted while someone watches. A view stops 5 minutes after its last viewer leaves.

## How long a simulator lives {#lifetime}

- **A simulator is deleted after 10 minutes without use.** Any action on it, an install, or someone watching it counts as use. The simulator's page shows when it will be deleted if nobody uses it. Delete it yourself when you're done, so you stop paying for it.
- **An iOS simulator's Mac lives at most a day.** When that day ends, the Mac and every simulator on it are deleted, even ones in use. The Mac is also deleted with the last simulator on it, and your next iOS simulator gets a new one.
- **An Android emulator stops 6 hours after it booted.** A warm emulator may have booted up to an hour before you got it, so count on at least 5 hours. Create a new one after that.
- **A create that fails is kept for 5 minutes** with its `error_code` and `error_message`, then deleted. A simulator still booting after 5 minutes fails.

A simulator's apps and their data live only on that simulator. Nothing is kept once it's deleted.

## Limits {#limits}

- **A free account runs up to 4 iOS simulators at once, and a Pro or Enterprise account up to 8.** A simulator counts from its create until it's deleted, booting included. A create past the limit fails at once with the HTTP status 429 and the code `simulator_limit`. Retrying doesn't help: delete a simulator you no longer need, or wait for an unused one to be deleted, then create again. To raise the limit, upgrade or write to contact@tuist.dev.
- **iOS simulators have a limit of their own.** Their Macs don't count against your account's macOS sandbox limit. Each Android emulator runs on a Linux machine of its own, which counts against your account's Linux sandbox limits, so at a limit an Android create gets an `account_limit` or `member_limit` error. See <.localized_link href="/guides/features/sandboxes#member-limit">sandbox limits</.localized_link>.
- **Tuist's simulator hosts are shared by every account.** When there's no room for the new Mac or Linux machine a create needs, it fails with the HTTP status 503 and the code `fleet_busy`. Don't retry in a loop: try again in a few minutes. An iOS simulator that fits on one of your account's Macs, even one still booting, needs no new Mac, so it isn't refused this way.
- **<.localized_link href="/guides/features/sandboxes#creator-only">Limit sandbox access to their creator</.localized_link> applies to simulators too.** While it's on, only whoever created a simulator can use it, install on it or watch it.

## What Android emulators can't do yet {#android}

Android emulators work with the same commands, endpoints and tools as iOS simulators, with these limits:

- **One device and one Android version**: `pixel_7` on Android 14 (API 34). `--runtime` is refused, and other hardware profiles aren't supported.
- **No rotate, shake or pinch.** The live view has Back, Home and App Switcher instead of Rotate and Shake.
- **No `fill`.** Tap the text field, then type.
- **No crash list.** An app's crashes appear in its log (`tuist simulator logs`), which is the emulator's logcat for that app.
- **No location, push notifications, appearance, status bar, clipboard or privacy settings.**
- **Software rendering.** The emulator draws without a GPU, so animations and games run slower than on a phone or a local emulator.
- **Coordinates are in pixels**, not points as on iOS.

## Pricing {#pricing}

Each iOS simulator or Android emulator costs **$0.02 per minute**, from its boot until it's deleted. The Mac or Linux machine it runs on isn't billed. An iOS simulator minute spends 0.4 of your account's free macOS minutes, so the 100 free macOS minutes cover 250 simulator minutes, and an emulator minute spends the free Linux minutes by its value. The Usage page in your account shows simulators on their own card. See <.localized_link href="/guides/features/sandboxes#pricing">sandbox pricing</.localized_link> for the free minutes and the plans.

An account on the free plan can't create simulators once its free minutes are spent, until the next month; it gets an `allowance_exhausted` error.
