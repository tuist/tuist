# Sourced by .github/workflows/golden-gate-point-releases.yml on the builder.
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# gx VM COMMAND runs COMMAND in the guest through Tart's guest agent, or over
# SSH as the vanilla admin user when the image has no agent.
gx() {
  local vm="$1"; shift
  if [ "$(cat "$WORK/$vm.transport" 2>/dev/null)" = exec ]; then
    tart exec "$vm" /bin/bash -c "$*"
  else
    expect -f "$here/ssh.exp" "$(tart ip "$vm")" "$*"
  fi
}

# reachable VM waits until a command runs in the guest.
reachable() {
  local vm="$1" i
  for i in $(seq 1 60); do
    if tart exec "$vm" true >/dev/null 2>&1; then echo exec > "$WORK/$vm.transport"; return 0; fi
    if ip=$(tart ip "$vm" 2>/dev/null) && expect -f "$here/ssh.exp" "$ip" true >/dev/null 2>&1; then echo ssh > "$WORK/$vm.transport"; return 0; fi
    sleep 10
  done
  echo "RESULT $vm: unreachable" | tee -a "$WORK/$vm.log"; return 1
}

# boot VM IMAGE clones IMAGE and runs it the way tart-kubelet runs a runner VM:
# no graphics or audio, cached root disk, a read-only env share and the cache
# volume's directory as the custom-cache share.
boot() {
  local vm="$1" image="$2"
  local provision=()
  case "$image" in
    https://*)
      # A fresh install from Apple's restore image. macOS 27's first-boot
      # provisioning (Tart 2.33+, macOS 27 host and guest) creates the
      # vanilla images' admin user with SSH, as Cirrus's
      # vanilla-golden-gate template does, so no Setup Assistant clicks.
      tart create --from-ipsw "$image" --disk-size 50 "$vm" || return 1
      provision=(--provisioning-opts "fullName=Managed via Tart,username=admin,password=admin,logsInAutomatically=true,enablesRemoteLogin=true")
      ;;
    *) tart clone "$image" "$vm" || return 1 ;;
  esac
  # Builders have 16 GB: leave half of it to the host.
  tart set "$vm" --cpu 4 --memory 4096
  mkdir -p "$WORK/share-$vm" "$WORK/env-$vm"
  cp "$here/guest.sh" "$WORK/share-$vm/guest.sh"
  tart run "$vm" ${provision[@]+"${provision[@]}"} --no-graphics --no-audio --root-disk-opts caching=cached \
    --dir "env:$WORK/env-$vm:ro" --dir "custom-cache:$WORK/share-$vm" > "$WORK/$vm.run.log" 2>&1 &
  reachable "$vm" || return 1
  gx "$vm" 'for i in $(seq 1 30); do [ -f "/Volumes/My Shared Files/custom-cache/guest.sh" ] && break; sleep 2; done; sw_vers; mount | grep -i virtio'
}

retire() { tart stop "$1" >/dev/null 2>&1; tart delete "$1" >/dev/null 2>&1; rm -rf "$WORK/share-$1" "$WORK/env-$1"; }

# update VM release|beta updates a 27.2 guest in place and waits for it to
# come back on the new release.
update() {
  local vm="$1" kind="$2" label before after i
  before=$(gx "$vm" 'sw_vers -productVersion' | tr -d '\r')
  if [ "$kind" = beta ]; then
    gx "$vm" 'printf "admin\n" | sudo -S -p "" /System/Library/PrivateFrameworks/Seeding.framework/Resources/seedutil enroll DeveloperSeed; printf "admin\n" | sudo -S -p "" /System/Library/PrivateFrameworks/Seeding.framework/Resources/seedutil current' 2>&1 | tee -a "$WORK/$vm.log"
  fi
  gx "$vm" 'softwareupdate --list 2>&1' | tee "$WORK/$vm.list"
  # A beta guest must be offered 27.3, not the 27.2.1 release update.
  if [ "$kind" = beta ]; then want='27\.3'; else want='27\.2\.1'; fi
  label=$(sed -n 's/^\* Label: \(macOS.*\)$/\1/p' "$WORK/$vm.list" | tr -d '\r' | grep -E "$want" | head -1)
  if [ -z "$label" ]; then echo "RESULT $vm: no $want update offered" | tee -a "$WORK/$vm.log"; return 1; fi
  echo "installing $label on $vm"
  gx "$vm" "printf 'admin\nadmin\n' | sudo -S -p '' softwareupdate -i '$label' -R --agree-to-license --user admin --stdinpass" 2>&1 | tail -20
  sleep 120
  for i in $(seq 1 100); do
    rm -f "$WORK/$vm.transport"
    if reachable "$vm" >/dev/null 2>&1; then
      after=$(gx "$vm" 'sw_vers -productVersion; sw_vers -buildVersion' 2>/dev/null | tr -d '\r' | paste -sd' ' -)
      case "$after" in "$before "*|"") ;; *) echo "RESULT $vm: updated $before -> $after"; return 0 ;; esac
    fi
    sleep 30
  done
  echo "RESULT $vm: update to $label did not apply" | tee -a "$WORK/$vm.log"; return 1
}

