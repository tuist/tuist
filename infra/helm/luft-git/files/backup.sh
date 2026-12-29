#!/bin/sh
# Backs up every repository as a Git bundle, and restores them.
#
#   backup.sh loop              back up now, then every $BACKUP_INTERVAL seconds
#   backup.sh backup            back up once
#   backup.sh list              list archives, oldest first
#   backup.sh restore <name>    restore an archive into this Enroute
#
# Bundles do not depend on the ledger disk, the bucket or Enroute's storage
# format. Runs beside Enroute because its Git listener is loopback-only.
set -eu

api=${ENROUTE_API:-http://127.0.0.1:50051}
git_url=${ENROUTE_GIT:-http://127.0.0.1:8080}
enroute=${ENROUTE_BIN:-/tools/enroute}
work=${BACKUP_WORK:-/work}
export HOME="$work" GIT_TERMINAL_PROMPT=0

# The key goes through stdin, so it never shows in a process list.
s3() {
  printf 'user = "%s:%s"\n' "$AWS_ACCESS_KEY_ID" "$AWS_SECRET_ACCESS_KEY" |
    curl --config - --aws-sigv4 "aws:amz:$BACKUP_REGION:s3" \
      --fail --silent --show-error --connect-timeout 10 --max-time 900 "$@"
}

backup() {
  rm -rf "$work/run"
  mkdir -p "$work/run/out"
  cd "$work/run"
  name=$(date -u +%Y%m%dT%H%M%SZ).tar.gz

  # key, default branch, last push; tab-separated.
  "$enroute" repo list --api "$api" >out/repos.tsv
  # What the CLI prints for none. Enroute also starts empty, and healthy, after
  # losing its disk, so this must not look like a good backup.
  if grep -qx 'no repositories' out/repos.tsv; then
    echo "nothing backed up: Enroute has no repositories" >&2
    return 1
  fi
  count=0
  while IFS="$(printf '\t')" read -r key _; do
    git clone --quiet --mirror "$git_url/$key.git" repo 2>clone.log || {
      cat clone.log >&2
      return 1
    }
    # Git cannot bundle an empty repository; repos.tsv still records it.
    if [ -n "$(git -C repo for-each-ref --count=1)" ]; then
      git -C repo bundle create --quiet "$PWD/out/$key.bundle" --all
    fi
    rm -rf repo
    count=$((count + 1))
  done <out/repos.tsv

  tar -C out -czf "$name" .
  s3 --upload-file "$name" "$BACKUP_ENDPOINT/$BACKUP_BUCKET/$name"
  echo "backup complete: $name, $count repositories, $(wc -c <"$name") bytes"
  cd "$work"
  rm -rf "$work/run"
}

list() {
  s3 "$BACKUP_ENDPOINT/$BACKUP_BUCKET?list-type=2" |
    tr '<' '\n' | sed -n 's/^Key>//p' | sort
}

restore() {
  rm -rf "$work/restore"
  mkdir -p "$work/restore/in"
  cd "$work/restore"
  s3 --output archive.tar.gz "$BACKUP_ENDPOINT/$BACKUP_BUCKET/$1"
  tar -C in -xzf archive.tar.gz

  # The keys come from the archive and become command arguments and paths. Check
  # all of them first, so a damaged or altered archive restores nothing. Enroute
  # would take a key such as --help as an option, exit 0 and create nothing.
  while IFS="$(printf '\t')" read -r key branch _; do
    case "$key" in
      '' | [!A-Za-z0-9]* | *[!A-Za-z0-9_-]*)
        echo "nothing restored: repos.tsv has an invalid repository key" >&2
        return 1
        ;;
    esac
    case "$branch" in
      refs/heads/?*) ;;
      *)
        echo "nothing restored: repos.tsv has an invalid default branch for $key" >&2
        return 1
        ;;
    esac
  done <in/repos.tsv

  failed=0
  while IFS="$(printf '\t')" read -r key branch _; do
    "$enroute" repo create "$key" --api "$api" --default-branch "$branch" >/dev/null
    if [ -f "in/$key.bundle" ]; then
      git clone --quiet --mirror "in/$key.bundle" repo
      # Without force: a repository that has moved on is refused, not rolled back.
      if ! git -C repo push --quiet "$git_url/$key.git" 'refs/*:refs/*'; then
        echo "not restored: $key" >&2
        failed=1
      fi
      rm -rf repo
    fi
  done <in/repos.tsv
  cd "$work"
  [ "$failed" = 0 ] || return 1
  echo "restore complete: $1, $(wc -l <"$work/restore/in/repos.tsv") repositories"
  rm -rf "$work/restore"
}

case "${1:-}" in
  loop)
    # Never exit on failure: a stopped container would take the whole pod out of
    # service. Waiting on background jobs lets a shutdown interrupt them.
    trap 'exit 0' TERM INT
    while :; do
      sh "$0" backup &
      wait $! || echo "backup failed" >&2
      sleep "$BACKUP_INTERVAL" &
      wait $!
    done
    ;;
  backup | list) "$1" ;;
  restore) restore "${2:?archive name}" ;;
  *)
    echo "usage: $0 loop|backup|list|restore <name>" >&2
    exit 64
    ;;
esac
