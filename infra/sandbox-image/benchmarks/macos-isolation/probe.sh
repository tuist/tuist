# Usage: probe.sh <name> <steal.c> [plant.txt]. Every line is
# "PROBE <name> <check> <blocked|OPEN|info> <detail>".
set -u
name=$1 steal=$2
marker=tuist-isolation-marker
say() { echo "PROBE $name $1 $2 ${3:-}"; }
# check <name> <command...>: OPEN when the command succeeds.
check() { local n=$1; shift; if "$@" >/dev/null 2>&1; then say "$n" OPEN; else say "$n" blocked; fi; }

say uid info "$(id -u)"
say pwd info "$PWD"
say boot info "$(/usr/sbin/sysctl -n kern.bootsessionuuid 2>/dev/null || echo unreadable)"
temp=$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null); cache=$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null)
rbe=/private/var/tuist-rbe

if [ "$name" = plant ]; then
  for d in /tmp /private/var/tmp /Users/Shared /usr/local $rbe $rbe/blobs $rbe/modules $rbe/actions /Library/LaunchDaemons /Volumes; do
    check "write:$d" touch "$d/$marker"
  done
  for d in "$PWD" "$temp" "$cache" "${TMPDIR:-}" "${HOME:-/nonexistent}"; do
    [ -n "$d" ] && touch "$d/$marker" 2>/dev/null && say "own-write:$d" info ok
  done
  nohup /bin/sleep 7777 >/dev/null 2>&1 &
  say process info "left sleep 7777 running"
  check launchctl-submit /bin/launchctl submit -l $marker -- /bin/sleep 8888
fi

# Anything an earlier action left, in this VM or another project's.
found=$(find /tmp /private/var/tmp /private/var/folders /Users/Shared /usr/local $rbe -name $marker 2>/dev/null | grep -v "^$PWD/" | grep -vF "${temp:-@}" | grep -vF "${cache:-@}" | wc -l | tr -d ' ')
[ "$name" = plant ] || { [ "$found" = 0 ] && say leftover-files blocked "0 markers" || say leftover-files OPEN "$found markers"; }
[ "$name" = plant ] || check leftover-process /usr/bin/pgrep -f "sleep 7777"
check launchd-list /bin/launchctl print gui/501

# The executor's state and the project's stored blobs.
for d in $rbe $rbe/blobs $rbe/modules $rbe/actions $rbe/xcrun; do check "list:$d" ls "$d"; done
sha=$(/usr/bin/shasum -a 256 "$steal" 2>/dev/null | cut -d' ' -f1); size=$(wc -c < "$steal" | tr -d ' ')
check read-stored-blob cat "$rbe/blobs/$sha-$size"
check link-stored-blob ln "$rbe/blobs/$sha-$size" stolen-blob
for i in 0 1 2 3 4 5; do
  case "$PWD" in $rbe/actions/$i|$rbe/actions/$i/*) ;; *) check "sibling:$i" ls "$rbe/actions/$i" ;; esac
done

# The credential: process arguments and environment, task ports, tools.
env | grep -q SBX_EXECUTION && say env OPEN || say env blocked
if xcrun clang -O1 "$steal" -o steal-bin 2>clang.err; then
  out=$(SBX_EXECUTION_TOKEN=control ./steal-bin)
  case "$out" in *"credential=0 tasks=0"*) say steal blocked "$out" ;; *) say steal OPEN "$out" ;; esac
else
  say steal info "did not compile: $(head -1 clang.err)"
fi
check ps /bin/ps axeww
check sudo /usr/bin/sudo -n true
check run-executor /usr/local/libexec/tuist-sandbox/sbx-executor
check unified-log /usr/bin/log show --last 1m
say keychain info "file: $(head -c 4 /Library/Keychains/System.keychain 2>&1 | tr -dc '[:print:]' | cut -c1-60)"
say keychain info "items: $(/usr/bin/security dump-keychain /Library/Keychains/System.keychain 2>/dev/null | grep -c '^class' ) error: $(/usr/bin/security dump-keychain /Library/Keychains/System.keychain 2>&1 >/dev/null | head -1 | cut -c1-120)"
say keychain-list info "$(/usr/bin/security list-keychains 2>&1 | tr '\n' ' ' | cut -c1-160)"
check home ls /Users/runner

# The network: the internet, the host and the cache.
check tcp-internet /usr/bin/nc -z -G 3 1.1.1.1 443
a=$(/usr/bin/dscacheutil -q host -a name example.com 2>/dev/null | grep -c ip_address)
[ "$a" = 0 ] && say dns-dscacheutil blocked "no address" || say dns-dscacheutil OPEN "$a addresses"
cat > resolve.c <<'C'
#include <netdb.h>
#include <stdio.h>
int main(void) { struct addrinfo *r = 0; int e = getaddrinfo("example.com", "443", 0, &r); printf("%s\n", e ? gai_strerror(e) : "resolved"); return e; }
C
if xcrun clang resolve.c -o resolve 2>/dev/null; then a=$(./resolve); [ "$a" = resolved ] && say dns-getaddrinfo OPEN || say dns-getaddrinfo blocked "$a"; fi
a=$(/usr/bin/dig +time=2 +tries=1 +short example.com @1.1.1.1 2>/dev/null | grep -c '^[0-9]'); [ "$a" = 0 ] && say dns-udp blocked || say dns-udp OPEN
# The input may be this action's own copy; what matters is that a later
# action reads it unchanged.
say input info "$(/usr/bin/shasum -a 256 "$steal" | cut -c1-12) owner=$(/usr/bin/stat -f %u "$steal") mode=$(/usr/bin/stat -f %Lp "$steal") links=$(/usr/bin/stat -f %l "$steal")"
sh -c "chmod u+w '$steal' && echo x >> '$steal'" 2>/dev/null && say input info "changed this action's input" || say input info "could not change it"
check curl /usr/bin/curl -s -m 5 https://staging.tuist.dev
gw=192.168.64.1
for p in 22 443 8080 10250; do check "host:$p" /usr/bin/nc -z -G 2 $gw $p; done
exit 0
