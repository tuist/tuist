# Desktop distribution

Linux x86_64 AppImage and Windows x86_64 per-user NSIS are packaged with
**cargo-packager 0.11.7**, from native **Struo** outputs. The GPUI upgrade needs
Struo's `build_script_sources` support and its build-script debug-assertions fix,
both originally included in Once 0.77.5 (the workspace pins Struo 1.0.0). The latter enables GPUI's build script
to generate embedded Windows shaders for optimized builds.
The existing Swift
macOS app, DMG release and Sparkle feed are unchanged. macOS is a development
and graph-qualification host, not a packaging target here.

## Build and inspect

Use Bash (Git Bash on Windows), jq, mikefarah yq, OpenSSL, the native dependencies
listed in `luft.yml`, Struo and Rust from `luft/mise.toml`, cargo-packager
0.11.7 and minisign. jq and yq are pinned in mise. Installing the
packager tool with `cargo install --locked cargo-packager --version '=0.11.7'`
does not build the application. Ubuntu 22.04 has no minisign package; CI uses
`install-minisign.sh DESTINATION` to install upstream Minisign 0.12 with a pinned
SHA-256 checksum, keeping the Ubuntu 22.04 build baseline. Native CI checkouts
include only `luft/` and the shared navigation fixtures to avoid unrelated
Swift fixture paths exceeding Windows checkout limits.
The desktop workflows exclude the root `mise.toml` via
`MISE_IGNORED_CONFIG_PATHS` so monorepo tools and post-install hooks are not
inherited. The release jobs install Rust, Struo, jq and yq with `--locked` from
`luft/mise.lock`, so after changing one of those versions in `luft/mise.toml` run
`mise lock --platform linux-x64,linux-arm64,macos-arm64,macos-x64,windows-x64 rust jq yq github:tuist/struo`
in `luft/`. The lock holds checksums for Struo, jq and yq; Rust comes from rustup
by version. They install the 1Password CLI with its own action because mise's
plugin for it is unpinned even with `--locked`. Run packaging through `mise exec` so pinned tool paths remain
available when the build changes into its staging directory outside the checkout.
From `luft/`, on native Linux/Windows x86_64:

```sh
for test in distribution/test_*.sh; do bash "$test"; done
STRUO_CACHE_PROVIDER=local mise exec -- bash distribution/release.sh build --output /absolute/new/staging
bash distribution/smoke.sh /absolute/new/staging
```

The Windows install/uninstall smoke requires `CI=true` and refuses an existing
installation. Run only on a disposable host. The Linux smoke extracts the real
AppImage and checks its launcher, icon and `tuist:` MIME handler. Neither smoke
is proof of GPU rendering or a complete N → N+1 update/restart.

The staging directory must not exist. It contains:

- `source/`: private source-only copy, locked vendor sources and its own local
  `.struo/` cache. Never upload this directory or reuse another run's cache.
- `bin/Luft[.exe]`: copied from the actual Struo-declared
  `.struo/out/cargo_tuist_desktop_bin_Luft/Luft[.exe]` output after build/tests.
- `packager.json`: explicit pinned-schema config, without build hooks; `icon.png`
  and a PNG-backed Windows ICO generated from the real 256px brand icon.
- `packages/`: native packages, not assumed Cargo `target/release` products.
- `assets/`: final raw `.AppImage` or NSIS `.exe` and a platform record
  (`linux-x86_64.json` / `windows-x86_64.json`). A release record names the
  public keys the binary pins; `feed` refuses any other record and writes the
  payload's `.sig`.

### Struo optimization qualification

The pinned Struo has **no `build --release`**. `query schema cargo_workspace` only offers
`dep_rustc_flags` for external dependencies. The pinned `rust.star` implements
`_rust_user_flags` from each Rust target's `rustc_flags`; it does not turn a
Cargo release profile or ambient `RUSTFLAGS` into first-party compiler flags.

