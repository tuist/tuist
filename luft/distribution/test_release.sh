#!/usr/bin/env bash
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=release.sh
source "$HERE/release.sh"
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
mkdir -p "$temp/project/crates/updater/src" "$temp/config" "$temp/bin"
printf '[workspace.package]\nversion="1.2.3"\n' > "$temp/project/Cargo.toml"
printf '[[package]]\nname="tuist-desktop"\nversion="1.2.3"\n' > "$temp/project/Cargo.lock"
touch "$temp/project/crates/updater/src/"{public-key,mldsa65-public-key,package-kind}.txt
key=$( { printf 'untrusted comment: test\n'; { printf Ed; dd if=/dev/zero bs=40 count=1 2>/dev/null; } | openssl base64 -A; printf '\n'; } | openssl base64 -A)
mldsa65_key=$(dd if=/dev/zero bs=1952 count=1 2>/dev/null | openssl base64 -A)
test "$(stamp "$temp/project" "$key" "$mldsa65_key" nsis)" = 1.2.3
test "$(cat "$temp/project/crates/updater/src/public-key.txt")" = "$key"
test "$(cat "$temp/project/crates/updater/src/mldsa65-public-key.txt")" = "$mldsa65_key"
test "$(cat "$temp/project/crates/updater/src/package-kind.txt")" = nsis
for invalid in '' invalid "$(dd if=/dev/zero bs=1951 count=1 2>/dev/null | openssl base64 -A)"; do
    if (stamp "$temp/project" "$key" "$invalid" nsis) >/dev/null 2>&1; then fail 'Accepted invalid ML-DSA-65 key'; fi
done
sed 's/1.2.3/1.2.2/' "$temp/project/Cargo.lock" > "$temp/lock"
mv "$temp/lock" "$temp/project/Cargo.lock"
if (stamp "$temp/project" "$key" "$mldsa65_key" appimage) >/dev/null 2>&1; then fail 'Accepted mismatched lockfile'; fi
for invalid in '' invalid bm90IGEga2V5; do
    if (public_key "$invalid" "$temp/key") >/dev/null 2>&1; then fail 'Accepted invalid key'; fi
done
rm "$temp/project/crates/updater/src/public-key.txt"
if (stamp "$temp/project" "$key" "$mldsa65_key" appimage) >/dev/null 2>&1; then fail 'Accepted missing source input'; fi
echo 'PASS updater stamping and version/key rejection'

