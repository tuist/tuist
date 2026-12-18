# macOS + Xcode Base Image

Layer 1 shared by runner and xcresult-processor Tart images. Keep Xcode and anything else large or slow to install here, not duplicated in downstream runtime layers. A base only rebuilds for a new Xcode, so a language runtime or small tool that has to stay current or ship quickly belongs in the runner image instead (Go is there).

Built by `.github/workflows/macos-xcode-image.yml` on
workflow_dispatch (we trigger it whenever Apple ships a new Xcode
and we want it in the fleet, regardless of whether Cirrus has
caught up).

Two image models live side by side while runners move to the second:

- **Per-Xcode images**, one Xcode each, which every active profile uses
  today. Each customer-facing profile ("Tahoe with Xcode 26.4.x") maps
  onto one image variant produced here.
- **Bundles**, a few Xcodes of one macOS in one image
  (`:bundle-<name>`, e.g. `bundle-27` holding 27.0, 27.1, 27.2 and 27.3).
  Profiles still store one Xcode; the runner selects it when a job
  claims the VM or a sandbox is created
  (`infra/runner-image/select-xcode.sh`), so jobs never need
  `xcode-select`. Fewer, shared pools keep more runners warm than one
  small pool per Xcode. A three-Xcode bundle is about 101 GB on GHCR.
  See "Building a bundle" below.

Published to `ghcr.io/tuist/macos-tahoe-xcode:<xcode-version-dashes>`:

| `xcode_version` | Pushed tag         | Bundle path                          | Alias                          |
|-----------------|--------------------|--------------------------------------|--------------------------------|
| 27.3            | `:27-3`            | `/Applications/Xcode_27.3.app`       | _(none — already major-minor)_ |
| 27.2            | `:27-2`            | `/Applications/Xcode_27.2.app`       | _(none — already major-minor)_ |
| 27.1            | `:27-1`            | `/Applications/Xcode_27.1.app`       | _(none — already major-minor)_ |
| 27.0            | `:27-0`            | `/Applications/Xcode_27.0.app`       | _(none — already major-minor)_ |
| 26.6            | `:26-6`            | `/Applications/Xcode_26.6.app`       | _(none — already major-minor)_ |
| 26.5            | `:26-5`            | `/Applications/Xcode_26.5.app`       | _(none — already major-minor)_ |
| 26.4.1          | `:26-4-1`          | `/Applications/Xcode_26.4.1.app`     | `Xcode_26.4.app` → `Xcode_26.4.1.app` |
| 26.3            | `:26-3`            | `/Applications/Xcode_26.3.app`       | _(none — already major-minor)_ |
| 26.1.1          | `:26-1-1`          | `/Applications/Xcode_26.1.1.app`     | `Xcode_26.1.app` → `Xcode_26.1.1.app` |
| 26.0.1          | `:26-0-1`          | `/Applications/Xcode_26.0.1.app`     | `Xcode_26.0.app` → `Xcode_26.0.1.app` |

When `xcode_version` carries a patch component (three-segment
`X.Y.Z`), the image lays down a symlink at the matching
`/Applications/Xcode_<major>.<minor>.app` path so repos pinning
the major-minor form in `.xcode-version` resolve to the patched
Xcode. Two-segment inputs (`X.Y`) don't get an extra alias —
the bundle is already at the major-minor path.

Prereleases take the same path. `xcode_version` is never Apple's
own string, which carries spaces ("27.0 Beta 6") that no push tag,
bundle path, RunnerPool name or k8s label can hold; it is the slug
`mise run xcode-mirror:upload` derives from it (lowercase, spaces
to dashes). Stable releases are already their own slug, so nothing
changes for them. The major-minor alias applies to betas too, and
`Xcode_27.0.app` is not a lie about one: 27.0 is the marketing
version Apple gives the beta and what `xcodebuild -version`
reports from inside it.

## Architecture: Layer 1 base for Tuist's macOS images

