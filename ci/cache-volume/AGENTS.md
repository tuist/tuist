# Provider cache-volume entry points

Buildkite's distributable plugin is in `buildkite/`; GitLab's reusable hidden
job is in `gitlab/`; Bitrise's step is in `bitrise/`. All call the preinstalled
Linux client. GitHub's action lives in `../../.github/actions/cache-volume/`.

Never accept trust, provider identity or publication decisions from workflow
inputs. The server resolves the assigned session against provider APIs.
Wrappers only pass quoted key/path arguments and propagate client failures;
they never implement publication hooks or download binaries.
A volume can take several paths: Buildkite `path` is a string or a list of up to
16, and the GitLab template reads one path per line from `TUIST_VOLUME_PATH`
(blank lines ignored, whitespace trimmed), as does the Bitrise step from its
`paths` input (at most 16). Each passes one `--path` per entry from
a Bash array in one client call and stay compatible with macOS `/bin/bash` 3.2.
`key` is required and keys starting with `tuist-` in any case are rejected. `size` (Buildkite per volume, GitLab `TUIST_VOLUME_SIZE`, Bitrise `size`) is passed as
`--size` only when `tuist-cache-volume -h` lists `-size`; otherwise the wrapper
warns and attaches without it. Buildkite (in jq) and Bitrise also check the size
format and range so that every input is validated before any attach; keep those
checks in step with the client's parser. The Bitrise step reads only the three
`TUIST_CACHE_VOLUME_*` routing lines from the runner's job env file, as data,
when the build's environment lacks them; never source that file, which also
holds the report token.

Run the Bash suites `integrations_test.sh`, `publish_test.sh`,
`release_check_test.sh`, and `prepare-release_test.sh` in this directory.
They use Git, jq and git-cliff; keep
tests and fixtures in Bash, consistent with runner-image and release scripts.
Keep the Buildkite and Bitrise packages self-contained and their hook and step
executable.
The cache-volume-action workflow tests and packages all four integrations and
releases them automatically on relevant main pushes, using the `cache-volume`
component in `release:check` and `cliff.toml`. All distributions share one version.
`publish.sh` owns atomic per-repository pushes and identical-content retries;
never overwrite an immutable tag. Record the monorepo release only after all
four distributions succeed. Distribution repositories/token access are a
one-time setup; publishing wrappers does not enable the fleet.
GitLab's direct command and vendorable template must work on self-managed
instances without a GitLab.com-only Catalog dependency.

`prepare-release.sh` recovers any incomplete distribution version from its original
SOURCE_COMMIT before building a new release. Validate against local bare remotes
with a rejected intermediate push, advanced main and deleted old artifacts.

- macOS custom volumes reuse the shared runner-cache lifecycle with an APFS
  backend; rollout and compatibility are documented in `infra/tart-kubelet/custom-cache-volumes.md` at repository root.
