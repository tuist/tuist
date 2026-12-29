#!/usr/bin/env bash
set -euo pipefail

root="$(git rev-parse --show-toplevel)"
if command -v mise >/dev/null 2>&1; then
  cliff_bin="$(mise which git-cliff 2>/dev/null || true)"
  if [[ -n "$cliff_bin" ]]; then
    export PATH="$(dirname "$cliff_bin"):$PATH"
  fi
fi
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

mkdir -p "$work/repo/mise/tasks/release" "$work/repo/pkg-a/sub" "$work/repo/pkg-b" "$work/repo/.github/workflows"
cp "$root/mise/tasks/release/check.sh" "$work/repo/mise/tasks/release/check.sh"
cp "$root/infra/helm/cliff.toml" "$work/repo/pkg-a/cliff.toml"
sed -i 's/helm@/pkg-a@/g' "$work/repo/pkg-a/cliff.toml"
cp "$root/infra/stable-egress-controller/cliff.toml" "$work/repo/pkg-b/cliff.toml"
sed -i 's/stable-egress-controller/pkg-b/g' "$work/repo/pkg-b/cliff.toml"

cat > "$work/repo/mise/tasks/release/components.json" <<'JSON'
{
  "components": [
    {
      "name": "pkg-a",
      "tag_prefix": "pkg-a@",
      "tag_regex": "^pkg-a@[0-9]+\\.[0-9]+\\.[0-9]+$",
      "cliff_config": "pkg-a/cliff.toml",
      "initial_version": "0.1.0",
      "include_paths": ["pkg-a/**/*", ".github/workflows/pkg-a*.yml"]
    },
    {
      "name": "pkg-b",
      "tag_prefix": "pkg-b@",
      "tag_regex": "^pkg-b@[0-9]+\\.[0-9]+\\.[0-9]+$",
      "cliff_config": "pkg-b/cliff.toml",
      "initial_version": "0.1.0",
      "include_paths": ["pkg-b/**/*", "shared.txt"]
    }
  ]
}
JSON

cd "$work/repo"
git init -q -b main
git config user.name "test"
git config user.email "test@example.com"

echo "v1" > pkg-a/file.txt
echo "v1" > pkg-b/file.txt
echo "v1" > shared.txt
echo "v1" > unrelated.txt
git add -A
git commit -q -m "feat(pkg-a): initial"

run_check() {
  local out="$work/out.env"
  : > "$out"
  GITHUB_OUTPUT="$out" bash "$work/repo/mise/tasks/release/check.sh" "$@" >/dev/null
  cat "$out"
}

assert_eq() {
  local label=$1 expected=$2 actual=$3
  if [[ "$expected" != "$actual" ]]; then
    echo "FAIL ($label): expected '$expected', got '$actual'" >&2
    exit 1
  fi
}

# 1. No tags yet -> initial version, should release.
out="$(run_check pkg-a)"
assert_eq "no-tag should" "pkg-a-should-release=true" "$(grep '^pkg-a-should-release=' <<< "$out")"
assert_eq "no-tag next" "pkg-a-next-version=pkg-a@0.1.0" "$(grep '^pkg-a-next-version=' <<< "$out")"

git tag pkg-a@0.1.0
git tag pkg-b@0.2.0

# 2. Unrelated commit -> neither releases.
echo "v2" > unrelated.txt
git add unrelated.txt
git commit -q -m "feat: unrelated change"
out="$(run_check pkg-a pkg-b)"
assert_eq "unrelated pkg-a" "pkg-a-should-release=false" "$(grep '^pkg-a-should-release=' <<< "$out")"
assert_eq "unrelated pkg-b" "pkg-b-should-release=false" "$(grep '^pkg-b-should-release=' <<< "$out")"
assert_eq "unrelated any" "should-release-any=false" "$(grep '^should-release-any=' <<< "$out")"

# 3. Skipped commit touching pkg-b exact file -> no release; matches raw git-cliff.
echo "v2" > shared.txt
git add shared.txt
git commit -q -m "chore(pkg-b): skip me"
out="$(run_check pkg-b)"
assert_eq "skipped pkg-b" "pkg-b-should-release=false" "$(grep '^pkg-b-should-release=' <<< "$out")"
assert_eq "skipped pkg-b next" "pkg-b-next-version=pkg-b@0.2.0" "$(grep '^pkg-b-next-version=' <<< "$out")"

# 4. Glob path match (.github/workflows/pkg-a-ci.yml) with fix -> patch bump.
echo "name: ci" > .github/workflows/pkg-a-ci.yml
git add .github/workflows/pkg-a-ci.yml
git commit -q -m "fix(pkg-a): glob path fix"
out="$(run_check pkg-a)"
assert_eq "glob fix should" "pkg-a-should-release=true" "$(grep '^pkg-a-should-release=' <<< "$out")"
assert_eq "glob fix next" "pkg-a-next-version=pkg-a@0.1.1" "$(grep '^pkg-a-next-version=' <<< "$out")"

# 5. Nested dir match with feat -> minor bump (beats earlier fix).
echo "v2" > pkg-a/sub/nested.txt
git add pkg-a/sub/nested.txt
git commit -q -m "feat(pkg-a): nested feature"
out="$(run_check pkg-a)"
assert_eq "nested feat should" "pkg-a-should-release=true" "$(grep '^pkg-a-should-release=' <<< "$out")"
assert_eq "nested feat next" "pkg-a-next-version=pkg-a@0.2.0" "$(grep '^pkg-a-next-version=' <<< "$out")"

# 6. Multi-line commit with BREAKING CHANGE footer -> major bump.
echo "v3" > pkg-b/file.txt
git add pkg-b/file.txt
git commit -q -m $'fix(pkg-b): drop old field\n\nBREAKING CHANGE: removed legacy field'
out="$(run_check pkg-b)"
assert_eq "breaking should" "pkg-b-should-release=true" "$(grep '^pkg-b-should-release=' <<< "$out")"
assert_eq "breaking next" "pkg-b-next-version=pkg-b@1.0.0" "$(grep '^pkg-b-next-version=' <<< "$out")"

# 7. Checking an older commit behind a newer tag -> no release.
git tag pkg-a@0.2.0
git checkout -q HEAD~2
out="$(run_check pkg-a)"
assert_eq "behind-tag should" "pkg-a-should-release=false" "$(grep '^pkg-a-should-release=' <<< "$out")"
assert_eq "behind-tag next" "pkg-a-next-version=pkg-a@0.2.0" "$(grep '^pkg-a-next-version=' <<< "$out")"

echo "ok - release:check fast path matches git-cliff across all cases"
