# GitHub automation

Workflows live in `workflows/`, reusable actions in `actions/`, and supporting
scripts in `scripts/`. Changes to privileged workflows must keep contributor
content separate from executable code.

`actions/setup-docker-builder/` configures a persistent Buildx builder on Linux
runners; see its `AGENTS.md`. Linux runner CI validates its persistence contract
against real Docker 28 with isolated ext4 storage and retains timing evidence.
`docker-build-cache-benchmark.yml` measures separate fleet jobs after deployment.
Use one experiment key and revision for cold, warm-layer and changed-source phases,
waiting for saved-cache publication between dispatches. Fail on unavailable cache,
missing layer hits or missing prior-job cache-mount contents; never present a
fallback or an unverified run as a warm-cache measurement.

`mgmt-cluster-tests.yml` checks the management health gates, disruption budgets
and reconciliation shell scripts without credentials on PRs and main.
`mgmt-cluster-apply.yml` synchronizes Flannel arguments and verifies private
endpoints plus cross-node pod traffic after Talos patches; webhook PDBs apply
after the replicas and External Secrets release. Keep public firewall removal
and the private API-target switch after that network rollout, as documented in
`infra/k8s/mgmt/talos/README.md`.

Management backup changes must pass `test-ha-followups.cjs`. After the Talos
API-access patch, the apply workflow deploys the backup-only Talos ServiceAccount
and verifies a real snapshot upload from every control-plane node. It never
deletes the old static credential automatically; the operator verification task
can do so only after all uploads succeed. Keep failure paths and Secret cleanup
guards covered without credentials.

Helm CI also watches hosted dashboard changes. Monitoring cost-control tests
start the production Alloy image to compile log selectors, exercise rendered
remote-write rules against a local Prometheus receiver, and check all migrated
latency queries across mixed-version rollout states. These checks need no cloud
credentials and must never write to the production telemetry destinations.
Helm CI also tests the runner macOS host-health rules with promtool, including
fixed kernels, uptime thresholds, stale samples and failed collection.
The Helm render job also runs `infra/helm/tuist/test-cluster-cookie.py` offline:
check all managed environment cookie references and Secret ownership without
reading 1Password or logging rendered cookie values. It also runs
`infra/helm/tuist/test-sso-domain-verification.py` to check the default-off DNS
policy and explicit opt-in across managed server runtime modes. The hosted
Docker smoke test explicitly enables and asserts the same DNS policy.

The existing runner-image release workflow runs the portable TCC report tests
on PRs with read-only permissions and without persisted checkout credentials
or the release token. Release planning is disabled on PRs and depends on the
tests on release events. PR concurrency must not block release serialization.

UI evidence for pull request discussions lives in `screenshots/`. Capture the
actual UI with demo data and link images using immutable commit URLs.

The app's device-build job generates with `--configuration Release` to match its
Release archive. Default Debug binary-cache hits cannot be optimized by the
archive's Release setting and make the bundle-size check depend on cache warmth.
Keep simulator build/test generation on its normal configuration.

The xcresult processor follows the newest stable runner Xcode, not beta or
RC toolchains. Its matching macOS + Xcode base must be published before release.

Stable cache certificate readiness is an operator bootstrap check documented in
`infra/cache-dns/README.md`, not a gate on routine server deployments. The Kura
controller verifies TLS before advertising stable endpoints.

`workflows/cache-dns.yml` plans `infra/cache-dns/zone.yaml` on pull requests and
applies it on `main`, assuming roles from `infra/cache-dns/deploy-role.yaml`. The
pull-request role can create change sets but never execute them, so a modified
workflow on a branch still cannot change the zone.

The runners-controller release publishes both the controller and cache-volume
agent under the same version. Its release tag requires both images to exist;
managed production selects that agent version and provisions host cache storage
through Helm, without a separate human kubectl elevation.

Server CI's Format job runs `scripts/server-clickhouse.test.sh` against the real local/CI launcher with stubbed ClickHouse/HTTP commands and child-process-only file limits. Cover low soft limits, already-raised limits, restricted hard ceilings, unsupported raises and the already-running fast path. The launcher raises ClickHouse's soft limit to its available hard limit before spawning it; do not replace this safeguard with seed retries or reduce seed coverage to hide file-descriptor exhaustion.

## Deploy sources, credentials and action pins

Every deploy that can reach production and takes a commit or image input starts with
`scripts/production-source-guard.sh`: the run must come from main,
`commit_sha` must be a full SHA that main contains, and every pre-built
`sha-<hex>` image override must name a commit on main. A run from main can name
any commit or any image a branch build pushed, so checking `github.ref` alone is
not enough. Pass new `sha-`-tagged override inputs to the guard too. Helm CI
runs its test, `bash .github/scripts/production-source-guard.test.sh`.
`scripts/production-source-guard-check.py` (`main-only-secrets.yml`) fails when a
job can enter `server-k8s-production` without it. A deploy job with `always()`
must require `needs.guard.result == 'success'`: a failed guard only marks the
build as skipped, which those jobs accept.

The guard does not close the path on its own. Image tags are mutable, and
overrides in other forms (Kura runtime semvers, macOS runner, CAPI and xcresult
processor tags, digests) cannot be traced to a commit and are not checked. The
guard also lives in the workflow it protects. The `server-k8s-production`
environment's main-only branch policy and required reviewers remain the
control; those settings are not in the repository.

Every branch's workflows can read repository secrets, including a
repository-level `OP_SERVICE_ACCOUNT_TOKEN`, so never put a credential that can
write to `main`, production or a public site behind one. A job that uses
`OP_SERVICE_ACCOUNT_TOKEN` must always run in an environment that holds its own
token; a job that also builds pull requests enters it only on main. Set it
only in the env of the steps that call `op`, never at job or workflow level.

Wrangler deploys (`docs-tuist-dev.yml`, `handbook.yml`,
`project-description-docs.yml`, `status-deploy.yml`) read
`op://tuist-cloudflare/Cloudflare` with the `OP_SERVICE_ACCOUNT_TOKEN` of the
main-only `cloudflare` environment, whose service account reads only that
vault. Jobs that also build pull
requests enter it only on main (`environment: ${{ github.ref == 'refs/heads/main' && 'cloudflare' || '' }}`).

Signing and publish credentials never use it. A job that signs or publishes
names a main-only environment (`apple-signing`, `app-release`, `desktop-release`,
`google-play`, `gradle-plugin-portal`) and reads `secrets.RELEASE_OP_SERVICE_ACCOUNT_TOKEN`,
which exists only as an environment secret, so a job outside the environment
gets nothing rather than a broader token. A job that also runs on pull requests
enters the environment only on main (`environment: ${{ github.ref == 'refs/heads/main' && 'apple-signing' || '' }}`).
Apple notarization and uploads use the App Store Connect API key, never an
Apple ID password. `apple-signing-renewal.yml` renews the Apple Distribution
certificate and its profiles. Only its environment, `apple-signing-renewal`, has
a 1Password token that can write and that reads the Admin App Store Connect key
(vault `tuist-apple-signing-renewal`); never use either in another workflow,
never move the key to `tuist-apple-signing`, and never log device IDs from it. Hex packages
publish through Workload Identity in the `hex-publish` environment with `id-token: write`; never set `HEX_API_KEY` in a
publish job, because Hex prefers it. Vaults, environments and rotation:
`infra/credential-rotation.md`, "Release signing and publishing credentials".

Never add a personal access token. Use `github.token` with job `permissions:`
first; jobs a pull request can reach use the read-only Tuist CI App
(`vars.TUIST_CI_APP_CLIENT_ID`, `secrets.TUIST_CI_APP_PRIVATE_KEY`); writes
`GITHUB_TOKEN` cannot make (other repositories, tags at off-main commits) use
`actions/github-app-token` with `secrets.TUIST_AUTOMATION_APP_PRIVATE_KEY`,
naming every repository and permission. That secret exists only in the
main-only environments `github-automation`, `gradle-plugin-portal` and
`hex-publish`, so the job must name one of them.
`scripts/main-only-secrets-check.py` (`main-only-secrets.yml`) enforces both
rules: add any new main-only secret or vault to its `MAIN_ONLY_SECRETS` or
`MAIN_ONLY_VAULTS`. A job that checks out a release branch loads that action from
`github.sha`, since older branches lack it. See "GitHub tokens in CI" in
`infra/credential-rotation.md`.

