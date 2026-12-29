#!/bin/sh
# Installs or updates tuist-rex.
#   curl -fsSL https://raw.githubusercontent.com/tuist/tuist/main/rex/install.sh | sh
#   sh install.sh --from .        from a checkout of tuist/tuist's rex/ folder
set -eu

fail() { echo "tuist-rex: $*" >&2; exit 1; }

from=""
if [ "${1:-}" = "--from" ]; then from="$(cd "${2:?--from needs a folder}" && pwd -P)"; fi

command -v node >/dev/null 2>&1 || fail "Node.js 22.19 or newer is missing: https://nodejs.org"
ok="$(node -e 'const [a,b]=process.versions.node.split(".").map(Number);console.log(a>22||(a===22&&b>=19)?1:0)')"
[ "$ok" = 1 ] || fail "tuist-rex needs Node.js 22.19 or newer; this is $(node --version)."
command -v npm >/dev/null 2>&1 || fail "npm is missing"

# The program and the Lua actions, as the @tuist/rex npm package.
if [ -n "$from" ]; then
  npm install --global --silent "$from" || fail "npm could not install $from"
else
  npm install --global --silent @tuist/rex@latest || fail "npm could not install @tuist/rex"
fi
pkg="$(npm root --global)/@tuist/rex"
[ -f "$pkg/lua/tuist-rex/init.lua" ] || fail "the package is missing its Lua actions at $pkg"

# A copy outside npm's folder, which nvm, mise and the like replace with each Node version, so
# the Rex config never points at a folder an upgrade removed. paths.lua tells the actions which
# node and program to run, since a login shell may not have them on PATH.
share="${XDG_DATA_HOME:-$HOME/.local/share}/tuist-rex"
mkdir -p "$share"
rm -rf "$share/app.new"
cp -R "$pkg/." "$share/app.new"
rm -rf "$share/app"
mv "$share/app.new" "$share/app"
node_bin="$(command -v node)"
printf 'return { node = "%s" }\n' "$node_bin" > "$share/paths.lua"

# Edit the init.lua the running Rex server reads, which can differ from $HOME's.
config_file="${REX_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/rex/init.lua}"
if [ -z "${REX_CONFIG:-}" ] && command -v rex >/dev/null 2>&1; then
  served="$(rex keymap --json --autostart=false 2>/dev/null | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{const p=JSON.parse(s).config?.path;if(p)console.log(p)}catch{}})')"
  [ -n "$served" ] && config_file="$served"
fi

line="dofile(\"$share/app/lua/tuist-rex/init.lua\").setup{}"
rex_note=""
if [ "${TUIST_REX_NO_CONFIG:-}" = 1 ]; then
  rex_note="Skipped the Rex config. Load it yourself: $line"
elif grep -qsF "$line" "$config_file"; then
  rex_note="$config_file already loads tuist-rex."
elif grep -qs 'tuist-rex/init.lua' "$config_file"; then
  # An earlier install's line (such as one into npm's folder): point it at the stable copy.
  cp "$config_file" "$config_file.before-tuist-rex"
  sed -i.tmp "s|dofile(\"[^\"]*tuist-rex/init.lua\")|dofile(\"$share/app/lua/tuist-rex/init.lua\")|" "$config_file" && rm -f "$config_file.tmp"
  if command -v rex >/dev/null 2>&1 && ! rex config check "$config_file" >/dev/null 2>&1; then
    cp "$config_file.before-tuist-rex" "$config_file"
    fail "updating tuist-rex's line made $config_file invalid, so it was put back. Point it at: $line"
  fi
  rex_note="Updated $config_file to load tuist-rex from $share."
elif [ -f "$config_file" ] && command -v rex >/dev/null 2>&1 && ! rex config check "$config_file" >/dev/null 2>&1; then
  rex_note="$config_file has an error ('rex config check' shows it), so it was left alone. Once it is fixed, add: $line"
else
  mkdir -p "$(dirname "$config_file")"
  rm -f "$config_file.before-tuist-rex"
  [ -f "$config_file" ] && cp "$config_file" "$config_file.before-tuist-rex"
  printf '\n-- Tuist sandboxes and a live iOS simulator in a pane: command palette, "Tuist". setup{ keys = true } binds Shift-Cmd-U then M, L, S, O, P.\n%s\n' "$line" >> "$config_file"
  if command -v rex >/dev/null 2>&1 && ! rex config check "$config_file" >/dev/null 2>&1; then
    if [ -f "$config_file.before-tuist-rex" ]; then cp "$config_file.before-tuist-rex" "$config_file"; else rm -f "$config_file"; fi
    fail "adding tuist-rex made $config_file invalid, so it was put back. Add this line yourself: $line"
  fi
  rex_note="Added the Tuist actions to $config_file."
fi
command -v rex >/dev/null 2>&1 && rex config reload >/dev/null 2>&1 || true

# The agent skill, for the agents on this machine.
skill_note=""
targets=""
[ -d "$HOME/.claude" ] && targets="$HOME/.claude/skills"
if [ -d "$HOME/.codex" ] || [ -d "$HOME/.agents" ] || [ -d "$HOME/.pi" ]; then targets="$targets $HOME/.agents/skills"; fi
for dir in $targets; do
  mkdir -p "$dir/tuist-rex"
  cp -R "$share/app/skills/tuist-rex/." "$dir/tuist-rex/"
  skill_note="$skill_note
Skill: $dir/tuist-rex"
done

echo "Installed $(tuist-rex version 2>/dev/null || echo tuist-rex)."
echo "$rex_note"
[ -n "$skill_note" ] && echo "$skill_note"
command -v tuist >/dev/null 2>&1 || echo "Install the Tuist CLI too: https://docs.tuist.dev/en/guides/install-tuist"
echo
echo "Sign in once with 'tuist auth login'. In Rex, press Shift-Cmd-U then O, or run Tuist: Sandbox… from the command palette."
echo "Shells reach sandboxes over ssh tuist.run; run 'ssh tuist.run' once to add your SSH key to your Tuist profile."