config "$temp/config" windows-x86_64 1.2.3 false
jq -e '.nsis.installMode == "currentUser" and .deepLinkProtocols == [{schemes:["tuist","luft"]}] and .resources[0].target == "tuist-installation" and (.nsis.preinstallSection | contains("Function un.onUninstSuccess")) and (has("beforePackagingCommand") | not)' "$temp/config/packager.json" >/dev/null
if (unset DESKTOP_WINDOWS_CERTIFICATE_THUMBPRINT DESKTOP_WINDOWS_TIMESTAMP_URL; config "$temp/config" windows-x86_64 1.2.3 true) >/dev/null 2>&1; then fail 'Accepted missing Authenticode config'; fi
if (export DESKTOP_WINDOWS_CERTIFICATE_THUMBPRINT=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA DESKTOP_WINDOWS_TIMESTAMP_URL=timestamp.example; config "$temp/config" windows-x86_64 1.2.3 true) >/dev/null 2>&1; then fail 'Accepted a timestamp server without a URL scheme'; fi
# SignTool accepts only http:// timestamp URLs.
(export DESKTOP_WINDOWS_CERTIFICATE_THUMBPRINT=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA DESKTOP_WINDOWS_TIMESTAMP_URL=http://timestamp.example; config "$temp/config" windows-x86_64 1.2.3 true)
jq -e '.windows.certificateThumbprint == "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA" and .windows.tsp == true and .windows.timestampUrl == "http://timestamp.example"' "$temp/config/packager.json" >/dev/null
echo 'PASS native packager configuration and signing guard'

icon "$ROOT/gpui/resources/icon.png" "$temp/icon.ico"
dd if="$temp/icon.ico" of="$temp/icon.png" bs=1 skip=22 2>/dev/null
cmp "$ROOT/gpui/resources/icon.png" "$temp/icon.png"
test "$(od -An -tx1 -N6 "$temp/icon.ico" | tr -d ' \n')" = 000001000100
echo 'PASS brand PNG retained in ICO'

yq -p toml -o json '.' "$ROOT/struo.toml" | toml | yq -p toml -o json '.' > "$temp/roundtrip"
yq -p toml -o json '.' "$ROOT/struo.toml" > "$temp/original"
jq -en --slurpfile original "$temp/original" --slurpfile roundtrip "$temp/roundtrip" '$original == $roundtrip' >/dev/null
echo 'PASS TOML source mappings round-trip'

# Struo represents a target without dependencies as JSON null. TOML has no
# null value, so those targets must survive optimization as an empty list.
(
    mkdir "$temp/graph"
    cp "$ROOT/struo.toml" "$temp/graph/struo.toml"
    mkdir -p "$temp/graph/local-patch"
    printf 'patched source\n' > "$temp/graph/local-patch/lib.rs"
    cargo() {
        if test "$1" = metadata; then
            jq -n --arg path "$PWD/local-patch/Cargo.toml" '{workspace_members:["app"],packages:[
              {id:"app",source:null,name:"app",version:"1.0.0",manifest_path:"/unused/Cargo.toml"},
              {id:"patched",source:null,name:"patched",version:"0.2.2",manifest_path:$path},
              {id:"registry",source:"registry",name:"registry",version:"1.0.0",manifest_path:"/unused/Cargo.toml"}]}'
        fi
    }
    query() {
        local root=$1
        shift
        case "$1" in
            schema) printf '{"attrs":[{"name":"dep_rustc_flags"}]}';;
            target)
                if test -f "$root/optimized"; then
                    yq -p toml -o json '.' "$root/struo.toml" | jq '{attrs:.target[1].attrs}'
                else
                    jq -n --arg id "$BINARY" '{label:{id:$id,name:$id},kind:"rust_binary",srcs:["src/main.rs"],deps:null,attrs:{}}'
                fi;;
            validate-workspace)
                yq -p toml -o json '.' "$root/struo.toml" |
                    jq -e '.target[1].deps == [] and .target[1].attrs.rustc_flags == ["-C","opt-level=3","-C","debuginfo=0"]' >/dev/null
                touch "$root/optimized"
                printf '{"valid":true}';;
            *STARTS*) jq -n --arg id "$BINARY" '{rows:[[$id,"rust_binary"]]}';;
            *) jq -n --argjson flags "$FLAGS" '{rows:[["dependency",$flags]]}';;
        esac
    }
    optimize_graph "$temp/graph"
    cmp "$temp/graph/local-patch/lib.rs" "$temp/graph/third_party/rust/vendor/patched-0.2.2/lib.rs"
    test ! -e "$temp/graph/third_party/rust/vendor/app-1.0.0"
    test ! -e "$temp/graph/third_party/rust/vendor/registry-1.0.0"
)
echo 'PASS optimized graph retains dependency-free targets and local patches'

pin=$(yq -p toml -r '.tools."github:tuist/struo"' "$ROOT/mise.toml")
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\nprintf "struo %%s\\n" "${TEST_STRUO_VERSION}"\n' > "$temp/bin/struo"
printf '#!/usr/bin/env bash\necho "cargo-packager 0.11.7"\n' > "$temp/bin/cargo-packager"
chmod +x "$temp/bin/"*
PATH="$temp/bin:$PATH" TEST_STRUO_VERSION="$pin" check_tools
if (PATH="$temp/bin:$PATH" TEST_STRUO_VERSION=0.75.0 check_tools) >/dev/null 2>&1; then fail 'Accepted obsolete Struo version'; fi
echo 'PASS packaging agrees with mise pin and rejects stale tool'