Jobs that name an environment, write contents or packages, or run in a called
workflow without their own `permissions:` set up mise through
`actions/mise` (or `mise-install`, `setup-server-mix`) with the tool cache off
(`cache: "false"`, `mise-cache: "false"`), never `jdx/mise-action` directly.
Any job of the same branch scope can save that cache; a restored entry
replaces mise and its `installs/`, and mise-action runs the restored mise
before checking its hash. The same check enforces it, through local
composites too. A cold install costs these jobs seconds. The same jobs never
mount or restore mise's data directory, `~/.rustup` or `~/.cargo/bin` through
`tuist/cache-volume` or `actions/cache` either; the check flags those paths.

Deploy and release workflows and the composite actions under `actions/` use
third-party actions by full commit SHA with the exact version in a trailing
comment (`@<sha> # v4.4.0`). Renovate pins new references in those files and
bumps SHA and comment together. `tuist/*` actions stay on major tags. Reusable
workflows they call, such as `sandbox-image.yml`, follow the same rule:
`scripts/action-pins-check.py` (`action-pins.yml`) takes the file patterns from
`renovate.json`, follows every `uses: ./.github/workflows/...` call, and fails on
a tag reference. Pin new references in called workflows by hand. The same rule
covers every workflow with a job that has `packages: write`, whatever its name:
that token can replace any image or layer cache this repository publishes.

BuildKit copies an imported cache layer into the image without rebuilding or
checking it, so whoever writes a layer cache decides what the image contains.
Any job of a main run can write any `type=gha` scope, whatever its
`permissions:`; the scope is only a key prefix. Jobs with `packages: write`
therefore import `type=registry` caches or none, usually the image's own
`:buildcache` tag, and never a persistent builder. Only a build of main's own
head writes one:
`cache-to: ${{ github.ref == 'refs/heads/main' && 'type=registry,ref=...' || '' }}`,
plus `<ref> == github.sha` when the job checks out another ref. Those jobs never
run for a pull request, whose branch chooses their actions; a workflow that
also builds pull requests gives them a `-pr` job that reuses the steps through a
YAML alias. `scripts/main-only-secrets-check.py` checks these rules on the
inputs of workflow steps. It cannot see registry caches that a `run:` script or
a bake `set:` names, nor a `type=local` cache restored through `actions/cache`,
so review those by hand. Cache names with `-v2` or `-v3` replaced ones that unpinned jobs
could write; never import the old names again. A same-repository branch that
edits a workflow can still write packages.

Every `1password/install-cli-action` step sets `with: version:` to the
`1password-cli` version in the root `mise.toml`, and the same check fails on
any other value, including a missing one. Without it the action resolves
"latest" from app-updates.agilebits.com at run time next to the
service-account token, and an empty answer from that service failed a
production deploy. Every step also uses the same commit of the action,
`1a3160d5…` (v4.1.0), which verifies the CLI's signature (gpg on Linux,
pkgutil on macOS); the check fails on any other commit, so a bump of the
action also updates `OP_INSTALLER_COMMIT` in `scripts/action-pins-check.py`.
Never install the CLI through mise in a workflow: mise runs its plugin from an
unpinned branch even with `--locked`. The check rejects it, and
`actions/mise` sets `MISE_DISABLE_TOOLS` so `mise run` does not add it. Bump
the version by hand in `mise.toml`, `mise.lock` (checksums from the release
zips), `atlas/mise.toml`, `atlas/mise.lock`,
`luft/mise.toml`, `swifterpm/mise.toml` and every workflow step at once.

`sandbox-image.yml` and `sandboxd-image.yml` attest every image they push
(GitHub build provenance) in a separate `attest` job, so the OIDC token that
signs is never in the build job. Both deploy workflows run "Verify sandbox image
provenance" before they touch a cluster: each image the deploy rolls out must
be signed by the publishing workflow, in every environment, and the step hands
the digests it verified to the charts, so nodes pull those whatever the tag
names later. The `vmm` images are not verified, because the current ones predate
attestations: the managed values pin them as `<tag>@<digest>` instead. Move both
parts together (`scripts/ghcr-manifest-digest.sh tuist/sandboxd <tag>` prints the
digest); `scripts/sandbox-vmm-pins.sh` checks the pairs in `helm.yml`, which does
not hold a deploy back, so run it before pushing a new pin. Every
caller up to the cascade must grant `id-token: write` and
`attestations: write`, or GitHub refuses the run. A tag published before
attestations existed can be allowed through the
`SANDBOX_UNATTESTED_IMAGE_TAGS` repository variable; it deploys by tag. Production accepts only
images signed by a run on main (`--source-ref`). The deploy workflows grant
`attestations: read` for the check. A missing attestation fails the deploy
after waiting up to five minutes for a late signature. A failed `attest` job
does not fail its publisher (`continue-on-error`); the deploy then stops on
the unsigned image. Re-run the failed attest job, not the whole workflow: a full re-run reuses the pushed tag and signs
nothing, which leaves allowlisting or deleting the tag.

## Server production deployment

`workflows/server-production-deployment.yml` decides whether a push deploys by
diffing the deployable paths from the commit production last deployed, not from
the push's `before`. Queued runs collapse, so a deployable commit whose run was
replaced by a non-deployable push must still deploy. That commit is the newest
run of this workflow in HEAD's history with a successful `… / Deploy to tuist`
job. Do not use the deployments API: other workflows record deployments to the
same environment. When the base cannot be resolved, the push deploys.

Consecutive runs overlap: there is no workflow-level lock. The release stage
(`server-release-stage.yml`, lock `release-workflow-main-release`) recomputes
versions inside its lock, since they come from the latest tags; builds run
beside it. Build images by commit before the lock and only tag them inside it,
as `build-capi-operator` and `build-xcresult-processor-image` do: the next
run's release waits on the lock. Image publish locks (`sandbox-image.yml`,
`sandboxd-image.yml`) are keyed on the image tag, so a run whose tag is
published never waits behind another tag's build. The
canary stage (`server-canary-stage.yml`, lock
`release-workflow-main-canary`) holds canary from the deploy until every gate
finishes. The production stage (`server-production-stage.yml`, lock
`release-workflow-main-production`, shared by the hotfix leg) spans the server
deploy and remote execution. Inside the canary and production locks,
`scripts/cascade-order-guard.sh` skips a run whose commit does not contain the
environment's last deploy, so a slower older run never rolls one back; Helm CI
runs its `.test.sh`. GitHub lets the last job to reach a lock replace its
pending one, whatever its commit, so before the canary lock
`scripts/cascade-queue-guard.sh` stops a run when a newer run is already
waiting for or in the canary stage. A push whose run a newer push's run already follows stops
in `check-releases` (`superseded`). Keep gates inside the canary stage and
every production write inside the production stage.

tart-kubelet (with its embedded macOS sandbox tools) ships inside the
`capi-scaleway@` operator image, and the operator's drift loop pushes it to the
macOS hosts after the Helm upgrade. Canary's deploy waits up to 20 minutes for
every serving host to report the operator's binary
(`scripts/tart-kubelet-rollout-gate.sh`, tested by its `.test.sh` in Helm CI)
and fails closed; staging only reports and production does not wait.

Sandbox guest templates and Amp provider images publish as one immutable version through `sandbox-image.yml`, called by both
server deployment workflows. Keep template-only changes in the production
path gate, require publication before every deploy leg, and promote one source
version through canary and production. Source tags must remain stable across
unrelated server changes. Pre-built server deploys without a template override
preserve the live template; never fall back to an old chart pin on rollback.
Provider source changes also enter that version and deployment gate; the chart uses the selected template tag for both images. Test provider workload identity requirements and graceful shutdown in the unprivileged read-only container before publication.
Validate with `mise exec -- node --test .github/scripts/sandbox-deployment.test.mjs infra/amp-orbs/provider.test.mjs` and
actionlint on the three workflows. PR image validation has read-only permissions.

## Atlas deployment validation