```
ghcr.io/cirruslabs/macos-tahoe-base:latest   <- vendor base (Golden Gate: our own
                                                 ghcr.io/tuist/macos-golden-gate-base)
        ↓ + Xcode + dev tools + WWDR certs   <- this image (Layer 1)
ghcr.io/tuist/macos-tahoe-xcode:26-4-1
        ↓ + runner agent + dispatch loop     <- infra/runner-image (Layer 2a)
ghcr.io/tuist/tuist-runner:macos-26-4-1
                                              <- shipped to customer runner Macs

ghcr.io/tuist/macos-tahoe-xcode:26-4-1       <- same Layer 1
        ↓ + Erlang release + launchd unit    <- infra/xcresult-processor-image (Layer 2b)
ghcr.io/tuist/tuist-xcresult-processor:<server-semver>
                                              <- runs on internal macOS fleet
```

Why split this layer out: the Xcode install is ~30 min of work
(unxip, license accept, runFirstLaunch, downloadAllPlatforms, and
download Metal Toolchain). If that lived in the runner-image /
xcresult-processor packer files,
every `fix(runner-image): ...` commit on main would pay the cost
again. With the split, Layer 2 builds re-clone Layer 1 and lay a
thin runtime on top — ~2 min instead of ~30.

## What's in the image

- One Xcode at `/Applications/Xcode_<xcode_version>.app` (a bundle
  holds several, one per build that added one). When
  `xcode_version` is three-segment (has a patch), an additional
  `/Applications/Xcode_<major>.<minor>.app` symlink resolves to
  the same bundle.
- iOS / tvOS / watchOS / visionOS simulator runtimes from
  `xcodebuild -downloadAllPlatforms`.
- The Metal compiler toolchain from
  `xcodebuild -downloadComponent MetalToolchain -buildVersion <build>`,
  where `<build>` is the toolchain Apple's downloadable index
  (`index2.dvtdownloadableindex`, `xcodeToOtherDownloadablesMappings`)
  maps the Xcode build to. Apple publishes some toolchains under a
  different build than the Xcode's own (26.4.1: 17E202 to 17E188), and
  a plain `-downloadComponent` then fails with `Failed fetching catalog`.
- Dev tools via brew: `xcodes`, `xcbeautify`, `swiftformat`,
  `swiftlint`, `swiftgen`, `licenseplist`, `mint`, `carthage`,
  `fastlane`, `cocoapods`, `libimobiledevice`, `ideviceinstaller`,
  `ios-deploy`.
- Apple WWDR + Developer ID Certification Authority certificates
  in the system trust store.
- Everything the base ships: brew, mise, gh, git-lfs, jq, yq,
  node@24, rbenv (Ruby 2.7 + latest 3.x), awscli, the Tart guest
  agent, `/Users/runner` → `/Users/admin` symlink for
  GH-hosted-runner path compatibility.

The Tuist CLI is **not** preinstalled. Customer workflows install
it themselves via mise / brew so the version is theirs to pin.

## Apple-auth-free CI: the `xcode-xips` mirror

The build workflow does **not** talk to Apple. It pulls the .xip
from `ghcr.io/tuist/xcode-xips:<version>` via oras — an in-house
mirror that holds every Xcode .xip we've published. CAPI-managed
builder Macs can rotate without breaking CI; the workflow has no
session state to lose.

**Why this one stays on GHCR.** The .xip mirror is the only artifact
in the set that is not anonymously pullable (hence the explicit `oras
login ghcr.io` in the workflow). The reason is the writer, not the
reader: the mirror's only writer is `mise run xcode-mirror:upload`
running on a maintainer's Mac over a home link. Measured from one with
the same 512 MB blob, that push is 136s to GHCR against 481s to the
tailnet-only registry: a ten-minute upload one way, closer to forty
the other. Worse, a fresh Tailscale session starts on a DERP relay and
only upgrades to a direct path once NAT traversal succeeds; over the
relay these uploads fail outright rather than merely crawl, which is
exactly what an occasional, once-per-Xcode-release task gets. GHCR's
rate limits were never the problem for a single-blob artifact pushed a
handful of times a year. They were the problem for the ~50 GB images,
and those are pushed from a builder over a datacenter link and do go
to our registry. Revisit only if the upload path stops being a
maintainer laptop.