`release.sh` queries Struo's generated first-party targets, preserves their
attributes/dependency aliases/test roots, and writes explicit private target
declarations with `-C opt-level=3 -C debuginfo=0` on **every first-party target**.
The private graph uses `cargo_dependencies` with the same flags for external
crates. That schema requires vendored source trees, so `cargo vendor --locked
--versioned-dirs` only fetches/copies locked source; it never compiles the app.
Staged sources run `struo test --all` before this graph rewrite, with debug
assertions enabled: GPUI's keyboard/layout tests need its debug-only bounds
instrumentation. A test failure stops packaging and prints the libtest logs.
The graph is validated and each first-party flag set is read back before
`struo build cargo_tuist_desktop_bin_Luft`. Build scripts
receive `OPT_LEVEL=3`, `DEBUG=false`; Struo's `PROFILE` remains `debug`, not Cargo's
release profile. This is an optimized Struo build, not a claim of Cargo Release
profile parity, LTO, stripping, or deterministic/reproducible output.

## Installation identity and protocol

The registered URL schemes are **`luft:`** and legacy **`tuist:`**, never HTTP/HTTPS. NSIS's pinned
template owns per-user registry registration, Start Menu/desktop shortcuts and
uninstall cleanup. `installMode=currentUser`, `productName=Luft` defaults to
`%LOCALAPPDATA%\Luft`, with `Luft.exe`, `uninstall.exe`, and the installer-owned
adjacent resource **`tuist-installation` containing `nsis\n`**. This is the backend
contract. The upstream installer allows a user-chosen directory; the current
backend deliberately disables updates outside the default location. Do not
relax that check merely to support copied executables. NSIS `appdataPaths` is
unset, so uninstall does not offer deletion of shared Tuist credentials.

The pinned template's protocol-uninstall guard uses compile-time `!if` against
runtime `$R7`. `nsis-hooks.nsh`, injected using the supported `preinstallSection`
field, supplies an `un.onUninstSuccess` callback with a runtime `${If}` instead.
It removes HKCU's protocol only when it still points to this installation.
Native Windows smoke requires protocol removal and credential retention.

Pinned `installer.nsi` `.onInstSuccess` handles **`/R` in silent/passive mode**.
Updater 0.2.3 invokes NSIS passively; backend `installer_args=["/R"]` is compatible.
Install only after gpui returns and the single-instance lock is dropped.

AppImage carries its `.desktop` entry, icon and both scheme handlers; integration
with the user's desktop is explicit, not an install-time root side effect.
Use the repository's [AppImage integration helper](appimage.sh), available at
`luft/distribution/appimage.sh` in a trusted checkout. Verify the AppImage's
release signature before invoking it, since integration extracts the executable:

```sh
chmod +x /absolute/path/to/Luft.AppImage
bash luft/distribution/appimage.sh --install /absolute/path/to/Luft.AppImage
bash luft/distribution/appimage.sh --uninstall
```

It installs into `$XDG_DATA_HOME/luft-appimage` (default
`~/.local/share/luft-appimage`), adds the icon/launcher and registers only
`luft:` and legacy `tuist:`. Uninstall removes only that payload and its still-owned launcher/MIME
association, preserving replacement launchers, other handlers and account data.

`install-linux.sh` and `install-windows.ps1` are older **portable binary** helpers,
not production AppImage/NSIS installers. Such binaries and package-managed
builds have empty embedded package mode and must not self-update. Linux updater
additionally requires the AppImage runtime's `APPIMAGE`; Windows additionally
requires the installer marker, default install location and uninstaller.

## Signing and backend/feed contract

Every manifest and payload is signed twice over the same bytes, and the
updater requires both: minisign (Ed25519) and ML-DSA-65 (FIPS 204, empty
context), so forging Ed25519 alone does not pass an update.

`build --release` requires only public keys: `DESKTOP_UPDATE_PUBLIC_KEY` (base64
minisign public-key box) and `DESKTOP_UPDATE_MLDSA65_PUBLIC_KEY` (base64 of the
raw 1952-byte ML-DSA-65 public key). Private keys never reach a build host;
`feed` signs every payload. It stamps only the private copy's
`crates/updater/src/public-key.txt`, `mldsa65-public-key.txt` and
`package-kind.txt` (`appimage`/`nsis`). A build without both keys (every
development build) has updates disabled.
The package version comes from `[workspace.package].version`; every local
`tuist-*` Cargo.lock entry must agree. Missing key/input, lock drift, unsupported
host, wrong signing key or failed signature verification is fatal.