`workflows/atlas-deployment-validation.yml` runs the standalone Compose/Helm
release checks. Documentation captures use `atlas/deploy/capture-docs.mjs` with
bounded Chrome page and process waits, rather than waiting indefinitely for
external resources. Its regression suite includes a local never-finishing image.
Run Chrome-bearing steps under `dbus-run-session` so Linux startup has an isolated
session bus instead of spending the capture budget on desktop-service discovery.
Retain screenshot PNGs and Chrome diagnostic logs on failures, but keep browser
profiles in the disposable validation directory, outside uploaded artifacts.

## Community notifications

`workflows/community-notifications.yml` sends new community issues and PRs to
Slack, and issues a staff member labels `agent:investigate` to the Amp listener
in `.amp/plugins/github-community-issues.ts`. Filtering and payload construction live in
`scripts/community-notifications.cjs`; setup and operational limitations are
documented in `COMMUNITY_NOTIFICATIONS.md`.

- Exclude `company` and `external` team members, GitHub bots, and explicitly
  listed legacy automation accounts. Do not use repository association as an
  employment signal.
- Membership lookup errors must fail visibly, not produce staff notifications.
- Never start an Amp agent from an event an outsider can cause. Its orb can push
  to `main`; check that the actor is staff, not that a label is present. Never add
  `agent:investigate` yourself.
- The privileged PR workflow must only check out trusted event code, never a
  PR head or merge ref. Keep contributor text in plain-text Slack blocks.
- Validate changes with `node --test scripts/community-notifications.test.cjs`
  from this directory and `actionlint workflows/community-notifications.yml`.
- The Amp listeners (`.amp/plugins/github-community-issues.ts`,
  `.amp/plugins/github-ci-failures.ts`) put contributor text in prompts for
  agents that hold admin GitHub credentials. Keep it quoted and marked as data,
  and keep unattended CI-fix pushes to first-party code with no `(hotfix)`.
  Check with `node --test .github/scripts/amp-listener-prompts.test.mjs` from
  the root.

Cache-volume distribution recovery uses the original immutable source commit from
a partial release; finish that version before dispatching a release of newer main
changes. Never substitute new contents beneath an existing distribution tag.

Linux Gradle tests and runner-controller tests use the released `tuist/cache-volume@v1`
action with stable keys and isolated paths outside checkout. Gradle uses one
home volume mounted at GRADLE_USER_HOME. Disable archive
caching for those same paths; keep Go test result reuse disabled with `-count=1`.

## Tuist Elixir package

`tuist-ex.yml` runs separate compilation, documentation, test, formatting,
and package jobs. Compilation covers the minimum and current supported Elixir
versions; the minimum-version job also runs the cache suite, including a real
cold remote round trip, to catch Mix/OTP artifact-layout differences. It also
runs the package's self-contained certificate-trust suite on minimum OTP; the
ordinary full-suite job exercises current OTP. Keep native alternate-path
validation and real-key fixtures covered without a separate shared harness.
The workflow is reused by `tuist-ex-release.yml` before publication.
Releases run only from `main`, serialize publishing, and use the shared
`release:check` registry with the `tuist-ex@` tag prefix by default. The opt-in
stable dispatch validates an immutable release-branch tip and exact next patch,
then reuses validation and publishing with that source. Keep control code on
main and recheck source/tag boundaries before publication. See the stable hotfix
procedure in `tuist_ex/README.md`; validate the guard with
`bash .github/scripts/tuist-ex-stable-release.test.sh`. Publishing uses Hex
Workload Identity in the `hex-publish` environment, which hex.pm must trust for
`tuist-ex-release.yml`.

The optional `custom_cache_apfs` staging smoke input runs the candidate shared
cache lifecycle and real APFS tests in a staging macOS runner. It validates native
filesystem behavior, not a deployed host/mailbox/server rollout. Keep that
limitation explicit when reporting smoke results.
`macos-cache-volumes-smoke.yml` exercises the deployed action, guest APFS mount
and teardown/publication path on main. Run seed, then verify with the same key
after publication; fail then verify checks that failed-job writes are discarded.
Require the symlink/APFS mount and warm hit so a cold fallback cannot pass.
The smoke retains real CLI Swift package dependencies in `.build` and runs
`tuist install --force-resolved-versions` in both phases. Verify saved dependency
manifest checksums before installing on warm runs. Its key includes the runner
profile, Xcode version file, package manifest and lockfile; reuse all of them
across phases. Keep authentication outside the cached directory and do not
restore an archive cache into the same path.
Retain `~/.cache/swifterpm` in a separate volume and pass it explicitly as
`--cache-path`. A warm `.build` alone leaves SwifterPM's source cache cold and
can delegate the install back to native SwiftPM. Require both volume hits and
verify retained source manifests and registry checksum markers before installing.
Wait for both snapshots to publish before verification. Use a fresh prefix when
changing the set of retained paths; the two volumes publish independently.
Keep smoke phase, hit and writer variables out of the installer environment:
SwifterPM fingerprints manifest-visible variables, so test-control changes would
otherwise invalidate its retained manifest JSON between phases and writers.
The optional `concurrent` phase starts two warm writers on the same key. Each
writes its own marker and waits until both jobs reach the attachment barrier
before proceeding; dispatching two independent runs alone does not prove overlap.
Require both private markers to survive, inspect the shared parent and publication
outcomes, then run `verify` and compare its retained writer with the accepted HEAD.
The barrier reads only its own workflow run attempt and fails if its peer fails
or does not attach within 25 minutes. Keep it outside the timed install command.
Rerun both jobs together: a failed-job-only retry cannot prove overlap with a
writer from an earlier attempt.

Kura's clients test shard also runs the portable Xcode lookup fixture lifecycle
regressions in `kura/spec/e2e/xcode_lookups_lifecycle_spec.sh`. These validate
cleanup and deletion guards without Xcode or a cache service; actual compiler
replay remains an opt-in Apple silicon test.

## SwifterPM E2E credentials

`swifterpm.yml` passes its read-only job token to the E2E task's HTTPS GitHub
credential helper. The fixtures deliberately isolate HOME and disable global/system
Git configuration, so checkout's local authentication does not reach their native
SwiftPM fetches. Keep the credential in the job environment, outside cached paths;
never persist it or extend its host scope beyond github.com.

## Runner profiles

Jobs that sign or publish what customers install, or hold the credentials to,
run on GitHub-hosted runners: the hosts of our fleet also run customer and fork
jobs. `scripts/main-only-secrets-check.py` enforces it, except for the release
jobs in its `SHARED_POOL_SIGNING_JOBS`, which have yet to move. Never add one.

Other macOS jobs in every `tuist` repository run on `runs-on: tuist-macos`, the
`tuist` account's protected `macos` profile. That profile, not the
workflows, chooses the Xcode, and it follows the catalog default
(`default: true` in `runnersFleet.xcodeVersions`,
`infra/helm/tuist/values-managed-common.yaml`), so our CI shares the
pool new accounts warm. When you move the default:

- Set the profile's Xcode with the Tuist MCP
  `update_runner_profile` (`account_handle: tuist`,
  `profile_name: macos`). This moves every repository's jobs at once,
  with no workflow change.
- Set `.xcode-version` to the same Xcode in the same change. Cache keys
  hash it, so a stale value reuses caches built with the old Xcode.

Only a job that needs a specific Xcode names a versioned profile:
CLI releases on `tuist-macos-26-0-1`, matching
`.xcode-version-releases`, and the backward-compatibility acceptance job
on `tuist-macos-26-6`, which needs an Xcode 26. Do not add others for
jobs that only need a recent Xcode.

## CLI dependency volumes

macOS jobs in `cli.yml`, `app.yml`, `tuist-project-tests.yml` and `tuist-project-coverage-backfill.yml` use the standard
`tuist-macos` profile and install dependencies through `tuist/install`.
Custom volumes do not require the larger M4 shape. If host cache capacity is
unavailable, each attachment falls back independently to an empty job-local directory; always
run dependency installation and do not require a hit in ordinary jobs. Forks use
the same custom volumes: the runner's verified job identity authorizes attachment
without workflow credentials, and the server forbids fork publication. This is
separate from the built-in account-wide cache policy. Retained contents must be
safe for fork contributors to read. Linux and release/backport workflows have
separate toolchain and runner requirements and are not part of this migration.

