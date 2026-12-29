# Xcode cache action

Source package for the standalone `tuist/xcode-cache` action. `module-cache/` is
its sibling and shares `activate.sh`, `action_test.sh` and `scripts/package.sh`
byte for byte; change both together.
The Buildkite and GitLab entry points for the same caches are in `ci/runner-caches/`.

- Keep the action a thin wrapper. The runner image's `tuist-runner-cache`
  (`infra/runner-image/`) owns activation, the xcconfig chaining and the env
  contract; the action only appends what it prints to `$GITHUB_ENV`.
- The optional `size` input reaches the helper as `--size` only when
  `tuist-runner-cache -h` lists it; an older image warns and activates at the
  current size. The server sizes the volume and the helper derives the cache's
  limit from the capacity it attached at.
- The optional `key` input reaches the helper as `--key` the same way; the
  helper attaches `<managed key>-<key>` at the same path, so only the volume
  changes. An older image warns and uses the shared volume.
- Never fail the job: a missing helper is a no-op, exit 3 and any other failure
  warn. Never turn on `COMPILATION_CACHE_ENABLE_CACHING`.
- Keep the distribution self-contained: `action.yml`, `activate.sh`, README,
  license and source commit.
- Run `bash .github/actions/xcode-cache/action_test.sh` and
  `bash infra/runner-image/runner-caches_test.sh`.
- macOS jobs get these caches only through the actions: the server puts every
  macOS job on managed cache volumes (`tuist-xcode`, `tuist-module`). See the
  "Opt-in caches" and "Managed cache volumes" paragraphs of
  `infra/runner-image/AGENTS.md`.
- Releases ship with the Buildkite and GitLab entry points as one `runner-caches`
  version; see `ci/runner-caches/AGENTS.md`.
