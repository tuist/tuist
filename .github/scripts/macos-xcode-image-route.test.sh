#!/usr/bin/env bash
# Test where a macOS + Xcode image builds, what it publishes, and which cached
# bases its builder keeps.

set -euo pipefail

SCRIPTS="$(cd "$(dirname "$0")" && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

mkdir -p "$scratch/bin" "$scratch/repo/infra/runner-image" "$scratch/repo/.github/scripts"
cp "$SCRIPTS/macos-xcode-image-route.sh" "$SCRIPTS/runner-image-base.sh" "$scratch/repo/.github/scripts/"
echo '["bundle-27", "bundle-27-macos-27", "bundle-26", "bundle-pre"]' > "$scratch/repo/infra/runner-image/profiles.json"
echo '{"bundle-pre": "27.3-beta"}' > "$scratch/repo/infra/runner-image/base-xcode-versions.json"
cat > "$scratch/repo/infra/runner-image/stacked-builders.json" <<'JSON'
{
  "runner-image-builder-1": ["bundle-26", "bundle-pre"],
  "runner-image-builder-2": ["bundle-27-macos-27"],
  "runner-image-builder-3": ["bundle-27"]
}
JSON

# Each image resolves to the digest named after its repository and reference,
# and the Cirrus bases do not resolve, as they would not without their login.
cat > "$scratch/bin/oras" <<'BASH'
#!/usr/bin/env bash
ref="$2"
case "$ref" in
  ghcr.io/tuist/macos-tahoe-xcode:*) echo "sha256:tahoe-${ref##*:}" ;;
  ghcr.io/tuist/macos-golden-gate-xcode:*) echo "sha256:golden-gate-${ref##*:}" ;;
  ghcr.io/tuist/*@*) echo "${ref##*@}" ;;
  *) exit 1 ;;
esac
BASH
chmod +x "$scratch/bin/oras"

# $1 MACOS_VERSION, $2 XCODE_VERSION, $3 BUNDLE_TAG, $4 BASE_IMAGE, $5 SIP.
route() {
  rm -f "$scratch/output"
  (cd "$scratch/repo" && PATH="$scratch/bin:$PATH" GITHUB_OUTPUT="$scratch/output" \
    MACOS_VERSION="$1" XCODE_VERSION="$2" BUNDLE_TAG="$3" BASE_IMAGE="$4" SIP="${5:-disabled}" \
    bash .github/scripts/macos-xcode-image-route.sh >/dev/null 2>&1)
}

output() {
  if [ "$1" = keep ]; then
    sed -n '/^keep<<KEEP_EOF$/,/^KEEP_EOF$/p' "$scratch/output" | sed '1d;$d' | paste -sd ' ' -
  else
    sed -n "s/^$1=//p" "$scratch/output"
  fi
}

# $1 output, $2 expected value, $3 description.
expect() {
  local actual
  actual="$(output "$1")"
  if [ "$actual" != "$2" ]; then
    echo "Expected $1=$2 for $3, got $actual." >&2
    exit 1
  fi
}

tahoe=ghcr.io/tuist/macos-tahoe-xcode

# An Xcode chained onto bundle-26 builds on bundle-26's builder and keeps the
# bundle it clones and the builder's other base, not bundle-27's.
route 26 "26.7" bundle-26 "${tahoe}:bundle-26"
expect tag bundle-26-26-7 "a bundle link"
expect channel_tag bundle-26 "a bundle link"
expect runs-on '["self-hosted","macos","bare-metal","macos-27","runner-image-builder-1"]' "bundle-26"
expect keep "${tahoe}@sha256:tahoe-bundle-26 ${tahoe}@sha256:tahoe-27-3-beta" "bundle-26"
expect free-floor-gb 120 "one added Xcode"
expect populate-cache true "bundle-26"
expect base-tags base-bundle-26 "bundle-26"

# A beta reaches its profile through its channel tag and base-xcode-versions.
# The Cirrus base it clones comes first, by the tag it is pulled by.
route 26 "27.3-beta-3" "" ""
expect tag 27-3-beta-3 "a numbered beta"
expect channel_tag 27-3-beta "a numbered beta"
expect runs-on '["self-hosted","macos","bare-metal","macos-27","runner-image-builder-1"]' "bundle-pre's base"
expect keep "ghcr.io/cirruslabs/macos-tahoe-base:latest ${tahoe}@sha256:tahoe-bundle-26" "bundle-pre's base"
expect base-tags base-bundle-pre "bundle-pre's base"

# Golden Gate's bundle-27 is bundle-27-macos-27's base, not Tahoe bundle-27's.
route 27 "27.3" bundle-27 "ghcr.io/tuist/macos-golden-gate-xcode@sha256:golden-gate-previous"
expect runs-on '["self-hosted","macos","bare-metal","macos-27","runner-image-builder-2"]' "Golden Gate bundle-27"
expect keep "ghcr.io/tuist/macos-golden-gate-xcode@sha256:golden-gate-previous" "Golden Gate bundle-27"

# Golden Gate's first bundle link clones our own macOS base, by its tag.
route 27 "27.0 27.1 27.2" bundle-27 ""
expect runs-on '["self-hosted","macos","bare-metal","macos-27","runner-image-builder-2"]' "a first Golden Gate bundle link"
expect keep "ghcr.io/tuist/macos-golden-gate-base:latest" "a first Golden Gate bundle link"

route 26 "27.3" bundle-27 "${tahoe}:bundle-27"
expect runs-on '["self-hosted","macos","bare-metal","macos-27","runner-image-builder-3"]' "Tahoe bundle-27"

# A bundle started with several Xcodes leaves room for each of them.
route 26 "26.1.1 26.3 26.5 26.6" bundle-26 ""
expect free-floor-gb 240 "four added Xcodes"
expect keep "ghcr.io/cirruslabs/macos-tahoe-base:latest ${tahoe}@sha256:tahoe-27-3-beta" "a first bundle link"

# An image no profile builds on goes to any image builder, as before.
route 26 "26.6" "" ""
expect tag 26-6 "a stable Xcode"
expect channel_tag "" "a stable Xcode"
expect runs-on '["self-hosted", "macos", "bare-metal", "vm-image-builder"]' "an unused image"
expect keep "" "an unused image"
expect free-floor-gb 300 "an unused image"
expect populate-cache false "an unused image"
expect base-tags "" "an unused image"

# Beta 1's slug is already its channel.
route 26 "27.4-beta" "" ""
expect tag 27-4-beta "beta 1"
expect channel_tag "" "beta 1"

# A SIP-on image of the Xcode bundle-27-macos-27 holds gets its own tag, no
# base tag, and runs where its SIP-on base is cached, keeping that builder's
# profile base, without caching itself.
sipbase=ghcr.io/tuist/macos-golden-gate-base:27-2-1-sip-on
route 27 "27.2" "" "$sipbase" enabled
expect tag 27-2-sip-on "a SIP-on image"
expect channel_tag "" "a SIP-on image"
expect runs-on '["self-hosted","macos","bare-metal","macos-27","runner-image-builder-2"]' "a SIP-on image"
expect keep "${sipbase} ghcr.io/tuist/macos-golden-gate-xcode@sha256:golden-gate-bundle-27" "a SIP-on image"
expect populate-cache false "a SIP-on image"
expect base-tags "" "a SIP-on image"

# A SIP-on image needs a SIP-on Golden Gate base and no bundle.
for args in '27|27.2||' '27|27.2||ghcr.io/tuist/macos-golden-gate-base:latest' '26|27.2||'"$sipbase" '27|27.2|bundle-27|'"$sipbase"; do
  IFS='|' read -r m x b i <<< "$args"
  if route "$m" "$x" "$b" "$i" enabled; then
    echo "Expected sip=enabled to refuse $args." >&2; exit 1
  fi
done

echo "macos-xcode-image-route tests passed"