`cli.yml` holds builds, lint and the Linux suite; every macOS `tuist test` run
of `tuist/tuist` lives in `tuist-project-tests.yml` (below). Lint and SwiftPM Build run on
pull requests only. The `Package.resolved`
job runs on both and checks that the lockfile's `originHash` is the SHA-256 of
the root `Package.swift`. `tuist/install` forces resolved versions, so the other
jobs never notice a stale hash, but local installs then fall back to a full
native resolution. It runs on pushes because a squash merge can produce a
`Package.swift` that no branch resolved.

Use the released `tuist/install@v1` action after tool installation and authentication.
It combines one package-relative `.build` volume with forced installation, explicit
scratch/cache paths, and symlink materialization on Tuist Runners. Other runners
use its automatic GitHub archive/copy backend. Do not add a second cache step.
The macOS native SwiftPM resolve/build commands use the same
`--cache-path "$PWD/.build/dependency-cache"`. The released CLI must include #14304
so internal manifest dumps honor that path too. Use stable per-job workspace
keys through the action's `cache-key` input (`cli-macos-workspace-${{ github.job }}`),
without Xcode-version, manifest, or lockfile hashes. The fork acceptance job uses
the stable acceptance-build key so default-branch runs can seed it. Preserve
fork guards for Tuist login, setup, and enterprise sources; installation itself
remains unconditional.
Keep configuration, security, and authentication outside the cache. Mise's
postinstall hook skips dependency installation on CI so it does not populate the
volume target before the action runs.

Set `TUIST_DEV_INSTANCE=1` before mise so random checkout-local development
settings do not invalidate manifest fingerprints. `Tuist.swift` uses plain
`packageManifestEnvironment: .automatic`, backed by #14162's released filtering
and separate native-resolution authentication. #14156's content-based manifest
caches reuse unchanged root and local packages across fresh checkout timestamps.
Keep platform/toolchain and application inputs visible, and always measure
fresh-runner reuse: a volume hit alone does not prove evaluation was skipped.
The historical 8.31-second result used explicit exclusions and a larger runner;
it is not a benchmark of this single-volume layout or the automatic policy.

Ordinary PR jobs consume private snapshots without publishing. Successful
permitted jobs seed the new keys; measure warm jobs only after publication.
Always run installation on hits to validate the current lockfile. Track queue
time separately, and distinguish actual attachment/hits from empty-directory
fallback. Retaining only an external source/native-manifest cache is possible,
but rebuilds workspace state and manifest JSON; benchmark it separately before
changing the retained layout.

The SwiftPM build job runs `e2e/global_flags.bats` against its newly built CLI.
Resolve the products directory with `--show-bin-path` and test its unmodified
outputs, including manifest loading and ProjectDescription helper compilation.

## Server deploy cascade volumes

The production cascade's acceptance job (canary environment) installs only
`tuist` and `rust`, fresh every run: mise, its installs and the Rust toolchain
run next to its credentials and nothing verifies them, so they never come from
a volume or cache (see "Deploy sources, credentials and action pins"). It
installs dependencies through `tuist/install@v1`. `Swatinem/rust-cache` keeps the
target and registry with `cache-bin: false`; never restore an archive into a
volume path. Jobs that install part of the toolset run tasks with
`mise run --skip-tools`, otherwise mise first installs every missing root tool
(about 17 seconds on Linux). The platform chart job installs Helm and kubectl
from `infra/` for the same reason, which also keeps infra's Helm pin.

## Bazel and Mix cache volumes

Kura's `.bazelrc` configures repository downloads and disk action caching under
`~/.cache/tuist/bazel` on Linux, not its output base or remote credentials. CI
attaches that directory with the released action. Keep Tuist remote cache setup
in trusted jobs. Idle disk-cache GC has a 12 GiB target and seven-day age limit;
this is a soft cleanup target within the 20 GB volume, not a build-time quota.

`mise-install` installs Node in the same phase as npm-backed tools, not the later
locked-tool phase: cold runners have no npm until Node is installed.

Mix jobs attach their ordinary `deps` and `_build` directories together on one
volume with a readable project/job key (`ci-<project>-<job>-mix-v1`, listing
both paths), so they are restored and saved as one snapshot. Mix owns compiler and dependency invalidation; do not
add lockfile-hash keys, compatibility-marker scripts or physical-path rewrites.
Always run dependency resolution and compilation on hits. Never retain ~/.hex
or authentication configuration. Preserve setup-server-mix's explicit
restore-mix-cache=false callers and its `deps` callers, which attach only the
`deps` volume. Do not add volume-specific composite wrappers.

## Server test sharding

`server.yml` compiles the test build once and creates separate four-shard plans
for current and oldest-supported ClickHouse, with references scoped to the GitHub
run, attempt, and variant. Each shard owns fresh PostgreSQL and ClickHouse databases.
Only the build job compiles, so it stays on `tuist-linux-large` while the shards
run on the default `tuist-linux` shape. Run `mix compile --warnings-as-errors`
through the server's bootstrap-aware compile alias before discovering
`tuist.test.build`: discovering an unloaded SDK task on a cold checkout lets
Mix compile all dependencies before Tuist can restore or observe the cache.
Bootstrap `tuist_ex` and its dependencies with `mix deps.compile tuist_ex --include-children`, then explicitly run `deps.loadpaths --no-compile --no-deps-check` in the same `mix do` chain before `tuist.test --prepare-only` or `tuist.coverage.complete`. OS compilation workers do not load the SDK in the parent; discovering its task without loading those paths compiles every remaining dependency.
`tuist_ex` exchanges the job's GitHub OpenID Connect token itself, so there is no
login step. Run `db:reset -- --no-compile --no-deps-check`
in a separate process before
`mix do deps.loadpaths --no-compile --no-deps-check + tuist.test --no-download --warnings-as-errors`,
so setup cannot rebuild the downloaded artifact and migration regression tests
do not redefine modules already loaded by setup. Load paths again before final
task discovery; forwarded flags arrive too late to prevent discovery-time
compilation. Different scheduler-dependent pool sizes can invalidate the build;
do not hide runtime configuration differences by dating source files. Explicit `--no-download` test execution bypasses the
project's preparation alias too, or ecto.create starts compilation again. The
server's project-local compile function must guard the bootstrap on
`--no-compile`; list aliases pass flags only to their final action.
The build, format and seed jobs retain both `deps` and `_build` through the normal
setup action. Shards attach only `deps` and download the exact build. Always
resolve dependencies and compile the builder on cache hits. On push and pull
requests, the builder instruments the current ClickHouse build once for
coverage (`mix tuist.test.build --cover`), so shards skip the pass that cost
each of them about 85 seconds on the 2-vCPU shape. Instrumenting rewrites BEAMs
in place, so the builder copies `_build/test/lib/tuist` (manifests included)
out of the volume first and moves it back right after the upload, before the
oldest-supported ClickHouse plan: the `_build` volume and the floor shards'
build stay plain. Never leave instrumented BEAMs in the volume.
The _build volume owns CLDR downloads; do not restore an archive inside it.
Keep mise archive caching enabled by default for jobs with additional tools;
only the measured builder/shard/coverage-completion jobs opt out. Postgres service health checks poll
every second as the `postgres` role; probing as `root` logs a FATAL on every check.
In CI, `db:reset` creates, migrates and lists migrations in one Mix process.
`bash .github/scripts/server-db.test.sh` checks argument forwarding and keeps
missing status output, pending migrations and failed Mix commands fatal.
Take shard references from the build job's outputs, not the current run attempt,
so rerunning only failed jobs reuses the original plan. Keep distinct `--scheme`
labels for ClickHouse variants so their outcomes are not treated as flaky reruns.
Pull requests plan and run the oldest-supported ClickHouse shards only when
`.github/scripts/server-clickhouse-floor.sh` finds ClickHouse migrations,
configuration, lockfiles, the workflow, added query code under `server/lib` or
`server/priv`, or the `ci:clickhouse-floor` label; every other event always runs
them, and an unreadable pull request runs them. Validate it with
`bash .github/scripts/server-clickhouse-floor.test.sh`.
Keep `TUIST_DEV_ALL_LOCALES=1` in both phases. Fork pull requests run both unsharded
variants without Tuist authentication or `id-token: write`, like the CLI and
Gradle fork fallbacks. The explicitly named unsharded fallback also runs both variants when the build-plan job fails, without changing that job's failure status. Never silently fall back to the whole suite inside an authenticated shard.