The mirror is operator-populated. Apple's `developer.apple.com`
auth requires a real Apple ID + post-2FA cookies that we can't
keep alive non-interactively in the cluster (xcodes can't be
driven without 2FA when its session lapses, Apple migrated the
signin endpoint to SRP so plain `curl` is out, and there's no
machine-credential surface that authorises Xcode downloads). So
we run that part locally on demand and skip the in-cluster
auto-download entirely:

1. **Notification: subscribe Slack to `xcodereleases.com`'s RSS
   feed.** In whichever Slack channel handles infra ops:

   ```
   /feed subscribe https://xcodereleases.com/api/all.rss
   ```

   You'll get a message in the channel within minutes of any new
   Xcode (or RC, beta, etc.) Apple ships. xcodereleases.com is
   the same data source xcodes uses internally and has been
   community-maintained since 2019.

2. **Upload the .xip to the mirror — `mise run xcode-mirror:upload
   <version>`.** On any maintainer's Mac:

   ```
   mise run xcode-mirror:upload 26.5.0
   mise run xcode-mirror:upload "27.0 Beta 6"
   ```

   The argument is the version string exactly as `xcodes list`
   prints it, because `xcodes download` has to resolve it against
   Apple's catalog and accepts no other form. The task slugs it
   (lowercase, spaces to dashes) and prints the result. That slug
   is the mirror tag and the `xcode_version` every later step
   takes.

   The task uses `xcodes` to authenticate against Apple (the
   maintainer's keychain caches the post-2FA session, so this is
   prompt-free after the first run per ~30-day window), downloads
   the .xip, and `oras push`es it to
   `ghcr.io/tuist/xcode-xips:<slug>`. ~10 min wall-clock for
   the download; ~2 min for the push.

3. **Promote**. For a stable Xcode, add it to
   `infra/runner-image/profiles.json` and to
   `runnersFleet.xcodeVersions` in
   `infra/helm/tuist/values-managed-common.yaml`, with an
   `xcodeOverrides` entry per env. See "Promoting a new Xcode to
   customer runners" below. Betas use the same route, keyed on a
   channel rather than a version; see "Promoting an Xcode beta".
   For the
   xcresult-processor, bump the inline `XCODE_VERSION` env var on
   `server-production-deployment.yml`'s
   `release-xcresult-processor-image.Build image` step. It should
   track at least as new a *stable* Xcode as the newest active
   runner-image profile (xcresulttool's JSON schema changes across
   Xcode majors). Never point it at a beta: it parses customer
   xcresults for the whole fleet, so a schema change Apple is still
   moving would land on every account at once.

The Apple ID used for the local mint is the one stored in 1Password
under `Tuist Apple ID` (Employee vault). `mise.toml` pins the
operator's `xcodes` + `oras` versions so anyone running the task
gets the same toolchain.

## Triggering a build

```
gh workflow run macos-xcode-image.yml -f xcode_version=26.4.1
gh workflow run macos-xcode-image.yml -f xcode_version=26.3
gh workflow run macos-xcode-image.yml -f xcode_version=26.1.1
gh workflow run macos-xcode-image.yml -f xcode_version=26.0.1
gh workflow run macos-xcode-image.yml -f xcode_version=26.5
gh workflow run macos-xcode-image.yml -f xcode_version=26.6
gh workflow run macos-xcode-image.yml -f xcode_version=27.0
gh workflow run macos-xcode-image.yml -f xcode_version=27.1
gh workflow run macos-xcode-image.yml -f xcode_version=27.2
gh workflow run macos-xcode-image.yml -f xcode_version=27.3
gh workflow run macos-xcode-image.yml -f xcode_version=27.2 -f macos_version=27
```

`macos_version` defaults to `26`, which builds over
`cirruslabs/macos-tahoe-base` and pushes `macos-tahoe-xcode`. `27` builds
over our own `tuist/macos-golden-gate-base` and pushes
`macos-golden-gate-xcode` with the same tag, which the `<xcode>-macos-27`
runner profiles use.

### Golden Gate base

