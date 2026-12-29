---
title: "A Mise guide for Swift developers"
category: "learn"
tags: ["tooling", "devtools"]
excerpt: "Pin SwiftLint in mise.toml, run the same checks locally and on CI, and turn an xcodebuild command into a reusable Mise task."
author: pepicrft
---

You push a change that passes SwiftLint on your Mac. CI flags a rule you've never seen. Before you change the code, run `swiftlint version` in both places. Which version did each machine pick up?

At Tuist we use [Mise](https://mise.jdx.dev/) to keep that choice in the repository. Xcode supplies the Swift toolchain. We use Mise for the tools we choose separately, like SwiftLint, SwiftFormat and Tuist itself.

## What is Mise?

Mise reads a `mise.toml` file in your project. It can install tools, set environment variables for a command and run tasks. You can start with one tool and leave your existing Makefile or Fastlane setup alone.

## Dev tools

**Updated December 2026.** [Install Mise](https://mise.jdx.dev/getting-started.html) and check that `mise --version` works. In the root of your repository, create `mise.toml` with the version your team wants to use. Here's the SwiftLint version we use in the Tuist repository:

```toml
[tools]
swiftlint = "0.59.1"
```

Review the configuration before trusting it, especially in a repository you just cloned. Mise can run scripts from it. Then run:

```bash
mise trust
mise install
mise exec -- swiftlint version
```

You should see `0.59.1`. Now try `swiftlint version` on its own. If you see a different version, `mise install` did its job, but your shell still finds another copy first. `mise exec` puts the project's tools on `PATH` for just that command. To use them automatically when you change directories, [activate Mise in your shell](https://mise.jdx.dev/getting-started.html#activate-mise).

### Running SwiftLint on CI

Commit `mise.toml` and, if Mise generated one, `mise.lock`. Use a macOS runner with Xcode selected and Mise installed. SwiftLint needs SourceKit from the Swift toolchain, even if `swiftlint version` works without it. Run these commands from the trusted checkout. They work without an interactive shell profile:

```bash
mise install
mise exec -- swiftlint version
mise exec -- swiftlint lint --strict
```

Keep the version line in the job log. The next time local and CI results differ, you can rule out a version mismatch without opening up the runner. When you upgrade SwiftLint, review the new warnings alongside the change to `mise.toml`.

### Backends

How does Mise know where to get SwiftLint? Run `mise registry swiftlint` to see the available installers, which Mise calls backends. You can also name a backend explicitly. For example, if your team maintains a Swift executable, the [SwiftPM backend](https://mise.jdx.dev/dev-tools/backends/spm.html) can build it from a Git tag. Replace the repository and version with your own:

```toml
[tools]
"spm:owner/repo" = "1.2.3"
```

Building from source requires a compatible Swift toolchain on each machine. If you distribute prebuilt binaries, you can spare everyone that compilation on a fresh checkout.

## Hooks

For a generated project that uses Tuist's package integration, installing the CLI and fetching the project's dependencies are separate steps. If your team always runs `tuist install` after installing tools, you can add a [hook](https://mise.jdx.dev/hooks.html) to `mise.toml` once you've pinned Tuist under `[tools]`:

```toml
[hooks]
postinstall = "tuist install"
```

If a lint job doesn't need the app's dependencies, keep `tuist install` in a build task instead. Otherwise even a job that only needs SwiftLint can end up fetching packages.

## Environment variables

If you use Fastlane, you probably type `bundle exec fastlane` a lot. With Ruby and Bundler installed, run `bundle install` and `bundle binstubs fastlane --path=.bundlestubs` in the directory containing your `Gemfile`. Add the directory to the project's search path:

```toml
[env]
_.path = [".bundlestubs"]
```

Now `mise exec -- fastlane --version` picks up the wrapper Bundler generated for this project. Other repositories don't have to share your app's version of Fastlane.

## Tasks

At Tuist we keep short [tasks in TOML](https://mise.jdx.dev/tasks/toml-tasks.html) and longer ones in [executable files](https://mise.jdx.dev/tasks/file-tasks.html). Here's a task you can add to the original SwiftLint example:

```toml
[tasks.lint]
run = "swiftlint lint --strict"
```

Run `mise run lint` locally and on CI. Mise puts the pinned tools on the task's `PATH`, so you don't need `mise exec` inside it.

For a build with an optional flag, create `.mise/tasks/build` and substitute your workspace and scheme names:

```bash
#!/usr/bin/env bash
#MISE description="Build MyApp"
#MISE alias="b"
#USAGE flag "-n --no-signing" help="Disable code signing"
set -euo pipefail

args=(-workspace "$MISE_PROJECT_ROOT/MyApp.xcworkspace" -scheme MyApp)
if [[ "${usage_no_signing:-false}" == true ]]; then
  args+=(CODE_SIGNING_ALLOWED=NO)
fi
xcodebuild "${args[@]}" build
```

Make the file executable and try it on a Mac with Xcode installed:

```bash
chmod +x .mise/tasks/build
mise run build --no-signing
```

The `#USAGE` line tells Mise how to parse the flag. `mise run b` uses the alias and leaves signing up to the project. `mise run b -n` turns signing off for that build.

## Some closing words

I'd start with the tool that last surprised you on CI. Pin it, run the same task on your Mac and on a runner, and compare the output. You can move the rest of your automation over one command at a time.