On push to main and on pull requests, the current ClickHouse shards also run
with `--cover`, reporting the server's coverage to `tuist/server`,
and `coverage-complete` then runs `mix tuist.coverage.complete`; a pull
request reports and completes its merge commit, the checkout's HEAD. Both
need the lockfile `assume-unchanged` step, or the dirty checkout's coverage
is discarded. `mix tuist.test --no-download --cover` finds the downloaded
build already instrumented and only loads it with native line counters.
Keep coverage
off forks and drafts (they never reach the sharded jobs), the merge queue,
the floor shards and the unsharded fallback, and never let it fail the run. Xcode coverage of `tuist/tuist` comes
from `tuist-project-tests.yml` (`tuist/tuist Tests`), which runs every macOS `tuist test` of the
CLI and the app (cli.yml and app.yml keep builds, lint and the Linux suite). On
a pull request the unit, app and acceptance tests run selectively: hashing
skips whole targets, then `Tuist.swift`'s `.coverage()` strategy asks the server
which tests of the targets left to run (Swift Testing tests outside
`.coverageAttribution` suites and the acceptance targets, which don't link
TestCoverageAttribution, always run when their target does; see `server/docs/coverage-test-selection.md`), and
`coverage-complete` runs `tuist coverage complete` once all three finished,
whatever their result (not on drafts or forks). On a push to main the
`cache` job warms the binary cache first, uploading the compilation-cache plugin's `cas.log`
and the CLI session logs when it fails, then the unit, app and acceptance tests run
selectively, like a pull request, and `coverage-complete`
follows when unit and app passed and the acceptance run has finished. No run
passes `--no-selective-testing`: tuist/tuist's run policy (Project Settings →
Test selection) decides when a run on main tests everything and records per-test
evidence, so coverage-based test selection, which reads checkpoints only from
full runs, always has a recent one.
The CLI's unit test targets and the app's `TuistMenuBarTests`
link TestCoverageAttribution (as a dynamic framework), so their XCTest tests
record per-test evidence: the server carries the tests of
targets selective testing skipped from runs that recorded it under
the same hash (main's full runs
for every selective run and a pull request's own runs for its later pushes),
or else one by one from the latest run whose executed files
match, and so it does for tests skipped by identifier (`--skip-test-targets`,
`-skip-testing`). Their Swift Testing suites carry `.coverageAttribution`, which
runs them one at a time while a run records, so they record evidence too and
the targets stay parallel;
acceptance tests have none, so when skipped they stay gaps (`not_linked` or `no_evidence`).
Quarantined tests are outside the figure either way. On main a run in progress
finishes and only the newest push waits behind it, so pushes in between are never
run and their changes land in the next run's diff; a new push to a
pull request cancels its run in progress, so a superseded commit is never
signalled. The default checkout is enough: every job of a run reports the same
commit, on a pull request the run's merge commit (`GITHUB_SHA`; the depth-1
checkout hides its parents, so the CLI can't resolve the head through `HEAD^2`).
`tuist-project-coverage-backfill.yml` is a dispatch-only
full run of an earlier commit on main, tested with main's `mise.toml`. The
selective runs upload coverage too; the server drops from their skips whatever a
full run of the scheme at the commit executed. The coverage settings are set once, in the
root `Tuist.swift`'s `coverage: .coverage(enabled: true, prefixMapping: true)`
and `testInsights: .testInsights(coverage: .coverage(upload: true), selectiveTesting:
.selectiveTesting(strategy: .coverage()))`, so every job and
every developer resolve the same variant and the same prefix mapping; both are
hashed into binary-cache and selective-testing keys, so never override them per
step with `TUIST_COVERAGE_ENABLED` or `TUIST_COVERAGE_PREFIX_MAPPING`. The test runs pass no
`-enableCodeCoverage`: schemes that leave their test action's coverage unset
follow the resolved option, and the acceptance-test schemes set `coverage: false`
to stay out. `tuist-project-tests.yml`'s single
`tuist cache` on main warms the variant those settings select. Plain environment variables
never reach the macOS test hosts (only `TEST_RUNNER_`-prefixed ones do), so
they cannot flip the CLI's own unit tests. The coverage runs pass no
`--derived-data-path`: the CLI locates Xcode's derived data itself
(`DerivedDataLocator`). If a run's export can't find it, it falls back to the
result bundle's xccov report, which never covers cached code; the server shows
that run's `coverage_tool` as `xccov`. Jobs that install Rust unlocked for the
Cargo fixtures (unit tests, acceptance shards, the backfill) mark `mise.lock`
and `cas-plugin/mise.lock` `assume-unchanged` before testing, like `server.yml`: the install rewrites it,
and a dirty checkout's coverage never counts toward the commit.

Keep persistent cache mounts outside `RUNNER_TEMP`: GitHub's end-of-job temp
cleanup deletes their contents before the cache-volume backend publishes them.
A warm attachment alone does not prove the snapshot retained the intended files.

`server-docker-mix-cache.yml` tests the production Mix snapshot bridge. Its manual
benchmark seeds one shared registry cache and compares the same Dockerfile and
app change with/without project-build state on fresh large runners. Require a
real cross-job snapshot restore whose `.run-id` matches the current run.
Only manually dispatched jobs get package-write permissions, and all writes go
to the isolated `tuist-mix-benchmark` package, never the deployment cache or image
tags. Count restore/export and asynchronous publication separately; a compilation
speedup alone does not establish a net win. The deployment workflows share the
stable `server-image-prod-hosted-amd64-projects-v3` volume after a measured win.
Keep fetched dependencies layer-cached, retain only the four local projects
and their `phoenix-colocated` assets (commit rejects snapshots without them),
and make attachment/preparation/export failures fall back without failing the
image build. Historical deployment SHAs without the helper stay registry-only.
Mix owns Elixir/OTP invalidation; native outputs never enter this snapshot.

The manual Elixir benchmark also has a two-value `compilation` choice: `default` preserves the runner's compiler configuration, while opt-in `deterministic` sets `ERL_COMPILER_OPTIONS=[deterministic]` before setup and SDK bootstrap for every sample. Label summaries, artifacts, per-sample results and environment metadata with the mode and exact compiler options; never compare modes as if they were the same workload or weaken keys to hide upstream byte differences. Keep seeded-app coverage guards unchanged. Deterministic compiler output is an explicitly documented user configuration, not an SDK default or a general reproducibility guarantee.

The same workflow's manual `benchmark: elixir-remote` mode runs the actual locked server dependency graph on `tuist-linux-large`, without a Mix snapshot volume. Its Python/Elixir drivers seed the normal REAPI cache with a run-ID/attempt input namespace, then alternate disabled and remote-only clean builds. Keep the namespace identical across samples but different across reruns; do not let an already-populated production cache silently replace the cold seed. Reset pristine dependency sources and all build/local artifact state for every sample, include SDK bootstrap and server compilation, preserve the lock and interrupted results, and require actual remote writes/hits rather than accepting fail-open compilation. After generic dependency setup, restore the committed lock and use `server-elixir-cache-reconcile.exs` to fetch its exact SCM revisions without another dependency resolution; verify the lock before measuring. OIDC permission belongs only to the manually dispatched same-repository benchmark job. Record partial coverage as degraded and reject any seeded dependency that fails to restore after collecting comparisons, including key drift, bypasses and missing observations. Parse partition-prefixed compiler output. Preserve started/interrupted samples and terminate only the driver's isolated child process group on timeout/cancellation, within a total budget measured from the job's first step and below its timeout. Native download caches remain shared; configured dependency workers do not parallelize selected cache misses/bypasses. Upload raw JSON/logs, never credentials or the cache directory; endpoint metadata is origin-only. Validate the driver with `python3 .github/scripts/server-elixir-cache-benchmark.test.py` and actionlint.

The production snapshot is executable build input. It uses the existing
same-repository writer trust model, as does the registry build cache: a permitted
same-repo writer can influence production artifacts. Forks cannot publish. Do
not describe this as default-branch-only protection; deployments requiring that
boundary need server-enforced per-key restrictions or account-wide writer policy.
No workflow-side check can fence another job that can publish the same key.
If a snapshot causes compilation to fail, clear that volume in Runners → Volumes
or rotate its `-vN` key; do not retry the image build automatically.

The deploy workflows attach the `server-image-prod-hosted-…-projects-v3`
volume only when they build the main commit the run was started for, because
attaching also lets the job save it: `mix compile` reuses a restored BEAM whose
Mix manifest still matches the checked-out source without recompiling it, so
whoever saves this key can plant BEAMs a later main build ships unreviewed. The
restore step runs only if `github.ref == 'refs/heads/main'`, and in
`server-deployment.yml` also `env.DEPLOY_SHA == github.sha`: a run dispatched
from main can name any `commit_sha`, including a branch commit, and the
production source guard checks that only for production. Branch dispatches and
manual builds of other commits build cold. The key moved from `-v1` to `-v2`
with this gate, because branches could save `-v1` before it, and to `-v3`
because builds that saved `-v2` had imported layer caches unpinned jobs could
write. The snapshot feeds the `server-v3` layer cache and is exported from it, so
rename both together. A rerun of an
older main run still saves that older main commit's snapshot; Mix recompiles
what changed since, and the next main build replaces it.

The xcresult processor release's two volumes (`xcresult-processor-release-mix-v2`
and `-nif-macos-<major>-v2`) follow the same rule, in its composite.

