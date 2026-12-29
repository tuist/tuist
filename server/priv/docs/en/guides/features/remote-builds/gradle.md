---
{
  "title": "Gradle",
  "titleTemplate": ":title · Remote builds · Features · Guides · Tuist",
  "description": "Run Gradle tasks of an Android project on Tuist's Linux runners with tuist gradle --remote, and get the APK back as a Preview."
}
---
# Gradle remote builds {#gradle-remote-builds}

`tuist gradle <tasks> --remote` runs your project's Gradle wrapper with the tasks you pass on one of your account's Tuist Linux runners, which come with the Android SDK. It sends your checkout as it is, uncommitted changes included, so nothing needs to be pushed first. The command streams Gradle's output to your terminal. When the build writes an APK, it shares the APK as a private Preview that you can install on an Android phone.

## Requirements {#requirements}

- <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> with at least one Linux runner profile on the account.
- A Tuist project connected to its GitHub repository. Its full handle is read from `project` in `tuist.toml`.
- A Git checkout of the repository with a Gradle wrapper (`gradlew`), on Linux or macOS.
- An account administrator, or an account token with the `account:remote_builds:write` or `account:runners:write` scope that can access the project. <.localized_link href="/guides/features/remote-builds#agents">Agents</.localized_link> in connected Amp workspaces and Claude Code environments have one.

## Quick start {#quick-start}

From the directory with the Gradle wrapper, or any directory below it, pass the tasks to run:

```bash
tuist gradle :app:assembleDebug --remote
```

```text
✔ Sent 06daaaa0c5 (4.1 MB) and 2 changed files (612 bytes)
✔ Queued job 4000000000000091
Running gradle :app:assembleDebug on Tuist Runners
Applied the local changes (2 files)
Tuist cache volume attached (warm=true)
openjdk version "17.0.13" 2024-10-15
...
BUILD SUCCESSFUL in 41s
Sharing app-debug.apk as a Preview

Preview    https://tuist.dev/acme/app/previews/01a27421-2de2-7a32-8ea2-fad6d475bd37
Dashboard  https://tuist.dev/acme/runners/runs/4000000000000091/jobs/4000000000000091
```

Every argument goes to the wrapper as you typed it, so tests and other tasks run the same way:

```bash
tuist gradle :app:testDebugUnitTest --remote
tuist gradle :app:lintDebug -Pci=true --info --remote
```

`--remote` is required: run `./gradlew` to build locally. The command exits with a non-zero status when the job fails, and paths in Gradle's output point at your local checkout.

## What runs on the runner {#what-runs}

1. **Checkout.** The job checks out the commit your checkout is on and applies your uncommitted changes, untracked files included. The runner never clones the repository.
2. **Caches.** The job attaches the Gradle caches and wrapper distributions your CI keeps in the `tuist-gradle` <.localized_link href="/guides/features/runners/cache-volumes">cache volume</.localized_link>, plus the [ones you list](#configuration). It reads them and never saves them. When the project applies the <.localized_link href="/guides/features/cache/gradle-cache">Tuist Gradle plugin</.localized_link>, Gradle also reads its remote build cache.
3. **JDK.** It installs Temurin JDK 17, or the version you pin, unless the runner image has a JDK and you pin none. Tuist fixes the exact release of each version and checks its checksum before unpacking it.
4. **Setup.** It runs your prepare script, if any.
5. **Build.** It runs `./gradlew` with your arguments in the directory of the wrapper nearest to where you ran the command. With the Tuist Gradle plugin, the build and its tests appear in <.localized_link href="/guides/features/build-insights/gradle">Build Insights</.localized_link> and <.localized_link href="/guides/features/test-insights">Test Insights</.localized_link>.
6. **Preview.** When the build wrote exactly one signed APK, such as `app-debug.apk`, it shares the APK as a private Preview that sends no notifications. Test and unsigned APKs don't count. When it wrote several, such as one per flavor, build one variant to get a Preview.

A job can run for up to 60 minutes. Android App Bundles (`.aab`) aren't shared, and no cloud Android device runs the Preview yet.

## Configuration {#configuration}

Remote Gradle builds work without configuration. The repository's root `tuist.toml` can pick the runner profile and the JDK, prepare the runner and attach more CI caches:

```toml
project = "acme/app"

[remote.linux]
profile = "linux-large"
java = "21"
prepare = "scripts/prepare-remote-build"

[[remote.linux.caches]]
key = "npm"
paths = ["~/.npm"]
```

| Key | Description |
| --- | --- |
| `[remote.linux] profile` | The Linux runner profile to build on |
| `[remote.linux] java` | The Temurin JDK major version: `"8"`, `"11"` or `"16"` to `"27"`. Defaults to `"17"` when the runner image has no JDK |
| `[remote.linux] prepare` | A script, relative to the repository's root, that runs before Gradle |
| `[[remote.linux.caches]]` | CI caches to attach, as in <.localized_link href="/guides/features/remote-builds/xcode#ci-caches">Xcode remote builds</.localized_link> |

Without `profile`, the build runs on the account's first Linux profile, by name, that uses Tuist's image, which has the Android SDK. `prepare` defaults to `[sandbox.linux] boot`. The <.localized_link href="/guides/features/remote-builds#secrets">account secrets</.localized_link> that the project's remote builds may use arrive as environment variables, for example to read a private Maven repository.

## Command reference {#reference}

```bash
tuist gradle <tasks and options> --remote [--detach] [--no-preview] [--path <directory>]
```

| Option | Description |
| --- | --- |
| `--remote` | Build on Tuist's runners. Required. |
| `--detach` | Queue the job and return without following it. |
| `--no-preview` | Don't share the APK as a Preview. |
| `--path` | The directory with `tuist.toml` and the wrapper. Defaults to the current one. |
