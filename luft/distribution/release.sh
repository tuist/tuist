#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
BINARY=cargo_tuist_desktop_bin_Luft
FLAGS='["-C","opt-level=3","-C","debuginfo=0"]'

fail() { printf '%s\n' "$*" >&2; exit 1; }
required() { test -n "${!1:-}" || fail "Provision $1 before releasing"; }
decode() {
    local value
    value=$(tr -d '\r\n')
    [[ $value =~ ^([A-Za-z0-9+/]{4})*([A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$ ]] || fail 'Invalid base64'
    printf '%s' "$value" | openssl base64 -d -A
}
query() { (cd "$1"; shift; struo --format json query "$@"); }

toml() {
    jq -r 'def value:
      if type == "object" then "{ " + (to_entries | map((.key | tojson) + " = " + (.value | value)) | join(", ")) + " }"
      elif type == "array" then "[" + (map(value) | join(", ")) + "]"
      else tojson end;
      to_entries | map((.key | tojson) + " = " + (.value | value)) | join("\n")'
}

public_key() {
    local value=$1 output=$2
    printf '%s' "$value" | decode > "$output"
    test "$(awk 'END {print NR}' "$output")" = 2 || fail 'Expected minisign public key box'
    head -n 1 "$output" | grep -q '^untrusted comment:' || fail 'Expected minisign public key comment'
    tail -n 1 "$output" | decode > "$output.raw"
    test "$(wc -c < "$output.raw" | tr -d ' ')" = 42 || fail 'Invalid minisign public key length'
    case $(head -c 2 "$output.raw") in Ed|ED) ;; *) fail 'Invalid minisign public key algorithm';; esac
    rm "$output.raw"
}

# DER SubjectPublicKeyInfo header for a raw 1952-byte ML-DSA-65 public key
# (OID 2.16.840.1.101.3.4.3.18), so OpenSSL can read the key the updater pins.
MLDSA65_SPKI_PREFIX=308207b2300b0609608648016503040312038207a100

mldsa65_public_key() {
    local value=$1 output=$2
    printf '%s' "$value" | decode > "$output.raw"
    test "$(wc -c < "$output.raw" | tr -d ' ')" = 1952 || fail 'Invalid ML-DSA-65 public key length'
    { printf '%b' "$(printf '%s' "$MLDSA65_SPKI_PREFIX" | sed 's/../\\x&/g')"; cat "$output.raw"; } > "$output"
    rm "$output.raw"
}

# The updater requires an ML-DSA-65 signature (FIPS 204, empty context) over
# the same bytes as each minisign signature. OpenSSL signs only from 3.5 on.
mldsa65_verify() (
    local path=$1 signature=$2 key=$3 temp
    temp=$(mktemp -d)
    trap 'rm -rf "$temp"' EXIT
    grep -qi 'ML-DSA-65' <<< "$(openssl list -signature-algorithms 2>/dev/null)" || fail 'ML-DSA-65 signatures need OpenSSL 3.5 or later'
    mldsa65_public_key "$key" "$temp/key.der"
    decode < "$signature" > "$temp/sig"
    test "$(wc -c < "$temp/sig" | tr -d ' ')" = 3309 || fail 'Invalid ML-DSA-65 signature length'
    openssl pkeyutl -verify -rawin -pubin -keyform DER -inkey "$temp/key.der" -in "$path" -sigfile "$temp/sig" >/dev/null ||
        fail "ML-DSA-65 signature verification failed: $path"
)

# Writes the base64 signature to OUTPUT, then verifies it against the public
# key the updater pins, which also refuses a private key that does not match.
mldsa65_sign() (
    local path=$1 output=$2 key=$3 temp
    required DESKTOP_UPDATE_MLDSA65_PRIVATE_KEY
    temp=$(umask 077; mktemp -d)
    trap 'rm -rf "$temp"' EXIT
    (umask 077; printf '%s\n' "$DESKTOP_UPDATE_MLDSA65_PRIVATE_KEY" > "$temp/key.pem")
    openssl pkeyutl -sign -rawin -inkey "$temp/key.pem" -in "$path" -out "$temp/sig" || fail "ML-DSA-65 signing failed: $path"
    openssl base64 -A < "$temp/sig" > "$output"
    mldsa65_verify "$path" "$output" "$key"
)