`scripts/main-only-secrets-check.py` fails when any job, privileged or not,
attaches a `server-image-prod-hosted-` or `xcresult-processor-release-` key or
the `tuist-server-docker-mix` or `tuist-ci/xcresult-processor-release`
directory, through local composites too, with any `if:` other than an `&&`
conjunction of exactly these terms: the main-ref test, one
`<ref> == github.sha` for every other ref an `actions/checkout` in the job or
its composites names, and `hashFiles('…') != ''` checks. Nothing else is
accepted, so parentheses, negation, `||` and function wrappers fail, and a
`run:` step that runs `git checkout` (or switch, reset, restore, worktree)
makes the job fail outright. Keys and paths resolve `${{ env.NAME }}` from the
step, job and workflow env; a key or path made only of other expressions counts
as this cache when the job, its workflow env or the composite mentions it.
Action names compare case-insensitively. The manual benchmark's isolated
`server-image-prod-amd64-mix-benchmark-v1` key never feeds a deployed image and
is exempt. Deliberate obfuscation, such as a key assembled in a shell step,
still passes. These checks govern only the repository's own workflows: a branch
that adds or modifies a workflow can still save the key, and a main-only
**Save cache from** profile policy would not stop a run from main that builds
another commit either. Closing that needs server-enforced per-key writer
restrictions.

The Docker smoke eval also runs the shipped activity-log parser with no arguments
and requires its usage message and exit code 2. Keep that assertion: app startup
alone does not check the parser's executable permissions or Swift runtime linkage.

## Restore drills

CNPG restore drills resolve production to namespace `tuist`, not `tuist-production`; staging and canary retain their prefixed namespaces. Validate the resolver with `python3 .github/scripts/cnpg-restore-drill.test.py` without credentials. Recovery clusters are isolated and must never archive into or delete the source backup path. Use a run-scoped disposable StorageClass cloned from the source data volume's provisioning settings, with `Delete` reclamation and no default-class annotation. Never change the source class or existing volumes. Teardown must target only the run's `pg-restore-drill-*` resources, use foreground cluster deletion, verify PVC/PV removal, and propagate failures rather than silently leaving copied data. Previously retained drill volumes require separate human-authorized cleanup.

## CLI Cargo cache packaging

The macOS CLI unit-test job installs the stable Rust toolchain pinned by `cas-plugin/mise.toml` before running the real Cargo/libtest fixture. Do not assume Rust is preinstalled on the runner image or silently replace the fixture with nextest.

Cargo compilation caching is implemented in Swift inside `tuist`. Do not package a separate Cargo cache executable or import an external cache engine. The existing Xcode CAS plugin and proxy remain separate Rust artifacts.

`cas-plugin.yml` dogfoods `tuist/cas-plugin` through the component's pinned Tuist CLI and mise build/test tasks. Trusted jobs authenticate with GitHub OIDC (`id-token: write`); the hosted project must remain linked to `tuist/tuist`. Fork pull requests use plain Cargo without Tuist credentials or OIDC permission. Check hosted build/test reports and actual cache transfer counters separately from job success; Cargo's experimental cache does not cover the entire build graph.

## CLI Linux builds

The Linux release ships a static musl binary built with the Swift Static Linux SDK. The PR `Linux Build` job in `cli.yml` compiles against the same SDK, installed through `mise/utilities/install_static_linux_sdk.sh` (shared with `mise/tasks/cli/bundle-linux.sh`), so it catches code that only builds against glibc. Its `.build` cache key uses the `linux-cli-musl-` prefix to stay separate from the glibc cache used by `Linux Unit Tests`, which keeps running on glibc.

## CLI release manifests

`cli-build-publish.yml` signs the final CLI archives with Packslip before publishing
any release channel. Keep signing in the checkout-free, read-only `sign-cli` job,
without the workflow-level release token; the existing publisher uploads the bundle.
Describe `tuist.zip` as universal macOS. Let Packslip infer Linux libc requirements
from the archived executables rather than declaring them. Never override libc
with `any`.
Record `inputs.ref`, not the caller's `github.sha`, as the source commit. Builds
do not currently publish provenance, so keep `attest: false` until provenance
can truthfully identify each archive's build source.

`cli-release-tests.yml` installs the CLI from the same pinned Packslip action and
runs `bash .github/scripts/cli-packslip.test.sh`. The tests use `yq`, `jq`, offline
keys, and generated ELF archives; they need neither OIDC nor release-write credentials.
They also require every release-channel caller to use the shared publisher and
keep signing unconditional across channels.

## Atlas releases

Atlas releases publish the image and standalone Helm chart with the same version, plus a Compose bundle. Managed deployment consumes the published chart with an explicit production overlay; publishing must not require cluster credentials. Deployment validation pins Helm, mikefarah yq, and jq and runs the rendering and fake-kubectl retirement checks before the image build. The offline ChatGPT configuration check verifies managed ExternalSecret sourcing, runtime `envFrom`, no explicit client-ID shadowing, and standalone/demo isolation. The push configuration check additionally verifies all APNs credential/scope references and verbatim private-PEM templating without reading real credentials. Managed deployment checks live legacy namespace retention after stuck-release recovery, because rollback can remove its retention annotation. Keep that read-only guard before upgrades that disable the legacy sandbox objects. The release-list arguments must remain compatible with the pinned Helm version; fake release-state tests also validate them against the real CLI without cluster access. After rollout and readiness, the managed release smoke test requires the public root to redirect signed-out visitors to `/login`, so a healthy but outdated or misrouted application cannot pass.

Automatic Atlas releases retain the conventional-scope policy. Manual recovery on main requires the latest stable `base_tag`, exact next `patch_version`, and a public, credential-free `reason`. The guard in `scripts/atlas-patch-release.sh` binds the checkout to the dispatch SHA and rechecks the latest tag, base commit and next patch immediately before publication under the release lock. Validation, publication and deployment use that same source. Run `bash .github/scripts/atlas-patch-release.test.sh` from the repository root; no cluster credentials are needed.

## Cloudflare configuration

`workflows/cloudflare-config-tests.yml` runs the crawler-exemption scope regressions without credentials on pull requests and main changes. These tests do not validate Cloudflare's API expression parser or modify the live zone.

## SwifterPM diagnostics

The SwifterPM E2E workflow probes public Git HTTP status and isolated Git access after a failure. Keep probes credential-free and do not log authorization headers or change the test result.

## Tailnet policy

`workflows/tailscale-policy.yml` validates `infra/tailscale/acls.json` on pull
requests, applies it on main behind the `tailscale-policy` environment's
required reviewers, and checks drift hourly, all through GitHub OIDC federated
identities and `scripts/tailscale-policy.sh`. Keep the apply job on a
GitHub-hosted runner, never print the live policy (this repository's logs are
public), and run `bash scripts/tailscale-policy.test.sh` from this directory
with `hujsonfmt` on PATH. Agents never approve its deployment; see
`infra/tailscale/README.md`.