Cirrus Labs publishes only `:latest` of `macos-golden-gate-base` and moves it
when they get to a new macOS, which left our images on 27.2 after Apple
shipped 27.2.1. `macos-golden-gate-base.yml` runs their templates
(`infra/macos-golden-gate-base`, MIT, copied at cirruslabs/macos-image-templates
d6a3774b29) from Apple's restore image on `runner-image-builder-2`, and pushes
`ghcr.io/tuist/macos-golden-gate-base:<version dashes>` and `:latest`. For a new
macOS 27 point release, take the IPSW URL and SHA-256 for `VirtualMac2,1`
(ipsw.me lists both), then:

```bash
gh workflow run macos-golden-gate-base.yml -f macos_version=27.2.1 \
  -f ipsw_url=https://updates.cdn-apple.com/.../UniversalMac_27.2.1_26B131_Restore.ipsw \
  -f ipsw_sha256=<sha256>
```

The build fails unless the guest reports that `sw_vers -productVersion`. Then
rebuild the Golden Gate bundle from its first Xcode (`bundle_first=true`, no
`base_image`) and release it. The first stage types into the guest's desktop
(`boot_command`); when it fails, compare the timing with Cirrus's current
`templates/vanilla-golden-gate.pkr.hcl`. The base's
`scripts/update-tcc-database.sh` grants the guest agent the privacy approvals
`infra/runner-image/tcc-approvals.sh guest-agent` carries over; without them
the runner image's screen capture check fails.

`-f sip=enabled` builds a base that keeps SIP on, for the shared simulator tier
(`infra/runner-image/shared-tenants/`): it skips the SIP step and the TCC
grants (SIP protects the databases), fails unless `csrutil` reports SIP on, and
pushes only `:<version dashes>-sip-on`, never `:latest`. Build the Xcode image
on it with `macos-xcode-image.yml -f macos_version=27 -f sip=enabled
-f base_image=ghcr.io/tuist/macos-golden-gate-base:<version dashes>-sip-on`: it
publishes `macos-golden-gate-xcode:<xcode dashes>-sip-on` from
`runner-image-builder-2`, tags no runner base and starts no release.

Push tag: 26.4.1 → `:26-4-1`, 26.3 → `:26-3`, 26.1.1 → `:26-1-1`, 26.0.1 → `:26-0-1`,
26.5 → `:26-5`, 26.6 → `:26-6`, 27.0 → `:27-0`, 27.1 → `:27-1`. Each invocation
publishes a fresh image — multiple Xcode versions exist in GHCR
side-by-side under their respective tags, and the customer
fleet's profile picker chooses between them.

The current Tahoe-era profile set is:
- `:27-3` (stable; the xcresult processor's base. Runners get 27.3 from the
  bundles)
- `:27-3-rc` (channel `:27-3-rc`; bundle-pre's base. The `:27-3-beta`
  channel and its beta tags remain in GHCR, but are no longer a runner
  profile)
- `:27-2` (stable; the `:27-2-beta` channel and its beta tags remain in
  GHCR, but are no longer an active runner profile)
- `:27-1` (stable; historical RC base and `.xip` tags remain in GHCR,
  but are no longer active runner profiles)
- `:27-0`
- `:26-6`
- `:26-5`
- `:26-4-1`
- `:26-3`
- `:26-1-1`
- `:26-0-1`

Exact tags are immutable: a patch bump from Apple (26.4.1 to
26.4.2) republishes under a *new* tag, never over an existing one,
and so does each beta. Prereleases additionally publish a moving
channel tag (`27.0-beta-6` also moves `:27-0-beta`), which is what
`profiles.json` names while a beta is active, so a beta bump needs
no repo edit. Promotion is covered by the
two sections below.

## Building a bundle

A bundle is built by chaining: each run clones the bundle so far
(`base_image`) and adds one Xcode to it, skipping the developer tools
and certificates the base already has. Start from a single-Xcode image:

```
gh workflow run macos-xcode-image.yml -f bundle_tag=bundle-27 \
  -f base_image=ghcr.io/tuist/macos-tahoe-xcode:27-0 -f xcode_version=27.1
gh workflow run macos-xcode-image.yml -f bundle_tag=bundle-27 \
  -f base_image=ghcr.io/tuist/macos-tahoe-xcode:bundle-27 -f xcode_version=27.2
```

