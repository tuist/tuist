# Tuist Xcode cache for Buildkite

Keep Xcode's compilation cache across jobs on Tuist macOS runners. Every
`xcodebuild` the step runs stores its compilation cache on storage that Tuist
restores into the next job, so a fresh runner starts warm.

```yaml
steps:
  - label: Build
    agents:
      queue: tuist-macos
    plugins:
      - tuist/xcode-cache#v1: ~
    command: xcodebuild build -scheme App COMPILATION_CACHE_ENABLE_CACHING=YES
```

The plugin only decides where the cache lives. Turning compilation caching on
stays with your project: set `COMPILATION_CACHE_ENABLE_CACHING`, or run
`tuist setup cache` to share it with your team through Tuist's remote cache.

The pre-command hook runs after checkout and points `XCODE_XCCONFIG_FILE` at a
file that sets the cache's location and size limit. If the step's environment
already sets `XCODE_XCCONFIG_FILE`, that file is included last, so its settings
win; a relative path is resolved against the checkout.

Successful webhook and schedule builds of your pipeline's repository save their
changes, including its pull requests. Fork pull requests, tags and builds started
from the API or the dashboard use the cache but never save. To save only from
some branches, limit them on the runner profile; see
[Choose which branches save](https://tuist.dev/en/docs/guides/features/runners/cache-volumes#choose-which-branches-save).
Directories you keep with the `tuist/cache-volume` plugin are separate.

The cache starts at `30gb`. Set `size` to give it another capacity, a whole
number of GB from `1gb` to `100gb`:

```yaml
    plugins:
      - tuist/xcode-cache#v1:
          size: 50gb
```

Tuist prunes the cache to fit whatever its capacity is. A larger size grows the
cache, keeping its contents, from its next build. A smaller one applies after
the cache is next cleared or expires. Runner images without size support keep
the current size and warn.

Builds of one repository share one cache. Set `key` to give steps that build
different apps their own, such as `rider`, up to 64 letters, digits, `.`, `_`
or `-`. Each key is a separate volume with its own size, saves and retention:

```yaml
    plugins:
      - tuist/xcode-cache#v1:
          key: rider
```

Runner images without key support warn and use the shared cache.

On agents that are not Tuist macOS runners the hook does nothing. If the runner
could not restore the cache, the hook warns and the build runs with an empty
one; it never fails the step.

This plugin's distribution repository is `tuist/xcode-cache-buildkite-plugin`.
`SOURCE_COMMIT` records its monorepo source.
