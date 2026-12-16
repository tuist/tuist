#!/usr/bin/env bash
#MISE description="Check default KVM availability, rollback and host preparation"
set -euo pipefail
root="$(git rev-parse --show-toplevel)"
chart="$root/infra/helm/tuist"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
for env in staging canary production; do
  # The KVM plugin DaemonSets ship in the unwaited runner-nodes release
  # (runnerNodes.ownRelease), so a render is both releases, as deployed.
  render() {
    local values=(-f "$chart/values-managed-common.yaml" -f "$chart/values-managed-$env.yaml" -f "$chart/values-ci.yaml")
    {
      helm template tuist "$chart" "${values[@]}" "$@" &&
        helm template tuist-runner-nodes "$root/infra/helm/runner-nodes" "${values[@]}" --set tuistRelease=tuist "$@"
    } | yq -o=json -I=0 'select(.kind != null)' | jq -s .
  }
  render > "$work/on.json"
  render --set runnersFleetLinux.nestedVirtualization.defaultEnabled=false > "$work/off.json"
  jq -e '[.[]|select(.kind == "RunnerPool" and .spec.os == "linux")] | length > 0 and all(.[]; .spec.nestedVirtualization == true and (.spec.runtimeClass | startswith("kata-qemu")))' "$work/on.json" >/dev/null
  jq -e 'all(.[]|select(.kind == "RunnerPool" and .spec.os == "linux"); .spec.nestedVirtualization != true)' "$work/off.json" >/dev/null
  jq -en --slurpfile on "$work/on.json" --slurpfile off "$work/off.json" '
    [$on[0][]|select(.kind == "RunnerPool" and .spec.os == "linux")] as $on |
    [$off[0][]|select(.kind == "RunnerPool" and .spec.os == "linux")] as $off |
    all($on[]; . as $pool | any($off[]; .metadata.name == $pool.metadata.name and .metadata.annotations["tuist.dev/runtime-class-revision"] != $pool.metadata.annotations["tuist.dev/runtime-class-revision"]))' >/dev/null
  if render --set runnersFleetLinux.nestedVirtualization.enabled=false > /dev/null 2> "$work/error"; then
    echo 'KVM default accepted without device plugin' >&2; exit 1
  fi
  # Without NRI, both the global default and explicit pool/shape opt-ins must
  # reject the pod-level-resources/device-plugin combination that panics kubelet.
  for setting in \
    'runnersFleetLinux.exclusiveCPUs.defaultEnabled=true' \
    'runnersFleetLinux.pools[0].name=test,runnersFleetLinux.pools[0].dispatchLabel=test,runnersFleetLinux.pools[0].runtimeClass=kata-qemu,runnersFleetLinux.pools[0].exclusiveCPUs=true' \
    'runnersFleetLinux.shapes[0].exclusiveCPUs=true,runnersFleetLinux.shapes[0].vcpus=2,runnersFleetLinux.shapes[0].memoryGb=8'; do
    if render --set runnersFleetLinux.nestedVirtualization.nri.enabled=false --set "$setting" > /dev/null 2> "$work/error"; then
      echo "Unsafe exclusive CPUs with nested KVM accepted: $env $setting" >&2; exit 1
    fi
    grep -q 'exclusiveCPUs cannot be combined with nestedVirtualization' "$work/error"
  done
  render --set runnersFleetLinux.nestedVirtualization.defaultEnabled=false \
    --set runnersFleetLinux.exclusiveCPUs.defaultEnabled=true \
    --set kataContainers.podFixed.memory=3584Mi > "$work/exclusive.json"
  jq -e '[.[]|select(.kind == "RunnerPool" and .spec.os == "linux" and (.spec.podCPUMilli % 2000 == 0))] |
    length > 0 and all(.[]; .spec.exclusiveCPUs == true and .spec.nestedVirtualization != true)' "$work/exclusive.json" >/dev/null
  # An exclusive Pod's cgroup is its budget plus podFixed, and the guest's
  # kernel memory and virtiofsd's page cache grow with it: at 3584Mi a full
  # 64 GiB guest was OOM-killed. Each exclusive pool runs under its own
  # RuntimeClass whose podFixed adds 4% of the budget, rounded up to 256 MiB;
  # shared-CPU Pods keep kata-qemu's. A pool with a smaller guest base
  # (kataPodFixedMemory) gets a kata-qemu-<size>-f<MiB> class with that podFixed.
  jq -e '([.[]|select(.kind == "RuntimeClass")|{key: .metadata.name, value: .overhead.podFixed.memory}]|from_entries) as $rc |
    $rc["kata-qemu"] == "3584Mi" and
    ([.[]|select(.kind == "RunnerPool" and .spec.exclusiveCPUs == true)] | length > 0 and all(.[];
      .spec.runtimeClass != "kata-qemu" and
      if (.spec.runtimeClass | test("-f[0-9]+$")) then
        (.metadata.annotations["io.katacontainers.config.hypervisor.default_memory"] != null and
          $rc[.spec.runtimeClass] == "\(.spec.runtimeClass | capture("-f(?<mib>[0-9]+)$").mib)Mi")
      else
        $rc[.spec.runtimeClass] == "\(3584 + ((((.spec.podMemoryMB * 4 / 100 | floor) + 255) / 256 | floor) * 256))Mi"
      end))' "$work/exclusive.json" >/dev/null
  # With the NRI plugin, exclusive-CPU pools keep KVM without the device plugin.
  render --set runnersFleetLinux.nestedVirtualization.nri.enabled=true \
    --set runnersFleetLinux.exclusiveCPUs.defaultEnabled=true \
    --set kataContainers.podFixed.memory=3584Mi > "$work/nri.json"
  jq -e '[.[]|select(.kind == "RunnerPool" and .spec.os == "linux" and (.spec.podCPUMilli % 2000 == 0))] |
    length > 0 and all(.[]; .spec.exclusiveCPUs == true and .spec.nestedVirtualization == true)' "$work/nri.json" >/dev/null
  jq -e '[.[]|select(.kind == "DaemonSet" and .metadata.labels["app.kubernetes.io/component"] == "kvm-nri-plugin")] | length == 1' "$work/nri.json" >/dev/null
  # An exclusive-CPU Pod's cgroup is its budget plus podFixed, and Kata's guest
  # alone is its 2 GiB base plus the budget, so 2560Mi left QEMU 512 MiB and
  # the host OOM killer stopped full 16vcpu-32gb VMs mid-job.
  if render --set runnersFleetLinux.exclusiveCPUs.defaultEnabled=true \
    --set kataContainers.podFixed.memory=2560Mi > /dev/null 2> "$work/error"; then
    echo "Exclusive CPUs accepted with a podFixed overhead the Kata guest outgrows: $env" >&2; exit 1
  fi
  grep -q 'exclusiveCPUs needs kataContainers.podFixed.memory' "$work/error"
  # An env's own render has the NRI DaemonSet exactly when it enables NRI, and
  # exclusive CPUs only alongside it.
  if yq -e '.runnersFleetLinux.nestedVirtualization.nri.enabled == true' "$chart/values-managed-$env.yaml" >/dev/null 2>&1; then
    jq -e '[.[]|select(.kind == "DaemonSet" and .metadata.labels["app.kubernetes.io/component"] == "kvm-nri-plugin")] | length == 1' "$work/on.json" >/dev/null
  else
    jq -e 'all(.[]; .kind != "DaemonSet" or .metadata.labels["app.kubernetes.io/component"] != "kvm-nri-plugin")' "$work/on.json" >/dev/null
    jq -e 'all(.[]|select(.kind == "RunnerPool" and .spec.os == "linux"); .spec.exclusiveCPUs != true)' "$work/on.json" >/dev/null
  fi
  echo "$env: every Linux pool has KVM; rollback changes the idle rollout revision."
done
yq -e '.runnersFleetLinux.nestedVirtualization.defaultEnabled == false and .runnersFleetLinux.nestedVirtualization.enabled == false' "$chart/values.yaml" >/dev/null
bash "$root/.github/scripts/runner-kvm-prepare.test.sh"