version() {
    local root=$1 value
    value=$(yq -p toml -r '.workspace.package.version' "$root/Cargo.toml")
    [[ $value =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || fail 'Stable desktop releases require X.Y.Z'
    yq -p toml -o json '.' "$root/Cargo.lock" | jq -e --arg version "$value" '
      [.package[] | select((.name | startswith("tuist-")) and (has("source") | not))] |
      length > 0 and all(.[]; .version == $version)' >/dev/null || fail 'Cargo.lock tuist-* versions must equal workspace.package.version'
    printf '%s\n' "$value"
}

stamp() (
    local root=$1 key=$2 mldsa65_key=$3 kind=$4 value temp
    temp=$(mktemp -d)
    trap 'rm -rf "$temp"' EXIT
    public_key "$key" "$temp/key"
    mldsa65_public_key "$mldsa65_key" "$temp/mldsa65-key"
    value=$(version "$root") || exit 1
    test -f "$root/crates/updater/src/public-key.txt" && test -f "$root/crates/updater/src/mldsa65-public-key.txt" &&
        test -f "$root/crates/updater/src/package-kind.txt" || fail 'Missing updater build input'
    printf '%s\n' "$key" > "$root/crates/updater/src/public-key.txt"
    printf '%s\n' "$mldsa65_key" > "$root/crates/updater/src/mldsa65-public-key.txt"
    printf '%s\n' "$kind" > "$root/crates/updater/src/package-kind.txt"
    printf '%s\n' "$value"
)

optimize_graph() (
    local root=$1 temp id source destination
    temp=$(mktemp -d)
    trap 'rm -rf "$temp"' EXIT
    query "$root" schema cargo_dependencies | jq -e '.attrs | any(.name == "dep_rustc_flags")' >/dev/null || fail 'Struo optimization schema changed'
    # Native Windows jq otherwise writes CRLF, making Bash read CR as part of each ID.
    query "$root" 'MATCH (t:Target) WHERE t.id STARTS WITH "cargo_" RETURN t.id, t.kind' | jq -br '.rows[][0]' > "$temp/ids"
    while IFS= read -r id; do query "$root" target "$id"; done < "$temp/ids" | jq -s '.' > "$temp/targets"
    jq -e --arg binary "$BINARY" 'any(.[]; .label.id == $binary)' "$temp/targets" >/dev/null || fail 'Struo did not declare the desktop binary'
    yq -p toml -o json '.' "$root/struo.toml" > "$temp/seed"
    (cd "$root"; cargo vendor --locked --versioned-dirs third_party/rust/vendor > /dev/null)
    # Cargo vendor omits local path patches. cargo_dependencies expects every
    # non-workspace crate in vendor_dir, including Luft's patched GPUI crates.
    (cd "$root"; cargo metadata --locked --format-version 1) |
        jq -br '. as $metadata | .packages[] |
          select(.source == null and (.id as $id | $metadata.workspace_members | index($id) | not)) |
          [(.manifest_path | gsub("\\\\"; "/") | rtrimstr("/Cargo.toml")), (.name + "-" + .version)] | @tsv' > "$temp/paths"
    while IFS=$'\t' read -r source destination; do
        mkdir -p "$root/third_party/rust/vendor/$destination"
        cp -R "$source/." "$root/third_party/rust/vendor/$destination/"
    done < "$temp/paths"
    jq -n --slurpfile seed "$temp/seed" --slurpfile targets "$temp/targets" --argjson flags "$FLAGS" '
      {workspace:{include:["struo.toml"],exclude:["**/Cargo.toml"]}, infrastructure:{cache:{provider:"local"}},
       target: ([{name:"DesktopDependencies",kind:"cargo_dependencies",srcs:$seed[0].target[0].srcs,
         attrs:($seed[0].target[0].attrs + {dep_rustc_flags:$flags,vendor_dir:"third_party/rust/vendor"})}] +
         [$targets[0][] | {name:.label.name,kind,srcs,deps:(.deps // []),attrs:(.attrs + {rustc_flags:$flags})}])}' |
      toml > "$root/struo.toml"
    query "$root" validate-workspace | jq -e '.valid' >/dev/null || fail 'Invalid optimized Struo graph'
    while IFS= read -r id; do
        query "$root" target "$id" | jq -e --argjson flags "$FLAGS" '.attrs.rustc_flags == $flags' >/dev/null || fail 'Struo dropped first-party optimization flags'
    done < "$temp/ids"
    query "$root" 'MATCH (t:Target) WHERE t.kind IN ["rust_crate", "rust_proc_macro"] RETURN t.id, t.attrs.rustc_flags' |
      jq -e --argjson flags "$FLAGS" '.rows | length > 0 and all(.[]; .[1] == $flags)' >/dev/null || fail 'Struo dropped dependency optimization flags'
)

icon() {
    local png=$1 destination=$2 size shift
    test "$(od -An -tx1 -N8 "$png" | tr -d ' \n')" = 89504e470d0a1a0a || fail 'Expected PNG icon'
    test "$(od -An -tx1 -j16 -N8 "$png" | tr -d ' \n')" = 0000010000000100 || fail 'Expected 256px icon'
    size=$(wc -c < "$png")
    {
        printf '\000\000\001\000\001\000\000\000\000\000\001\000\040\000'
        for shift in 0 8 16 24; do printf '%b' "\\$(printf '%03o' "$(((size >> shift) & 255))")"; done
        printf '\026\000\000\000'
        cat "$png"
    } > "$destination"
}

config() {
    local stage=$1 target=$2 value=$3 release=$4 fmt=appimage
    test "$target" != windows-x86_64 || fmt=nsis
    jq -n --arg stage "$stage" --arg version "$value" --arg fmt "$fmt" '
      {name:"luft",productName:"Luft",version:$version,identifier:"dev.tuist.guild",publisher:"Tuist",
       description:"Luft",category:"DeveloperTool",homepage:"https://tuist.dev",formats:[$fmt],
       binaries:[{path:"Luft",main:true}],binariesDir:($stage+"/bin"),outDir:($stage+"/packages"),
       icons:[($stage+"/icon.png"),($stage+"/icon.ico")],deepLinkProtocols:[{schemes:["tuist","luft"]}]}' > "$stage/packager.json"
    if test "$fmt" = nsis; then
        jq --arg stage "$stage" --rawfile hook "$ROOT/distribution/nsis-hooks.nsh" '
          . + {resources:[{src:($stage+"/tuist-installation"),target:"tuist-installation"}],
           nsis:{installMode:"currentUser",installerIcon:($stage+"/icon.ico"),languages:["English"],preinstallSection:$hook},windows:{allowDowngrades:false}}' \
          "$stage/packager.json" > "$stage/config.tmp"
        mv "$stage/config.tmp" "$stage/packager.json"
        if test "$release" = true; then
            required DESKTOP_WINDOWS_CERTIFICATE_THUMBPRINT
            required DESKTOP_WINDOWS_TIMESTAMP_URL
            [[ $DESKTOP_WINDOWS_CERTIFICATE_THUMBPRINT =~ ^[A-Fa-f0-9]{40}$ ]] || fail 'Require approved Authenticode certificate SHA1 thumbprint'
            # SignTool rejects https:// timestamp URLs. The RFC 3161 token is
            # signed, and verify-authenticode.ps1 requires it on the installer.
            [[ $DESKTOP_WINDOWS_TIMESTAMP_URL =~ ^https?://[^[:space:]]+$ ]] || fail 'Require an RFC 3161 Authenticode timestamp URL'
            jq --arg thumb "$DESKTOP_WINDOWS_CERTIFICATE_THUMBPRINT" --arg url "$DESKTOP_WINDOWS_TIMESTAMP_URL" '
              .windows += {certificateThumbprint:$thumb,digestAlgorithm:"sha256",timestampUrl:$url,tsp:true}' \
              "$stage/packager.json" > "$stage/config.tmp"
            mv "$stage/config.tmp" "$stage/packager.json"
        fi
    fi
}

verify() (
    local path=$1 key=$2 temp
    temp=$(mktemp -d)
    trap 'rm -rf "$temp"' EXIT
    public_key "$key" "$temp/key"
    decode < "$path.sig" > "$temp/sig"
    minisign -Vm "$path" -p "$temp/key" -x "$temp/sig"
)

sign() {
    required CARGO_PACKAGER_SIGN_PRIVATE_KEY
    test "${CARGO_PACKAGER_SIGN_PRIVATE_KEY_PASSWORD+x}" = x || fail 'Provision signing password (may be empty)'
    cargo-packager signer sign "$1"
    verify "$1" "$2"
}

# cargo-packager 0.11.7 downloads AppRun into its tool cache with mode 0764 and
# copies it into the AppDir as is, while the appimagetool it pulls from the
# plugin's `continuous` release rejects AppDir executables that others cannot
# run (since build 370). It skips tools that already exist, so seed a verified
# AppRun with mode 0755 at the path it would download to.
apprun() {
    local cache=${XDG_CACHE_HOME:-}
    [[ $cache == /* ]] || cache=$HOME/.cache
    local path=$cache/.cargo-packager/AppImage/AppRun-x86_64
    mkdir -p "$(dirname "$path")"
    if ! echo "f30140a43a0a59e46db21bdefdf749b9e9f2c6946e92afabbacf98b8ae73fb4f  $path" | sha256sum -c --status - 2>/dev/null; then
        curl -fsSL --retry 3 -o "$path.tmp" https://github.com/tauri-apps/binary-releases/releases/download/apprun-old/AppRun-x86_64
        echo "f30140a43a0a59e46db21bdefdf749b9e9f2c6946e92afabbacf98b8ae73fb4f  $path.tmp" | sha256sum -c --status - || fail 'AppRun checksum mismatch'
        mv "$path.tmp" "$path"
    fi
    chmod 0755 "$path"
}

# cargo-packager runs its own NSIS, not one on PATH, and unpacks a plugin archive
# it never hashes over it; those plugins ship inside the installer. It keeps an
# NSIS directory that has every file it needs, so build one from verified files.
nsis_tools() (
    local cache temp path sha256
    cache="$(cygpath -u "$LOCALAPPDATA")/.cargo-packager"
    temp=$(mktemp -d)
    trap 'rm -rf "$temp"' EXIT
    while read -r sha256 path; do
        curl -fsSL --retry 3 -o "$temp/${path##*/}" "https://github.com/tauri-apps/$path"
        echo "$sha256  $temp/${path##*/}" | sha256sum -c --status - || fail "${path##*/} checksum mismatch"
    done <<'FILES'
f5dc52eef1f3884230520199bac6f36b82d643d86b003ce51bd24b05c6ba7c91 binary-releases/releases/download/nsis-3.9/nsis-3.09.zip
1c2772b0edfb0f96a7524734d6c8fac1fc011f26221faf88f3ed2c950f0c06c0 binary-releases/releases/download/nsis-plugins-v0/NSIS-ApplicationID.zip
0eed48313a7f904d7cc1977b70000ab3f11f18cadc8e6a69b807d288ca71f9db nsis-tauri-utils/releases/download/nsis_tauri_utils-v0.2.1/nsis_tauri_utils.dll
FILES
    # Git Bash has no unzip, and its GNU tar cannot read zip files; Windows' tar can.
    for path in nsis-3.09.zip NSIS-ApplicationID.zip; do
        "$(cygpath -u "$SYSTEMROOT")/System32/tar.exe" -xf "$(cygpath -w "$temp/$path")" -C "$(cygpath -w "$temp")"
    done
    cp "$temp/ReleaseUnicode/ApplicationID.dll" "$temp/nsis_tauri_utils.dll" "$temp/nsis-3.09/Plugins/x86-unicode/"
    rm -rf "$cache/NSIS"
    mkdir -p "$cache"
    mv "$temp/nsis-3.09" "$cache/NSIS"
)

check_tools() {
    local expected actual
    expected=$(yq -p toml -r '.tools."github:tuist/struo"' "$ROOT/mise.toml")
    actual=$(struo --version)
    test "$actual" = "struo $expected" || fail "Require Struo $expected; got $actual"
    check_packager
}

check_packager() {
    test "$(cargo-packager --version)" = 'cargo-packager 0.11.7' || fail 'Require cargo-packager 0.11.7'
}

native_target() {
    case $(uname -m) in x86_64|amd64|AMD64) ;; *) fail 'Package natively on x86_64 only';; esac
    case $(uname -s) in Linux) echo linux-x86_64;; MINGW*|MSYS*) echo windows-x86_64;; *) fail 'Package natively on Linux/Windows x86_64 only';; esac
}

# Builds, tests and stages the app without packaging it, so this step, which
# runs every dependency's build script, needs no signing certificate.
compile() (
    local stage=$1 release=$2 target fmt=appimage root value binary name
    check_tools
    target=$(native_target) || exit 1
    test "$target" != windows-x86_64 || fmt=nsis
    mkdir -p "$(dirname "$stage")"
    mkdir "$stage"
    if test "$fmt" = nsis; then stage=$(cd "$stage" && pwd -W); else stage=$(cd "$stage" && pwd); fi
    root=$stage/source
    mkdir "$root"
    cp "$ROOT/Cargo.toml" "$ROOT/Cargo.lock" "$root/"
    # Every workspace member and [patch] path must exist, or Cargo resolution fails.
    # Core tests read the app definitions in apps/ with include_str!.
    cp -R "$ROOT/gpui" "$ROOT/gpui-web" "$ROOT/crates" "$ROOT/vendor" "$ROOT/apps" "$root/"
    # Packaging needs only the Cargo graph, not native frontend rules or prepared SDK dependencies.
    yq -p toml -o json '.' "$ROOT/struo.toml" |
        jq '.workspace.include = ["struo.toml"] | del(.modules) | .target |= map(select(.name == "LuftDesktop"))' |
        toml > "$root/struo.toml"
    value=$(version "$root")
    if test "$release" = true; then
        # Only public keys reach the build host; `feed` signs the payload.
        required DESKTOP_UPDATE_PUBLIC_KEY
        required DESKTOP_UPDATE_MLDSA65_PUBLIC_KEY
        stamp "$root" "$DESKTOP_UPDATE_PUBLIC_KEY" "$DESKTOP_UPDATE_MLDSA65_PUBLIC_KEY" "$fmt" >/dev/null
    else
        printf '%s\n' "$fmt" > "$root/crates/updater/src/package-kind.txt"
    fi
    export STRUO_CACHE_PROVIDER=local
    # Concurrent Struo test batches remove and recreate shared per-package
    # outputs (`.struo/out/<package>/deps-rlib-search`). Windows fails on that
    # race, so run its batches one at a time.
    jobs=
    test "$fmt" != nsis || jobs=1
    # GPUI keyboard/layout tests require debug-only bounds instrumentation.
    # Test the staged sources before switching the graph to shipping flags.
    (
        cd "$root"
        if struo test --all ${jobs:+--jobs "$jobs"}; then :; else
            status=$?
            for log in .struo/out/*/test/rust-libtest.log; do
                test -f "$log" || continue
                printf '\n--- %s ---\n' "$log"
                cat "$log"
            done
            exit "$status"
        fi
    )
    optimize_graph "$root"
    (cd "$root"; struo build "$BINARY")
    name=Luft
    test "$fmt" != nsis || name=Luft.exe
    binary=$root/.struo/out/$BINARY/$name
    test -f "$binary" && test ! -L "$binary" || fail 'Expected native Struo declared binary output'
    mkdir "$stage/bin"
    cp "$binary" "$stage/bin/$name"
    cp "$ROOT/gpui/resources/icon.png" "$stage/icon.png"
    icon "$stage/icon.png" "$stage/icon.ico"
    printf 'nsis\n' > "$stage/tuist-installation"
)

# Packages what `compile` staged. A Windows release signs here, with the
# certificate named by its thumbprint; nothing from the source tree is built.
package() (
    local stage=$1 release=$2 target fmt=appimage value payload name
    check_packager
    target=$(native_target) || exit 1
    test "$target" != windows-x86_64 || fmt=nsis
    if test "$release" = true; then
        required DESKTOP_UPDATE_PUBLIC_KEY
        required DESKTOP_UPDATE_MLDSA65_PUBLIC_KEY
    fi
    if test "$fmt" = nsis; then stage=$(cd "$stage" && pwd -W); else stage=$(cd "$stage" && pwd); fi
    value=$(version "$ROOT") || exit 1
    config "$stage" "$target" "$value" "$release"
    if test "$fmt" = appimage; then apprun; else nsis_tools; fi
    (
        while IFS= read -r name; do unset "$name"; done < <(compgen -A variable CARGO_PACKAGER_SIGN_)
        cargo-packager --config "$stage/packager.json"
    )
    shopt -s nullglob
    local packages=()
    if test "$fmt" = nsis; then packages=("$stage/packages/"*.exe); else packages=("$stage/packages/"*.AppImage); fi
    test "${#packages[@]}" = 1 || fail 'Expected exactly one native package'
    payload=${packages[0]}
    if test "$fmt" = nsis && test "$release" = true; then
        powershell -NoProfile -File "$ROOT/distribution/verify-authenticode.ps1" -Path "$payload" -Thumbprint "$DESKTOP_WINDOWS_CERTIFICATE_THUMBPRINT"
    fi
    mkdir "$stage/assets"
    cp "$payload" "$stage/assets/"
    # A release record names the keys the binary pins, so `feed` refuses to
    # sign a payload that would not trust the keys signing its feed.
    jq -n --arg version "$value" --arg target "$target" --arg fmt "$fmt" --arg payload "$(basename "$payload")" --argjson release "$release" \
      --arg key "${DESKTOP_UPDATE_PUBLIC_KEY:-}" --arg mldsa65_key "${DESKTOP_UPDATE_MLDSA65_PUBLIC_KEY:-}" \
      '{version:$version,target:$target,format:$fmt,payload:$payload,release:$release} +
       if $release then {public_key:$key,mldsa65_public_key:$mldsa65_key} else {} end' | tee "$stage/assets/$target.json"
)

feed() (
    local directory=$1 output=$2 key=$3 mldsa65_key=$4 notes=$5 temp value target fmt name path signature
    temp=$(mktemp -d)
    trap 'rm -rf "$temp"' EXIT
    jq -se 'length == 2 and ([.[].version] | unique | length == 1)' "$directory/linux-x86_64.json" "$directory/windows-x86_64.json" >/dev/null || fail 'Platform versions differ'
    value=$(jq -r .version "$directory/linux-x86_64.json")
    [[ $value =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail 'Invalid release version'
    jq -n --arg version "$value" --arg notes "$notes" '{version:$version,notes:$notes,platforms:{}}' > "$temp/feed"
    for target in linux-x86_64 windows-x86_64; do
        fmt=appimage
        test "$target" != windows-x86_64 || fmt=nsis
        jq -e --arg target "$target" --arg fmt "$fmt" '.target == $target and .format == $fmt and .release == true' "$directory/$target.json" >/dev/null || fail 'Wrong or non-release platform'
        jq -e --arg key "$key" --arg mldsa65_key "$mldsa65_key" '.public_key == $key and .mldsa65_public_key == $mldsa65_key' "$directory/$target.json" >/dev/null ||
            fail "The $target build pins different update keys"
        name=$(jq -er .payload "$directory/$target.json")
        [[ $name =~ ^[A-Za-z0-9_.-]+$ ]] && [[ $name != . && $name != .. ]] || fail 'Unsafe payload name'
        case "$fmt:$name" in appimage:*.AppImage|nsis:*.exe) ;; *) fail 'Wrong updater payload extension';; esac
        path=$directory/$name
        sign "$path" "$key"
        signature=$(cat "$path.sig")
        mldsa65_sign "$path" "$temp/payload.mldsa65" "$mldsa65_key"
        jq --arg target "$target" --arg fmt "$fmt" --arg signature "$signature" --rawfile mldsa65 "$temp/payload.mldsa65" \
          --arg url "https://github.com/tuist/tuist/releases/download/desktop@$value/$name" \
          '.platforms[$target] = {url:$url,signature:$signature,mldsa65_signature:$mldsa65,format:$fmt}' "$temp/feed" > "$temp/next"
        mv "$temp/next" "$temp/feed"
    done
    mkdir -p "$(dirname "$output")"
    cp "$temp/feed" "$output"
    sign "$output" "$key"
    mldsa65_sign "$output" "$output.mldsa65" "$mldsa65_key"
    (cd "$directory"; for path in *; do
        test -f "$path" && test "$path" != SHA256SUMS || continue
        if command -v sha256sum >/dev/null; then sha256sum "$path"; else shasum -a 256 "$path"; fi
    done) > "$temp/checksums"
    cp "$temp/checksums" "$directory/SHA256SUMS"
    printf '%s\n' "$value"
)

main() {
    local command=${1:-} output='' assets='' notes='' release=false
    test $# -gt 0 || fail 'Usage: release.sh build|compile|package --output PATH [--release] | feed --assets PATH --output PATH [--notes TEXT]'
    shift
    while test $# -gt 0; do
        case $1 in
            --output|--assets|--notes) test $# -ge 2 || fail "Missing value for $1"; case $1 in --output) output=$2;; --assets) assets=$2;; --notes) notes=$2;; esac; shift 2;;
            --release) release=true; shift;;
            *) fail "Unknown argument: $1";;
        esac
    done
    test -n "$output" || fail 'Require --output'
    case $command in
        build) compile "$output" "$release"; package "$output" "$release";;
        compile) compile "$output" "$release";;
        package) package "$output" "$release";;
        feed)
            test -n "$assets" || fail 'Require --assets'
            required DESKTOP_UPDATE_PUBLIC_KEY
            required DESKTOP_UPDATE_MLDSA65_PUBLIC_KEY
            feed "$assets" "$output" "$DESKTOP_UPDATE_PUBLIC_KEY" "$DESKTOP_UPDATE_MLDSA65_PUBLIC_KEY" "$notes";;
        *) fail 'Expected build, compile, package or feed';;
    esac
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