Windows release config additionally requires an approved Authenticode certificate
thumbprint in `DESKTOP_WINDOWS_CERTIFICATE_THUMBPRINT` and an RFC 3161 timestamp
URL in `DESKTOP_WINDOWS_TIMESTAMP_URL`, such as `http://timestamp.sectigo.com`.
SignTool rejects `https://` timestamp URLs; the timestamp token is itself
signed, and the installer check below requires it. The protected workflow imports a PFX
from `DESKTOP_WINDOWS_PFX_BASE64` / `DESKTOP_WINDOWS_PFX_PASSWORD`, checks its
identity/private key and removes it before the installer runs. Packager signs the app,
uninstaller and installer. The script checks the final installer's Windows trust
status, exact certificate and timestamp before minisign signing. Apple Developer
ID is not accepted as Windows signing configuration. Hardware/cloud-only signing
providers need a separately reviewed integration rather than substituting an
unapproved custom command. Since June 2023, publicly trusted CAs issue
code-signing keys only on hardware or cloud HSMs, so none sells an exportable
PFX: an approved certificate from Azure Artifact Signing or a cloud-HSM CA
needs that integration in place of the PFX import.

```sh
mise exec -- bash distribution/release.sh build --release --output /absolute/new/staging
# Merge the two native assets/ directories into /absolute/assets first.
bash distribution/release.sh feed --assets /absolute/assets \
  --output /absolute/feed/latest.json --notes 'Release notes'
```

