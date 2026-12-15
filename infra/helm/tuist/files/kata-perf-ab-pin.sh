#!/bin/sh
# Throwaway staging experiment (do not merge). Runs on the host (host PID and
# mount namespaces). Pins each Kata VM's vCPU k to the first thread of the
# k-th core in its QEMU's cpuset, and QEMU's other threads to those cores'
# sibling threads, so no two vCPUs share a core.
command -v taskset >/dev/null || { echo "no taskset on the host"; exec sleep infinity; }
plan() { # plan <pid>: prints "primaries;secondaries" for the QEMU's cpuset
  list=$(awk '/^Cpus_allowed_list/ {print $2}' /proc/$1/status 2>/dev/null) || return 1
  prim=; sec=
  for r in $(echo "$list" | tr , ' '); do
    a=${r%-*}; b=${r#*-}; i=$a
    while [ "$i" -le "$b" ]; do
      first=$(cut -d, -f1 /sys/devices/system/cpu/cpu$i/topology/thread_siblings_list | cut -d- -f1)
      if [ "$first" = "$i" ]; then prim="$prim $i"; else sec="$sec,$i"; fi
      i=$((i + 1))
    done
  done
  echo "$prim;${sec#,}"
}
pinned=" "
while :; do
  for p in $(grep -l '^CPU [0-9]*/KVM' /proc/[0-9]*/task/[0-9]*/comm 2>/dev/null | cut -d/ -f3 | sort -u); do
    pl=$(plan "$p") || continue
    set -- ${pl%;*}; sec=${pl#*;}
    for t in /proc/$p/task/[0-9]*; do
      tid=${t##*/}; n=$(cat $t/comm 2>/dev/null) || continue
      case "$n" in
        "CPU "*"/KVM") k=${n#CPU }; k=${k%%/KVM}; eval "want=\${$((k + 1)):-}" ;;
        *) want=$sec ;;
      esac
      [ -n "$want" ] || continue
      case "$pinned" in *" $tid "*) continue ;; esac
      taskset -pc "$want" "$tid" >/dev/null 2>&1 && pinned="$pinned$tid " && echo "$(date -u +%T) qemu $p $n -> $want"
    done
  done
  sleep 2
done