Each run publishes the immutable `:bundle-27-<xcode dashes>` for the
Xcode it added and moves `:bundle-27` onto it. Run them one after the
other: the second clones what the first published. The last Xcode added
is the image's `xcode-select` default.

A bundle that will not grow later is built in one run instead:
`xcode_version` takes a space-separated list, installed in order in one
VM and pushed once. The push dominates a chain step (22 to 42 minutes
against about 20 to add an Xcode), so this skips most of the time:

```
gh workflow run macos-xcode-image.yml -f bundle_tag=bundle-26 \
  -f base_image=ghcr.io/tuist/macos-tahoe-xcode:26-0-1 \
  -f xcode_version="26.1.1 26.3 26.5 26.6"
```

That publishes `:bundle-26-26-6` and `:bundle-26`. Tahoe bundle runs build
on a 240 GB disk instead of 140 GB: each Xcode with its runtimes takes
about 23 GiB.

Chaining was measured against rebuilding the bundle from the macOS base
(experiment branch `exp/xcode-bundle-tahoe-27`): adding 27.2 changed
about 75 of 112 GB of the disk when chained, against about 95 of 113 GB
rebuilt. Either way a host downloads tens of GB when an Xcode joins a
bundle, so add Xcodes to a bundle rarely and start a new bundle for a new
major. `bundle-27` is a runner profile (see "Active profiles" in
`infra/runner-image/AGENTS.md`) with its own rack pools, which no Runner
Profile routes to yet.

## Warmed simulators

Every bundle run boots the newest runtime's iPhones and the iOS
simulators customer jobs use most once, waits for the guest's first-boot
work to settle, and shuts them down (`warm-simulators.sh`). They ship
shut down, so an unused one costs only disk, and a job's first boot of
one is a warm boot. `warm_simulators` defaults on and is the opt-out;
single-Xcode images, betas and the xcresult-processor base are never
warmed. It used to be opt-in, set on a bundle's last link, and Xcode 27.3
joined bundle-27 without it: sessions booted iOS 27.3 cold and ran their
first tests at a load of 170 for about five minutes (2026-12-16).

- **Set.** From usage: the server ranks the iOS simulators CI used on
  each bundle's pools over the last 14 days (`Tuist.Runners.WarmSimulators`,
  daily) into production's `tuist-runner-warm-simulators` ConfigMap, one
  key per bundle tag. A warming run warms the default rule's devices on
  the newest iOS runtime first (a runtime that just joined has no usage,
  and it is what `name=` destinations and repository Macs boot), then
  its bundle's list (the `warm-set` job) most-used first, then the rest
  of the default rule's devices, up to six devices (three on bundle-26, whose disk budget is
  tighter), skipping any the image lacks. Without usage, or when the read
  fails, it warms the default rule: on each iOS runtime of the newest
  major, the highest `iPhone <N> Pro` and `iPhone <N>`, and a
  single-device runtime's device (iPhone Duo). `warm_simulator_devices`
  replaces both and is warmed whole.