## CodeQL

`workflows/codeql.yml` replaces GitHub's CodeQL default setup. Default setup
must stay disabled in the repository settings, or uploads from this workflow
are rejected.

- Runner-controller checks, image builds and release path filters include the shared `infra/runner-cache` module.

## CLI Linux release

`release-cli-linux` in `workflows/cli-build-publish.yml` builds both Linux
tarballs inside `swift:6.4.1-noble`, x86_64 on `tuist-linux-large` (16 GB) and
aarch64 on `tuist-linux-xlarge` (32 GB): the aarch64 cross-compile of TuistServer's
generated OpenAPI code went past 16 GB while x86_64 peaks near 10 GB. Swift Build
does not report a compiler the kernel kills for memory and links the stale objects
in `.build`, so the job's memory check fails on any kill and warns above 75% of the
limit. Treat undefined `TuistServer` symbols at link time as memory, not cache,
until that check says otherwise. The fleet is amd64-only,
so aarch64 is cross-compiled through the static Linux SDK and the bundle
script checks the architecture and that the binary is static before packaging.
The job builds `inputs.ref` with the bundler and SDK setup from the
workflow's own revision, checked out into `.linux-bundler`: release lines cut
before the bundler took `TUIST_LINUX_ARCH` build only for the host, so their
aarch64 leg would package an x86_64 binary under the x86_64 name. Keep
`bundle-linux.sh` resolving `install_static_linux_sdk.sh` relative to itself.
`mise/utilities/install_static_linux_sdk.sh` (shared with the PR `Linux Build`
job) hides the host's zlib and libxml2 `.pc` files: SwiftPM's pkg-config
parser keeps the host's `/usr/lib/<host-triple>` from them, and a cross link
then fails on the host's archives. Do not point SwiftPM at the SDK's own `.pc`
files instead; SwiftPM rewrites any `-I`/`-L` path containing `.sdk`, which
corrupts every path inside the static SDK's `musl-*.sdk/<arch>` root.
Keep one matrix job per architecture: per-architecture compile time is
dominated by single-threaded release modules, so a shared job serializes them.
`.build` is a cache volume keyed by architecture and Swift version, and the
SwiftPM download cache is a second, shared one. A fresh checkout still
recompiles every first-party module; the volume only spares the pinned
third-party graph. Mounted cache directories are emptied in place, never
removed. Keep the registry proxy, the resolve retry and the
`cli-linux-<arch>-artifacts` names that `publish-cli` merges.

## Cloud simulators probe

`workflows/simulators-probe.yml` drives an iOS simulator and an Android emulator
end to end in production, hourly and after every production deploy.
`workflows/notify-failure.yml` sends failures to the Amp CI failure listener.
Its scripts live in `scripts/simulators-probe/`.

- It signs in with its GitHub identity token. The server grants sandbox access
  only to that file on main (`TuistWeb.API.OIDCController`), so rename the file
  and the server's pinned ref together, server first. A branch run fails at
  `create`; to try a change, run `probe.mjs` with a `TUIST_TOKEN`.
- The same grant marks its token, so its creates are recorded with `probe`
  and left out of the time-to-ready target; a `TUIST_TOKEN` run is not.
- The post-deploy run asks for an iPhone the warm pool does not hold, since warm
  Macs can predate the deploy by an hour. Change it if the pool's device changes.
- `runner-image-line-probes.yml` runs `simstream-check.py` on the simulator Macs'
  line only, and a failure holds the image rollout. Keep its line and Xcode in
  step with `@host_shape` in `Tuist.Sandboxes.Simulators`.
- It also runs `runners-acceptance/parallel-simulators.sh` on `bundle-27`, about
  17 minutes on the image's pre-booted simulators. A failure keeps every line
  of that release from customers. Its test runs seldom catch an image without
  the LaunchServices link (none refused in 8 on `bundle-27`), so the link check
  is the one that decides; do not drop it.

## Runners acceptance

`workflows/runners-acceptance.yml` runs a job on each Tuist Runners fleet of an
environment and fails, naming the layer, when dispatch, a Linux runner VM that
its host kills once the guest fills its RAM, the server's OIDC token, Kura
reachability, Kura auth, the Kura data path, Xcode cache setup or remote
cache hits break. Its scripts and fixture live in `scripts/runners-acceptance/`.
The deploy cascade's `runners-acceptance` job runs it against canary through
`gate.sh` and gates `production` on it; the hourly schedule runs it against
production's alder rack and Linux pool.
Canary's macOS probe runs on ber1-runner-b02, which production lends canary
(see "Lending a host to another env" in `infra/rack-nodes/AGENTS.md`); its
jobs take canary's public cache, so the rack-local cache on ber1-store-a is
covered only by the production schedule.

- A job no runner picks up stays queued for a day and `timeout-minutes` ignores
  that wait, so the in-run dispatch watchdog fails and cancels the run past the
  pickup bound. That is why the gate dispatches a separate run instead of
  calling the workflow: cancelling it must not cancel the cascade.
- GitHub occasionally never delivers a probe job's `workflow_job.queued`
  webhook, so dispatch never enqueues it and an idle runner never takes it.
  When `Dispatch` is the run's only titled failure and no probe job failed,
  `gate.sh` reports it as a warning and dispatches the probe run once more
  within the same `GATE_MINUTES`; a second failure blocks the deploy. Any other
  failing layer is never retried.
- Production's probes share the `tuist` account's concurrency limit with our own
  CI. The watchdog asks the server (`waiting_for_concurrency_limit` on the job)
  before failing a stuck probe: one held by the limit gets `LIMIT_WAIT_MINUTES`,
  then ends as `Dispatch inconclusive`. Any other answer fails as `Dispatch`.
  Canary leaves it off, because its run gates deploys.
- Each Linux target runs a native probe (image/toolchains, KVM, Docker, Go,
  setup-beam, process file limits, and Kura) and a
  real job-container probe (workspace/actions/externals mounts and environment
  files). Count both in the dispatch watchdog. The cascade gate rejects missing,
  skipped, or unsuccessful native/container Linux probes even if the workflow
  conclusion is successful. Validate this contract with
  `node --test .github/scripts/runners-acceptance/acceptance.test.cjs` after
  `npm ci --ignore-scripts` at the repository root.
- Canary also runs three sequential Docker-cache phases through
  `runners-docker-cache-probe.yml` beside the ordinary Linux probes, which only
  read the Docker cache (they publish `unchanged`): cold (which
  also builds the changed source in-job), same-size write and final reuse. Each
  publication wait costs the deploy about 2.5 minutes, so the gate keeps only the
  cross-job transitions: the next job reads the cold job's mutable marker, and
  final reuse hits the same-size write's compile layer. The Docker e2e test in
  `linux-runner-image.yml` runs every phase as its own job. Count the
  three `Linux Docker cache ... / Build` jobs in the watchdog; exclude their
  GitHub-hosted publication-window jobs. Require every phase in `gate.sh`,
  including final reuse, and pass the deploy's intended Linux image digest
  before staging holds. A mounted cache, correct compile output and actual
  cross-job layer/mutable-cache reuse are mandatory. The Build jobs and their
  callers grant `id-token: write` so the job-started hook binds the pod through
  its OIDC token; without it binding races GitHub's webhook and API within the
  agent's 25-second wait and the attach fails as `timeout`. The 120-second pauses are
  allowances, not publication proof; slow publication fails rather than retries.
  Keep production's scheduled probes usable while its Docker cache is disabled.
  The deploy cascade runs these phases only when `check-releases` reports
  `docker-cache-changed` (a Docker cache path changed since production's last
  deploy, or no base was found); otherwise `gate.sh` dispatches with
  `docker_cache=false` and requires only the native and container probes. A
  manual dispatch and runner-image releases still run them. Add a path to that
  list when it starts to affect a job's Docker cache.
- Health checks are not enough: a Kura that cannot reach the server's token
  introspection answers `/up` and degrades every lookup into a slow miss. Keep
  the authenticated blob round trip and the rebuild from an empty local CAS,
  which must be fully served remotely, and fail on any cache error the builds
  or the proxy log.
