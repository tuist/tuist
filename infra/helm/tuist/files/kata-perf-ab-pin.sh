#!/bin/sh
# Throwaway staging experiment (do not merge). Runs on the host (host PID and
# mount namespaces). For each Kata VM whose vCPUs run in an exclusive kubelet
# CPU assignment of at least two whole cores, pins vCPU k to the first thread
# of the k-th core in that assignment, so no two vCPUs share a core. VMs on
# shared CPUs and all non-vCPU threads are left alone. A VM is checked again
# whenever its cpuset changes: QEMU starts on every CPU and moves into the
# Pod's exclusive set later.
command -v taskset >/dev/null || { echo "no taskset on the host"; exec sleep infinity; }
state=/var/lib/kubelet/cpu_manager_state
primaries() { # primaries <cpulist>: the first thread of each core in the list
  for r in $(echo "$1" | tr , ' '); do
    a=${r%-*}; b=${r#*-}; i=$a
    while [ "$i" -le "$b" ]; do
      first=$(cut -d, -f1 /sys/devices/system/cpu/cpu$i/topology/thread_siblings_list | cut -d- -f1)
      [ "$first" = "$i" ] && printf '%s ' "$i"
      i=$((i + 1))
    done
  done
}
seen=" "; pinned=" "
while :; do
  for p in $(grep -l '^CPU 0/KVM' /proc/[0-9]*/task/[0-9]*/comm 2>/dev/null | cut -d/ -f3 | sort -u); do
    t0=$(grep -l '^CPU 0/KVM' /proc/$p/task/*/comm 2>/dev/null | head -1 | cut -d/ -f5)
    cg=$(sed -n 's/^0:://p' /proc/$p/task/$t0/cgroup 2>/dev/null)
    cpus=$(cat /sys/fs/cgroup$cg/cpuset.cpus.effective 2>/dev/null) || continue
    case "$seen" in *" $p:$cpus "*) continue ;; esac
    set -- $(primaries "$cpus")
    if ! grep -q "\"cpuSet\":\"$cpus\"" $state || [ $# -lt 2 ]; then
      seen="$seen $p:$cpus "; echo "$(date -u +%T) qemu $p skip cpuset=$cpus cores=$#"; continue
    fi
    for t in /proc/$p/task/[0-9]*; do
      tid=${t##*/}; n=$(cat $t/comm 2>/dev/null) || continue
      case "$n" in "CPU "*"/KVM") ;; *) continue ;; esac
      case "$pinned" in *" $tid "*) continue ;; esac
      k=${n#CPU }; k=${k%%/KVM}; eval "want=\${$((k + 1)):-}"
      [ -n "$want" ] || continue
      taskset -pc "$want" "$tid" >/dev/null 2>&1 && pinned="$pinned$tid " && echo "$(date -u +%T) qemu $p cpuset=$cpus $n -> $want"
    done
  done
  sleep 2
done