- **Docs.** The runner images docs list the warmed devices ("Pre-booted
  simulators"), generated: `infra/runner-image/agent-guide.sh prebooted`
  records them in the image, the release in `build-manifest.json`,
  `server-deployment.yml` in `runnersFleet.prebootedSimulators`, and the
  server renders `{{runner_macos_prebooted_simulators}}` from it.
- **Disk.** Each warmed device takes about 2 GB of the runner's disk
  budget. Check the bundle's last "disk budget" line in
  `runner-image-release.yml` before warming more.
- **Cost.** About 12 GB (1.8 to 2.3 GB per device) and 23 to 24
  minutes for six devices, one at a time on an 8 vCPU builder VM (the
  workflow raises it from 4). Booting several at once was slower.
- **Gain.** 12 to 22 s to `bootstatus` instead of 39 to 47 s on a
  4 vCPU VM, and about half the simulator CPU in the minutes after.
- **Hand-off.** The devices live in admin's home. `infra/runner-image`
  moves them into runner's, where they still boot warm after the clone's
  new serial (experiment branch `exp/simulator-warm-overlay`).

Each link warms the runtimes installed so far; devices an earlier link
warmed are skipped. To warm a bundle that exists, rebuild it in one run:

```
gh workflow run macos-xcode-image.yml -f bundle_tag=bundle-27 \
  -f bundle_first=true -f xcode_version="27.0 27.1 27.2 27.3"
gh workflow run macos-xcode-image.yml -f bundle_tag=bundle-26 \
  -f bundle_first=true -f xcode_version="26.0.1 26.1.1 26.3 26.5 26.6"
```

## Promoting a new Xcode to customer runners

This image is just the base layer — pushing `:26-5` doesn't
automatically roll customer runners to Xcode 26.5. To promote:

1. Trigger this workflow with the new `xcode_version`. Verify the
   tag appears in GHCR.
2. Add the version to `infra/runner-image/profiles.json` with a
   `feat(runner-image): ...` commit. `runner-image-release.yml`
   builds the new profile and carries the others over. To retire an
   Xcode, drop its entry. The `:macos-<dashes>` tag stays in GHCR for
   lingering pins; use `runner-image.yml` dispatch for one-off
   refreshes.
3. Add a matching `runnersFleet.xcodeVersions` entry in
   `infra/helm/tuist/values-managed-common.yaml` and an
   `xcodeOverrides` entry in each of the three managed env values
   files. The catalog entry is what renders the RunnerPool and what
   the Runner Profiles dropdown offers; `default: true` marks the
   version `runs-on: tuist-macos` resolves to for new accounts. Moving
   `default: true` also means updating the `tuist` account's `macos`
   profile, which moves our own CI ("Runner profiles" in
   `.github/AGENTS.md`). Land this after the
   `runner-image@` release that publishes the new profile: a catalog
   entry deployed before it renders a pool whose image does not exist.
4. Bump the inline `XCODE_VERSION` on
   `server-production-deployment.yml`'s
   `release-xcresult-processor-image.Build image` step in the same
   commit so the processor doesn't lag a newly-active runner profile.
5. After merge, `runner-image-release.yml` publishes
   `tuist-runner:macos-<xcode-version-dashes>-<semver>` and dispatches
   the deploy that rolls the pools onto it;
   `release-xcresult-processor-image` rebuilds on the next server
   release.

## Promoting an Xcode beta

A beta is an ordinary profile with one twist: `profiles.json` and
the chart's catalog both name a **channel** (`27.0-beta`), never a
beta (`27.0-beta-6`), and the base image publishes both tags.

The channel has to be the identity because customers' Runner
Profiles store the `xcode_version` string. Retiring a catalog entry
a profile still names strands it on a RunnerPool that no longer
renders, and a stranded macOS profile queues its jobs forever
rather than failing them. A channel that outlives each individual
beta avoids that entirely.

Once wired, a beta bump needs **no repo change**:

1. `mise run xcode-mirror:upload "27.0 Beta 7"` on a maintainer
   Mac. Note the slug it prints (`27.0-beta-7`).
2. `gh workflow run macos-xcode-image.yml -f xcode_version=27.0-beta-7`.
   Publishes `macos-tahoe-xcode:27-0-beta-7` and moves
   `:27-0-beta` onto it. Budget a couple of hours for a fresh
   major: `-downloadAllPlatforms` pulls simulator runtimes Apple
   has not cached anywhere yet, and a ~50 GB upload follows.

Moving the channel dispatches `runner-image-release.yml`, which
rebuilds only the `27.0-beta` profile against it and dispatches the
deploy that rolls the pool.

The immutable `:27-0-beta-<n>` tags are what make a bad beta
recoverable: rebuild the runner image from the previous one and
pin it the same way.

When the major goes stable, promote it through the normal stable
path above and retire the channel in the same change: drop its
`profiles.json`, catalog and `xcodeOverrides` entries, and add a
migration that moves the Runner Profiles still naming the channel
onto the stable version. Migrations run before the chart rolls, so
no profile is left pointing at the dropped pool.
