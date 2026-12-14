---
{
  "title": "Remote builds",
  "titleTemplate": ":title · Features · Guides · Tuist",
  "description": "Build and test your app on Tuist's runners from any machine, including Linux and cloud agents, without pushing first."
}
---
# Remote builds {#remote-builds}

Remote builds run your build or tests on one of your account's <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> while you stay on your own machine. The CLI sends your checkout as it is, uncommitted changes included, so nothing needs to be pushed first. It then streams the log to your terminal and gives you back what the build produced, such as an app to try on a cloud simulator.

Use them for:

- **Agents.** A coding agent in a Linux container changes the code, builds the app and tries it, without owning a Mac or the toolchain.
- **Builds your machine can't run.** Build an iOS app from Linux, or with an Xcode version you don't have installed.
- **A free machine.** Keep your own computer available while the build runs elsewhere.

<.home_cards>
  <.home_card
    title="Xcode"
    details="Build and test an Apple project on macOS runners with tuist xcodebuild --remote, and install the app on a cloud simulator."
    link="/guides/features/remote-builds/xcode"
/>
  <.home_card
    title="Gradle"
    details="Run Gradle tasks of an Android project on Linux runners with tuist gradle --remote, and get the APK back as a Preview."
    link="/guides/features/remote-builds/gradle"
/>
</.home_cards>

## How a remote build runs {#how-it-runs}

Each remote build is a job on a fresh runner of your account:

- **Your source, not a clone.** The CLI uploads the commit you're on and a patch of your uncommitted changes, untracked files included. The runner never clones the repository, so builds work for private repositories and for commits that exist only on your machine. The uploaded source is deleted about a day after the build.
- **CI's caches, read-only.** The job attaches the caches your CI keeps on Tuist Runners, so it starts warm. It reads them and never saves them, because your changes haven't been reviewed.
- **Your setup.** A script in the repository prepares the runner, and the account's [build secrets](#secrets) give it access to private dependencies.

A job can run for up to 60 minutes, and appears with your CI jobs in the account's Runners dashboard.

## Follow, detach and cancel {#jobs}

The build command follows its job until it ends, and Ctrl-C cancels it. Pass `--detach` to queue the job and return at once with its dashboard link and job ID. Then follow or stop it from any machine:

| Command | What it does |
| --- | --- |
| `tuist runner job show <job>` | Shows the job's status and conclusion |
| `tuist runner job logs <job> --follow` | Prints the job's log, and keeps printing until it ends |
| `tuist runner job cancel <job>` | Cancels the job |

## Build secrets {#secrets}

Private dependencies need credentials, such as a token for a private package repository. Store them as build secrets of the account, which every remote build receives as environment variables:

```bash
tuist runner secret set GITHUB_TOKEN          # prompts for the value without echoing it
printf %s "$TOKEN" | tuist runner secret set GITHUB_TOKEN
tuist runner secret list                      # names only; values never leave Tuist
tuist runner secret delete GITHUB_TOKEN
```

Secret values are masked in the job's log. A name starts with a letter or underscore, contains only letters, digits and underscores, and can't start with `TUIST_`, which Tuist sets itself. A value holds up to 32 KB, and an account holds up to 100 secrets.
