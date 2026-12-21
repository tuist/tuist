# Gradle cache action

Source package for the standalone `tuist/gradle-cache` action. Its Buildkite and
GitLab entry points are in `ci/runner-caches/gradle-cache/`.

- Unlike the Xcode and module caches, this one is a custom cache volume: it
  calls the installed `tuist-cache-volume` client (Linux and macOS images) with
  key `tuist-gradle` and `$GRADLE_USER_HOME/{caches,wrapper}`. The `tuist-` prefix keeps
  it apart from keys customers pick for `tuist/cache-volume`. No server flag gates it.
- The optional `size` input (`TUIST_GRADLE_CACHE_SIZE`; Buildkite `size`,
  GitLab `TUIST_GRADLE_CACHE_SIZE`) is passed as `--size` only when the client's
  `-h` output lists `-size`. Older clients attach without it and the step warns.
  A size the client rejects is a client failure: it warns and never fails the job.
- The optional `key` input (`TUIST_GRADLE_CACHE_KEY`; Buildkite `key`, GitLab
  `TUIST_GRADLE_CACHE_KEY`) attaches `tuist-gradle-<key>` instead. A key that is
  not 1 to 64 of `[A-Za-z0-9._-]` warns and keeps the shared volume.
- Cleanup runs once per job: the step leaves `$GRADLE_USER_HOME/tuist-gradle-cleanup`
  (outside the volume's paths), and the root build that deletes it sets
  `Cleanup.ALWAYS`; every later build sets `DISABLED`, since repeating the walk
  over the whole cache costs time and only rewrites Gradle's bookkeeping.
- The init script it writes must stay byte-identical across `setup.sh`, the
  Buildkite hook and the GitLab snippet; `ci/runner-caches/integrations_test.sh`
  enforces it. It must never fail a build: look the cleanup API up dynamically
  and catch everything, because Gradle changed that API between versions and
  older versions lack it. Check changes against real Gradle 8 and 9.
- Never fail the job: a missing client is a no-op and a client failure warns.
- After attaching, the step keeps the volume within its capacity, since Gradle's
  seven-day cleanup does not bound it: from 75% used (`df` of the caches mount) it
  removes `caches/build-cache-1`, and if the volume is still at 75% it empties
  `caches` (never `wrapper`) and warns to raise `size`. It runs before Gradle,
  so nothing holds the files. The Buildkite hook and GitLab snippet repeat it;
  both tests stub `df`.
- Keep the distribution self-contained: `action.yml`, `setup.sh`, README,
  license and source commit. Run `bash .github/actions/gradle-cache/action_test.sh`.
- Releases ship with the Buildkite and GitLab entry points as one `runner-caches`
  version; see `ci/runner-caches/AGENTS.md`.