cat > "$temp/bin/struo" <<'STRUO'
#!/usr/bin/env bash
set -euo pipefail
if test "$1" = --version; then printf 'struo %s\n' "$TEST_STRUO_VERSION"; exit; fi
test "$1 $2" = 'test --all'
yq -p toml -o json '.' struo.toml | jq -e '
    .workspace.include == ["struo.toml"] and (has("modules") | not) and
    (.target | length == 1) and .target[0].name == "LuftDesktop" and
    .target[0].kind == "cargo_workspace" and
    .target[0].attrs.resolver_inputs == ["Cargo.toml", "Cargo.lock", "gpui/Cargo.toml", "crates/*/Cargo.toml"]' >/dev/null
test -f gpui/Cargo.toml && test -f crates/core/Cargo.toml && test -f Cargo.lock
test ! -d native-dependencies && test ! -d modules && test ! -d android
printf 'PASS isolated desktop packaging workspace\n' > "$TEST_PACKAGING_MARKER"
# Stop before compilation/packaging; the real build must propagate this failure.
exit 73
STRUO
# Do not invoke compile in an if-condition: Bash would disable its errexit handling.
set +e
(set -e; PATH="$temp/bin:$PATH" TEST_STRUO_VERSION="$pin" TEST_PACKAGING_MARKER="$temp/staged" compile "$temp/package" false)
status=$?
set -e
test "$status" = 73 || fail 'Packaging failed before reaching the isolated graph test'
cat "$temp/staged"

# The release packages Windows on another machine than the one that compiled it,
# so packaging must work from a moved staging directory and build nothing.
mkdir -p "$temp/moved/bin"
cat > "$temp/bin/struo" <<'STRUO'
#!/usr/bin/env bash
echo 'Packaging ran the build tool' >&2
exit 1
STRUO
cat > "$temp/bin/cargo-packager" <<'PACKAGER'
#!/usr/bin/env bash
set -euo pipefail
if test "$1" = --version; then echo 'cargo-packager 0.11.7'; exit; fi
out=$(jq -r .outDir "$2")
extension=AppImage
test "$(jq -r '.formats[0]' "$2")" != nsis || extension=exe
mkdir "$out"
printf package > "$out/Luft.$extension"
PACKAGER
(
    apprun() { :; }
    nsis_tools() { :; }
    PATH="$temp/bin:$PATH" package "$temp/moved" false >/dev/null
)
test "$(cat "$temp/moved/assets/Luft."*)" = package
echo 'PASS packaging a moved staging directory without building'

mkdir "$temp/assets"
for target in linux-x86_64 windows-x86_64; do
    fmt=appimage; name=Luft_1.2.3.AppImage
    if test "$target" = windows-x86_64; then fmt=nsis; name=Luft_1.2.3.exe; fi
    printf payload > "$temp/assets/$name"
    jq -n --arg target "$target" --arg fmt "$fmt" --arg name "$name" --arg key "$key" --arg mldsa65_key "$mldsa65_key" \
      '{version:"1.2.3",target:$target,format:$fmt,release:true,payload:$name,public_key:$key,mldsa65_public_key:$mldsa65_key}' > "$temp/assets/$target.json"
