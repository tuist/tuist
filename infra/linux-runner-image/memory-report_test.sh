#!/usr/bin/env bash
# Exercises memory-report.sh, the job-completed hook, against fixture
# /proc/vmstat, vitals low-water and dind sidecar files.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"
fixtures="$(mktemp -d)"
trap 'rm -rf "${fixtures}"' EXIT
export TUIST_RUNNER_VMSTAT="${fixtures}/vmstat"
export TUIST_RUNNER_MEMORY_LOW_FILE="${fixtures}/low"
export TUIST_RUNNER_DIND_MEMORY_FILE="${fixtures}/dind"

report() { bash ./memory-report.sh >"${fixtures}/out"; }
total=35517284 # a 16x32 runner's MemTotal, 33.9 GB

# A job that kept 4 GB free and killed nothing gets no annotation.
printf 'pgfault 1\noom_kill 0\n' >"${TUIST_RUNNER_VMSTAT}"
printf '4194304 %s\n' "${total}" >"${TUIST_RUNNER_MEMORY_LOW_FILE}"
report
test ! -s "${fixtures}/out"
echo "ok: a job with room to spare is not annotated"

# Within 5% of the VM: a warning that names how close it came.
printf '629146 %s\n' "${total}" >"${TUIST_RUNNER_MEMORY_LOW_FILE}"
report
grep -qx '::warning title=Close to the memory limit::This job came within 0.6 GB of running the runner out of memory (33.9 GB).*' "${fixtures}/out"
test "$(wc -l <"${fixtures}/out")" -eq 1
echo "ok: a job that came within 5% of the limit gets a warning"

# Just above 5%: no warning.
printf '%s %s\n' $((total / 20 + 1)) "${total}" >"${TUIST_RUNNER_MEMORY_LOW_FILE}"
report
test ! -s "${fixtures}/out"
echo "ok: the warning threshold is 5% of the VM"

# One kill the sidecar named: an error naming the process and its size.
printf 'oom_kill 1\n' >"${TUIST_RUNNER_VMSTAT}"
printf 'dind.mem.current=1 dind.oom_kill=1 oom.victim=java oom.victim.anon.kb=27262976\n' >"${TUIST_RUNNER_DIND_MEMORY_FILE}"
report
grep -qx '::error title=Out of memory::This job ran the runner out of memory, and the Linux kernel stopped java (26.0 GB) to free some. The runner has 33.9 GB of memory. To fit, lower the JVM heap .*' "${fixtures}/out"
test "$(wc -l <"${fixtures}/out")" -eq 1
echo "ok: an OOM kill is an error naming the victim"

# The victim's container, and advice that fits a process that is not a JVM.
printf 'oom.victim=node oom.victim.anon.kb=1048576 oom.victim.container=web-build oom.victim.image=node:22@sha256:ab\n' >"${TUIST_RUNNER_DIND_MEMORY_FILE}"
report
grep -q 'stopped node (1.0 GB) in container web-build (node:22@sha256:ab) to free some' "${fixtures}/out"
if grep -q 'JVM' "${fixtures}/out"; then echo "FAIL: JVM advice for node"; exit 1; fi
printf 'oom.victim=cc1plus oom.victim.anon.kb=1048576 oom.victim.container=docker-build\n' >"${TUIST_RUNNER_DIND_MEMORY_FILE}"
report
grep -q 'stopped cc1plus (1.0 GB) in a docker build step to free some' "${fixtures}/out"
echo "ok: the victim's container is named, and JVM advice is only for java"

# Several kills, no sidecar report (a pool without cache volumes).
printf 'oom_kill 3\n' >"${TUIST_RUNNER_VMSTAT}"
rm "${TUIST_RUNNER_DIND_MEMORY_FILE}"
report
grep -q 'the Linux kernel stopped 3 processes to free some' "${fixtures}/out"
printf 'oom.victim=java oom.victim.anon.kb=1048576\n' >"${TUIST_RUNNER_DIND_MEMORY_FILE}"
report
grep -q 'stopped 3 processes, the last one java (1.0 GB), to free some' "${fixtures}/out"
echo "ok: several kills are counted, with or without a named victim"

# The job can write the shared file; it must not start a workflow command or
# break the annotation onto a second line.
printf 'oom.victim=x%%0A::add-mask::y oom.victim.anon.kb=12;rm oom.victim.container=c%%0A"$(id)\n' >"${TUIST_RUNNER_DIND_MEMORY_FILE}"
report
test "$(wc -l <"${fixtures}/out")" -eq 1
grep -q 'stopped 3 processes, the last one x0Aadd-masky (0.0 GB) in container c0Aid,' "${fixtures}/out"
echo "ok: a hostile victim name stays inside the annotation"

# A container over its own memory limit: the kernel counts the kill like any
# other, but the runner did not run out of memory.
printf 'oom_kill 1\n' >"${TUIST_RUNNER_VMSTAT}"
printf 'oom.victim=tail oom.victim.anon.kb=65024 oom.victim.limit=1 oom.limit.kills=1 oom.victim.container=awf-api-proxy oom.victim.image=alpine:3.20\n' >"${TUIST_RUNNER_DIND_MEMORY_FILE}"
report
grep -qx '::error title=Container memory limit::The Linux kernel stopped tail (0.1 GB) in container awf-api-proxy (alpine:3.20) because a container reached the memory limit the job set for it. The runner itself did not run out of memory. To fit, raise that container.s memory limit .*' "${fixtures}/out"
test "$(wc -l <"${fixtures}/out")" -eq 1
echo "ok: a kill at a container's own limit does not blame the runner"

# VM-wide kills as well: the runner error counts only those, and does not name
# a victim that was killed at its container's limit.
printf 'oom_kill 3\n' >"${TUIST_RUNNER_VMSTAT}"
report
grep -qx '::error title=Out of memory::This job ran the runner out of memory, and the Linux kernel stopped 2 processes to free some\..*' "${fixtures}/out"
test "$(wc -l <"${fixtures}/out")" -eq 1
printf 'oom.victim=java oom.victim.anon.kb=1048576 oom.limit.kills=2\n' >"${TUIST_RUNNER_DIND_MEMORY_FILE}"
report
grep -q 'the Linux kernel stopped java (1.0 GB) to free some' "${fixtures}/out"
echo "ok: VM-wide kills are reported without the container-limit kills"

# Nothing readable: no annotation, and never a failing hook.
rm -f "${TUIST_RUNNER_VMSTAT}" "${TUIST_RUNNER_MEMORY_LOW_FILE}" "${TUIST_RUNNER_DIND_MEMORY_FILE}"
report
test ! -s "${fixtures}/out"
echo "ok: missing inputs report nothing and exit 0"
