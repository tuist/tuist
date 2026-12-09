#!/bin/bash
# Writes the guide for coding agents that work on this Mac, generated from what
# the image holds, and the instruction files that point agents at it.
#
#   agent-guide.sh write <guide path>   prints nothing; writes the guide
#   agent-guide.sh link <home>          writes the pointers in <home>
#   agent-guide.sh prebooted            prints the pre-booted simulators (JSON)
#
# The image build runs `write` as runner after everything else is installed,
# so the versions it lists are the ones a sandbox boots with.
set -euo pipefail

xcodes() {
  local app version build
  for app in /Applications/Xcode*.app; do
    [ -d "$app" ] && [ ! -L "$app" ] || continue
    version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist" 2>/dev/null || echo unknown)
    build=$(/usr/libexec/PlistBuddy -c 'Print :ProductBuildVersion' "$app/Contents/version.plist" 2>/dev/null || echo unknown)
    echo "- Xcode $version ($build) at \`$app\`"
  done
}

PREBOOTED=/opt/tuist/prebooted-simulators.json
RUNTIMES_LIST=/opt/tuist/simulator-runtimes.txt

# Prints, as a JSON object of runtime name to Xcode versions
# (`{"iOS 26.3": ["26.3"]}`), which Xcode's jobs see each runtime in an image
# whose claims unregister the runtimes the job's Xcode did not install
# (select-xcode.sh trim-runtimes, bundle-26), and `{}` in any other image.
runtime_xcodes() {
  [ -f "$RUNTIMES_LIST" ] || { echo '{}'; return; }
  awk '!/^#/ && NF > 1 { for (i = 2; i <= NF; i++) print $1 "\t" $i }' "$RUNTIMES_LIST" |
    jq -Rnc --argjson runtimes "$(xcrun simctl list -j runtimes)" '
      ($runtimes.runtimes | map({(.identifier): .name}) | add // {}) as $names
      | reduce (inputs | split("\t")) as [$xcode, $rt] ({};
          .[$names["com.apple.CoreSimulator.SimRuntime." + $rt] // $rt] += [$xcode])'
}

# Prints, as a JSON array of {runtime, name}, the simulators in this user's
# device set that the image build booted once (warm-simulators.sh in
# infra/macos-xcode-image): their data is about 2 GB, a never-booted device's
# about 18 MB. In an image whose claims trim runtimes, each also carries
# `xcodes`, the Xcodes whose jobs see it. The runner image release publishes it
# (build-manifest.json), and the docs render it from there ("Pre-booted
# simulators").
prebooted() {
  local devices="$HOME/Library/Developer/CoreSimulator/Devices" dir warm
  warm=$(for dir in "$devices"/*/; do
    [ -d "$dir/data" ] || continue
    if [ "$(du -sk "$dir/data" | cut -f1)" -gt 512000 ]; then basename "$dir"; fi
  done | jq -R . | jq -sc .)
  jq -nc --argjson warm "$warm" --argjson xcodes "$(runtime_xcodes)" \
    --argjson runtimes "$(xcrun simctl list -j runtimes)" \
    --argjson devices "$(xcrun simctl list -j devices available)" '
    ($runtimes.runtimes | map({(.identifier): .name}) | add // {}) as $names
    | [$devices.devices | to_entries[] | .key as $rt | .value[]
       | select(.udid | IN($warm[])) | ($names[$rt] // $rt) as $runtime
       | {runtime: $runtime, name} + (if $xcodes[$runtime] then {xcodes: $xcodes[$runtime]} else {} end)]
    | unique'
}

simulators() {
  local warm="" xcodes
  [ -f "$PREBOOTED" ] && warm=$(jq -r '.[] | "\(.runtime)|\(.name)"' "$PREBOOTED")
  xcodes=$(runtime_xcodes | jq -r 'to_entries[] | "\(.key)|\(.value | join(", "))"')
  # `-- iOS 26.5 --` headers, then one device per line; keep names only.
  xcrun simctl list devices available | WARM="$warm" XCODES="$xcodes" awk '
    BEGIN {
      m = split(ENVIRON["WARM"], w, "\n"); for (i = 1; i <= m; i++) prebooted[w[i]] = 1
      m = split(ENVIRON["XCODES"], x, "\n")
      for (i = 1; i <= m; i++) { j = index(x[i], "|"); jobs[substr(x[i], 1, j - 1)] = substr(x[i], j + 1) }
    }
    /^-- / { sub(/^-- /, ""); sub(/ --$/, ""); runtime = $0; next }
    /^    / && runtime != "" {
      name = $0; sub(/^ +/, "", name); sub(/ \([0-9A-F]+-[0-9A-F-]+\) \([^()]*\) *$/, "", name)
      if ((runtime "|" name) in prebooted) name = name " (pre-booted)"
      devices[runtime] = devices[runtime] (devices[runtime] == "" ? "" : ", ") name
      if (!(runtime in seen)) { seen[runtime] = 1; order[++n] = runtime }
    }
    END {
      for (i = 1; i <= n; i++) {
        r = order[i]
        printf "- %s%s: %s\n", r, (r in jobs ? " (CI jobs on Xcode " jobs[r] ")" : ""), devices[r]
      }
    }'
}

# Says which runtimes a CI job sees, in an image whose claims trim them.
trimmed_runtimes_note() {
  [ -f "$RUNTIMES_LIST" ] || return 0
  cat <<'NOTE'

A CI job on this image sees only the simulator runtimes its runner profile's
Xcode installed, as the list above marks: the others are unregistered when the
job starts, and switching Xcode inside the job does not bring them back. To
test on another runtime, use a runner profile with the Xcode that ships it. A
sandbox keeps every runtime.
NOTE
}

tools() {
  local tool line=""
  for tool in brew mise git git-lfs gh jq yq xcbeautify swiftlint swiftformat fastlane pod carthage xcodes ruby node python3; do
    command -v "$tool" >/dev/null 2>&1 && line="${line:+$line, }\`$tool\`"
  done
  echo "$line"
}

write() {
  local out=$1 tuist_version
  tuist_version=$(/opt/tuist/cli/bin/tuist version 2>/dev/null | tail -1)
  cat >"$out" <<EOF
# Working on this Mac

This is a Tuist macOS VM: a sandbox when an agent or a person created it, or a
CI runner that runs one job and shuts down. This guide was generated from the
image when it was built.

## The machine

- macOS $(sw_vers -productVersion) ($(sw_vers -buildVersion)), Apple silicon. You are \`runner\`, with passwordless \`sudo\`.
$(xcodes)
- The active Xcode is \`$(xcode-select -p)\`. A sandbox keeps the Xcode it booted with; another Xcode needs another sandbox.

Simulators, by runtime (\`xcrun simctl list devices available\`; boot one with
\`xcrun simctl boot "<name>"\`). Those marked pre-booted were booted once when
the image was built, so their first boot skips a new simulator's one-time setup:

$(simulators)
$(trimmed_runtimes_note)

Other tools: $(tools).

## Where the code is

- Repositories live in \`/Users/runner/work/<name>\`, a volume with its own
  quota. \`tuist sandbox sync\` mirrors a local Git worktree to
  \`/Users/runner/work/<name>\`, where \`<name>\` comes from its \`origin\`
  remote, and prints that path as \`root\`.
- **A ready snapshot**: when a sandbox is created for a repository whose
  account prepares Macs for it, it boots from that repository's snapshot for
  its Xcode. The default branch is already cloned to
  \`/Users/runner/work/<name>\`, the account's macOS setup script has run there
  (dependencies installed, project generated, the scheme built), and Xcode's
  DerivedData is warm. The first sync sends only the files that differ from that
  commit, so builds are incremental. Without a snapshot the Mac boots bare and
  \`/Users/runner/work\` is empty.
- Sync is one way: the agent edits files where it runs, and the next sync
  overwrites changes to tracked files made here. Files Git ignores, such as build
  products, stay.

## Tuist

- Tuist $tuist_version is installed. \`tuist\` runs a repository's own version
  when it pins one through mise (\`mise.toml\`, \`.tool-versions\`), installing
  it on first use, and this one otherwise. Commands started with
  \`tuist sandbox exec\` have both on \`PATH\`; in another shell, use
  \`\$HOME/.local/share/mise/shims\` and then \`/opt/tuist/cli/bin\`.
- Each command started with \`tuist sandbox exec\` gets \`TUIST_URL\`, the
  in-rack \`TUIST_CACHE_ENDPOINT\` and a short-lived \`TUIST_OIDC_TOKEN\`, so
  Tuist 4.218.0 or later signs in to the account's cache on its own. Don't
  copy Tuist credentials onto the Mac. With 4.215.0 to 4.217.x, run
  \`tuist auth login\` first in the same command.

## Driving it from another machine

An agent that runs elsewhere, such as on Linux, uses the Tuist CLI there with
\`--account <account>\`:

- \`tuist sandbox sync <id> --json\` before every command; it returns \`root\`.
- \`tuist sandbox exec <id> --cwd <root> -- '<command>'\` streams output and
  exits with the command's status. Start long builds in the background with
  output in a log file, then read the log.
- \`tuist sandbox screenshot <id> --out shot.png\` captures the booted
  simulator as a PNG on that machine (\`--screen\` for the whole screen,
  \`--device <name>\` when several simulators are booted). Boot one, install
  and launch the app first. Over the Tuist MCP server, \`list_sandbox_devices\`,
  \`boot_sandbox_device\`, \`launch_sandbox_app\`, \`open_sandbox_url\` and
  \`get_sandbox_screenshot\` (which returns the image) do the same.
- \`tuist sandbox cp <id>:<path> <local-path>\` copies other results back, such
  as an \`.xcresult\` bundle or a built app.
- Run only the builds and tests the user asked for, and delete the sandbox
  (\`tuist sandbox delete <id> --yes\`) when the task is done. An idle sandbox
  pauses, and the next command resumes it.
- A sandbox created this way lives until its \`expires_at\`
  (\`tuist sandbox show <id>\`), two hours from creation or its last resume by
  default. Then its running commands are cancelled and it is paused and
  archived, keeping its files. Before a long build, extend it with
  \`tuist sandbox extend <id> --lifetime-minutes <n>\` (at most a day).

## Builds

- Build into a known directory: \`xcodebuild ... -derivedDataPath build/dd\`,
  then \`xcrun simctl install booted build/dd/Build/Products/Debug-iphonesimulator/<App>.app\`.
- Pipe long output through \`xcbeautify\` or \`tail\`.
EOF
}

link() {
  local home=$1 pointer
  pointer="This Mac carries a guide for agents at /opt/tuist/agent-guide.md: its Xcode and simulators, where the repository is, what a ready snapshot means, and how Tuist and its cache work here. Read it before working on this machine."
  mkdir -p "$home/.claude" "$home/.codex" "$home/.config/amp"
  # Claude Code reads ~/.claude/CLAUDE.md and every CLAUDE.md above the working
  # directory, and inlines `@` imports.
  printf '%s\n\n@/opt/tuist/agent-guide.md\n' "$pointer" >"$home/.claude/CLAUDE.md"
  printf '%s\n\n@/opt/tuist/agent-guide.md\n' "$pointer" >"$home/CLAUDE.md"
  # Codex reads ~/.codex/AGENTS.md; Amp ~/.config/amp/AGENTS.md; others walk up
  # to ~/AGENTS.md.
  for file in "$home/.codex/AGENTS.md" "$home/.config/amp/AGENTS.md" "$home/AGENTS.md"; do
    printf '%s\n' "$pointer" >"$file"
  done
}

case "${1:-}" in
  write) write "$2" ;;
  link) link "$2" ;;
  prebooted) prebooted ;;
  *) echo "usage: $0 write <guide path> | link <home> | prebooted" >&2; exit 64 ;;
esac