done
(
    sign() { test -f "$1" && test "$2" = "$key" && printf 'minisign-%s' "${1##*/}" > "$1.sig"; }
    mldsa65_sign() { test "$3" = "$mldsa65_key" && printf 'mldsa65-%s' "${1##*/}" > "$2"; }
    feed "$temp/assets" "$temp/feed/latest.json" "$key" "$mldsa65_key" Notes >/dev/null
)
jq -e '.platforms["linux-x86_64"].mldsa65_signature == "mldsa65-Luft_1.2.3.AppImage" and .platforms["windows-x86_64"].mldsa65_signature == "mldsa65-Luft_1.2.3.exe"' "$temp/feed/latest.json" >/dev/null
jq -e '.platforms["linux-x86_64"].signature == "minisign-Luft_1.2.3.AppImage" and .platforms["windows-x86_64"].signature == "minisign-Luft_1.2.3.exe"' "$temp/feed/latest.json" >/dev/null
test "$(cat "$temp/feed/latest.json.sig")" = minisign-latest.json
test "$(cat "$temp/feed/latest.json.mldsa65")" = mldsa65-latest.json
jq -e '.version == "1.2.3" and .notes == "Notes" and (.platforms | length == 2) and .platforms["linux-x86_64"].format == "appimage" and .platforms["windows-x86_64"].url == "https://github.com/tuist/tuist/releases/download/desktop@1.2.3/Luft_1.2.3.exe"' "$temp/feed/latest.json" >/dev/null
if grep -q SHA256SUMS "$temp/assets/SHA256SUMS"; then fail 'Checksums include themselves'; fi
cp "$temp/assets/linux-x86_64.json" "$temp/record"
for mutation in '.release=false' 'del(.public_key)' '.mldsa65_public_key="other"' '.target="windows-x86_64"' '.version="1.2.4"' '.payload="../other.AppImage"' '.format="deb"'; do
    jq "$mutation" "$temp/record" > "$temp/assets/linux-x86_64.json"
    if (sign() { :; }; mldsa65_sign() { :; }; feed "$temp/assets" "$temp/feed/latest.json" "$key" "$mldsa65_key" '') >/dev/null 2>&1; then fail "Accepted invalid feed: $mutation"; fi
done
echo 'PASS feed artifacts and rejection of non-release/other-key/mismatched/traversal records'

if command -v minisign >/dev/null && command -v cargo-packager >/dev/null; then
    cargo-packager signer generate --password '' --path "$temp/signing"
    key=$(cat "$temp/signing.pub")
    export CARGO_PACKAGER_SIGN_PRIVATE_KEY CARGO_PACKAGER_SIGN_PRIVATE_KEY_PASSWORD=''
    CARGO_PACKAGER_SIGN_PRIVATE_KEY=$(cat "$temp/signing")
    printf original > "$temp/payload"
    sign "$temp/payload" "$key"
    printf tampered > "$temp/payload"
    if (verify "$temp/payload" "$key") >/dev/null 2>&1; then fail 'Accepted tampered signature'; fi
    printf original > "$temp/payload"
    cargo-packager signer generate --password '' --path "$temp/other"
    if (verify "$temp/payload" "$(cat "$temp/other.pub")") >/dev/null 2>&1; then fail 'Accepted wrong signing key'; fi
    echo 'PASS real offline signer rejects tampering and wrong key'
else
    echo 'SKIP real signer checks: install minisign and cargo-packager 0.11.7'
fi

if grep -qi 'ML-DSA-65' <<< "$(openssl list -signature-algorithms 2>/dev/null)"; then
    openssl genpkey -algorithm ML-DSA-65 -out "$temp/mldsa65.pem" 2>/dev/null
    openssl genpkey -algorithm ML-DSA-65 -out "$temp/other-mldsa65.pem" 2>/dev/null
    mldsa65_key=$(openssl pkey -in "$temp/mldsa65.pem" -pubout -outform DER | tail -c 1952 | openssl base64 -A)
    printf original > "$temp/payload"
    DESKTOP_UPDATE_MLDSA65_PRIVATE_KEY=$(cat "$temp/mldsa65.pem") mldsa65_sign "$temp/payload" "$temp/payload.mldsa65" "$mldsa65_key"
    test "$(openssl base64 -d -A < "$temp/payload.mldsa65" | wc -c | tr -d ' ')" = 3309
    printf tampered > "$temp/payload"
    if (mldsa65_verify "$temp/payload" "$temp/payload.mldsa65" "$mldsa65_key") >/dev/null 2>&1; then fail 'Accepted tampered ML-DSA-65 signature'; fi
    printf original > "$temp/payload"
    if (DESKTOP_UPDATE_MLDSA65_PRIVATE_KEY=$(cat "$temp/other-mldsa65.pem") mldsa65_sign "$temp/payload" "$temp/other.mldsa65" "$mldsa65_key") >/dev/null 2>&1; then
        fail 'Signed with an ML-DSA-65 key the updater does not pin'
    fi
    echo 'PASS real ML-DSA-65 signing rejects tampering and an unpinned key'
else
    echo 'SKIP real ML-DSA-65 checks: they need OpenSSL 3.5 or later'
fi
