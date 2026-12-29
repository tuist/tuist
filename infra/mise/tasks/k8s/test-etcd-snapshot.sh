#!/usr/bin/env bash
#MISE description="Test etcd-snapshot against a local etcd: the copy verifies, and no host-network process can read the restored etcd"
# Runs etcd-snapshot.sh unchanged against a fake kubectl that runs the
# snapshot Pod's containers as local processes in this machine's network
# namespace, as hostNetwork does on the node, next to a "live" etcd that
# requires client certificates like a kubeadm member. While the Pod is Ready,
# it plays a host-network process without credentials: it tries to read a
# Secret from every TCP port the Pod's processes listen on, and through the
# restored etcd's old address. Needs curl, jq, yq, openssl and ss; downloads
# the etcd release kubeadm pins for Kubernetes 1.36 unless ETCD_BIN_DIR holds
# etcd, etcdctl and etcdutl.
set -euo pipefail
umask 077
script_dir=$(dirname "$(realpath "$0")")
etcd_version=3.6.8

if [[ -z "${ETCD_BIN_DIR:-}" ]]; then
  os=$(uname -s | tr '[:upper:]' '[:lower:]')
  arch=$(uname -m); [[ "$arch" == x86_64 ]] && arch=amd64; [[ "$arch" == aarch64 ]] && arch=arm64
  name="etcd-v$etcd_version-$os-$arch"
  ext=tar.gz; [[ "$os" == darwin ]] && ext=zip
  ETCD_BIN_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/tuist-etcd-snapshot-test/$name"
  if [[ ! -x "$ETCD_BIN_DIR/etcd" ]]; then
    dl=$(mktemp -d)
    base="https://github.com/etcd-io/etcd/releases/download/v$etcd_version"
    curl -fsSL -o "$dl/$name.$ext" "$base/$name.$ext"
    want=$(curl -fsSL "$base/SHA256SUMS" | awk -v f="$name.$ext" '$2 == f {print $1}')
    got=$( (sha256sum "$dl/$name.$ext" 2>/dev/null || shasum -a 256 "$dl/$name.$ext") | cut -d' ' -f1)
    [[ -n "$want" && "$want" == "$got" ]] || { echo "etcd download checksum mismatch" >&2; exit 1; }
    mkdir -p "$(dirname "$ETCD_BIN_DIR")"
    if [[ "$ext" == zip ]]; then unzip -q "$dl/$name.$ext" -d "$dl"; else tar -xzf "$dl/$name.$ext" -C "$dl"; fi
    rm -rf "$ETCD_BIN_DIR" && mv "$dl/$name" "$ETCD_BIN_DIR" && rm -rf "$dl"
  fi
fi
export ETCD_BIN_DIR

fixture=$(mktemp -d)
export FAKE_ROOT="$fixture"
live_pid=
cleanup() {
  [[ -f "$fixture/pod/pid" ]] && kill -TERM -- "-$(cat "$fixture/pod/pid")" 2>/dev/null || true
  [[ -n "$live_pid" ]] && kill "$live_pid" 2>/dev/null || true
  wait 2>/dev/null || true
  rm -rf "$fixture"
}
trap cleanup EXIT
mkdir -p "$fixture/bin" "$fixture/live" "$fixture/host/etc/kubernetes/pki/etcd"

# The node's etcd PKI, as kubeadm lays it out.
pki="$fixture/host/etc/kubernetes/pki/etcd"
cert() { # name cn ext [ca]
  openssl req -new -newkey rsa:2048 -nodes -keyout "$pki/$1.key" -subj "/CN=$2" -out "$fixture/$1.csr" 2>/dev/null
  openssl x509 -req -in "$fixture/$1.csr" -CA "$pki/ca.crt" -CAkey "$pki/ca.key" -CAcreateserial -days 1 \
    -extfile <(printf '%s\n' "$3") -out "$pki/$1.crt" 2>/dev/null
}
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$pki/ca.key" -subj /CN=etcd-ca -days 1 -out "$pki/ca.crt" 2>/dev/null
cert server fixture-cp $'subjectAltName=IP:127.0.0.1,DNS:localhost\nextendedKeyUsage=serverAuth,clientAuth'
cert healthcheck-client kube-etcd-healthcheck-client 'extendedKeyUsage=clientAuth'