# host_prepare VM ROUND creates the host-made images FORMATS asks for in the
# VM's share before the guest's round, the way tart-kubelet creates a cache
# image (createCustomImage) for a sparseimage.
host_prepare() {
  local dir="$WORK/share-$1/x-$2" n
  mkdir -p "$dir"
  for n in 1 2 3; do
    case " ${FORMATS:-} " in *" sparse-host "*)
      hdiutil create -sectors $((100 * 1024 * 1024 * 1024 / 512)) -fs APFS -volname TuistCustomCache -type SPARSE -quiet "$dir/sparse-host-$n.sparseimage" ;; esac
    case " ${FORMATS:-} " in *" udrw-host "*)
      hdiutil create -size 4g -fs APFS -volname TuistCustomCache -type UDIF -quiet "$dir/udrw-host-$n.dmg" ;; esac
  done
}

# host_check VM ROUND attaches, read-only on the host, every image the guest
# left on its share in ROUND and checks the files against the guest's source
# checksums: whether the image file itself holds the data, independent of the
# guest's view. Deletes the images after.
host_check() {
  local vm="$1" round="$2" dir="$WORK/share-$1/x-$2" m="$WORK/hc-$1" f k d bad
  mkdir -p "$m"
  for f in "$dir"/*.sparseimage "$dir"/*.dmg; do
    [ -e "$f" ] || continue
    k=$(basename "$f"); k=${k%.*}
    echo "TIMING [$vm host] $round | $k file size=$(( $(stat -f %z "$f") / 1048576 ))MB allocated=$(( $(du -k "$f" | cut -f1) / 1024 ))MB"
    if perl -e 'alarm 120; exec @ARGV' hdiutil attach "$f" -readonly -noverify -owners off -nobrowse -mountpoint "$m" -quiet; then
      for d in cp pc; do
        bad=$(cd "$m/$d" 2>/dev/null && shasum -a 256 -c "$dir/src.sum" 2>/dev/null | grep -vc ': OK$' || echo missing)
        echo "RESULT [$vm host] $round | $k on host | $d: bad=$bad of 400"
      done
      hdiutil detach "$m" -force -quiet
    else
      echo "RESULT [$vm host] $round | $k on host: attach failed"
    fi
    rm -f "$f"
  done
  for f in "$dir"/one-*.bin; do
    [ -e "$f" ] || continue
    bad=$(perl -MDigest::SHA=sha256_hex -e 'open(F, "<", $ARGV[0]) or exit 1; binmode F; my $i = 0; while (read(F, my $b, 262144)) { print "$i ", sha256_hex($b), "\n"; $i++ }' "$f" | diff "$dir/one-ref.txt" - | grep -c '^>')
    echo "RESULT [$vm host] $round | $(basename "$f" .bin) plain file on host: bad=$bad of 1024 chunks"
    rm -f "$f"
  done
  rm -rf "$dir"
}

# pair A B runs the guest check in both VMs at once, twice: idle, then with
# each guest under its own memory pressure (guest.sh). Host-side
# memory_pressure got the job's step killed on a 16 GB builder.
# An optional third argument tags a repeat, so repeats keep their own logs.
pair() {
  local a="$1" b="$2" rep="${3:-}" round tag deadline
  for tag in idle pressure; do
    round="$tag${rep:+-$rep}"
    host_prepare "$a" "$round"; host_prepare "$b" "$round"
    gx "$a" "bash '/Volumes/My Shared Files/custom-cache/guest.sh' $round '${FORMATS:-sparse}'" > "$WORK/$a-$b-$round-a.log" 2>&1 &
    local ja=$!
    gx "$b" "bash '/Volumes/My Shared Files/custom-cache/guest.sh' $round '${FORMATS:-sparse}'" > "$WORK/$a-$b-$round-b.log" 2>&1 &
    local jb=$!
    # A guest stuck in a read on the share never returns: give a round 20
    # minutes, report what both guests printed, and stop the repeats.
    deadline=$((SECONDS + 1200))
    while kill -0 "$ja" 2>/dev/null || kill -0 "$jb" 2>/dev/null; do
      if [ "$SECONDS" -ge "$deadline" ]; then
        pkill -P "$ja"; pkill -P "$jb"; kill "$ja" "$jb" 2>/dev/null
        sed -E "s/^(RESULT|TIMING) /\1 [$a with $b] /" "$WORK/$a-$b-$round-a.log" | grep -E '^(RESULT|TIMING)' > "$WORK/$a-$b-$round.log"
        sed -E "s/^(RESULT|TIMING) /\1 [$b with $a] /" "$WORK/$a-$b-$round-b.log" | grep -E '^(RESULT|TIMING)' >> "$WORK/$a-$b-$round.log"
        echo "RESULT [$a with $b] $round: round timed out; last guest lines: $(tail -2 "$WORK/$a-$b-$round-a.log" | tr '\n' ' ') / $(tail -2 "$WORK/$a-$b-$round-b.log" | tr '\n' ' ')" >> "$WORK/$a-$b-$round.log"
        cat "$WORK/$a-$b-$round.log"
        return 1
      fi
      sleep 10
    done
    sed -E "s/^(RESULT|TIMING) /\1 [$a with $b] /" "$WORK/$a-$b-$round-a.log" | grep -E '^(RESULT|TIMING)' > "$WORK/$a-$b-$round.log"
    sed -E "s/^(RESULT|TIMING) /\1 [$b with $a] /" "$WORK/$a-$b-$round-b.log" | grep -E '^(RESULT|TIMING)' >> "$WORK/$a-$b-$round.log"
    host_check "$a" "$round" >> "$WORK/$a-$b-$round.log"
    host_check "$b" "$round" >> "$WORK/$a-$b-$round.log"
    cat "$WORK/$a-$b-$round.log"
  done
}