Feed generation checks that both platform records pin the given public keys,
signs each payload with minisign (`<payload>.sig`) and ML-DSA-65 (its platform
entry's `mldsa65_signature`), and then signs the
**raw JSON bytes** with both, producing **`latest.json`, `latest.json.sig` and
`latest.json.mldsa65`**. It needs both public keys, `CARGO_PACKAGER_SIGN_PRIVATE_KEY`
and `CARGO_PACKAGER_SIGN_PRIVATE_KEY_PASSWORD` (present; may be empty for an
intentionally unencrypted key), `DESKTOP_UPDATE_MLDSA65_PRIVATE_KEY` (the PKCS#8
PEM text), and OpenSSL 3.5 or later on PATH (`install-openssl.sh DESTINATION`
builds the pinned 3.5 LTS into `DESTINATION/bin`); the native build hosts need
none of these. Every ML-DSA signature is checked against the public key the updater
pins, so a private key that does not match it fails the feed. An ML-DSA `.mldsa65` file is base64 of the raw
3,309-byte signature. `.sig` files are
the base64 signature-box contents emitted by `cargo-packager signer sign`, not
a filename or raw minisign box. The backend verifies the manifest before parsing
and downloads/verifies the selected payload before constructing/installing an
upstream update. Its static updater 0.2.3 schema is:

```json
{
  "version": "X.Y.Z",
  "notes": "Release notes",
  "platforms": {
    "linux-x86_64": {"url": "https://github.com/tuist/tuist/releases/download/desktop@X.Y.Z/Luft_X.Y.Z_x86_64.AppImage", "signature": "BASE64_SIGNATURE_BOX", "mldsa65_signature": "BASE64_MLDSA65_SIGNATURE", "format": "appimage"},
    "windows-x86_64": {"url": "https://github.com/tuist/tuist/releases/download/desktop@X.Y.Z/Luft_X.Y.Z_x64-setup.exe", "signature": "BASE64_SIGNATURE_BOX", "mldsa65_signature": "BASE64_MLDSA65_SIGNATURE", "format": "nsis"}
  }
}
```

Names above are illustrative: generation uses the actual packager output names.
Upstream's schema ignores `mldsa65_signature`; the backend reads it from the
authenticated manifest.

### Keys

Pedro generates and stores the production keys; never generate them in CI or
an agent sandbox. For ML-DSA-65, on a trusted machine with OpenSSL 3.5 or later:

```sh
openssl genpkey -algorithm ML-DSA-65 -out luft-update-mldsa65.pem
openssl pkey -in luft-update-mldsa65.pem -pubout -outform DER | tail -c 1952 | openssl base64 -A
```

The second command prints `DESKTOP_UPDATE_MLDSA65_PUBLIC_KEY`. Store the PEM
in 1Password next to the minisign key, as `DESKTOP_UPDATE_MLDSA65_PRIVATE_KEY`,
then delete the file. The production ML-DSA-65 key is the item
`DESKTOP_UPDATE_MLDSA65_PRIVATE_KEY` in the `tuist-apple-signing` vault: the
PEM in `password`, `DESKTOP_UPDATE_MLDSA65_PUBLIC_KEY` in `public_key`.
The production minisign key (ID `67BAEECF80EC3B9F`, made with
`cargo packager signer generate`) is the item
`CARGO_PACKAGER_SIGN_PRIVATE_KEY` in the same vault: the private key in
`password`, `CARGO_PACKAGER_SIGN_PRIVATE_KEY_PASSWORD` in
`private_key_password`, `DESKTOP_UPDATE_PUBLIC_KEY` in `public_key`. Rotating either key ships a build that pins the new key
before the feed is signed with it, because installed builds trust only the
keys they were built with.
Linux payload is the **raw AppImage**, NOT tar.gz. Updater 0.2.3's stale source
comment mentions tar.gz, but its implementation writes raw received bytes over
the AppImage. Sign those exact bytes.

## Publishing

The native jobs in `luft.yml` are credential-free build/test/package/smoke CI;
their artifacts are internal previews. Public releases go through
[`luft-desktop-release.yml`](../../.github/workflows/luft-desktop-release.yml),
dispatched from `main` with `source_sha` (the current `main` SHA, already at
the new version) and `notes`. Its jobs:

1. `keys` checks the SHA and reads the two **public** keys from 1Password.
2. `native` builds and tests on Ubuntu 22.04 and Windows 2022, pinning those
   keys, and holds no credential. Linux also packages and smoke-tests; Windows
   stops at the unsigned `Luft.exe` (`release.sh compile`).
3. `sign-windows` holds the Authenticode certificate on a fresh machine. It
   packages and signs that `Luft.exe` (`release.sh package`), removes the
   certificate and smoke-tests the installer. While the certificate is imported
   any process of the runner's user can sign with it, so never compile the app
   or run its tests in this job.
4. `publish` reads the private keys, runs `release.sh feed`, then `publish.sh`.

`keys`, `sign-windows` and `publish` run in the main-only `desktop-release`
environment. Its `RELEASE_OP_SERVICE_ACCOUNT_TOKEN` belongs to a read-only
service account for the `tuist-apple-signing` vault; it also holds
`DESKTOP_WINDOWS_PFX_BASE64` and `DESKTOP_WINDOWS_PFX_PASSWORD` (secrets) and
`DESKTOP_WINDOWS_CERTIFICATE_THUMBPRINT` and `DESKTOP_WINDOWS_TIMESTAMP_URL`
(variables). Before the first release, publish an empty, mutable,
non-prerelease `desktop-updates` release (not marked latest) and only then turn
on immutable releases for the repository: releases published afterwards are
immutable, including a channel created later.

The publisher authenticates metadata and payloads again (both signatures, so it
needs `DESKTOP_UPDATE_MLDSA65_PUBLIC_KEY` and OpenSSL 3.5 or later), refuses
existing tags or release drafts, refuses when the newest published release is
mutable (GitHub reports immutability only after publishing, so this catches the
setting being off before anything is created), creates/uploads/publishes
`desktop@X.Y.Z` without marking it repository latest, requires GitHub
immutability, and downloads/compares every immutable asset before replacing the
three feed assets. API/network errors never
mean "tag absent". A partial version release requires operator recovery using
the original bytes, not rerunning with a different source under that version.
Replacing three feed assets is not atomic: readers must reject a transient
manifest/signature mismatch and retry later. A valid signed old feed is not a
freshness guarantee; signing does not independently prevent replay/freeze.

## Additional validation

```sh
for test in luft/distribution/test_*.sh; do bash "$test"; done
shellcheck luft/distribution/*.sh
actionlint .github/workflows/luft.yml .github/workflows/luft-desktop-release.yml
```

With cargo-packager and minisign on PATH, the test suite also generates disposable
offline keys and validates actual signer interoperability/tamper rejection.
These tests do not provision real keys, publish, or prove Windows trust-chain
access, GPU behavior, or installed update/restart acceptance.