# The live member: mTLS on 127.0.0.1:2379 like kubeadm's.
(cd "$fixture/live" && exec "$ETCD_BIN_DIR/etcd" --name=fixture-cp --data-dir=data \
  --listen-client-urls=https://127.0.0.1:2379 --advertise-client-urls=https://127.0.0.1:2379 \
  --cert-file="$pki/server.crt" --key-file="$pki/server.key" --client-cert-auth --trusted-ca-file="$pki/ca.crt" \
  --listen-peer-urls=http://127.0.0.1:2380 --initial-advertise-peer-urls=http://127.0.0.1:2380 \
  --initial-cluster=fixture-cp=http://127.0.0.1:2380 >"$fixture/live/log" 2>&1) &
live_pid=$!
live=("$ETCD_BIN_DIR/etcdctl" --endpoints=https://127.0.0.1:2379 --cacert="$pki/ca.crt" --cert="$pki/healthcheck-client.crt" --key="$pki/healthcheck-client.key")
for _ in $(seq 50); do "${live[@]}" endpoint health >/dev/null 2>&1 && break; sleep 0.2; done
"${live[@]}" put /registry/secrets/default/db-password SECRET_FIXTURE_VALUE >/dev/null
"${live[@]}" put /registry/configmaps/default/settings fixture >/dev/null
"${live[@]}" put /registry/pods/default/web fixture >/dev/null
if curl -sk --max-time 3 https://127.0.0.1:2379/v3/kv/range -d '{"key":"L3JlZ2lzdHJ5Lw==","range_end":"L3JlZ2lzdHJ5MA=="}' | grep -q kvs; then
  echo "The fixture's live member answered without a client certificate" >&2; exit 1
fi

cat >"$fixture/bin/kubectl" <<'MOCK'
#!/usr/bin/env bash
# Runs the snapshot Pod as local processes. Volumes become directories under
# $FAKE_ROOT (hostPath under host/, emptyDir under pod/vol/), and every
# container's command, probe and workingDir have their mount paths rewritten.
set -euo pipefail
F=$FAKE_ROOT P=$FAKE_ROOT/pod
export PATH="$ETCD_BIN_DIR:$PATH"
args=()
while (($#)); do case "$1" in -n) shift 2 ;; *) args+=("$1"); shift ;; esac; done
set -- "${args[@]}"

remap() { # map-file arg -> arg with a leading or "="-following mount path replaced
  local a=$1 mp loc
  while IFS=$'\t' read -r mp loc; do
    if [[ "$a" == "$mp" || "$a" == "$mp/"* ]]; then printf '%s' "$loc${a#"$mp"}"; return; fi
    if [[ "$a" == *"=$mp" || "$a" == *"=$mp/"* ]]; then printf '%s' "${a%%"=$mp"*}=$loc${a#*"=$mp"}"; return; fi
  done <"$2"
  printf '%s' "$a"
}
in_container() { # container -- command...: run it the way exec would
  local c=$1 d=$P/c/$1; shift 2
  local cmd=() a
  for a in "$@"; do cmd+=("$(remap "$a" "$d/map")"); done
  (cd "$(cat "$d/wd")" && "${cmd[@]}")
}
probe_attacker() { # a host-network process with no credentials
  local out=$F/attack who=() pids p
  if sudo -n -u nobody true 2>/dev/null; then who=(sudo -n -u nobody); fi
  : >"$out"
  pids=$(ps -eo pid=,sess= | awk -v s="$(cat "$P/pid")" '$2 == s {print $1}')
  for p in $pids; do
    ss -ltnpH 2>/dev/null | grep "pid=$p," | awk '{print $4}' | sed 's/.*://' >>"$F/ports" || true
  done
  echo "pod TCP listeners: $(sort -u "$F/ports" 2>/dev/null | tr '\n' ' ')" >>"$out"
  for port in $(sort -u "$F/ports" 2>/dev/null) 12379; do
    r=$("${who[@]}" curl -s --max-time 3 "http://127.0.0.1:$port/v3/kv/range" \
      -d '{"key":"L3JlZ2lzdHJ5L3NlY3JldHMv","range_end":"L3JlZ2lzdHJ5L3NlY3JldHMw"}' || true)
    v=$(jq -r '.kvs[]?.value | @base64d' <<<"$r" 2>/dev/null || true)
    echo "port $port as ${who[*]:-$(id -un)}: ${v:-no secret}" >>"$out"
  done
}

case "$1" in
  create)
    rm -rf "$P"; mkdir -p "$P/vol" "$P/c"
    yq -o=json >"$P/spec.json"
    [[ "$(jq -r .spec.hostNetwork "$P/spec.json")" == true ]] || { echo "fake kubectl runs only hostNetwork Pods" >&2; exit 1; }
    jq -r '.metadata.name' "$P/spec.json" >"$P/name"
    jq -c '.spec as $s | ($s.initContainers // [] | map(.init = true)) + $s.containers | .[] | . as $c
      | {name, init, cmd: .command, probe: (.readinessProbe.exec.command // null), wd: (.workingDir // null),
         map: [(.volumeMounts // [])[] | . as $m | ($s.volumes[] | select(.name == $m.name)) as $v
               | [$m.mountPath, (if $v.hostPath then env.FAKE_ROOT + "/host" + $v.hostPath.path else env.FAKE_ROOT + "/pod/vol/" + $v.name end)]]
               | sort_by(-(.[0] | length))}' "$P/spec.json" | while read -r c; do
      n=$(jq -r .name <<<"$c"); d=$P/c/$n; mkdir -p "$d" "$P/root-$n"
      jq -r '.map[] | @tsv' <<<"$c" >"$d/map"
      while IFS=$'\t' read -r _ loc; do mkdir -p "$loc"; done <"$d/map"
      jq -r .init <<<"$c" >"$d/init"
      jq -j '.cmd[] | ., "\u0000"' <<<"$c" >"$d/cmd"
      jq -j '(.probe // [])[] | ., "\u0000"' <<<"$c" >"$d/probe"
      wd=$(jq -r '.wd // empty' <<<"$c"); if [[ -n "$wd" ]]; then remap "$wd" "$d/map" >"$d/wd"; else echo "$P/root-$n" >"$d/wd"; fi
      echo "$n" >>"$P/order"
    done
    echo Pending >"$P/phase"
    setsid "$0" __run </dev/null >/dev/null 2>&1 &
    echo $! >"$P/pid" ;;
  __run)
    while read -r n; do
      mapfile -d '' cmd <"$P/c/$n/cmd"
      if [[ "$(cat "$P/c/$n/init")" == true ]]; then
        if in_container "$n" -- "${cmd[@]}" >"$P/c/$n/log" 2>&1; then echo 0 >"$P/c/$n/exit"; else echo $? >"$P/c/$n/exit"; echo Failed >"$P/phase"; exit 0; fi
        if [[ "$n" == save && -n "${FAKE_CORRUPT:-}" ]]; then
          f=$P/vol/backup/snapshot.db; printf 'corrupt' | dd of="$f" bs=1 seek=$(($(wc -c <"$f") / 2)) conv=notrunc 2>/dev/null
        fi
      else
        in_container "$n" -- "${cmd[@]}" >"$P/c/$n/log" 2>&1 &
      fi
    done <"$P/order"
    echo Running >"$P/phase"
    wait ;;
  get)
    case "$*" in
      *'-l component=etcd'*) printf etcd-fixture-cp ;;
      *'pod etcd-fixture-cp'*'nodeName'*) printf fixture-cp ;;
      *'pod etcd-fixture-cp'*'image'*) printf registry.k8s.io/etcd:3.6.8-0 ;;
      *'daemonset cilium'*) printf quay.io/cilium/cilium:fixture ;;
      *'status.phase'*)
        phase=$(cat "$P/phase"); ready=False
        if [[ "$phase" == Running ]]; then
          ready=True
          while read -r n; do
            [[ "$(cat "$P/c/$n/init")" == false && -s "$P/c/$n/probe" ]] || continue
            mapfile -d '' probe <"$P/c/$n/probe"
            in_container "$n" -- timeout 5 "${probe[@]}" >/dev/null 2>&1 || ready=False
          done <"$P/order"
        fi
        if [[ "$ready" == True && ! -e "$F/attack" ]]; then probe_attacker; fi
        printf '%s %s' "$phase" "$([[ $phase == Failed ]] || echo "$ready")" ;;
      *'containerStatuses'*) while read -r n; do echo "$n: exit $(cat "$P/c/$n/exit" 2>/dev/null || echo running)"; done <"$P/order" ;;
      *) echo "fake kubectl: unexpected get $*" >&2; exit 99 ;;
    esac ;;
  exec)
    pod=$2; shift 2; c=; [[ "$1" == -c ]] && { c=$2; shift 2; }; shift
    if [[ "$pod" == etcd-fixture-cp ]]; then
      cmd=(); for a in "$@"; do cmd+=("${a//\/etc\/kubernetes/$F/host/etc/kubernetes}"); done
      (cd "$F/live" && "${cmd[@]}")
    else
      [[ "$pod" == "$(cat "$P/name")" ]] || exit 1
      in_container "$c" -- "$@"
    fi ;;
  logs) tail -n 5 "$P/c/$4/log" 2>/dev/null || true ;;
  delete)
    [[ -f "$P/pid" ]] && kill -TERM -- "-$(cat "$P/pid")" 2>/dev/null || true
    rm -f "$P/pid" ;;
  *) echo "fake kubectl: unexpected $*" >&2; exit 99 ;;
