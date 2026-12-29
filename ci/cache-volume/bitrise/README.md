# Tuist cache volumes for Bitrise

Attach a private persistent directory to builds that run on a Tuist Linux
runner pool:

```yaml
workflows:
  primary:
    steps:
      - git-clone@8: {}
      - git::https://github.com/tuist/cache-volume-bitrise.git@v1:
          title: Gradle cache volume
          inputs:
            - key: gradle
            - paths: |-
                $HOME/.gradle/caches
                $HOME/.gradle/wrapper
            - size: 30gb
      - script@1:
          inputs:
            - content: ./gradlew assembleDebug
```

| Input | Contract |
| --- | --- |
| `key` | Required stable volume name. Keys starting with `tuist-` are reserved. |
| `paths` | Required. One absent or empty directory per line, up to 16. Blank lines are ignored and each line is trimmed. |
| `size` | Optional capacity, a whole number of GB from `1gb` to `100gb`, such as `50gb`. New volumes start at `20gb` without it. |

Add the step once per volume, before any step writes to its paths. Don't
restore another cache, such as Bitrise's own key-based cache steps, into the
same directories. Bitrise expands environment variables in inputs, so
`$HOME/.gradle/caches` works.

Mount the directory a tool installs into, not the directories it creates
inside it. Each path is a mount point, and a tool that unpacks into a temporary
directory and renames it into place fails on one ("Device or resource busy").
The Android SDK manager does this, so give it an SDK root of its own and mount
that root:

```yaml
- git::https://github.com/tuist/cache-volume-bitrise.git@v1:
    title: Android SDK cache volume
    inputs:
      - key: android-sdk
      - paths: $HOME/android-sdk
      - size: 20gb
- script@1:
    inputs:
      - content: |-
          sdkmanager --sdk_root="$HOME/android-sdk" emulator \
            "system-images;android-34;google_apis;x86_64"
```

A key is a stable volume name, not a content hash: don't include lockfile,
tool-version or commit hashes. Each build starts from the latest saved contents
and your tools update them; a new key starts empty. Volumes are scoped to your
Tuist account and the Bitrise app, so every workflow of the app that uses a key
shares it. Concurrent builds get private copies, and the last saved copy wins.
Idle volumes expire after seven days without a build.

Saved contents live on a few Tuist hosts, which download each new save in the
background. A build that lands on a host without a copy starts with an empty
volume and doesn't save, so the first builds after a save, and builds in a
burst, can still start cold.

A successful branch build saves its changes after the build ends, narrowed by
the runner profile's **Save cache from** setting. Bitrise does not tell Tuist
the repository's default branch, so a profile that saves only from the default
branch saves Bitrise builds only from the branches it lists. Pull request and
tag builds, and builds that fail or are aborted, read the volume without saving
it. Which builds save comes from Bitrise's API, read by the Tuist server with
your connection's API token, never from step inputs or build variables.

All paths share the volume's capacity and are restored and saved together. With
several paths, each has its own directory inside the volume, identified by how
the path is written. A larger `size` grows the volume from its next build; a
smaller one applies after the volume is next cleared or expires.

The step fails on invalid inputs or a nonempty target. An unavailable volume
falls back to an ordinary empty directory. Caches are disposable, not storage
for secrets or irreplaceable data.

This step's distribution repository is `tuist/cache-volume-bitrise`. Relevant
changes merged to the monorepo's `main` publish it alongside the GitHub action,
Buildkite plugin and GitLab template, using a shared semantic version.
`v1.x.y` tags are immutable; `v1` tracks the latest release in that major
version. Pin a release tag for reproducible builds.
