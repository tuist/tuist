---
{
  "title": "Xcode",
  "titleTemplate": ":title · Remote builds · Features · Guides · Tuist",
  "description": "Build and test an Apple project on Tuist's macOS runners from Linux or a Mac with tuist xcodebuild --remote, and get the app back as a Preview to run on a cloud simulator."
}
---
# Xcode remote builds {#xcode-remote-builds}

`tuist xcodebuild build --remote` builds an Xcode scheme on one of your account's Tuist macOS runners, and `tuist xcodebuild test --remote` runs its tests there. It sends your checkout as it is, uncommitted changes included, so nothing needs to be pushed first. The command streams the build log to your terminal. When the scheme builds an app, it shares the app as a private Preview that you can install on a cloud simulator.

Remote builds need no Mac, so you can run them from:

- **Linux machines and cloud agents.** An agent in a Linux container changes the code, builds the iOS app and tries it on a simulator, without owning a Mac.
- **A Mac.** Build on a runner when your own machine lacks the Xcode version or the capacity, or keep it free for other work.

## Requirements {#requirements}

- <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> with at least one macOS runner profile on the account.
- A Tuist project connected to its GitHub repository. Its full handle is read from `project` in `tuist.toml` or `fullHandle` in `Tuist.swift`.
- A Git checkout of the repository, on Linux or macOS.
- An account administrator, or an account token with the `account:remote_builds:write` or `account:runners:write` scope that can access the project. <.localized_link href="/guides/features/remote-builds#agents">Agents</.localized_link> in connected Amp workspaces and Claude Code environments have one. Every member of the account can read remote builds' jobs and logs.

## Quick start {#quick-start}

From the repository's root, build the app's scheme:

```bash
tuist xcodebuild build -scheme App --remote
```

`--remote` is the default on Linux, and required on a Mac, where `tuist xcodebuild` without it builds locally. Pass `-workspace` or `-project` with a path relative to where you run the command when the repository holds more than one:

```bash
tuist xcodebuild build -workspace ios/App.xcworkspace -scheme App --remote
```

The command uploads the commit and your changes, queues a job, prints the job's log as it runs, and ends with the links to the Preview and the job:

```text
✔ Sent 06daaaa0c5 (9.8 MB) and 1 changed files (153 bytes)
✔ Queued job 4000000000000076
Running build App on Tuist Runners
Checking out https://github.com/acme/app.git at 06daaaa0c591c2f3454062608f24bbc1eec0c8dc
Applied the local changes (1 files)
...
Build Succeeded
Sharing App.app as a Preview

Preview    https://tuist.dev/acme/app/previews/01a27421-2de2-7a32-8ea2-fad6d475bd37
Dashboard  https://tuist.dev/acme/runners/runs/4000000000000076/jobs/4000000000000076

Next: tuist simulator install <simulator> --preview 01a27421-2de2-7a32-8ea2-fad6d475bd37
```

Install the Preview on a cloud simulator with `tuist simulator install <simulator> --preview <id>`. The command exits with a non-zero status when the job fails, and compiler errors point at the files in your local checkout.

Run tests the same way:

```bash
tuist xcodebuild test -scheme AppTests --remote
tuist xcodebuild test -scheme AppTests --remote -only-testing AppTests/LoginTests
```

Without `-destination`, tests run on the first available iPhone simulator of the runner's Xcode. Results appear in <.localized_link href="/guides/features/test-insights">Test Insights</.localized_link>, and the command prints the link to the test run.

## What runs on the runner {#what-runs}

Each remote build runs as a job on a fresh macOS runner:

1. **Checkout.** The job checks out the commit your checkout is on, at the path CI checks the repository out at, and applies your uncommitted changes, untracked files included. The runner never clones the repository: the CLI uploads the commit itself, so builds work for private repositories and for commits that exist only on your machine.
2. **Caches.** The job attaches the repository's Xcode compilation cache and Tuist module cache, plus the [cache volumes you list](#ci-caches). It reads them and never saves them, because your changes haven't been reviewed.
3. **Setup.** It runs your [prepare script](#prepare), then `tuist install` and `tuist generate` when the directory of the workspace or project holds a `Tuist.swift`, `Project.swift` or `Workspace.swift`. `tuist` is the version the repository pins with mise, or the runner's own when it pins none.
4. **Build.** It runs `tuist xcodebuild` with your scheme, the `Debug` configuration unless you pass `-configuration`, and the generic iOS Simulator destination for builds.
5. **Preview.** When the build produced an iOS simulator app, it shares the app as a Preview. The Preview is private and sends no notifications. A build of unchanged code keeps the earlier build's Preview.

A job can run for up to 60 minutes. The uploaded source is deleted about a day after the build.

## Follow, detach and cancel {#jobs}

Press Ctrl-C to cancel the job while the command follows it. To queue the job and return at once, pass `--detach`:

```bash
tuist xcodebuild build -scheme App --remote --detach
```

```text
✔ Sent 06daaaa0c5 (9.8 MB) and 1 changed files (153 bytes)
✔ Queued job 4000000000000076

Dashboard  https://tuist.dev/acme/runners/runs/4000000000000076/jobs/4000000000000076
Terminal   tuist runner job logs 4000000000000076 --follow
```

Then follow or stop it from any machine with the <.localized_link href="/guides/features/remote-builds#jobs">`tuist runner job` commands</.localized_link>.

## Use remote builds from an agent {#agents}

Give a coding agent a prompt like this one to build your app and show it to you on a simulator:

```text
Build the iOS app with `tuist xcodebuild build -scheme App --remote`
from the repository root. It prints a Preview ID when the build succeeds.
Create a simulator with `tuist simulator create --preview <id>`, launch
the app with `tuist simulator launch`, and take a screenshot with
`tuist simulator screenshot`. If the build fails, fix the error it
points to and build again. You're done when you've shown me a
screenshot of the app and deleted the simulator.
```

## Configuration {#configuration}

Remote builds work without configuration. The repository's root `tuist.toml` can pick the Xcode version, prepare the runner and attach CI caches. The CLI sends the file with the build, so changes to it apply before you commit them.

```toml
project = "acme/app"

[sandbox.macos]
xcode = "26.3"
boot = "scripts/prepare-mac"

[remote.macos]
prepare = "scripts/prepare-remote-build"

[[remote.macos.caches]]
key = "spm"
paths = ["~/Library/Caches/org.swift.swiftpm", ".build"]
size = "20gb"
```

| Key | Description |
| --- | --- |
| `[sandbox.macos] xcode` | The Xcode version, such as `"26.3"` |
| `[sandbox.macos] os` | The macOS release, such as `"macos-26"` |
| `[remote.macos] prepare` | A script that [prepares the runner](#prepare) |
| `[[remote.macos.caches]]` | [CI caches](#ci-caches) to attach |

The build runs on the account's first macOS runner profile, by name, with the pinned Xcode and macOS release, or on its first profile when the file pins neither. `prepare` defaults to `[sandbox.macos] boot`, which also prepares <.localized_link href="/guides/features/sandboxes">sandboxes</.localized_link>.

### Prepare the runner {#prepare}

The prepare script installs what the build needs beyond Xcode and Tuist, such as the repository's mise tools, Ruby gems, CocoaPods or a code generator. It runs after the caches are attached, with mise's shims on `PATH`, so the tools `mise install` installs also run in the steps after it:

```bash
#!/bin/bash
set -euo pipefail
mise install
bundle install
bundle exec pod install
```

Give its path relative to the repository's root, and make it executable (`chmod +x`). A failing script fails the build.

### Reuse CI caches {#ci-caches}

The Xcode compilation cache and the Tuist module cache are always attached. To reuse other caches your CI keeps on Tuist Runners, list the same keys your CI's <.localized_link href="/guides/features/runners/cache-volumes">cache volume</.localized_link> steps use, with the paths each one holds: up to 16 caches of up to 8 paths each. Paths are relative to the repository's root or start with `~/`. Keys can't start with `tuist-`, which Tuist's own caches use. `size` takes a value such as `"20gb"` or `"500mb"`.

When your CI installs dependencies with <.localized_link href="/guides/features/projects/best-practices">`tuist/install`</.localized_link>, list the key it uses with the package's `.build` directory as the path, and remote builds install packages from it the way CI does. The key is `install-v1-<job>`, followed by the package's directory when it isn't the repository's root, unless the step sets `cache-key`:

```toml
[[remote.macos.caches]]
key = "install-v1-build"
paths = [".build"]
```

A remote build reads a cache volume and never saves it, so only CI's builds of the repository's branches and pull requests warm it. A cache problem never fails a build: the job logs a warning and builds without the cache.

> [!NOTE]
> Runners on macOS 27 don't attach cache volumes yet, so builds there start without caches. Pin an Xcode that runs on macOS 26 with `[sandbox.macos]` to use them.

### Build secrets {#secrets}

Private Swift packages and CocoaPods repositories need credentials. Store them as the account's <.localized_link href="/guides/features/remote-builds#secrets">build secrets</.localized_link>, which the build receives as environment variables, and use them in the prepare script, for example to give Git access to private packages:

```bash
git config --global url."https://x-access-token:${GITHUB_TOKEN}@github.com/".insteadOf "https://github.com/"
```

## Command reference {#reference}

```bash
tuist xcodebuild build|test -scheme <scheme> [xcodebuild options] \
  [--remote] [--detach] [--no-preview] [--path <directory>]
```

| Option | Description |
| --- | --- |
| `-scheme` | The scheme to build or test. Required. |
| `-workspace`, `-project` | The workspace or project, relative to the current directory. |
| `-configuration` | The build configuration. Defaults to `Debug`. |
| `-destination` | The destination. Defaults to an iOS Simulator. |
| `-only-testing` | Tests to run, repeatable. Tests only. |
| `--remote` | Build on Tuist's runners. The default on Linux. |
| `--detach` | Queue the job and return without following it. |
| `--no-preview` | Don't share the app as a Preview. |
| `--path` | The directory with `tuist.toml`. Defaults to the current one. |

Builds default to `generic/platform=iOS Simulator`, and tests to the first available iPhone simulator. Other `xcodebuild` options aren't supported yet, and the command stops with an error that names them.
