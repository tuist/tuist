#!/usr/bin/env bash
set -uo pipefail

if command -v tuist-cache-volume >/dev/null 2>&1; then
  client=tuist-cache-volume
elif [ -x /__e/tuist-cache-volume ]; then
  client=/__e/tuist-cache-volume
else
  echo "This runner does not provide Tuist cache volumes; nothing to set up."
  exit 0
fi

gradle_home=${GRADLE_USER_HOME:-$HOME/.gradle}
case "$gradle_home" in
  /*) ;;
  *) gradle_home="$PWD/$gradle_home" ;;
esac

volume_key=tuist-gradle
key=${TUIST_GRADLE_CACHE_KEY:-}
if [ -n "$key" ]; then
  # Listed rather than ranged: a range can match other letters in some locales.
  case "$key" in
    *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-]*) ;;
    *) if [ "${#key}" -le 64 ]; then volume_key="tuist-gradle-$key"; fi ;;
  esac
  if [ "$volume_key" = tuist-gradle ]; then
    echo "::warning::The key input takes up to 64 letters, digits, '.', '_' or '-'; the Gradle cache uses the shared volume."
  fi
fi

arguments=(--key "$volume_key" --path "$gradle_home/caches" --path "$gradle_home/wrapper")
size=${TUIST_GRADLE_CACHE_SIZE:-}
if [ -n "$size" ]; then
  case "$("$client" -h 2>&1 || true)" in
    *-size*) arguments+=(--size "$size") ;;
    *) echo "::warning::This runner image does not support the size input yet; the Gradle cache keeps its current size." ;;
  esac
fi

status=0
"$client" "${arguments[@]}" || status=$?
if [ "$status" != 0 ]; then
  echo "::warning::Could not attach the Gradle cache (tuist-cache-volume exited $status); the job runs with an empty one."
  exit 0
fi

# Gradle drops only entries unused for seven days, so a busy repository fills the
# volume within hours and the job that reaches the top fails. From three quarters
# full, drop Gradle's local build cache, and start the caches empty if that is not
# enough. Nothing holds these files before Gradle runs.
used=$(df -Pk "$gradle_home/caches" 2>/dev/null | awk 'NR == 2 && $3 + $4 > 0 { print int($3 * 100 / ($3 + $4)) }')
if [ "${used:-0}" -ge 75 ]; then
  rm -rf "$gradle_home/caches/build-cache-1"
  used=$(df -Pk "$gradle_home/caches" 2>/dev/null | awk 'NR == 2 && $3 + $4 > 0 { print int($3 * 100 / ($3 + $4)) }')
  if [ "${used:-0}" -ge 75 ]; then
    find "$gradle_home/caches" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
    echo "::warning::The Gradle cache was nearly full, so this job starts it empty. Raise the size input if this repeats."
  else
    echo "The Gradle cache was nearly full; dropped Gradle's local build cache."
  fi
fi

mkdir -p "$gradle_home/init.d"
: >"$gradle_home/tuist-gradle-cleanup"
cat >"$gradle_home/init.d/tuist-gradle-cache.gradle" <<'GROOVY'
// Written by Tuist's Gradle cache step. Gradle cleans its user home only when
// the daemon stops, which a CI job rarely reaches, so the persisted cache would
// grow until it fills its volume. The job's first build cleans instead and drops
// entries unused for seven days; the step leaves a marker that the first build
// deletes. Later builds skip the cleanup, which walks the whole cache and would
// only find what the first one left. Gradle versions without this API keep
// their own settings.
beforeSettings { settings ->
    try {
        if (settings.gradle.parent != null) {
            return
        }
        // Look the API up first, so a Gradle without it leaves the marker to a later build.
        def cleanupType = Class.forName('org.gradle.api.cache.Cleanup', true, Settings.classLoader)
        def first = new File(settings.gradle.gradleUserHomeDir, 'tuist-gradle-cleanup').delete()
        def cleanup = cleanupType.getField(first ? 'ALWAYS' : 'DISABLED').get(null)
        settings.caches { caches ->
            caches.cleanup.set(cleanup)
            [caches.releasedWrappers, caches.snapshotWrappers, caches.downloadedResources, caches.createdResources, caches.buildCache].each {
                it.setRemoveUnusedEntriesAfterDays(7)
            }
        }
    } catch (Throwable ignored) {
    }
}
GROOVY