esac
MOCK
chmod +x "$fixture/bin/kubectl"
export PATH="$fixture/bin:$PATH"

fail() { echo "FAIL: $*" >&2; cat "$fixture/console" >&2; exit 1; }
listeners() { ss -ltnH 2>/dev/null | awk '{print $4}' | grep -cE ':(12379|12380)$' || true; }

# A snapshot that verifies is copied out.
out="$fixture/snapshot.db"
bash "$script_dir/etcd-snapshot.sh" "$out" >"$fixture/console" 2>&1 || fail "etcd-snapshot failed"
grep -q "^OK: $out (sha256 " "$fixture/console" || fail "no OK line"
grep -q "Restored keys by resource: configmaps 1, pods 1, secrets 1" "$fixture/console" || fail "wrong key counts"
"$ETCD_BIN_DIR/etcdutl" snapshot status "$out" -w json | jq -e '.totalKey > 0' >/dev/null || fail "the copy is not a snapshot"
! grep -q SECRET_FIXTURE_VALUE "$fixture/console" || fail "the console printed a Secret value"

# Nothing a host-network process can reach without credentials served it.
[[ -s "$fixture/attack" ]] || fail "the attacker probe did not run while the Pod was Ready"
if grep -q SECRET_FIXTURE_VALUE "$fixture/attack"; then
  cat "$fixture/attack" >&2
  fail "a host-network process without credentials read a Secret from the restored etcd"
fi
grep -q '^pod TCP listeners: $' "$fixture/attack" || { cat "$fixture/attack" >&2; fail "the snapshot Pod listened on TCP"; }

# The Pod is gone with its listeners.
sleep 1
[[ "$(listeners)" == 0 ]] || fail "the restored etcd outlived the run"

# A snapshot whose integrity hash is wrong is refused and not copied out.
rm -f "$fixture/attack" "$fixture/ports"
out="$fixture/corrupt.db"
if FAKE_CORRUPT=1 bash "$script_dir/etcd-snapshot.sh" "$out" >"$fixture/console" 2>&1; then fail "accepted a corrupt snapshot"; fi
[[ ! -e "$out" ]] || fail "copied out a corrupt snapshot"
grep -q "restore: exit" "$fixture/console" || fail "the restore step did not refuse it"

echo "etcd-snapshot verification and restored-etcd isolation checks passed."