- The fixture is salted per run so the rebuild can only hit what that run
  published. Keep probe job names starting with `macOS ` or `Linux `; the
  watchdog finds the jobs it bounds by name.
- Runner images export `XCODE_XCCONFIG_FILE`, pointing the compilation cache
  store at the job's cache volume and outranking a command-line
  `COMPILATION_CACHE_CAS_PATH`, so the probe unsets it and also requires the
  cas-proxy's `remote_hits` for the rebuild's store to be above zero. The
  project lives in `project/`, not `fixture/`: the root `.gitignore` ignores
  `Fixture`, which matches case-insensitively on macOS.
- On canary only, the macOS probe also round-trips cache volumes, and a failure
  blocks production like any other layer. `scripts/runners-acceptance/volume.sh`
  attaches four volumes after the Xcode build, since GitHub can report which job
  a runner runs later than the host's 25-second authorization budget: custom
  volumes `runners-acceptance-probe` (emptied and reseeded with the run id each
  run) and `runners-acceptance-static` (written once, then never changed, which
  covers an unchanged volume losing its saved copy), and the managed Xcode and
  module cache volumes through the in-repo `actions/xcode-cache` and
  `actions/module-cache`, each with a run-id marker at its root. The job's last
  step writes a 256 MB payload into the probe volume, so the host's
  incomplete-image check and the guest's detach flush handle a large final
  write. `volume-wait` then waits on a GitHub-hosted runner for the host to
  publish, and `macos-volume` attaches them all and requires `cache-hit=true`,
  a real APFS mount, the run id or a later one (overlapping probe runs share
  the volumes), the payload's checksum and exactly the seeded entries. An
  older run's id is a failure unless that run's seed job overlapped this one's
  (each widened by the 120 s publish allowance): both cloned the same saved
  copy and the host turns down whichever saves second, so the volume is
  `Cache volumes inconclusive`. Verify reads both seed jobs' times from the
  Actions API, which is why `macos-volume` has `actions: read`.
  Canary has one rack host, so verify lands where seed published; production's
  multi-host fleets would make it depend on convergence.
- The script attaches through the in-repo action sources rather than the
  released actions because it reads the client's output: an unavailable volume
  falls back to a job-local directory and the job still succeeds, so any
  fallback fails as `Cache volumes`, except one refused because GitHub had not
  yet reported the runner's job (the client's "GitHub had not yet reported which
  job this runner is running", the server's 425 `execution_pending`). That is a
  webhook delay, not a regression: the volume is skipped with a
  `Cache volumes inconclusive` warning, the seed job hands its skipped volumes
  to verify, and `gate.sh` re-raises the warning without failing. The round trip
  is not retried: the regressions it guards against were deterministic or
  intermittent save losses, which a retry would hide or merely repeat.
  The pattern must match `errExecutionPending` in
  `infra/linux-runner-image/cmd/tuist-cache-volume/main.go`.
  `macos-cache-volumes-smoke.yml` covers the released `tuist/cache-volume`.
- Canary qualifies runner image releases on both platforms. Its deploy waits for
  host staging and fails closed (Linux 300 s, macOS 30 minutes, never accepting
  an announcement's age), and the cascade passes the deployed images to the
  probes: Linux checks `EXPECTED_LINUX_IMAGE`, the macOS probe requires its
  `TUIST_RUNNER_IMAGE` to be one of `EXPECTED_MACOS_IMAGES`.
- Production rolls macOS runner image releases out through the server
  (`Tuist.Runners.ImageRollouts`), not deploys. `runner-image-release.yml`'s
  `rollout` job lists the lines the release moves
  (`scripts/runner-image-rollout-lines.sh`, tested by its `.test.sh`) and
  reports them to `POST /api/internal/runners/image-releases` before it
  dispatches the deploy; the server first pins each line to the image it runs
  (the `tuist-runner-line-images` ConfigMap the chart reads), so that deploy
  moves no production line. If the report fails, the deploy is not
  dispatched. The server opens each line's `…-candidate` pool once its hosts
  hold the target, and the `probe` job, which waits on the server, then
  dispatches `runner-image-line-probes.yml` at the candidates with the
  release, whose `report` job posts each line's result back. Waves advance on
  the server's gate and promote by patching the pools. A release that skips
  staging is expedited and promotes as soon as the server ticks.
- Linux runner images release from `linux-runner-image-release.yml`, outside the
  cascade, like macOS's `runner-image-release.yml`: build, tag, stage on canary
  and production (up to an hour), report production's default Ubuntu shapes to
  the same endpoint (`scripts/linux-runner-image-rollout-lines.sh`, tested by its
  `.test.sh` in `linux-runner-image.yml`), whose Linux rollout moves them wave by
  wave, then dispatch the deployment for everything else. If the report fails,
  the deploy is not dispatched. Its `probe` job dispatches the same line probes
  with `platform=linux` (a `Linux <line> (<label>)` job running
  `linux-runtime.sh`); their pickup bound is 45 minutes because a Linux
  candidate starts no runner while its line has queued jobs.
- To prove a broken endpoint fails fast, dispatch with `cache_endpoint` set to a
  wrong URL; it skips the expected-host check and overrides what dispatch hands
  each job.

## Generated-project dependency installation

`actions/install/` implements the standalone `tuist/install` action; see
[its guidance](actions/install/AGENTS.md). It automatically uses a custom workspace
volume when the runner client is available, or GitHub archives otherwise, with
pinned dependency installation using the project's already-installed CLI.
`workflows/install-action.yml` tests/packages changes and automatically publishes
relevant main changes through the `install-action` release component after tests
pass. Bootstrap the distribution repository and release credential first.
Recover an unrecorded distribution from its original SOURCE_COMMIT before
publishing newer source; never replace an immutable version.

Kura CSI's rack plugin is deployed by the independent, unwaited rack-nodes
release with the same pinned CSI image as the main release. Its offline chart
regression needs Helm; the CSI workflow installs it before running Go tests.
CSI builds publish only in the manually dispatched image workflow. Ordinary
server deploys preserve both CSI releases' image; explicit upgrades require a
verified digest. API-read failures must fail resolution rather than remove the
driver. Validate selection with `bash .github/scripts/kura-csi-image.test.sh`
from the repository root. `qualification_only` runs the disposable stack without
publishing images.

## Nested KVM runner acceptance

`linux-runners-staging-smoke.yml` has a manual `nested_kvm` mode, isolated from
its ordinary smoke and cache jobs. It targets `tuist-staging-linux-kvm` as a
native, non-root job and requires working emulator acceleration before running
an API 34 x86_64 Gradle Managed Device instrumented test and 15 cold-start
Macrobenchmark iterations. The pinned fixture and its contract live in
`infra/kata-kvm-kernel/android-smoke/AGENTS.md`. Retain test results and traces
on failure too; do not accept a successful build that executed no tests.

Managed server deployment prepares KVM before upgrading runner pools, using the same resolved provider/plugin images as Helm. `scripts/runner-kvm-prepare.sh` updates only the existing provider image and the four Helm-owned plugin resources, then the kvm-nri-plugin DaemonSet when the release renders it; it waits for current-boot host proof and allocations covering Pod capacity. A failed gate leaves preparation in place and pools untouched. Rollback skips the gate. Validate with `bash scripts/runner-kvm-prepare.test.sh` from `.github`, or the Helm `nested-kvm` task.

## macOS maintenance validation

`macos-maintenance.test.sh` exercises the explicit host-maintenance request task
with a fake kubectl and no credentials. The provider's macOS Go suite runs it;
keep planning read-only and refuse a new request over active or failed status.

Manual Kura controller image builds from branches publish only immutable SHA
candidates; only main updates `latest`. This keeps staging storage rehearsals
from changing the default controller image.

The manually dispatched Kura runtime-image workflow validates formatting, Clippy
and unit tests before publishing a staging SHA candidate. It keeps the PR draft
while allowing Linux validation when the local platform toolchain is unavailable.

The CSI image dispatch requires real thin-stack qualification in disposable
GitHub-hosted Ubuntu VMs (64 and 512 KiB chunks) before publishing. These tests
create only private loop-backed VGs; never move them onto shared staging hosts.
PR builds retain the ordinary unit-test/image path.
