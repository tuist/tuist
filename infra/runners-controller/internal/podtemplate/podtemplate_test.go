package podtemplate

import (
	"maps"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"testing"

	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/labels"

	tuistv1 "github.com/tuist/tuist/infra/runners-controller/api/v1alpha1"
	"github.com/tuist/tuist/infra/runners-controller/internal/kvmnri"
)

const testDindImage = "docker:28-dind"

func basePool(os string) *tuistv1.RunnerPool {
	spec := tuistv1.RunnerPoolSpec{
		OS:            os,
		Image:         "ghcr.io/tuist/tuist-runner:test",
		FleetSelector: "fleet-x",
		DispatchLabel: "tuist-test",
		PodCPUMilli:   4000,
		PodMemoryMB:   16384,
	}
	// Linux pools get the privileged dind sidecar, which Build
	// only permits under the kata-qemu microVM boundary.
	if os == "linux" {
		spec.RuntimeClass = "kata-qemu"
	}
	return &tuistv1.RunnerPool{
		ObjectMeta: metav1.ObjectMeta{Name: "pool-1", Namespace: "tuist-runners"},
		Spec:       spec,
	}
}

func build(t *testing.T, p *tuistv1.RunnerPool) *corev1.Pod {
	t.Helper()
	pod, err := Build(p, "pod-name", "sa-name", "http://dispatch", "http://internal-dispatch", testDindImage, "", "", "", "", "")
	if err != nil {
		t.Fatalf("Build returned error: %v", err)
	}
	return pod
}

func TestBuild_MacOSScheduling(t *testing.T) {
	pod := build(t, basePool(""))

	if got, want := pod.Spec.NodeSelector["kubernetes.io/os"], "darwin"; got != want {
		t.Errorf("nodeSelector os = %q, want %q", got, want)
	}
	if got, want := pod.Spec.NodeSelector["tuist.dev/runtime"], "tart"; got != want {
		t.Errorf("nodeSelector runtime = %q, want %q", got, want)
	}
	if got, want := pod.Spec.NodeSelector["tuist.dev/fleet"], "fleet-x"; got != want {
		t.Errorf("nodeSelector fleet = %q, want %q", got, want)
	}
	if len(pod.Spec.Tolerations) != 2 || pod.Spec.Tolerations[0].Key != "tuist.dev/macos" {
		t.Errorf("Tolerations = %+v, want tuist.dev/macos plus the reservation toleration", pod.Spec.Tolerations)
	}
	assertReservationToleration(t, pod, "pool-1")
}

func TestBuild_MacOSGoldenAffinity(t *testing.T) {
	p := basePool("")
	pod := build(t, p)

	aff := pod.Spec.Affinity
	if aff == nil || aff.NodeAffinity == nil {
		t.Fatal("macOS pod is missing golden node affinity")
	}
	terms := aff.NodeAffinity.PreferredDuringSchedulingIgnoredDuringExecution
	if len(terms) != 2 {
		t.Fatalf("preferred terms = %d, want the golden and session-free ones", len(terms))
	}
	exprs := terms[0].Preference.MatchExpressions
	if len(exprs) != 1 {
		t.Fatalf("match expressions = %d, want 1", len(exprs))
	}
	if got, want := exprs[0].Key, GoldenNodeAffinityKey(p.Spec.Image); got != want {
		t.Fatalf("affinity key = %q, want %q", got, want)
	}
	if exprs[0].Operator != corev1.NodeSelectorOpExists {
		t.Fatalf("affinity operator = %q, want Exists", exprs[0].Operator)
	}
	// A CI job avoids hosts whose sandbox sessions can resume only there.
	if exprs := terms[1].Preference.MatchExpressions; len(exprs) != 1 || exprs[0].Key != MacosSandboxSessionsLabel || exprs[0].Operator != corev1.NodeSelectorOpDoesNotExist {
		t.Fatalf("second preference = %+v, want %s DoesNotExist", terms[1].Preference, MacosSandboxSessionsLabel)
	}
	// Soft, not required: a Pod must still schedule onto a cold host when
	// no warm one is free.
	if aff.NodeAffinity.RequiredDuringSchedulingIgnoredDuringExecution != nil {
		t.Fatal("golden affinity must be preferred, never required")
	}
}

func TestBuild_LinuxHasNoGoldenAffinity(t *testing.T) {
	pod := build(t, basePool("linux"))
	if prefs := pod.Spec.Affinity.NodeAffinity.PreferredDuringSchedulingIgnoredDuringExecution; len(prefs) != 0 {
		t.Fatalf("linux pod got node preferences %+v, want none (no golden-base concept)", prefs)
	}
}

// Pins the golden Node-label key to the exact value tart-kubelet derives for
// the same image (asserted on the other side in podagent's TestGoldenNodeLabel).
// The two live in separate Go modules; this shared literal is the contract.
func TestGoldenNodeAffinityKey_MatchesTartKubelet(t *testing.T) {
	img := "ghcr.io/tuist/tuist-runner@sha256:" + strings.Repeat("a", 64)
	const wantKey = "tuist.dev/golden-9c8af651fdf30b10"
	if got := GoldenNodeAffinityKey(img); got != wantKey {
		t.Fatalf("GoldenNodeAffinityKey = %q, want %q", got, wantKey)
	}
}

func TestBuild_LinuxScheduling(t *testing.T) {
	pod := build(t, basePool("linux"))
	// Linux pools must use the in-cluster URL — the public path
	// hits Hetzner Cloud LB hairpin and silently times out. The poll
	// loop (and therefore the dispatch URL) lives on the poller init
	// container after the credential split, not the runner.
	poller := initContainerByName(t, pod, "poller")
	if got := envValue(poller.Env, "TUIST_RUNNER_DISPATCH_URL"); got != "http://internal-dispatch" {
		t.Errorf("Linux dispatch URL = %q, want http://internal-dispatch", got)
	}

	if got, want := pod.Spec.NodeSelector["kubernetes.io/os"], "linux"; got != want {
		t.Errorf("nodeSelector os = %q, want %q", got, want)
	}
	if got, want := pod.Spec.NodeSelector["kubernetes.io/arch"], "amd64"; got != want {
		t.Errorf("nodeSelector arch = %q, want %q", got, want)
	}
	if got, want := pod.Spec.NodeSelector["node.cluster.x-k8s.io/pool"], "fleet-x"; got != want {
		t.Errorf("nodeSelector pool = %q, want %q", got, want)
	}
	if _, present := pod.Spec.NodeSelector["tuist.dev/fleet"]; present {
		t.Errorf("nodeSelector should NOT carry tuist.dev/fleet on Linux pools (that's the macOS-only key)")
	}
	if _, present := pod.Spec.NodeSelector["tuist.dev/runtime"]; present {
		t.Errorf("nodeSelector should NOT carry tuist.dev/runtime on Linux pools")
	}
	if len(pod.Spec.Tolerations) != 3 {
		t.Fatalf("Tolerations = %+v, want the bare-metal runner-tier plus the reservation and floor tolerations", pod.Spec.Tolerations)
	}
	if floor := pod.Spec.Tolerations[2]; floor.Key != FloorTaintKey || floor.Value != ReservationValue(basePool("linux").Name) || floor.Effect != "NoSchedule" {
		t.Errorf("floor Toleration = %+v, want %s=%s:NoSchedule for the pool alone", floor, FloorTaintKey, ReservationValue(basePool("linux").Name))
	}
	tol := pod.Spec.Tolerations[0]
	if tol.Key != "tuist.dev/runner-tier" || tol.Value != "bare-metal" || tol.Effect != "NoSchedule" {
		t.Errorf("Toleration = %+v, want {Key:tuist.dev/runner-tier Value:bare-metal Effect:NoSchedule}", tol)
	}
	assertReservationToleration(t, pod, "pool-1")
}

func TestBuild_LinuxMetricsSidecar(t *testing.T) {
	pod := build(t, basePool("linux"))
	m := initContainerByName(t, pod, "metrics")

	// Native sidecar so it runs alongside the job and kubelet stops it
	// when the runner exits.
	if m.RestartPolicy == nil || *m.RestartPolicy != corev1.ContainerRestartPolicyAlways {
		t.Errorf("metrics sidecar RestartPolicy = %v, want Always", m.RestartPolicy)
	}
	if len(m.Command) == 0 || !strings.Contains(m.Command[0], "metrics-sampler.sh") {
		t.Errorf("metrics command = %v, want metrics-sampler.sh", m.Command)
	}
	// Holds the dispatch token (it POSTs authenticated) like the poller,
	// and reads the JIT emptyDir (to gate on a claim + df the disk).
	if !hasVolumeMount(m.VolumeMounts, corev1.VolumeMount{Name: "tuist-runner-token", MountPath: "/var/run/secrets/tuist-runner"}) {
		t.Errorf("metrics sidecar missing tuist-runner-token mount; got %+v", m.VolumeMounts)
	}
	if !hasVolumeMount(m.VolumeMounts, corev1.VolumeMount{Name: "tuist-runner-jit", MountPath: jitMountPath}) {
		t.Errorf("metrics sidecar missing tuist-runner-jit mount; got %+v", m.VolumeMounts)
	}
	// Carries the dispatch env (the in-cluster URL is the metrics base)
	// and the JIT path it waits on before sampling.
	if got := envValue(m.Env, "TUIST_RUNNER_DISPATCH_URL"); got != "http://internal-dispatch" {
		t.Errorf("metrics DISPATCH_URL = %q, want http://internal-dispatch", got)
	}
	if got := envValue(m.Env, "TUIST_RUNNER_JIT_PATH"); got != jitFilePath {
		t.Errorf("metrics JIT_PATH = %q, want %q", got, jitFilePath)
	}
}

func TestBuild_LinuxTokenHoldersRunTheSidecarImage(t *testing.T) {
	const sidecar = "ghcr.io/tuist/tuist-linux-runner:test-sidecar"
	pool := basePool("linux")
	pool.Spec.Image = "ghcr.io/acme/custom:1"
	pod, err := Build(pool, "pod-name", "sa-name", "http://dispatch", "http://internal-dispatch", testDindImage, sidecar, "", "", "", "")
	if err != nil {
		t.Fatalf("Build returned error: %v", err)
	}
	// The job's image may be a customer's, so no container that can read
	// the dispatch token may run it.
	holders := 0
	for _, c := range append(append([]corev1.Container{}, pod.Spec.InitContainers...), pod.Spec.Containers...) {
		for _, m := range c.VolumeMounts {
			if m.Name != "tuist-runner-token" {
				continue
			}
			holders++
			if c.Image != sidecar {
				t.Errorf("%s mounts the dispatch token with image %q, want %q", c.Name, c.Image, sidecar)
			}
		}
	}
	if holders != 3 {
		t.Errorf("containers mounting the dispatch token = %d, want 3 (poller, metrics, shell)", holders)
	}
	// The job and the externals it ships keep the pool's image.
	if got := pod.Spec.Containers[0].Image; got != pool.Spec.Image {
		t.Errorf("runner image = %q, want %q", got, pool.Spec.Image)
	}
	if got := initContainerByName(t, pod, "dind-externals").Image; got != pool.Spec.Image {
		t.Errorf("dind-externals image = %q, want %q", got, pool.Spec.Image)
	}
	// Without a sidecar image every container keeps the pool's image.
	if got := initContainerByName(t, build(t, pool), "poller").Image; got != pool.Spec.Image {
		t.Errorf("poller image without a sidecar image = %q, want %q", got, pool.Spec.Image)
	}
}

func TestWithDispatchTLS_MovesOnlyTheTokenHoldersToTLS(t *testing.T) {
	const tlsURL = "https://server.tuist.svc.cluster.local/api/internal/runners/dispatch"
	pod := build(t, basePool("linux"))
	WithDispatchTLS(pod, tlsURL, "tuist-tuist-server-internal-ca")

	for _, name := range []string{"poller", "metrics", "shell"} {
		c := initContainerByName(t, pod, name)
		if got := envValue(c.Env, "TUIST_RUNNER_DISPATCH_TLS_URL"); got != tlsURL {
			t.Errorf("%s TLS URL = %q, want %q", name, got, tlsURL)
		}
		// The plaintext URL stays: it names the report URL the job receives.
		if got := envValue(c.Env, "TUIST_RUNNER_DISPATCH_URL"); got != "http://internal-dispatch" {
			t.Errorf("%s dispatch URL = %q, want the plaintext one", name, got)
		}
		if got := envValue(c.Env, "TUIST_RUNNER_DISPATCH_CA_FILE"); got != DispatchCAMountPath+"/ca.crt" {
			t.Errorf("%s CA file = %q", name, got)
		}
		// curl would take an unhashed SSL_CERT_DIR as its only CA path.
		if got, want := envValue(c.Env, "SSL_CERT_DIR"), map[bool]string{true: DispatchCAMountPath}[name == "shell"]; got != want {
			t.Errorf("%s SSL_CERT_DIR = %q, want %q", name, got, want)
		}
		mounted := false
		for _, m := range c.VolumeMounts {
			mounted = mounted || (m.MountPath == DispatchCAMountPath && m.ReadOnly)
		}
		if !mounted {
			t.Errorf("%s does not mount the CA read-only at %s", name, DispatchCAMountPath)
		}
	}
	// The job's container never sees the TLS URL or the CA.
	runner := pod.Spec.Containers[0]
	if envValue(runner.Env, "TUIST_RUNNER_DISPATCH_TLS_URL") != "" || envValue(runner.Env, "TUIST_RUNNER_DISPATCH_CA_FILE") != "" {
		t.Errorf("runner container got the dispatch TLS env: %v", runner.Env)
	}
	cas := 0
	for _, v := range pod.Spec.Volumes {
		if v.ConfigMap != nil && v.ConfigMap.Name == "tuist-tuist-server-internal-ca" {
			cas++
		}
	}
	if cas != 1 {
		t.Errorf("CA ConfigMap volumes = %d, want 1", cas)
	}

	// macOS Pods have none of these sidecars, and an empty URL (the switch
	// off) changes nothing.
	mac := build(t, basePool("macos"))
	before := len(mac.Spec.Volumes)
	WithDispatchTLS(mac, tlsURL, "tuist-tuist-server-internal-ca")
	if len(mac.Spec.Volumes) != before {
		t.Errorf("macOS Pod got a CA volume")
	}
	off := build(t, basePool("linux"))
	WithDispatchTLS(off, "", "tuist-tuist-server-internal-ca")
	if envValue(initContainerByName(t, off, "poller").Env, "TUIST_RUNNER_DISPATCH_TLS_URL") != "" {
		t.Errorf("empty TLS URL still moved the poller")
	}
}

func TestBuild_LinuxAgentImageKeepsTuistBinariesOutOfTheJobImage(t *testing.T) {
	const sidecar = "ghcr.io/tuist/tuist-linux-runner:test-sidecar"
	const agent = "ghcr.io/tuist/tuist-linux-runner:test-agent"
	for _, mode := range []string{"plain", "cache-volumes", "docker-cache"} {
		t.Run(mode, func(t *testing.T) {
			pool := basePool("linux")
			pool.Spec.Image = "ghcr.io/acme/custom:1"
			pool.Spec.AgentImage = agent
			if mode != "plain" {
				pool.Spec.CacheVolumeRoot = "/var/lib/cache"
				pool.Spec.CacheVolumeURL = "http://agent:8090"
			}
			pool.Spec.DockerCache = mode == "docker-cache"
			pod, err := Build(pool, "pod-name", "sa-name", "http://dispatch", "http://internal-dispatch", testDindImage, sidecar, "", "", "", "")
			if err != nil {
				t.Fatalf("Build returned error: %v", err)
			}
			// Only the job runs the customer's image: dind runs the externals as
			// root, so they must come from the agent bundle.
			for _, c := range append(append([]corev1.Container{}, pod.Spec.InitContainers...), pod.Spec.Containers...) {
				if (c.Image == pool.Spec.Image) != (c.Name == "runner") {
					t.Errorf("%s runs image %q", c.Name, c.Image)
				}
			}
			copier := initContainerByName(t, pod, "agent")
			if copier.Image != agent || pod.Spec.InitContainers[0].Name != "agent" {
				t.Errorf("agent copy = %q at index of %q, want %q first", copier.Image, pod.Spec.InitContainers[0].Name, agent)
			}
			// A native sidecar, so dockerd starts while it copies.
			if copier.RestartPolicy == nil || *copier.RestartPolicy != corev1.ContainerRestartPolicyAlways || copier.StartupProbe != nil {
				t.Errorf("agent copy blocks the containers after it: restartPolicy %v, startupProbe %v", copier.RestartPolicy, copier.StartupProbe)
			}
			staging := initContainerByName(t, pod, "dind-externals")
			if staging.Image != agent || !strings.Contains(staging.Args[0], "test -d /opt/tuist-agent/actions-runner/externals;") {
				t.Errorf("dind-externals = %q %q, want the agent's externals", staging.Image, staging.Args[0])
			}
			const runnerExternals = "/opt/tuist/actions-runner/externals"
			dind := initContainerByName(t, pod, "dind")
			if !hasMount(dind.VolumeMounts, "dind-externals", runnerExternals) {
				t.Errorf("dind mounts %v, want dind-externals at the runner's %s", dind.VolumeMounts, runnerExternals)
			}
			if mode != "plain" && (!strings.Contains(dind.Args[0], runnerExternals+"/tuist-cache-volume") || strings.Contains(dind.Args[0], externalsPath)) {
				t.Errorf("dind command %q, want the cache client from %s", dind.Args[0], runnerExternals)
			}
			runner := pod.Spec.Containers[0]
			if got := strings.Join(runner.Command, " "); !strings.Contains(got, "exec /opt/tuist/bin/run-job.sh") || !strings.Contains(got, "/opt/tuist/bin/runner-shell-agent &") {
				t.Errorf("runner command = %q, want the agent's run-job.sh", got)
			}
			if !hasMount(runner.VolumeMounts, "tuist-agent", "/opt/tuist") || envValue(runner.Env, "TUIST_AGENT_ROOT") != "/opt/tuist" {
				t.Errorf("runner mounts %v env %v, want the agent at /opt/tuist", runner.VolumeMounts, runner.Env)
			}
			// The bundle's copy leaves the externals out, so the runner needs
			// dind's, which the job must not be able to change.
			if !hasVolumeMount(runner.VolumeMounts, corev1.VolumeMount{Name: "dind-externals", MountPath: runnerExternals, ReadOnly: true}) {
				t.Errorf("runner mounts %v, want dind-externals read-only at %s", runner.VolumeMounts, runnerExternals)
			}
			if pod.Annotations[AgentImageAnnotation] != agent {
				t.Errorf("agent image annotation = %q", pod.Annotations[AgentImageAnnotation])
			}
		})
	}

	// Without the separate sidecar image the token holders would run the job
	// image, and macOS has no such split: both refuse.
	pool := basePool("linux")
	pool.Spec.AgentImage = agent
	if _, err := Build(pool, "pod-name", "sa-name", "http://dispatch", "http://internal-dispatch", testDindImage, "", "", "", "", ""); err == nil {
		t.Error("Build accepted agentImage without a sidecar image")
	}
	mac := basePool("darwin")
	mac.Spec.AgentImage = agent
	if _, err := Build(mac, "pod-name", "sa-name", "http://dispatch", "", "", sidecar, "", "", "", ""); err == nil {
		t.Error("Build accepted agentImage on macOS")
	}
	// A pool without one runs the job image's own agent, unannotated.
	plain := build(t, basePool("linux"))
	if _, ok := plain.Annotations[AgentImageAnnotation]; ok || strings.Contains(strings.Join(plain.Spec.Containers[0].Command, " "), "/opt/tuist") {
		t.Error("a pool without agentImage got the agent")
	}
}

func TestBuild_LinuxAgentStagingGatesThePoller(t *testing.T) {
	pool := basePool("linux")
	pool.Spec.AgentImage = "agent"
	for name, dind := range map[string]string{"dind": testDindImage, "no dind": ""} {
		t.Run(name, func(t *testing.T) {
			pod, err := Build(pool, "pod-name", "sa-name", "http://dispatch", "http://internal-dispatch", dind, "sidecar", "", "", "", "")
			if err != nil {
				t.Fatal(err)
			}
			dir := t.TempDir()
			source, stage, externals := filepath.Join(dir, "source"), filepath.Join(dir, "stage"), filepath.Join(dir, "externals")
			write := func(path string, mode os.FileMode) {
				t.Helper()
				if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
					t.Fatal(err)
				}
				if err := os.WriteFile(path, []byte("x"), mode); err != nil {
					t.Fatal(err)
				}
			}
			for _, file := range []string{"bin/run-job.sh", "share/ca.crt", "state/keep", "actions-runner/run.sh", "actions-runner/.hidden", "actions-runner/bin/Runner.Listener", "actions-runner/externals/node24/bin/node"} {
				write(filepath.Join(source, file), 0o755)
			}
			write(filepath.Join(externals, externalsStagedMarker), 0o644)
			write(filepath.Join(dir, "dispatch-poll.sh"), 0o755)
			if err := os.WriteFile(filepath.Join(dir, "dispatch-poll.sh"), []byte("#!/bin/sh\necho polling\n"), 0o755); err != nil {
				t.Fatal(err)
			}
			if err := os.MkdirAll(stage, 0o755); err != nil {
				t.Fatal(err)
			}
			run := func(command string) (string, error) {
				command = strings.NewReplacer(
					agentImageRoot, source, agentStagePath, stage, externalsStagePath, externals,
					"/usr/local/bin/dispatch-poll.sh", filepath.Join(dir, "dispatch-poll.sh"),
					"-ge "+strconv.Itoa(externalsStageTimeoutTicks), "-ge 1",
					"chown -R 1000:1000", "ls -d",
				).Replace(command)
				out, err := exec.Command("sh", "-c", command).CombinedOutput()
				return string(out), err
			}
			wait := initContainerByName(t, pod, "poller").Command[2]
			if out, err := run(wait); err == nil || strings.Contains(out, "polling") {
				t.Fatalf("poller polled before the agent was staged: %v, %s", err, out)
			}
			copyOnly, _, ok := strings.Cut(initContainerByName(t, pod, "agent").Args[0], "; trap ")
			if !ok {
				t.Fatal("agent args do not end by idling")
			}
			if out, err := run(copyOnly); err != nil {
				t.Fatalf("staging failed: %v, %s", err, out)
			}
			for _, file := range []string{"bin/run-job.sh", "share/ca.crt", "state/keep", "actions-runner/run.sh", "actions-runner/.hidden", "actions-runner/bin/Runner.Listener", "actions-runner/externals"} {
				if _, err := os.Stat(filepath.Join(stage, file)); err != nil {
					t.Errorf("staged agent misses %s: %v", file, err)
				}
			}
			// Without dind nothing else brings the externals.
			_, err = os.Stat(filepath.Join(stage, "actions-runner/externals/node24/bin/node"))
			if (err == nil) != (dind == "") {
				t.Errorf("externals in the agent copy: %v", err)
			}
			if out, err := run(wait); err != nil || !strings.Contains(out, "polling") {
				t.Fatalf("poller did not start after staging: %v, %s", err, out)
			}
			// A restarted sidecar leaves files a job may be running alone.
			if err := os.Remove(filepath.Join(stage, "bin/run-job.sh")); err != nil {
				t.Fatal(err)
			}
			if out, err := run(copyOnly); err != nil {
				t.Fatalf("restart failed: %v, %s", err, out)
			}
			if _, err := os.Stat(filepath.Join(stage, "bin/run-job.sh")); !os.IsNotExist(err) {
				t.Errorf("restart copied over a finished agent: %v", err)
			}
		})
	}
}

func TestBuild_LinuxShellSidecar(t *testing.T) {
	pod := build(t, basePool("linux"))
	shell := initContainerByName(t, pod, "shell")

	if shell.RestartPolicy == nil || *shell.RestartPolicy != corev1.ContainerRestartPolicyAlways {
		t.Errorf("shell sidecar RestartPolicy = %v, want Always", shell.RestartPolicy)
	}
	if got := strings.Join(append(shell.Command, shell.Args...), " "); !strings.Contains(got, "runner-shell-agent") {
		t.Errorf("shell command = %v args = %v, want runner-shell-agent", shell.Command, shell.Args)
	}
	if got := strings.Join(shell.Args, " "); !strings.Contains(got, "runner ALL=(ALL) NOPASSWD") {
		t.Errorf("shell args must remove the runner passwordless sudo rule before spawning PTYs; got %v", shell.Args)
	}
	for _, mount := range []corev1.VolumeMount{
		{Name: "tuist-runner-token", MountPath: "/var/run/secrets/tuist-runner"},
		{Name: "tuist-runner-jit", MountPath: jitMountPath},
		{Name: "shell-sock", MountPath: shellSocketMountPath},
	} {
		if !hasVolumeMount(shell.VolumeMounts, mount) {
			t.Errorf("shell sidecar missing mount %+v; got %+v", mount, shell.VolumeMounts)
		}
	}
	if got := envValue(shell.Env, "TUIST_RUNNER_DISPATCH_URL"); got != "http://internal-dispatch" {
		t.Errorf("shell DISPATCH_URL = %q, want http://internal-dispatch", got)
	}
	if got := envValue(shell.Env, "TUIST_RUNNER_JIT_PATH"); got != jitFilePath {
		t.Errorf("shell JIT_PATH = %q, want %q", got, jitFilePath)
	}
	if got := envValue(shell.Env, "TUIST_RUNNER_TOKEN_PATH"); got != "/var/run/secrets/tuist-runner/token" {
		t.Errorf("shell TOKEN_PATH = %q, want token mount path", got)
	}
	if got := envValue(shell.Env, "TUIST_RUNNER_SHELL_SOCKET"); got != shellSocketPath {
		t.Errorf("shell socket path = %q, want %q", got, shellSocketPath)
	}
	if got := envValue(shell.Env, "TUIST_RUNNER_SHELL_WORKDIR"); got != workPath {
		t.Errorf("shell workdir = %q, want the runner work directory %q", got, workPath)
	}
	if shell.SecurityContext == nil || shell.SecurityContext.RunAsUser == nil || *shell.SecurityContext.RunAsUser != 0 {
		t.Errorf("shell sidecar must start as root to read the token before dropping PTY children; got %+v", shell.SecurityContext)
	}
}

func TestBuild_MacOSHasNoMetricsSidecar(t *testing.T) {
	// macOS samples in-VM via a script forked from dispatch-poll.sh, not
	// a sidecar — Build must not add a metrics init container there.
	pod := build(t, basePool(""))
	for _, c := range pod.Spec.InitContainers {
		if c.Name == "metrics" {
			t.Fatalf("macOS pod should have no metrics init container; got %+v", pod.Spec.InitContainers)
		}
	}
}

func TestBuild_MacOSHasNoShellSidecar(t *testing.T) {
	// macOS runs the shell agent in the Tart VM from dispatch-poll.sh.
	pod := build(t, basePool(""))
	for _, c := range pod.Spec.InitContainers {
		if c.Name == "shell" {
			t.Fatalf("macOS pod should have no shell init container; got %+v", pod.Spec.InitContainers)
		}
	}
}

func TestBuild_UnknownOSFallsBackToMacOS(t *testing.T) {
	// A misconfigured OS field should still produce a schedulable
	// Pod against the macOS fleet rather than fail open.
	pod := build(t, basePool("solaris"))
	if got, want := pod.Spec.NodeSelector["kubernetes.io/os"], "darwin"; got != want {
		t.Errorf("nodeSelector os = %q, want darwin fallback", got)
	}
}

func TestBuild_ClusterDNSEnvOnMacOSOnly(t *testing.T) {
	// macOS Pods carry the in-VM resolver config when the controller
	// has a cluster DNS IP; Linux Pods (CNI DNS) never do, and macOS
	// Pods on a controller without the flag don't either — the env
	// presence is what makes dispatch-poll.sh write /etc/resolver.
	macPod, err := Build(basePool("macos"), "pod-name", "sa-name", "http://dispatch", "http://internal-dispatch", "", "", "", "10.128.0.10", "cluster.local", "")
	if err != nil {
		t.Fatalf("Build returned error: %v", err)
	}
	macEnv := macPod.Spec.Containers[0].Env
	if got, want := envValue(macEnv, "TUIST_CLUSTER_DNS_IP"), "10.128.0.10"; got != want {
		t.Errorf("TUIST_CLUSTER_DNS_IP = %q, want %q", got, want)
	}
	if got, want := envValue(macEnv, "TUIST_CLUSTER_DOMAIN"), "cluster.local"; got != want {
		t.Errorf("TUIST_CLUSTER_DOMAIN = %q, want %q", got, want)
	}

	macPodNoDNS, err := Build(basePool("macos"), "pod-name", "sa-name", "http://dispatch", "http://internal-dispatch", "", "", "", "", "cluster.local", "")
	if err != nil {
		t.Fatalf("Build returned error: %v", err)
	}
	if got := envValue(macPodNoDNS.Spec.Containers[0].Env, "TUIST_CLUSTER_DNS_IP"); got != "" {
		t.Errorf("TUIST_CLUSTER_DNS_IP = %q on macOS without --cluster-dns-ip, want absent", got)
	}

	linuxPod, err := Build(basePool("linux"), "pod-name", "sa-name", "http://dispatch", "http://internal-dispatch", testDindImage, "", "", "10.128.0.10", "cluster.local", "")
	if err != nil {
		t.Fatalf("Build returned error: %v", err)
	}
	for _, c := range append(linuxPod.Spec.InitContainers, linuxPod.Spec.Containers...) {
		if got := envValue(c.Env, "TUIST_CLUSTER_DNS_IP"); got != "" {
			t.Errorf("TUIST_CLUSTER_DNS_IP = %q on linux container %s, want absent", got, c.Name)
		}
	}
}

func TestBuild_LinuxResolvesDottedNamesAbsoluteFirst(t *testing.T) {
	// ndots:1 keeps external names off the cluster search path. A pod
	// without it inherits ndots:5 and pays three NXDOMAINs per new name.
	dns := build(t, basePool("linux")).Spec.DNSConfig
	if dns == nil || len(dns.Options) != 1 || dns.Options[0].Name != "ndots" || dns.Options[0].Value == nil || *dns.Options[0].Value != "1" {
		t.Errorf("linux DNSConfig = %+v, want options [ndots:1]", dns)
	}
	if dns := build(t, basePool("macos")).Spec.DNSConfig; dns != nil {
		t.Errorf("macOS DNSConfig = %+v, want nil (tart-kubelet VMs use their own resolver)", dns)
	}
}

func TestBuild_RuntimeClassNameStampedWhenSet(t *testing.T) {
	pool := basePool("linux")
	pool.Spec.RuntimeClass = "kata-qemu"
	pool.Annotations = map[string]string{
		RuntimeClassRevisionAnnotation: "revision-1",
	}
	pod := build(t, pool)
	if pod.Spec.RuntimeClassName == nil {
		t.Fatalf("RuntimeClassName = nil, want \"kata-qemu\"")
	}
	if got := *pod.Spec.RuntimeClassName; got != "kata-qemu" {
		t.Errorf("RuntimeClassName = %q, want \"kata-qemu\"", got)
	}
	if got := pod.Annotations[RuntimeClassRevisionAnnotation]; got != "revision-1" {
		t.Errorf("RuntimeClass revision annotation = %q, want revision-1", got)
	}
}

func TestBuild_RuntimeClassNameNilWhenUnset(t *testing.T) {
	// A pool with no RuntimeClass and no dind sidecar (empty
	// dindImage) is allowed to fall back to the default runtime.
	pool := basePool("linux")
	pool.Spec.RuntimeClass = ""
	pod, err := Build(pool, "pod-name", "sa-name", "http://dispatch", "http://internal-dispatch", "", "", "", "", "", "")
	if err != nil {
		t.Fatalf("Build returned error: %v", err)
	}
	if pod.Spec.RuntimeClassName != nil {
		t.Errorf("RuntimeClassName = %v, want nil for default runtime", *pod.Spec.RuntimeClassName)
	}
}

func TestBuild_IdleTimeoutEnvInjectedWhenSet(t *testing.T) {
	// macOS runner container (the dispatch-poll loop runs in-VM).
	macPool := basePool("")
	macPool.Spec.IdleTimeoutSeconds = 300
	macRunner := build(t, macPool).Spec.Containers[0]
	if got := envValue(macRunner.Env, "TUIST_RUNNER_IDLE_TIMEOUT_SECONDS"); got != "300" {
		t.Errorf("macOS runner TUIST_RUNNER_IDLE_TIMEOUT_SECONDS = %q, want \"300\"", got)
	}

	// Linux runner container (credential-free run-job.sh).
	linuxPool := basePool("linux")
	linuxPool.Spec.IdleTimeoutSeconds = 120
	linuxRunner := build(t, linuxPool).Spec.Containers[0]
	if got := envValue(linuxRunner.Env, "TUIST_RUNNER_IDLE_TIMEOUT_SECONDS"); got != "120" {
		t.Errorf("Linux runner TUIST_RUNNER_IDLE_TIMEOUT_SECONDS = %q, want \"120\"", got)
	}
}

func TestBuild_IdleTimeoutEnvAbsentWhenZero(t *testing.T) {
	// 0 means the watchdog is disabled: the env is omitted entirely
	// rather than passed as "0", so the image never arms it.
	runner := build(t, basePool("linux")).Spec.Containers[0]
	if got := envValue(runner.Env, "TUIST_RUNNER_IDLE_TIMEOUT_SECONDS"); got != "" {
		t.Errorf("TUIST_RUNNER_IDLE_TIMEOUT_SECONDS = %q, want it absent when IdleTimeoutSeconds is 0", got)
	}
}

func TestBuild_LinuxDindWithoutKataFailsClosed(t *testing.T) {
	// A Linux pool that would get the privileged dind sidecar but
	// isn't pinned to kata-qemu must be refused — otherwise the
	// privileged container runs on the host runtime, escaping the
	// microVM boundary.
	pool := basePool("linux")
	pool.Spec.RuntimeClass = ""
	_, err := Build(pool, "pod-name", "sa-name", "http://dispatch", "http://internal-dispatch", testDindImage, "", "", "", "", "")
	if err == nil {
		t.Fatal("Build returned nil error; want refusal for Linux+dind without kata-qemu")
	}

	pool.Spec.RuntimeClass = "some-other-runtime"
	if _, err := Build(pool, "pod-name", "sa-name", "http://dispatch", "http://internal-dispatch", testDindImage, "", "", "", "", ""); err == nil {
		t.Fatal("Build accepted non-kata runtimeClass for Linux+dind; want refusal")
	}
}

func TestBuild_LinuxPodGetsDindSidecar(t *testing.T) {
	// Linux pods get a dind native sidecar (initContainer with
	// restartPolicy=Always) instead of running dockerd in the
	// runner container. Mirrors the ARC pattern.
	pod := build(t, basePool("linux"))

	// Five init containers: the externals staging sidecar, then the dind
	// sidecar (whose startupProbe gates the rest of the Pod), then the
	// metrics and shell sidecars, then the poller.
	if len(pod.Spec.InitContainers) != 5 {
		t.Fatalf("InitContainers = %d, want 5 (externals staging + dind sidecar + metrics sidecar + shell sidecar + poller)", len(pod.Spec.InitContainers))
	}
	names := make([]string, 0, len(pod.Spec.InitContainers))
	for _, c := range pod.Spec.InitContainers {
		names = append(names, c.Name)
	}
	// dind must still precede the poller so docker is up before a job
	// can be claimed, and the staging sidecar must precede dind, which
	// runs the tuist-cache-volume binary it stages.
	if got, want := names, []string{"dind-externals", "dind", "metrics", "shell", "poller"}; !slices.Equal(got, want) {
		t.Errorf("initContainer order = %v, want %v", got, want)
	}
	dind := initContainer(t, pod, "dind")
	if dind.Image != testDindImage {
		t.Errorf("sidecar Image = %q, want %q", dind.Image, testDindImage)
	}
	if dind.RestartPolicy == nil || *dind.RestartPolicy != corev1.ContainerRestartPolicyAlways {
		t.Errorf("sidecar RestartPolicy = %v, want Always (native sidecar)", dind.RestartPolicy)
	}
	if dind.SecurityContext == nil || dind.SecurityContext.Privileged == nil || !*dind.SecurityContext.Privileged {
		t.Errorf("sidecar SecurityContext = %+v, want privileged=true", dind.SecurityContext)
	}
	if dind.StartupProbe == nil || dind.StartupProbe.Exec == nil {
		t.Fatalf("sidecar missing exec startupProbe; got %+v", dind.StartupProbe)
	}
	if cmd := dind.StartupProbe.Exec.Command; len(cmd) != 2 || cmd[0] != "docker" || cmd[1] != "info" {
		t.Errorf("sidecar startupProbe.exec = %v, want [docker info]", cmd)
	}

	// Runner container stays unprivileged; defense in depth on top
	// of the kata-qemu microVM boundary.
	runner := pod.Spec.Containers[0]
	if runner.SecurityContext != nil && runner.SecurityContext.Privileged != nil && *runner.SecurityContext.Privileged {
		t.Errorf("runner SecurityContext = %+v, want no privileged flag", runner.SecurityContext)
	}

	// DOCKER_HOST points at the shared socket so the runner's
	// docker CLI hits the sidecar's daemon.
	var sawDockerHost bool
	for _, env := range runner.Env {
		if env.Name == "DOCKER_HOST" && env.Value == "unix:///var/run/docker.sock" {
			sawDockerHost = true
		}
	}
	if !sawDockerHost {
		t.Errorf("runner env missing DOCKER_HOST=unix:///var/run/docker.sock; got %+v", runner.Env)
	}

	// Shared between containers: docker.sock + work paths so
	// docker-run -v bind-mounts resolve identically on both sides.
	for _, vm := range []corev1.VolumeMount{
		{Name: "dind-sock", MountPath: "/var/run"},
		{Name: "work", MountPath: workPath},
	} {
		if !hasVolumeMount(runner.VolumeMounts, vm) {
			t.Errorf("runner missing volumeMount %+v; got %+v", vm, runner.VolumeMounts)
		}
		if !hasVolumeMount(dind.VolumeMounts, vm) {
			t.Errorf("sidecar missing volumeMount %+v; got %+v", vm, dind.VolumeMounts)
		}
	}
	// dind-storage holds the sparse disk.img the dind entrypoint
	// loop-mounts as ext4 onto /var/lib/docker. Mounted at
	// /mnt/dind-disk on the sidecar only; the runner has no
	// business reaching either dockerd's image store or the raw
	// disk image.
	dindStorage := corev1.VolumeMount{Name: "dind-storage", MountPath: "/mnt/dind-disk"}
	if !hasVolumeMount(dind.VolumeMounts, dindStorage) {
		t.Errorf("sidecar missing %+v; got %+v", dindStorage, dind.VolumeMounts)
	}
	if hasVolumeMount(runner.VolumeMounts, dindStorage) {
		t.Errorf("runner should not mount dind-storage")
	}
	for _, v := range []string{"dind-sock", "work", "dind-storage"} {
		if !hasVolume(pod.Spec.Volumes, v) {
			t.Errorf("pod missing volume %q; got %+v", v, pod.Spec.Volumes)
		}
	}

	// dind-storage must be a plain node-disk emptyDir. The
	// loop-mounted ext4 inside the kata VM is what gives dockerd
	// real trusted.* xattr support; medium:Memory would put the
	// disk.img on tmpfs and eat pod memory pointlessly.
	for _, v := range pod.Spec.Volumes {
		if v.Name == "dind-storage" {
			if v.EmptyDir == nil {
				t.Fatalf("dind-storage volume = %+v, want EmptyDir source", v.VolumeSource)
			}
			if v.EmptyDir.Medium != "" {
				t.Errorf("dind-storage EmptyDir.Medium = %q, want \"\" (node disk)", v.EmptyDir.Medium)
			}
		}
	}
}

func TestBuild_LinuxDindSharesRunnerExternals(t *testing.T) {
	// `jobs.<id>.container` makes the runner bind-mount its own
	// externals directory into the job container as /__e, and dockerd
	// resolves that path in the sidecar. Without the staged copy the
	// daemon creates an empty directory there and every step in the
	// container fails on a missing /__e/node2x/bin/node.
	pod := build(t, basePool("linux"))

	staging := initContainer(t, pod, "dind-externals")
	// Copies from the runner image, so it must run that image.
	if staging.Image != pod.Spec.Containers[0].Image {
		t.Errorf("staging Image = %q, want the runner image %q", staging.Image, pod.Spec.Containers[0].Image)
	}
	// A native sidecar, so the containers after it start while it copies.
	if staging.RestartPolicy == nil || *staging.RestartPolicy != corev1.ContainerRestartPolicyAlways {
		t.Errorf("staging RestartPolicy = %v, want Always (native sidecar)", staging.RestartPolicy)
	}
	if staging.StartupProbe != nil {
		t.Errorf("staging startupProbe = %+v, want none: a probe would hold the containers after it", staging.StartupProbe)
	}
	// Staging must not mount the volume over its own source.
	if hasVolumeMount(staging.VolumeMounts, corev1.VolumeMount{Name: "dind-externals", MountPath: "/home/runner/actions-runner/externals"}) {
		t.Errorf("staging mounts the volume over its copy source; got %+v", staging.VolumeMounts)
	}
	if !hasVolumeMount(staging.VolumeMounts, corev1.VolumeMount{Name: "dind-externals", MountPath: "/mnt/dind-externals"}) {
		t.Errorf("staging missing the dind-externals mount; got %+v", staging.VolumeMounts)
	}

	// The sidecar sees them at the runner's own path, because that is
	// the path the runner hands to docker.
	dind := initContainer(t, pod, "dind")
	externals := corev1.VolumeMount{Name: "dind-externals", MountPath: "/home/runner/actions-runner/externals"}
	if !hasVolumeMount(dind.VolumeMounts, externals) {
		t.Errorf("sidecar missing %+v; got %+v", externals, dind.VolumeMounts)
	}
	// The runner keeps the copy baked into its image; shadowing it
	// with the staging volume would be a way to serve it a stale one.
	if hasVolumeMount(pod.Spec.Containers[0].VolumeMounts, externals) {
		t.Errorf("runner should not mount dind-externals over its own externals directory")
	}
	if !hasVolume(pod.Spec.Volumes, "dind-externals") {
		t.Errorf("pod missing volume \"dind-externals\"; got %+v", pod.Spec.Volumes)
	}

	// The poller reads the copy's marker, and nothing else.
	poller := initContainerByName(t, pod, "poller")
	if !hasVolumeMount(poller.VolumeMounts, corev1.VolumeMount{Name: "dind-externals", MountPath: "/mnt/dind-externals", ReadOnly: true}) {
		t.Errorf("poller missing the read-only dind-externals mount; got %+v", poller.VolumeMounts)
	}
}

func TestBuild_LinuxExternalsStagingGatesThePoller(t *testing.T) {
	pool := basePool("linux")
	pool.Spec.CacheVolumeRoot = "/var/lib/cache"
	pool.Spec.CacheVolumeURL = "http://agent:8090"
	pod := build(t, pool)

	dir := t.TempDir()
	source := filepath.Join(dir, "externals")
	stage := filepath.Join(dir, "stage")
	for _, path := range []string{filepath.Join(source, "node24", "bin"), stage} {
		if err := os.MkdirAll(path, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	for name, mode := range map[string]os.FileMode{"node24/bin/node": 0o755, "tuist-cache-volume": 0o755, ".hidden": 0o644} {
		if err := os.WriteFile(filepath.Join(source, name), []byte(name), mode); err != nil {
			t.Fatal(err)
		}
	}
	localize := func(command string) string {
		command = strings.ReplaceAll(command, externalsStagePath, stage)
		return strings.ReplaceAll(command, externalsPath, source)
	}
	run := func(command string) ([]byte, error) {
		cmd := exec.Command("sh", "-c", command)
		cmd.Env = append(os.Environ(), "PATH="+dir+":"+os.Getenv("PATH"))
		return cmd.CombinedOutput()
	}

	// The poller refuses to claim before the copy lands. dispatch-poll.sh
	// is replaced by a stub, and the wait bounded to one tick.
	if err := os.WriteFile(filepath.Join(dir, "dispatch-poll.sh"), []byte("#!/bin/sh\necho polling\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	poller := initContainerByName(t, pod, "poller")
	wait := localize(poller.Command[2])
	wait = strings.ReplaceAll(wait, "/usr/local/bin/dispatch-poll.sh", filepath.Join(dir, "dispatch-poll.sh"))
	wait = strings.ReplaceAll(wait, "-ge "+strconv.Itoa(externalsStageTimeoutTicks), "-ge 1")
	if out, err := run(wait); err == nil || strings.Contains(string(out), "polling") {
		t.Fatalf("poller polled before the externals were staged: %v, %s", err, out)
	}

	staging := initContainerByName(t, pod, "dind-externals")
	copyOnly, _, ok := strings.Cut(localize(staging.Args[0]), "; trap ")
	if !ok {
		t.Fatalf("staging args %q do not end by idling", staging.Args[0])
	}
	if out, err := run(copyOnly); err != nil {
		t.Fatalf("staging failed: %v, %s", err, out)
	}
	for _, name := range []string{"node24/bin/node", "tuist-cache-volume", ".hidden", externalsStagedMarker} {
		if _, err := os.Stat(filepath.Join(stage, name)); err != nil {
			t.Errorf("staged copy missing %s: %v", name, err)
		}
	}
	if info, err := os.Stat(filepath.Join(stage, "node24/bin/node")); err != nil || info.Mode().Perm() != 0o755 {
		t.Errorf("staged node lost its mode: %v, %v", info, err)
	}
	if _, err := os.Stat(filepath.Join(stage, ".tuist-cache-volume.partial")); !os.IsNotExist(err) {
		t.Errorf("partial cache-volume binary left behind: %v", err)
	}
	if out, err := run(wait); err != nil || !strings.Contains(string(out), "polling") {
		t.Fatalf("poller did not start after staging: %v, %s", err, out)
	}

	// A restarted sidecar keeps the finished copy instead of rewriting
	// files a job may already be running.
	if err := os.Remove(filepath.Join(source, "node24/bin/node")); err != nil {
		t.Fatal(err)
	}
	if out, err := run(copyOnly); err != nil {
		t.Fatalf("restaged copy failed: %v, %s", err, out)
	}
	if _, err := os.Stat(filepath.Join(stage, "node24/bin/node")); err != nil {
		t.Errorf("restart rewrote the finished copy: %v", err)
	}

	// dind runs the binary, so it waits for that file alone.
	if command := initContainerByName(t, pod, "dind").Args[0]; !strings.Contains(command, "until [ -x "+externalsPath+"/tuist-cache-volume ]") {
		t.Errorf("dind does not wait for the staged tuist-cache-volume: %s", command)
	}
}

func TestBuild_LinuxStagingFailsWithoutExternals(t *testing.T) {
	pod := build(t, basePool("linux"))
	dir := t.TempDir()
	staging := initContainerByName(t, pod, "dind-externals")
	copyOnly, _, _ := strings.Cut(staging.Args[0], "; trap ")
	copyOnly = strings.ReplaceAll(copyOnly, externalsStagePath, dir)
	copyOnly = strings.ReplaceAll(copyOnly, externalsPath, filepath.Join(dir, "missing"))
	if out, err := exec.Command("sh", "-c", copyOnly).CombinedOutput(); err == nil {
		t.Fatalf("staging succeeded with no externals directory: %s", out)
	}
	if _, err := os.Stat(filepath.Join(dir, externalsStagedMarker)); !os.IsNotExist(err) {
		t.Errorf("marker written without externals: %v", err)
	}
}

func TestBuild_LinuxDindSharesRunnerWorkDirectory(t *testing.T) {
	// The runner honors the absolute `work_folder` the server mints
	// into the JIT config (`Tuist.Runners`, /home/runner/work on
	// Linux) and never touches its own `<runner root>/_work`
	// default. Mount the shared volume anywhere else and the real
	// work directory stays container-local: dockerd then bind-mounts
	// a path that does not exist in the sidecar, docker creates it
	// empty, and every step of a `jobs.<id>.container` job fails —
	// `run:` steps on a missing /__w/_temp/<id>.sh, JS actions on a
	// missing /__w/_actions/<owner>/<repo>/<ref>/dist/index.js.
	pod := build(t, basePool("linux"))

	if workPath != "/home/runner/work" {
		t.Fatalf("workPath = %q, want the server-minted work_folder /home/runner/work", workPath)
	}
	work := corev1.VolumeMount{Name: "work", MountPath: workPath}
	if !hasVolumeMount(pod.Spec.Containers[0].VolumeMounts, work) {
		t.Errorf("runner missing %+v; got %+v", work, pod.Spec.Containers[0].VolumeMounts)
	}
	if !hasVolumeMount(initContainer(t, pod, "dind").VolumeMounts, work) {
		t.Errorf("sidecar missing %+v; docker resolves /__w in its namespace", work)
	}
}

func TestBuild_LinuxShellSocketIsNotInsideTheWorkTree(t *testing.T) {
	// The runner bind-mounts the whole work directory into a job
	// container as /__w. The PTY socket is the runner container's
	// entry point, so it lives on its own volume rather than being
	// handed to the workflow along with the workspace.
	pod := build(t, basePool("linux"))

	if strings.HasPrefix(shellSocketPath, workPath+"/") {
		t.Errorf("shell socket %q sits under the work directory %q, which is bind-mounted into job containers as /__w", shellSocketPath, workPath)
	}
	sock := corev1.VolumeMount{Name: "shell-sock", MountPath: shellSocketMountPath}
	if !hasVolumeMount(pod.Spec.Containers[0].VolumeMounts, sock) {
		t.Errorf("runner missing %+v; got %+v", sock, pod.Spec.Containers[0].VolumeMounts)
	}
	if !hasVolumeMount(initContainer(t, pod, "shell").VolumeMounts, sock) {
		t.Errorf("shell sidecar missing %+v; it brokers the PTY over that socket", sock)
	}
	if !hasVolume(pod.Spec.Volumes, "shell-sock") {
		t.Errorf("pod missing volume \"shell-sock\"; got %+v", pod.Spec.Volumes)
	}
}

func TestBuild_LinuxDindRegistryMirror(t *testing.T) {
	// With a mirror URL configured, dockerd launches with
	// --registry-mirror plus a matching --insecure-registry (the
	// in-cluster cache is plain http).
	const mirror = "http://registry-cache.svc:5000"
	pod, err := Build(basePool("linux"), "pod-name", "sa-name", "http://dispatch", "http://internal-dispatch", testDindImage, "", mirror, "", "", "")
	if err != nil {
		t.Fatalf("Build returned error: %v", err)
	}
	args := strings.Join(initContainer(t, pod, "dind").Args, " ")
	if !strings.Contains(args, "--registry-mirror="+mirror) {
		t.Errorf("dind args missing --registry-mirror=%s; got %v", mirror, args)
	}
	if !strings.Contains(args, "--insecure-registry=registry-cache.svc:5000") {
		t.Errorf("dind args missing --insecure-registry for the cache host (scheme must be stripped); got %v", args)
	}
}

func TestBuild_LinuxRunnerGetsTheExecutionEndpointOnlyWhenConfigured(t *testing.T) {
	const endpoint = "grpc://remote-execution-gateway.tuist-sandboxes.svc.cluster.local:50051"
	pod, err := Build(basePool("linux"), "pod-name", "sa-name", "http://dispatch", "http://internal-dispatch", testDindImage, "", "", "", "", endpoint)
	if err != nil {
		t.Fatalf("Build returned error: %v", err)
	}
	if got := envValue(containerByName(t, pod, "runner").Env, "TUIST_EXECUTION_ENDPOINT"); got != endpoint {
		t.Errorf("runner TUIST_EXECUTION_ENDPOINT = %q, want %q", got, endpoint)
	}
	pod = build(t, basePool("linux"))
	for _, e := range containerByName(t, pod, "runner").Env {
		if e.Name == "TUIST_EXECUTION_ENDPOINT" {
			t.Errorf("runner carries TUIST_EXECUTION_ENDPOINT=%q with none configured", e.Value)
		}
	}
}

func TestBuild_LinuxDindNoRegistryMirrorByDefault(t *testing.T) {
	// Empty mirror → no --registry-mirror flag; dockerd pulls docker.io
	// directly.
	pod := build(t, basePool("linux"))
	args := strings.Join(initContainer(t, pod, "dind").Args, " ")
	if strings.Contains(args, "--registry-mirror") {
		t.Errorf("dind args must not carry --registry-mirror when none configured; got %v", args)
	}
}

func TestBuild_LinuxPodHasNoKataVirtioFsAnnotation(t *testing.T) {
	// The dind sidecar's entrypoint loop-mounts an ext4 file
	// onto /var/lib/docker, so dockerd never touches virtio-fs
	// for overlay2 — no virtiofsd flag is needed. Earlier
	// attempts to fix overlay-on-virtiofs via --xattr alone, or
	// via --xattrmap, were either silent no-ops (--xattr) or
	// broke kata sandbox creation (--xattrmap, which Rust
	// virtiofsd-rs doesn't accept).
	pod := build(t, basePool("linux"))
	if _, ok := pod.Annotations["io.katacontainers.config.hypervisor.virtio_fs_extra_args"]; ok {
		t.Errorf("Linux pod should not carry virtio_fs_extra_args annotation anymore; got %+v", pod.Annotations)
	}
}

func TestBuild_MacOSPodHasNoKataXattrAnnotation(t *testing.T) {
	pod := build(t, basePool(""))
	if _, ok := pod.Annotations["io.katacontainers.config.hypervisor.virtio_fs_extra_args"]; ok {
		t.Errorf("macOS pod should not carry kata virtiofsd annotations; got %+v", pod.Annotations)
	}
}

func TestBuild_NestedVirtualizationBootsKVMKernelAndRequestsTheDevice(t *testing.T) {
	pool := basePool("linux")
	pool.Spec.NestedVirtualization = true
	pod := build(t, pool)

	if pod.Spec.Resources != nil {
		t.Fatal("nested KVM must use container-level resources to avoid kubelet's pod-level device allocation race")
	}
	runner := containerByName(t, pod, "runner")
	if got := runner.Resources.Limits.Cpu().MilliValue(); got != 4000 {
		t.Fatalf("nested KVM runner CPU limit = %dm, want 4000m", got)
	}
	if got := pod.Annotations["io.katacontainers.config.hypervisor.kernel"]; got != KVMGuestKernelPath {
		t.Errorf("kernel annotation = %q, want %q", got, KVMGuestKernelPath)
	}
	if got := pod.Annotations["io.katacontainers.config.hypervisor.kernel_params"]; got != "psi=1" {
		t.Errorf("kernel_params annotation = %q, want psi=1 kept alongside the kernel override", got)
	}
	if got := pod.Spec.NodeSelector[KVMNodeLabel]; got != "true" {
		t.Errorf("nodeSelector %s = %q, want \"true\"", KVMNodeLabel, got)
	}

	for name, list := range map[string]corev1.ResourceList{"requests": runner.Resources.Requests, "limits": runner.Resources.Limits} {
		quantity, ok := list[KVMResourceName]
		if !ok || quantity.Value() != 1 {
			t.Errorf("runner %s %s = %v, want 1", name, KVMResourceName, list[KVMResourceName])
		}
	}
	if runner.SecurityContext != nil && runner.SecurityContext.Privileged != nil && *runner.SecurityContext.Privileged {
		t.Error("runner container is privileged; /dev/kvm must arrive through the device plugin, not privilege")
	}
	for _, c := range pod.Spec.InitContainers {
		if _, ok := c.Resources.Limits[KVMResourceName]; ok {
			t.Errorf("init container %q requests %s; the runner's allocation covers the shared Kata guest", c.Name, KVMResourceName)
		}
	}
}

func TestBuild_WithoutNestedVirtualizationHasNoKVM(t *testing.T) {
	pod := build(t, basePool("linux"))

	if _, ok := pod.Annotations["io.katacontainers.config.hypervisor.kernel"]; ok {
		t.Error("kernel annotation set on a pool that did not opt in")
	}
	if _, ok := pod.Spec.NodeSelector[KVMNodeLabel]; ok {
		t.Errorf("nodeSelector carries %s on a pool that did not opt in", KVMNodeLabel)
	}
	if _, ok := containerByName(t, pod, "runner").Resources.Limits[KVMResourceName]; ok {
		t.Errorf("runner requests %s on a pool that did not opt in", KVMResourceName)
	}
	if strings.Contains(initContainerByName(t, pod, "dind").Args[0], "/dev/kvm") {
		t.Fatal("Docker creates a KVM device on a pool that did not opt in")
	}
}

func TestBuild_DockerKVMSetupPrecedesEveryDaemonMode(t *testing.T) {
	for _, mode := range []string{"plain", "cache-volumes", "docker-cache"} {
		for _, failure := range []string{"", "mknod", "chmod"} {
			t.Run(mode+"/fail="+failure, func(t *testing.T) {
				pool := basePool("linux")
				pool.Spec.NestedVirtualization = true
				if mode != "plain" {
					pool.Spec.CacheVolumeRoot = "/var/lib/cache"
					pool.Spec.CacheVolumeURL = "http://agent:8090"
				}
				pool.Spec.DockerCache = mode == "docker-cache"
				pod := build(t, pool)
				for _, c := range pod.Spec.InitContainers {
					if quantity := c.Resources.Limits[KVMResourceName]; quantity.Value() != 0 {
						t.Fatal("Docker must share the guest's KVM without another allocation")
					}
				}
				command := initContainerByName(t, pod, "dind").Args[0]
				// Execute the generated startup suffix with fake daemon/device
				// commands: no mounts, real devices or Docker are touched. This
				// catches shell-list precedence letting dockerd start after a
				// failed setup, particularly the mount-server background mode.
				_, command, ok := strings.Cut(command, "mount -o loop /mnt/dind-disk/disk.img /var/lib/docker && ")
				if !ok || !strings.Contains(command, "/dev/kvm") {
					t.Fatal("missing KVM setup before Docker startup")
				}
				dir := t.TempDir()
				command = strings.ReplaceAll(command, "/dev/kvm", filepath.Join(dir, "kvm"))
				command = strings.ReplaceAll(command, externalsPath, dir)
				command = strings.ReplaceAll(command, workPath, dir)
				for name, body := range map[string]string{
					"mknod":              "[ \"$FAIL\" != mknod ] || exit 1\n[ \"$2 $3 $4\" = 'c 10 232' ] || exit 2\ntouch \"$1\"",
					"chmod":              "[ \"$FAIL\" != chmod ] || exit 1\n[ \"$1\" = 0666 ] || exit 2\ntouch \"$PROOF\"",
					"dockerd":            "test -e \"$PROOF\" || exit 3\ntouch \"$STARTED\"",
					"tuist-cache-volume": "[ \"$1\" != mount-server ] || exit 0\ntest -e \"$PROOF\" || exit 3\ntouch \"$STARTED\"",
				} {
					if err := os.WriteFile(filepath.Join(dir, name), []byte("#!/bin/sh\nset -e\n"+body+"\n"), 0o755); err != nil {
						t.Fatal(err)
					}
				}
				cmd := exec.Command("sh", "-ec", command)
				cmd.Env = append(os.Environ(), "PATH="+dir+":"+os.Getenv("PATH"), "FAIL="+failure, "PROOF="+filepath.Join(dir, "mode-set"), "STARTED="+filepath.Join(dir, "started"))
				out, err := cmd.CombinedOutput()
				_, started := os.Stat(filepath.Join(dir, "started"))
				if failure == "" && (err != nil || started != nil) {
					t.Fatalf("Docker did not start after KVM setup: %v, %s", err, out)
				}
				if failure != "" && (err == nil || !os.IsNotExist(started)) {
					t.Fatalf("Docker started despite %s failure: %v, %s", failure, err, out)
				}
			})
		}
	}
}

func TestBuild_NestedVirtualizationOutsideKataFailsClosed(t *testing.T) {
	linux := basePool("linux")
	linux.Spec.NestedVirtualization = true
	linux.Spec.RuntimeClass = ""
	if _, err := Build(linux, "pod-name", "sa-name", "http://dispatch", "http://internal-dispatch", "", "", "", "", "", ""); err == nil {
		t.Error("Build accepted nested virtualization on a runc Linux pool; want refusal")
	}

	macos := basePool("darwin")
	macos.Spec.NestedVirtualization = true
	if _, err := Build(macos, "pod-name", "sa-name", "http://dispatch", "http://internal-dispatch", testDindImage, "", "", "", "", ""); err == nil {
		t.Error("Build accepted nested virtualization on a macOS pool; want refusal")
	}
}

func TestBuild_ExclusiveCPUsMovesTheBudgetToThePod(t *testing.T) {
	pool := basePool("linux")
	pool.Spec.ExclusiveCPUs = true
	pod := build(t, pool)

	if pod.Spec.Resources == nil {
		t.Fatal("pod.Spec.Resources = nil, want the Pod-level budget")
	}
	for name, list := range map[string]corev1.ResourceList{"requests": pod.Spec.Resources.Requests, "limits": pod.Spec.Resources.Limits} {
		// Guaranteed QoS needs requests equal to limits; the static CPU
		// manager pins only Guaranteed Pods.
		if got := list.Cpu().MilliValue(); got != 4000 {
			t.Errorf("pod %s cpu = %dm, want 4000m", name, got)
		}
		if got := list.Memory().Value(); got != 16<<30 {
			t.Errorf("pod %s memory = %d, want 16Gi", name, got)
		}
		if len(list) != 2 {
			t.Errorf("pod %s = %v, want only cpu and memory", name, list)
		}
	}
	// A container keeping its own CPU would take an exclusive slice of
	// the budget and leave the sidecars an empty shared pool.
	for _, c := range append(append([]corev1.Container{}, pod.Spec.Containers...), pod.Spec.InitContainers...) {
		for _, list := range []corev1.ResourceList{c.Resources.Requests, c.Resources.Limits} {
			if _, ok := list[corev1.ResourceCPU]; ok {
				t.Errorf("container %q sets cpu %v alongside the Pod-level budget", c.Name, list)
			}
			if _, ok := list[corev1.ResourceMemory]; ok {
				t.Errorf("container %q sets memory %v alongside the Pod-level budget", c.Name, list)
			}
		}
	}
	if got := pod.Spec.NodeSelector[PodLevelResourceManagersNodeLabel]; got != "true" {
		t.Errorf("nodeSelector %s = %q, want \"true\"", PodLevelResourceManagersNodeLabel, got)
	}
}

func TestBuild_WithoutExclusiveCPUsKeepsTheBudgetOnTheRunner(t *testing.T) {
	pod := build(t, basePool("linux"))

	if pod.Spec.Resources != nil {
		t.Errorf("pod.Spec.Resources = %v on a pool that did not opt in", pod.Spec.Resources)
	}
	if _, ok := pod.Spec.NodeSelector[PodLevelResourceManagersNodeLabel]; ok {
		t.Errorf("nodeSelector carries %s on a pool that did not opt in", PodLevelResourceManagersNodeLabel)
	}
	runner := containerByName(t, pod, "runner")
	if got := runner.Resources.Limits.Cpu().MilliValue(); got != 4000 {
		t.Errorf("runner cpu limit = %dm, want 4000m", got)
	}
}

func TestBuild_ExclusiveCPUsFailsClosed(t *testing.T) {
	for name, mutate := range map[string]func(*tuistv1.RunnerPool){
		// Odd counts cannot fill whole two-thread cores, and full-pcpus-only
		// would reject the Pod at admission on the node.
		"odd cpus":        func(p *tuistv1.RunnerPool) { p.Spec.PodCPUMilli = 1000 },
		"fractional cpus": func(p *tuistv1.RunnerPool) { p.Spec.PodCPUMilli = 2500 },
		"runc":            func(p *tuistv1.RunnerPool) { p.Spec.RuntimeClass = "" },
		"macos":           func(p *tuistv1.RunnerPool) { p.Spec.OS = "darwin"; p.Spec.RuntimeClass = "" },
	} {
		t.Run(name, func(t *testing.T) {
			pool := basePool("linux")
			pool.Spec.ExclusiveCPUs = true
			mutate(pool)
			if _, err := Build(pool, "pod-name", "sa-name", "http://dispatch", "http://internal-dispatch", testDindImage, "", "", "", "", ""); err == nil {
				t.Error("Build accepted exclusive CPUs; want refusal")
			}
		})
	}
}

// guestVCPUs keeps the Pod-level budget at the threads it pins (8 = four
// two-thread cores) and only caps the CPUs the guest brings online.
func TestBuild_GuestVCPUsCapsTheGuestNotTheBudget(t *testing.T) {
	pool := basePool("linux")
	pool.Spec.ExclusiveCPUs = true
	pool.Spec.PodCPUMilli = 8000
	pool.Spec.GuestVCPUs = 4
	pod := build(t, pool)

	if got := pod.Annotations[KataKernelParamsAnnotation]; got != "psi=1 maxcpus=4" {
		t.Errorf("kernel_params annotation = %q, want \"psi=1 maxcpus=4\"", got)
	}
	if got := pod.Annotations[CRIRuntimeHandlerAnnotation]; got != "kata-qemu" {
		t.Errorf("runtime-handler annotation = %q, want kata-qemu so pulls unpack into its snapshotter", got)
	}
	if got := pod.Spec.Resources.Limits.Cpu().MilliValue(); got != 8000 {
		t.Errorf("pod cpu limit = %dm, want the 8000m the host pins", got)
	}
}

func TestBuild_GuestVCPUsFailsClosed(t *testing.T) {
	for name, mutate := range map[string]func(*tuistv1.RunnerPool){
		// Without a Pod-level budget nothing pins whole cores to idle.
		"shared cpus":      func(p *tuistv1.RunnerPool) { p.Spec.ExclusiveCPUs = false },
		"more than pinned": func(p *tuistv1.RunnerPool) { p.Spec.GuestVCPUs = 5 },
		"negative":         func(p *tuistv1.RunnerPool) { p.Spec.GuestVCPUs = -1 },
	} {
		t.Run(name, func(t *testing.T) {
			pool := basePool("linux")
			pool.Spec.ExclusiveCPUs = true
			pool.Spec.GuestVCPUs = 2
			mutate(pool)
			if _, err := Build(pool, "pod-name", "sa-name", "http://dispatch", "http://internal-dispatch", testDindImage, "", "", "", "", ""); err == nil {
				t.Error("Build accepted guestVCPUs; want refusal")
			}
		})
	}
}

// An exclusive pool runs under a RuntimeClass sized for its guest
// (kata-qemu-<size>, same handler, larger podFixed), and is still a Kata pool.
func TestBuild_ExclusiveCPUsAcceptsASizedKataRuntimeClass(t *testing.T) {
	pool := basePool("linux")
	pool.Spec.ExclusiveCPUs = true
	pool.Spec.NestedVirtualization = true
	pool.Spec.RuntimeClass = "kata-qemu-16g"
	pod := build(t, pool)

	if pod.Spec.RuntimeClassName == nil || *pod.Spec.RuntimeClassName != "kata-qemu-16g" {
		t.Errorf("runtimeClassName = %v, want kata-qemu-16g", pod.Spec.RuntimeClassName)
	}
	if _, ok := pod.Annotations[KVMContainersAnnotation]; !ok {
		t.Errorf("annotations = %v, want %s for the kvm-nri-plugin", pod.Annotations, KVMContainersAnnotation)
	}

	pool.Spec.RuntimeClass = "kata-qemux"
	if _, err := Build(pool, "pod-name", "sa-name", "http://dispatch", "http://internal-dispatch", testDindImage, "", "", "", "", ""); err == nil {
		t.Error("Build accepted exclusive CPUs under runtimeClass kata-qemux; want refusal")
	}
}

func TestKVMContainersAnnotationMatchesThePlugin(t *testing.T) {
	if KVMContainersAnnotation != kvmnri.KVMContainersAnnotation {
		t.Errorf("podtemplate annotates %q, kvm-nri-plugin reads %q", KVMContainersAnnotation, kvmnri.KVMContainersAnnotation)
	}
}

func TestBuild_ExclusiveCPUsWithNestedKVMGetsKVMThroughNRI(t *testing.T) {
	pool := basePool("linux")
	pool.Spec.ExclusiveCPUs = true
	pool.Spec.NestedVirtualization = true
	pod := build(t, pool)

	// A device-plugin resource next to a Pod-level budget is what panics the
	// kubelet (kubernetes/kubernetes#143490).
	if pod.Spec.Resources == nil {
		t.Fatal("pod.Spec.Resources = nil, want the Pod-level budget")
	}
	if _, ok := pod.Spec.Resources.Limits[KVMResourceName]; ok {
		t.Errorf("Pod-level budget requests %s", KVMResourceName)
	}
	for _, c := range append(append([]corev1.Container{}, pod.Spec.Containers...), pod.Spec.InitContainers...) {
		if _, ok := c.Resources.Requests[KVMResourceName]; ok {
			t.Errorf("container %q requests %s alongside the Pod-level budget", c.Name, KVMResourceName)
		}
	}
	if got := pod.Annotations[KVMContainersAnnotation]; got != "poller,runner" {
		t.Errorf("%s = %q, want poller,runner", KVMContainersAnnotation, got)
	}
	if got := pod.Annotations["io.katacontainers.config.hypervisor.kernel"]; got != KVMGuestKernelPath {
		t.Errorf("kernel annotation = %q, want %q", got, KVMGuestKernelPath)
	}
	for _, label := range []string{KVMNodeLabel, PodLevelResourceManagersNodeLabel} {
		if got := pod.Spec.NodeSelector[label]; got != "true" {
			t.Errorf("nodeSelector %s = %q, want \"true\"", label, got)
		}
	}
	if !strings.Contains(initContainerByName(t, pod, "dind").Args[0], "mknod /dev/kvm c 10 232") {
		t.Error("dind no longer creates the guest's /dev/kvm for Docker")
	}

	// Run the poller command with fakes: without /dev/kvm it must exit
	// before the externals wait and before it can claim a job.
	poller := initContainerByName(t, pod, "poller").Command
	if len(poller) != 3 || poller[0] != "sh" {
		t.Fatalf("poller command = %q, want a sh -c wrapper", poller)
	}
	for _, kvm := range []string{"missing", "present"} {
		t.Run("kvm "+kvm, func(t *testing.T) {
			dir := t.TempDir()
			script := strings.ReplaceAll(poller[2], "/usr/local/bin/dispatch-poll.sh", filepath.Join(dir, "dispatch-poll.sh"))
			script = strings.ReplaceAll(script, externalsStagePath, dir)
			device := "/dev/null" // a character device, as /dev/kvm is
			if kvm == "missing" {
				device = filepath.Join(dir, "kvm")
			} else if err := os.WriteFile(filepath.Join(dir, externalsStagedMarker), nil, 0o644); err != nil {
				t.Fatal(err)
			}
			script = strings.ReplaceAll(script, "/dev/kvm", device)
			if err := os.WriteFile(filepath.Join(dir, "dispatch-poll.sh"), []byte("#!/bin/sh\ntouch "+filepath.Join(dir, "polled")+"\n"), 0o755); err != nil {
				t.Fatal(err)
			}
			out, err := exec.Command("sh", "-c", script).CombinedOutput()
			_, polled := os.Stat(filepath.Join(dir, "polled"))
			if kvm == "missing" {
				if err == nil || polled == nil || !strings.Contains(string(out), "kvm is missing") {
					t.Fatalf("poller without /dev/kvm: err=%v polled=%v output=%q, want exit 1 before polling", err, polled == nil, out)
				}
				return
			}
			if err != nil || polled != nil {
				t.Fatalf("poller with /dev/kvm did not poll: %v, %q", err, out)
			}
		})
	}
}

func TestBuild_NestedKVMWithoutExclusiveCPUsKeepsTheDevicePlugin(t *testing.T) {
	pool := basePool("linux")
	pool.Spec.NestedVirtualization = true
	pod := build(t, pool)

	if _, ok := pod.Annotations[KVMContainersAnnotation]; ok {
		t.Errorf("pod carries %s without exclusive CPUs", KVMContainersAnnotation)
	}
	if quantity := containerByName(t, pod, "runner").Resources.Limits[KVMResourceName]; quantity.Value() != 1 {
		t.Errorf("runner %s = %v, want 1", KVMResourceName, quantity)
	}
	if strings.Contains(strings.Join(initContainerByName(t, pod, "poller").Command, " "), "/dev/kvm") {
		t.Error("poller checks /dev/kvm, which the device plugin gives only the runner")
	}
}

func TestBuild_LinuxPodEnablesPSIViaKataAnnotation(t *testing.T) {
	// The vitals probe reads /proc/pressure/* for CPU/memory pressure,
	// but the kata guest kernel boots with PSI off unless psi=1 is on
	// the cmdline. The annotation appends it (whitelisted via the
	// containerd kata runtime's io.katacontainers.* pod_annotations).
	pod := build(t, basePool("linux"))
	if got := pod.Annotations["io.katacontainers.config.hypervisor.kernel_params"]; got != "psi=1" {
		t.Errorf("kernel_params annotation = %q, want \"psi=1\"", got)
	}
}

func TestBuild_KataPodTakesThePoolsHypervisorAnnotations(t *testing.T) {
	// A pool's hypervisor annotations reach its Pods, but cannot replace
	// the kernel parameters the vitals probe depends on, and other pool
	// annotations stay on the pool.
	pool := basePool("linux")
	pool.Annotations = map[string]string{
		"io.katacontainers.config.hypervisor.default_memory":             "512",
		"io.katacontainers.config.hypervisor.reclaim_guest_freed_memory": "true",
		"io.katacontainers.config.hypervisor.kernel_params":              "quiet",
		"meta.helm.sh/release-name":                                      "tuist",
	}
	pod := build(t, pool)
	for key, want := range map[string]string{
		"io.katacontainers.config.hypervisor.default_memory":             "512",
		"io.katacontainers.config.hypervisor.reclaim_guest_freed_memory": "true",
		"io.katacontainers.config.hypervisor.kernel_params":              "psi=1",
	} {
		if got := pod.Annotations[key]; got != want {
			t.Errorf("%s = %q, want %q", key, got, want)
		}
	}
	if _, ok := pod.Annotations["meta.helm.sh/release-name"]; ok {
		t.Error("pod carries the pool's Helm annotation")
	}
}

func TestBuild_MacOSPodHasNoKataKernelParamsAnnotation(t *testing.T) {
	// psi=1 is a kata-guest concern; macOS pods aren't kata, so the
	// annotation must not leak onto them.
	pod := build(t, basePool(""))
	if _, ok := pod.Annotations["io.katacontainers.config.hypervisor.kernel_params"]; ok {
		t.Errorf("macOS pod should not carry kata kernel_params annotation; got %+v", pod.Annotations)
	}
}

func TestBuild_GuestDiskGBOnlyOnMacOSPoolsThatSetIt(t *testing.T) {
	// tart-kubelet grows the VM's disk from this annotation; a pool
	// without podDiskGB must keep the image's disk.
	if _, ok := build(t, basePool("")).Annotations[GuestDiskGBAnnotation]; ok {
		t.Errorf("macOS pod without podDiskGB carries %s", GuestDiskGBAnnotation)
	}
	pool := basePool("")
	pool.Spec.PodDiskGB = 400
	if got := build(t, pool).Annotations[GuestDiskGBAnnotation]; got != "400" {
		t.Errorf("%s = %q, want \"400\"", GuestDiskGBAnnotation, got)
	}
	linux := basePool("linux")
	linux.Spec.PodDiskGB = 400
	if _, ok := build(t, linux).Annotations[GuestDiskGBAnnotation]; ok {
		t.Errorf("Linux pod carries %s; only tart-kubelet reads it", GuestDiskGBAnnotation)
	}
}

func TestBuild_LinuxPodWithoutDindImageSkipsSidecar(t *testing.T) {
	// Empty dindImage (macOS-only install) must not produce a
	// sidecar or DOCKER_HOST env even on a Linux pool.
	pod, err := Build(basePool("linux"), "pod-name", "sa-name", "http://dispatch", "http://internal-dispatch", "", "", "", "", "", "")
	if err != nil {
		t.Fatalf("Build returned error: %v", err)
	}
	// The metrics and shell sidecars + poller remain — but no dind sidecar.
	if len(pod.Spec.InitContainers) != 3 {
		t.Fatalf("InitContainers = %d, want 3 (metrics sidecar + shell sidecar + poller) when dindImage is empty", len(pod.Spec.InitContainers))
	}
	for _, c := range pod.Spec.InitContainers {
		if c.Name == "dind" {
			t.Errorf("found a dind init container; want none when dindImage is empty")
		}
	}
	_ = initContainerByName(t, pod, "poller")
	for _, env := range pod.Spec.Containers[0].Env {
		if env.Name == "DOCKER_HOST" {
			t.Errorf("runner should not carry DOCKER_HOST when sidecar is absent; got %q", env.Value)
		}
	}
}

func TestBuild_MacOSPodHasNoDindSidecar(t *testing.T) {
	pod := build(t, basePool(""))
	if len(pod.Spec.InitContainers) != 0 {
		t.Errorf("macOS pods must not get the dind sidecar; got %d initContainers", len(pod.Spec.InitContainers))
	}
	for _, env := range pod.Spec.Containers[0].Env {
		if env.Name == "DOCKER_HOST" {
			t.Errorf("macOS pods should not carry DOCKER_HOST; got %q", env.Value)
		}
	}
}

func TestBuild_LinuxCredentialSplit(t *testing.T) {
	// Token isolation: the runner container (which runs untrusted
	// workflow code) must never mount the dispatch token; only the
	// poller does. The handoff is the JIT staged on a shared emptyDir.
	pod := build(t, basePool("linux"))

	runner := containerByName(t, pod, "runner")
	poller := initContainerByName(t, pod, "poller")

	// Runner: no token mount, no dispatch env, JIT mounted read-only,
	// and a local PTY server started before run-job.sh.
	if hasVolumeMount(runner.VolumeMounts, corev1.VolumeMount{Name: "tuist-runner-token", MountPath: "/var/run/secrets/tuist-runner"}) {
		t.Errorf("runner must NOT mount the dispatch token; got %+v", runner.VolumeMounts)
	}
	for _, name := range []string{"TUIST_RUNNER_DISPATCH_URL", "TUIST_RUNNER_POOL"} {
		if envValue(runner.Env, name) != "" {
			t.Errorf("runner must not carry dispatch env %q; got %+v", name, runner.Env)
		}
	}
	jitMount := corev1.VolumeMount{Name: "tuist-runner-jit", MountPath: jitMountPath}
	if !hasVolumeMount(runner.VolumeMounts, jitMount) {
		t.Errorf("runner missing JIT mount %+v; got %+v", jitMount, runner.VolumeMounts)
	}
	for _, m := range runner.VolumeMounts {
		if m.Name == "tuist-runner-jit" && !m.ReadOnly {
			t.Errorf("runner JIT mount should be read-only; got %+v", m)
		}
	}
	if got, want := runner.Command, []string{
		"sh",
		"-c",
		"TUIST_RUNNER_SHELL_PTY_SERVER=1 /usr/local/bin/runner-shell-agent & exec /usr/local/bin/run-job.sh",
	}; len(got) != len(want) || got[0] != want[0] || got[1] != want[1] || got[2] != want[2] {
		t.Errorf("runner Command = %v, want %v", got, want)
	}
	if envValue(runner.Env, "TUIST_RUNNER_JIT_PATH") != jitFilePath {
		t.Errorf("runner TUIST_RUNNER_JIT_PATH = %q, want %q", envValue(runner.Env, "TUIST_RUNNER_JIT_PATH"), jitFilePath)
	}
	if got := envValue(runner.Env, "TUIST_RUNNER_SHELL_SOCKET"); got != shellSocketPath {
		t.Errorf("runner socket path = %q, want %q", got, shellSocketPath)
	}

	// Poller: holds the token (read-only), can write the JIT, runs the
	// poll loop, and runs as root so it can write to the root-owned
	// emptyDir.
	tokenMount := corev1.VolumeMount{Name: "tuist-runner-token", MountPath: "/var/run/secrets/tuist-runner"}
	if !hasVolumeMount(poller.VolumeMounts, tokenMount) {
		t.Errorf("poller missing token mount %+v; got %+v", tokenMount, poller.VolumeMounts)
	}
	for _, m := range poller.VolumeMounts {
		if m.Name == "tuist-runner-token" && !m.ReadOnly {
			t.Errorf("poller token mount should be read-only; got %+v", m)
		}
		if m.Name == "tuist-runner-jit" && m.ReadOnly {
			t.Errorf("poller JIT mount must be writable; got %+v", m)
		}
	}
	if !hasVolumeMount(poller.VolumeMounts, corev1.VolumeMount{Name: "tuist-runner-jit", MountPath: jitMountPath}) {
		t.Errorf("poller missing writable JIT mount; got %+v", poller.VolumeMounts)
	}
	if envValue(poller.Env, "TUIST_RUNNER_JIT_OUTPUT_PATH") != jitFilePath {
		t.Errorf("poller TUIST_RUNNER_JIT_OUTPUT_PATH = %q, want %q", envValue(poller.Env, "TUIST_RUNNER_JIT_OUTPUT_PATH"), jitFilePath)
	}
	if got := poller.Command; len(got) != 3 || got[0] != "sh" || !strings.HasSuffix(got[2], "; exec /usr/local/bin/dispatch-poll.sh") {
		t.Errorf("poller Command = %v, want dispatch-poll.sh exec'd after the externals wait", got)
	}
	if poller.SecurityContext == nil || poller.SecurityContext.RunAsUser == nil || *poller.SecurityContext.RunAsUser != 0 {
		t.Errorf("poller must run as root (uid 0) to write the JIT emptyDir; got %+v", poller.SecurityContext)
	}

	// Both the JIT and token volumes exist on the Pod, and the runner
	// keeps automount off.
	for _, v := range []string{"tuist-runner-jit", "tuist-runner-token"} {
		if !hasVolume(pod.Spec.Volumes, v) {
			t.Errorf("pod missing volume %q; got %+v", v, pod.Spec.Volumes)
		}
	}
	for _, v := range pod.Spec.Volumes {
		if v.Name == "tuist-runner-token" {
			if v.Projected == nil || v.Projected.DefaultMode == nil || *v.Projected.DefaultMode != 0o400 {
				t.Errorf("token volume DefaultMode = %+v, want 0400", v.Projected)
			}
		}
	}
	if pod.Spec.AutomountServiceAccountToken == nil || *pod.Spec.AutomountServiceAccountToken {
		t.Errorf("Linux pod must disable default SA token automount; got %v", pod.Spec.AutomountServiceAccountToken)
	}
}

func TestBuild_MacOSHasNoPollerOrTokenVolume(t *testing.T) {
	// macOS keeps the single-container shape: the Tart VM is the
	// isolation boundary and tart-kubelet projects the token into it,
	// so there's no poller init container, no JIT volume, and the
	// runner container carries the dispatch env itself.
	pod := build(t, basePool(""))

	for _, c := range pod.Spec.InitContainers {
		if c.Name == "poller" {
			t.Errorf("macOS pod must not get a poller init container")
		}
	}
	for _, v := range []string{"tuist-runner-jit", "tuist-runner-token"} {
		if hasVolume(pod.Spec.Volumes, v) {
			t.Errorf("macOS pod must not carry volume %q", v)
		}
	}
	runner := containerByName(t, pod, "runner")
	if runner.Command != nil {
		t.Errorf("macOS runner must use the image CMD, not a Command override; got %v", runner.Command)
	}
	if envValue(runner.Env, "TUIST_RUNNER_DISPATCH_URL") != "http://dispatch" {
		t.Errorf("macOS runner dispatch URL = %q, want public http://dispatch", envValue(runner.Env, "TUIST_RUNNER_DISPATCH_URL"))
	}
	if pod.Spec.AutomountServiceAccountToken == nil || !*pod.Spec.AutomountServiceAccountToken {
		t.Errorf("macOS pod must keep default SA token automount on; got %v", pod.Spec.AutomountServiceAccountToken)
	}
}

func TestBuild_RunnerMirrorsDiagLogToStdout(t *testing.T) {
	// ACTIONS_RUNNER_PRINT_LOG_TO_STDOUT=1 streams the actions/runner
	// _diag log to the runner's stdout so an abnormal exit's reason
	// survives in Loki after the Pod is reaped. It belongs on the runner
	// container in every shape, since that's where the runner binary runs.
	for _, os := range []string{"linux", ""} {
		pod := build(t, basePool(os))
		runner := containerByName(t, pod, "runner")
		if got := envValue(runner.Env, "ACTIONS_RUNNER_PRINT_LOG_TO_STDOUT"); got != "1" {
			t.Errorf("os=%q: runner ACTIONS_RUNNER_PRINT_LOG_TO_STDOUT = %q, want \"1\"; env %+v", os, got, runner.Env)
		}
	}

	// The poller runs dispatch-poll.sh, not the runner binary, so it must
	// not carry the flag.
	pod := build(t, basePool("linux"))
	poller := initContainerByName(t, pod, "poller")
	if got := envValue(poller.Env, "ACTIONS_RUNNER_PRINT_LOG_TO_STDOUT"); got != "" {
		t.Errorf("poller must not carry ACTIONS_RUNNER_PRINT_LOG_TO_STDOUT; got %q", got)
	}
}

func containerByName(t *testing.T, pod *corev1.Pod, name string) corev1.Container {
	t.Helper()
	for _, c := range pod.Spec.Containers {
		if c.Name == name {
			return c
		}
	}
	t.Fatalf("container %q not found; got %+v", name, pod.Spec.Containers)
	return corev1.Container{}
}

func initContainerByName(t *testing.T, pod *corev1.Pod, name string) corev1.Container {
	t.Helper()
	for _, c := range pod.Spec.InitContainers {
		if c.Name == name {
			return c
		}
	}
	t.Fatalf("init container %q not found; got %+v", name, pod.Spec.InitContainers)
	return corev1.Container{}
}

func envValue(env []corev1.EnvVar, name string) string {
	for _, e := range env {
		if e.Name == name {
			return e.Value
		}
	}
	return ""
}

// initContainer returns the init container with the given name.
// Looking them up by name rather than index keeps these tests from
// churning every time a sidecar is added ahead of another.
func initContainer(t *testing.T, pod *corev1.Pod, name string) corev1.Container {
	t.Helper()
	for _, c := range pod.Spec.InitContainers {
		if c.Name == name {
			return c
		}
	}
	t.Fatalf("pod has no %q init container; got %+v", name, pod.Spec.InitContainers)
	return corev1.Container{}
}

func hasVolumeMount(mounts []corev1.VolumeMount, want corev1.VolumeMount) bool {
	for _, m := range mounts {
		if m.Name == want.Name && m.MountPath == want.MountPath {
			return true
		}
	}
	return false
}

func hasVolume(volumes []corev1.Volume, name string) bool {
	for _, v := range volumes {
		if v.Name == name {
			return true
		}
	}
	return false
}

// A runner Pod tolerates a reservation held for its OWN pool and no
// other, which is what makes a reserved node stop admitting everyone
// else while the seats it is clearing accumulate.
func assertReservationToleration(t *testing.T, pod *corev1.Pod, poolName string) {
	t.Helper()

	for _, tol := range pod.Spec.Tolerations {
		if tol.Key != ReservationTaintKey {
			continue
		}
		if tol.Value != poolName {
			t.Errorf("reservation toleration value = %q, want the pool's own name %q", tol.Value, poolName)
		}
		if tol.Operator != corev1.TolerationOpEqual {
			t.Errorf("reservation toleration operator = %q, want Equal so it matches only this pool", tol.Operator)
		}
		if tol.Effect != corev1.TaintEffectNoSchedule {
			t.Errorf("reservation toleration effect = %q, want NoSchedule", tol.Effect)
		}
		return
	}
	t.Errorf("no %s toleration on the Pod: %+v", ReservationTaintKey, pod.Spec.Tolerations)
}

func TestReservationValueFallsBackToADigestForUnusableNames(t *testing.T) {
	long := strings.Repeat("a", 80)
	got := ReservationValue(long)

	if got == long {
		t.Fatalf("a name too long for a label value must not be used verbatim")
	}
	if len(got) > 63 {
		t.Fatalf("ReservationValue = %q (%d chars), want a valid label value", got, len(got))
	}
	if ReservationValue(long) != got {
		t.Fatalf("ReservationValue must be deterministic")
	}
}

func TestCacheVolumesArePrivateAndVisibleToDocker(t *testing.T) {
	pool := basePool("linux")
	pool.Spec.CacheVolumeRoot = "/var/lib/cache"
	pool.Spec.CacheVolumeURL = "http://agent:8090"
	pod := build(t, pool)
	dind := initContainer(t, pod, "dind")
	if !strings.Contains(strings.Join(dind.Args, " "), "tuist-cache-volume mount-server "+workPath+"/.tuist-cache-mount.sock "+workPath+"/_tuist_cache") {
		t.Fatal("missing pod-scoped mount broker")
	}
	if !strings.Contains(strings.Join(dind.StartupProbe.Exec.Command, " "), "test -S "+workPath+"/.tuist-cache-mount.sock") {
		t.Fatal("runner can start before mount broker")
	}
	if pod.Spec.ShareProcessNamespace != nil && *pod.Spec.ShareProcessNamespace {
		t.Fatal("volume mounting exposes other sidecars' process namespaces")
	}
	found := false
	for _, v := range pod.Spec.Volumes {
		if v.Name == "cache-volumes" {
			found = true
			if v.HostPath == nil || v.HostPath.Path != "/var/lib/cache/pods" {
				t.Fatalf("wrong source: %+v", v)
			}
			// Kubelet must never create pods/ itself: on a fresh host it would land
			// on the host disk before the cache filesystem is mounted over it.
			if v.HostPath.Type == nil || *v.HostPath.Type != corev1.HostPathDirectory {
				t.Fatalf("cache source may be created by kubelet: %+v", v.HostPath.Type)
			}
		}
	}
	if !found {
		t.Fatal("missing volume")
	}
	check := func(c corev1.Container, want bool) {
		t.Helper()
		found := false
		for _, m := range c.VolumeMounts {
			if m.Name == "cache-volumes" {
				found = true
				if m.SubPathExpr != "$(TUIST_CACHE_VOLUME_UID)" || m.MountPath != workPath+"/_tuist_cache" {
					t.Fatalf("unscoped cache mount in %s: %+v", c.Name, m)
				}
			}
		}
		if found != want {
			t.Fatalf("cache visibility in %s = %t", c.Name, found)
		}
	}
	for _, c := range pod.Spec.Containers {
		check(c, c.Name == "runner")
	}
	for _, c := range pod.Spec.InitContainers {
		check(c, c.Name == "dind")
	}
	for _, c := range append(pod.Spec.Containers, pod.Spec.InitContainers...) {
		if c.Name == "runner" || c.Name == "dind" {
			found := false
			for _, e := range c.Env {
				if e.Name == "TUIST_CACHE_VOLUME_UID" && e.ValueFrom.FieldRef.FieldPath == "metadata.uid" {
					found = true
				}
			}
			if !found {
				t.Fatal("missing UID subpath source")
			}
		}
	}
	pool.Spec.RuntimeClass = "runc"
	if _, err := Build(pool, "p", "sa", "url", "", "", "", "", "", "", ""); err == nil {
		t.Fatal("accepted cache mounts outside Kata")
	}
}

func TestMetricsSidecarReadsTheDindReportOnlyOnCacheVolumePools(t *testing.T) {
	pool := basePool("linux")
	pool.Spec.CacheVolumeRoot = "/var/lib/cache"
	pool.Spec.CacheVolumeURL = "http://agent:8090"
	metrics := initContainerByName(t, build(t, pool), "metrics")
	want := corev1.VolumeMount{Name: "dind-sock", MountPath: "/var/run/tuist-dind", ReadOnly: true}
	if !slices.Contains(metrics.VolumeMounts, want) {
		t.Fatalf("metrics mounts = %+v, want %+v", metrics.VolumeMounts, want)
	}
	if got := envValue(metrics.Env, "TUIST_RUNNER_DIND_MEMORY_FILE"); got != "/var/run/tuist-dind/tuist-dind-memory" {
		t.Fatalf("TUIST_RUNNER_DIND_MEMORY_FILE = %q", got)
	}

	// Pools without cache volumes run no reporter, so their Pods stay as
	// they are instead of rolling for a mount nothing writes to.
	pool.Spec.CacheVolumeRoot = ""
	pool.Spec.CacheVolumeURL = ""
	for _, mount := range initContainerByName(t, build(t, pool), "metrics").VolumeMounts {
		if mount.Name == "dind-sock" {
			t.Fatalf("metrics mounts dind-sock without cache volumes: %+v", mount)
		}
	}
}

func TestCacheReadinessIsPreferredRatherThanRequired(t *testing.T) {
	pool := basePool("linux")
	pool.Spec.CacheVolumeRoot = "/var/lib/cache"
	pool.Spec.CacheVolumeURL = "http://agent:8090"
	pod := build(t, pool)
	if _, exists := pod.Spec.NodeSelector["tuist.dev/linux-cache-volumes"]; exists {
		t.Fatal("cache readiness blocks ordinary jobs")
	}
	if pod.Spec.NodeSelector["node.cluster.x-k8s.io/pool"] != pool.Spec.FleetSelector {
		t.Fatal("lost fleet isolation")
	}
	affinity := pod.Spec.Affinity.NodeAffinity
	for _, term := range affinity.RequiredDuringSchedulingIgnoredDuringExecution.NodeSelectorTerms {
		for _, expr := range term.MatchExpressions {
			if expr.Key == "tuist.dev/linux-cache-volumes" {
				t.Fatal("cache readiness is required")
			}
		}
	}
	preferences := affinity.PreferredDuringSchedulingIgnoredDuringExecution
	if len(preferences) != 1 || preferences[0].Preference.MatchExpressions[0].Key != "tuist.dev/linux-cache-volumes" {
		t.Fatal("missing readiness preference", preferences)
	}
	pool.Spec.CacheVolumeRoot = ""
	pool.Spec.CacheVolumeURL = ""
	if prefs := build(t, pool).Spec.Affinity.NodeAffinity.PreferredDuringSchedulingIgnoredDuringExecution; len(prefs) != 0 {
		t.Fatal("changed scheduling for disabled cache fleet")
	}
}

// Small Linux runners pack onto hosts already running runners, so whole hosts
// stay free for 16 vCPU shapes instead of every host keeping a few vCPU used.
func TestLinuxRunnersPreferHostsWithRunners(t *testing.T) {
	for _, cache := range []bool{true, false} {
		pool := basePool("linux")
		if cache {
			pool.Spec.CacheVolumeRoot = "/var/lib/cache"
			pool.Spec.CacheVolumeURL = "http://agent:8090"
		}
		affinity := build(t, pool).Spec.Affinity
		if affinity == nil || affinity.PodAffinity == nil {
			t.Fatalf("cache=%v: no packing preference", cache)
		}
		if affinity.PodAffinity.RequiredDuringSchedulingIgnoredDuringExecution != nil ||
			(affinity.PodAntiAffinity != nil && affinity.PodAntiAffinity.RequiredDuringSchedulingIgnoredDuringExecution != nil) {
			t.Fatalf("cache=%v: packing must be preferred only", cache)
		}
		terms := affinity.PodAffinity.PreferredDuringSchedulingIgnoredDuringExecution
		if len(terms) != 1 || terms[0].PodAffinityTerm.TopologyKey != "kubernetes.io/hostname" ||
			terms[0].PodAffinityTerm.LabelSelector.MatchLabels["tuist.dev/runner"] != "true" {
			t.Fatalf("cache=%v: packing term = %+v", cache, terms)
		}
	}
	if affinity := build(t, basePool("darwin")).Spec.Affinity; affinity.PodAffinity != nil {
		t.Fatal("macOS Pods are placed by golden image, not packing")
	}
}

func TestPreferCacheVolumeNode(t *testing.T) {
	p := basePool("")
	pod := build(t, p)

	PreferCacheVolumeNode(pod, "b03")

	terms := pod.Spec.Affinity.NodeAffinity.PreferredDuringSchedulingIgnoredDuringExecution
	if len(terms) != 3 {
		t.Fatalf("terms = %+v, want the golden, session-free and one volume preference", terms)
	}
	if terms[0].Preference.MatchExpressions[0].Key != GoldenNodeAffinityKey(p.Spec.Image) {
		t.Fatal("the golden preference must stay first")
	}
	field := terms[2].Preference.MatchFields[0]
	if field.Key != "metadata.name" || field.Operator != corev1.NodeSelectorOpIn || strings.Join(field.Values, ",") != "b03" {
		t.Fatalf("volume preference = %+v, want metadata.name In [b03]", field)
	}
	// A host without the golden pulls the image for minutes; a session on a
	// full host waits or moves cold; a host without a volume only starts that
	// volume cold.
	if !(terms[0].Weight > terms[1].Weight && terms[1].Weight > terms[2].Weight) {
		t.Fatalf("weights golden %d, session-free %d, volume %d, want strictly decreasing", terms[0].Weight, terms[1].Weight, terms[2].Weight)
	}
}

func TestPreferCacheVolumeNodeLeavesThePodAloneWithoutANode(t *testing.T) {
	pod := build(t, basePool("linux"))
	PreferCacheVolumeNode(pod, "")
	if prefs := pod.Spec.Affinity.NodeAffinity.PreferredDuringSchedulingIgnoredDuringExecution; len(prefs) != 0 {
		t.Fatalf("node preferences = %+v, want none", prefs)
	}
}

// A rack fleet spans every site whose runners are on. A pool with no site
// places its Pods anywhere in it, exactly as before sites were selectable; a
// pool that names one pins them to that site's Nodes.
func TestBuild_MacOSSitePin(t *testing.T) {
	unpinned := build(t, basePool(""))
	if _, ok := unpinned.Spec.NodeSelector[RackSiteNodeLabel]; ok {
		t.Errorf("a pool without a site selects %s: %v", RackSiteNodeLabel, unpinned.Spec.NodeSelector)
	}
	if got, want := len(unpinned.Spec.NodeSelector), 3; got != want {
		t.Errorf("nodeSelector has %d entries, want %d: %v", got, want, unpinned.Spec.NodeSelector)
	}

	pool := basePool("")
	pool.Spec.Site = "ber1"
	pinned := build(t, pool)
	if got, want := pinned.Spec.NodeSelector[RackSiteNodeLabel], "ber1"; got != want {
		t.Errorf("nodeSelector %s = %q, want %q", RackSiteNodeLabel, got, want)
	}
	if got, want := pinned.Spec.NodeSelector["tuist.dev/fleet"], "fleet-x"; got != want {
		t.Errorf("nodeSelector fleet = %q, want %q", got, want)
	}
}

// Without the Docker cache the sidecar's command must stay byte for byte what
// pools run today: any change replaces every Pod of every pool.
func TestDockerCacheOffKeepsTheSidecarCommand(t *testing.T) {
	pool := basePool("linux")
	pool.Spec.CacheVolumeRoot = "/var/lib/cache"
	pool.Spec.CacheVolumeURL = "http://agent:8090"
	dind := initContainer(t, build(t, pool), "dind")
	want := "set -e && ulimit -n 1048576 && mkdir -p /sys/fs/cgroup/init && (xargs -rn1 < /sys/fs/cgroup/cgroup.procs > /sys/fs/cgroup/init/cgroup.procs || :) && sed -e 's/ / +/g' -e 's/^/+/' < /sys/fs/cgroup/cgroup.controllers > /sys/fs/cgroup/cgroup.subtree_control && { { command -v mkfs.ext4 >/dev/null; } || apk add --no-cache e2fsprogs >/dev/null; } && mkdir -p /mnt/dind-disk && truncate -s 100G /mnt/dind-disk/disk.img && mkfs.ext4 -q -F /mnt/dind-disk/disk.img && mkdir -p /var/lib/docker && mount -o loop /mnt/dind-disk/disk.img /var/lib/docker && " +
		"until [ -x /home/runner/actions-runner/externals/tuist-cache-volume ]; do sleep 0.1; done && " +
		"rm -f " + workPath + "/.tuist-cache-mount.sock && (/home/runner/actions-runner/externals/tuist-cache-volume mount-server " + workPath + "/.tuist-cache-mount.sock " + workPath + "/_tuist_cache &); " +
		"exec dockerd --host=unix:///var/run/docker.sock --group=123 --default-ulimit nofile=1048576:1048576"
	if got := dind.Args[0]; got != want {
		t.Fatalf("sidecar command changed:\n got %s\nwant %s", got, want)
	}
}

// The sidecar replaces docker:dind's entrypoint, so it must do the image's
// cgroup v2 nesting itself before anything else starts: with the sidecar's
// processes left in its cgroup root, runc turns /docker threaded on the first
// container and then refuses every container with a memory or CPU limit.
func TestDindNestsItsProcessesBeforeStartingDocker(t *testing.T) {
	nesting := "mkdir -p /sys/fs/cgroup/init && (xargs -rn1 < /sys/fs/cgroup/cgroup.procs > /sys/fs/cgroup/init/cgroup.procs || :) && sed -e 's/ / +/g' -e 's/^/+/' < /sys/fs/cgroup/cgroup.controllers > /sys/fs/cgroup/cgroup.subtree_control && "
	plain := basePool("linux")
	cacheVolumes := basePool("linux")
	cacheVolumes.Spec.CacheVolumeRoot = "/var/lib/cache"
	cacheVolumes.Spec.CacheVolumeURL = "http://agent:8090"
	dockerCache := basePool("linux")
	dockerCache.Spec.CacheVolumeRoot = "/var/lib/cache"
	dockerCache.Spec.CacheVolumeURL = "http://agent:8090"
	dockerCache.Spec.DockerCache = true
	nested := basePool("linux")
	nested.Spec.NestedVirtualization = true
	for name, pool := range map[string]*tuistv1.RunnerPool{"plain": plain, "cache volumes": cacheVolumes, "docker cache": dockerCache, "nested virtualization": nested} {
		command := initContainer(t, build(t, pool), "dind").Args[0]
		at := strings.Index(command, nesting)
		if at < 0 {
			t.Errorf("%s: sidecar does not delegate cgroup controllers: %s", name, command)
			continue
		}
		for _, process := range []string{"dockerd", "tuist-cache-volume"} {
			if started := strings.Index(command, process); started >= 0 && started < at {
				t.Errorf("%s: %s starts before the nesting and stays in the cgroup root: %s", name, process, command)
			}
		}
	}
}

func TestDockerCacheRunsDockerdUnderTheSupervisor(t *testing.T) {
	pool := basePool("linux")
	pool.Spec.CacheVolumeRoot = "/var/lib/cache"
	pool.Spec.CacheVolumeURL = "http://agent:8090"
	pool.Spec.DockerCache = true
	pod := build(t, pool)
	reportedImage := ""
	for _, env := range pod.Spec.Containers[0].Env {
		if env.Name == "TUIST_RUNNER_IMAGE" {
			reportedImage = env.Value
		}
	}
	if reportedImage == "" || reportedImage != pod.Spec.Containers[0].Image {
		t.Fatalf("acceptance image %q does not identify the actual runner image %q", reportedImage, pod.Spec.Containers[0].Image)
	}
	dind := initContainer(t, pod, "dind")
	command := dind.Args[0]
	want := "exec /home/runner/actions-runner/externals/tuist-cache-volume dind " + workPath + "/.tuist-cache-mount.sock " + workPath + "/_tuist_cache /mnt/dind-disk/disk.img -- dockerd --host=unix:///var/run/docker.sock --group=123 --default-ulimit nofile=1048576:1048576 --max-concurrent-downloads=8"
	if !strings.HasSuffix(command, want) {
		t.Fatalf("sidecar command %s", command)
	}
	if strings.Contains(command, "mount-server") {
		t.Fatal("a second mount broker would race the supervisor's socket")
	}
	if strings.Contains(command, "util-linux") {
		t.Fatal("util-linux replaces the BusyBox loop mount used in Kata")
	}
	if !strings.Contains(command, "cp --version 2>/dev/null | grep -q coreutils; } || apk add --no-cache e2fsprogs coreutils") {
		t.Fatal("BuildKit merges need GNU cp to preserve overlay xattrs")
	}
	if !strings.Contains(strings.Join(dind.StartupProbe.Exec.Command, " "), "test -S "+workPath+"/.tuist-cache-mount.sock") {
		t.Fatal("runner can start before the supervisor's socket")
	}
}

func TestDockerCacheNeedsCacheVolumes(t *testing.T) {
	pool := basePool("linux")
	pool.Spec.DockerCache = true
	if _, err := Build(pool, "pod", "sa", "http://dispatch", "http://dispatch-internal", "docker:dind", "", "", "10.0.0.10", "cluster.local", ""); err == nil {
		t.Fatal("built a Docker cache pool without cache volumes")
	}
}

func TestBuild_MacOSSandboxWarmPoolHoldsNoCredentialAndNeedsAWarmHost(t *testing.T) {
	pool := basePool("darwin")
	pool.Labels = map[string]string{MacosSandboxWarmLabel: "true"}
	pool.Spec.PodMemoryMB = 8192
	pod := build(t, pool)

	if pod.Labels[MacosSandboxWarmLabel] != "true" || pod.Spec.NodeSelector[MacosSandboxWarmHostLabel] != "v1" {
		t.Fatalf("warm Pod not labelled or not pinned to warm hosts: labels=%v selector=%v", pod.Labels, pod.Spec.NodeSelector)
	}
	// A larger warm VM reserves more disk, so it selects the label tart-kubelet
	// advertises only with room for that shape, never the 8 GiB one.
	pool.Spec.PodMemoryMB = 24576
	large := build(t, pool)
	if large.Spec.NodeSelector["tuist.dev/macos-sandbox-warm-host-24576"] != "v1" || large.Spec.NodeSelector[MacosSandboxWarmHostLabel] != "" {
		t.Fatalf("24 GiB warm Pod selector = %v", large.Spec.NodeSelector)
	}
	if _, ok := pod.Annotations[MacosSandboxSnapshotAnnotation]; ok {
		t.Fatal("a plain warm Pod names a disk snapshot")
	}
	// A repository's warm pool boots its snapshot, only on hosts holding it.
	pool.Annotations = map[string]string{MacosSandboxSnapshotAnnotation: "3cd24213-90b6-4110-8718-1f117549677c"}
	repository := build(t, pool)
	if repository.Annotations[MacosSandboxSnapshotAnnotation] != "3cd24213-90b6-4110-8718-1f117549677c" ||
		repository.Spec.NodeSelector["tuist.dev/macos-sandbox-snapshot-3cd24213-90b6-4110-8718-1f117549677c"] != "v1" {
		t.Fatalf("repository warm Pod annotations=%v selector=%v", repository.Annotations, repository.Spec.NodeSelector)
	}
	if pod.Spec.AutomountServiceAccountToken == nil || *pod.Spec.AutomountServiceAccountToken {
		t.Fatal("warm Pod mounts a ServiceAccount token")
	}
	// A warm VM boots only an image its host prepared as a sandbox template.
	// On 2026-12-19 no host had prepared held bundle-26's new image, and its
	// warm pool failed a Pod every 3 s for 16 hours. The label key is the one
	// tart-kubelet derives for the image (macosandbox.ImageHostLabel).
	pool.Annotations = nil
	pool.Spec.Image = "ghcr.io/tuist/tuist-runner@sha256:56c56d0fec7123d13ac01be4cbc0e9a8ccaa3e6b8a59bfe59ba7cf97c241d7ce"
	gated := build(t, pool)
	for _, host := range []struct {
		name   string
		labels map[string]string
		want   bool
	}{
		{"prepared the image", map[string]string{"tuist.dev/macos-sandbox-image-labels": "v1", "tuist.dev/macos-sandbox-image-969cf02ce3db6f75": "v1"}, true},
		{"prepared only another image", map[string]string{"tuist.dev/macos-sandbox-image-labels": "v1", "tuist.dev/macos-sandbox-image-0123456789abcdef": "v1"}, false},
		{"prepared nothing yet", map[string]string{"tuist.dev/macos-sandbox-image-labels": "v1"}, false},
		{"runs a kubelet without image labels", map[string]string{}, true},
	} {
		if got := requiredNodeAffinityMatches(gated, host.labels); got != host.want {
			t.Errorf("warm Pod schedules on a host that %s: %v, want %v", host.name, got, host.want)
		}
	}
	// CI Pods never wait on a sandbox template.
	ciPool := basePool("darwin")
	ciPool.Spec.Image = pool.Spec.Image
	if !requiredNodeAffinityMatches(build(t, ciPool), map[string]string{"tuist.dev/macos-sandbox-image-labels": "v1"}) {
		t.Fatal("a CI Pod requires a prepared sandbox template")
	}
	if len(pod.Spec.Containers[0].Env) != 0 || len(pod.Spec.Volumes) != 0 {
		t.Fatalf("warm Pod carries dispatch env or volumes: %v %v", pod.Spec.Containers[0].Env, pod.Spec.Volumes)
	}

	// A warm VM becomes a session itself, so it need not avoid hosts holding one.
	if terms := pod.Spec.Affinity.NodeAffinity.PreferredDuringSchedulingIgnoredDuringExecution; len(terms) != 1 || terms[0].Preference.MatchExpressions[0].Key == MacosSandboxSessionsLabel {
		t.Fatalf("warm Pod preferences = %+v, want only the golden one", terms)
	}

	ci := build(t, basePool("darwin"))
	if _, ok := ci.Labels[MacosSandboxWarmLabel]; ok || ci.Spec.NodeSelector[MacosSandboxWarmHostLabel] != "" || len(ci.Spec.Containers[0].Env) == 0 {
		t.Fatal("an unlabelled darwin pool changed shape")
	}
}

func hasMount(mounts []corev1.VolumeMount, name, path string) bool {
	for _, m := range mounts {
		if m.Name == name && m.MountPath == path {
			return true
		}
	}
	return false
}

func TestBuild_RefusesImagePoolWithoutAgentImage(t *testing.T) {
	pool := basePool("linux")
	pool.Spec.ImagePool = true
	if _, err := Build(pool, "pod-name", "sa-name", "http://dispatch", "http://internal-dispatch", testDindImage, "ghcr.io/tuist/sidecar:test", "", "", "", ""); err == nil {
		t.Fatal("Build returned no error for an image pool without agentImage")
	}
}

// A half-host shape (8 vCPU on a RISE-L) seats two per host only when the
// second lands beside the first and small runners leave that half free. A
// rollout's candidate pool is the same shape, so its Pods pair with the line's.
func TestPairOnHostPairsTheShapeAndKeepsOthersAway(t *testing.T) {
	pairPool := func(name string) *tuistv1.RunnerPool {
		pool := basePool("linux")
		pool.Name = name
		pool.Spec.PodCPUMilli = 14000
		pool.Spec.PodMemoryMB = 32768
		pool.Spec.PairOnHost = true
		return pool
	}
	line := build(t, pairPool("linux-8vcpu-32gb"))
	candidate := build(t, pairPool("linux-8vcpu-32gb-candidate"))
	small := build(t, basePool("linux"))

	// matches reports whether a preferred term of `of` selects pod `on`.
	matches := func(terms []corev1.WeightedPodAffinityTerm, on *corev1.Pod) bool {
		for _, term := range terms {
			if term.PodAffinityTerm.TopologyKey != "kubernetes.io/hostname" {
				t.Fatalf("term %+v is not per host", term)
			}
			selector, err := metav1.LabelSelectorAsSelector(term.PodAffinityTerm.LabelSelector)
			if err != nil {
				t.Fatal(err)
			}
			if selector.Matches(labels.Set(on.Labels)) {
				return true
			}
		}
		return false
	}
	attracts := func(of, on *corev1.Pod) bool {
		return of.Spec.Affinity.PodAffinity != nil && matches(of.Spec.Affinity.PodAffinity.PreferredDuringSchedulingIgnoredDuringExecution, on)
	}
	repels := func(of, on *corev1.Pod) bool {
		return of.Spec.Affinity.PodAntiAffinity != nil && matches(of.Spec.Affinity.PodAntiAffinity.PreferredDuringSchedulingIgnoredDuringExecution, on)
	}

	for _, c := range []struct {
		name             string
		of, on           *corev1.Pod
		attracts, repels bool
	}{
		{"pair beside its own shape", line, line, true, false},
		{"pair beside the candidate's", line, candidate, true, false},
		{"candidate beside the line's", candidate, line, true, false},
		{"pair ignores small runners", line, small, false, false},
		{"small avoids a pair Pod", small, line, false, true},
		{"small avoids a candidate pair Pod", small, candidate, false, true},
		{"small packs with small", small, small, true, false},
	} {
		if got := attracts(c.of, c.on); got != c.attracts {
			t.Errorf("%s: attracts = %v, want %v", c.name, got, c.attracts)
		}
		if got := repels(c.of, c.on); got != c.repels {
			t.Errorf("%s: repels = %v, want %v", c.name, got, c.repels)
		}
	}

	// A different shape with pairing on pairs only with itself.
	other := pairPool("linux-8vcpu-16gb")
	other.Spec.PodMemoryMB = 16384
	if attracts(build(t, other), line) {
		t.Error("an 8vcpu-16gb pair Pod prefers an 8vcpu-32gb host")
	}
}

// Only pools with largeShapeHosts may land on a large-shape host, and they
// prefer it; every other Linux pool requires the label absent.
func TestLargeShapeHostsKeepSmallPoolsOff(t *testing.T) {
	small := basePool("linux")
	borrower := basePool("linux")
	borrower.Spec.BorrowLargeShapeHosts = true
	pool := basePool("linux")
	pool.Spec.LargeShapeHosts = true

	largeHost := map[string]string{LargeShapeHostLabel: "true"}
	lent := map[string]string{LargeShapeHostLabel: "true", LargeShapeLentLabel: ReservationValue(borrower.Name)}
	lentToOther := map[string]string{LargeShapeHostLabel: "true", LargeShapeLentLabel: "other"}
	execution := map[string]string{RemoteExecutionHostLabel: "true"}
	for _, c := range []struct {
		name   string
		pool   *tuistv1.RunnerPool
		labels map[string]string
		want   bool
	}{
		{"small on a shared host", small, nil, true},
		{"small on a large-shape host", small, largeHost, false},
		{"small on a lent host", small, lent, false},
		{"small on an execution host", small, execution, true},
		{"borrower on a shared host", borrower, nil, true},
		{"borrower on a large-shape host", borrower, largeHost, false},
		{"borrower on a host lent to it", borrower, lent, true},
		{"borrower on a host lent to another pool", borrower, lentToOther, false},
		{"large on a shared host", pool, nil, true},
		{"large on a large-shape host", pool, largeHost, true},
		{"large on an execution host", pool, execution, false},
	} {
		pod := build(t, c.pool)
		// A shard storage site takes the host out until it is on the
		// private network, whatever its host group.
		for _, network := range []struct {
			name   string
			labels map[string]string
			usable bool
		}{
			{"no storage site", nil, true},
			{"site, not enrolled", map[string]string{ShardStorageSiteLabel: "gra"}, false},
			{"site, enrolled", map[string]string{ShardStorageSiteLabel: "gra", PrivateNetworkLabel: "pn-1"}, true},
		} {
			labels := maps.Clone(network.labels)
			if labels == nil {
				labels = map[string]string{}
			}
			maps.Copy(labels, c.labels)
			if got, want := requiredNodeAffinityMatches(pod, labels), c.want && network.usable; got != want {
				t.Errorf("%s, %s: matches = %v, want %v", c.name, network.name, got, want)
			}
		}
	}

	large := build(t, pool).Spec.Affinity.NodeAffinity
	prefs := large.PreferredDuringSchedulingIgnoredDuringExecution
	if len(prefs) != 1 || prefs[0].Preference.MatchExpressions[0].Key != LargeShapeHostLabel || prefs[0].Preference.MatchExpressions[0].Operator != corev1.NodeSelectorOpIn {
		t.Fatalf("large pool preferences %+v, want %s In", prefs, LargeShapeHostLabel)
	}
}

// requiredNodeAffinityMatches reports whether a Node with labels satisfies
// pod's required node affinity: its terms are ORed, each term's expressions
// ANDed, as kube-scheduler evaluates them.
func requiredNodeAffinityMatches(pod *corev1.Pod, labels map[string]string) bool {
	if pod.Spec.Affinity == nil || pod.Spec.Affinity.NodeAffinity == nil ||
		pod.Spec.Affinity.NodeAffinity.RequiredDuringSchedulingIgnoredDuringExecution == nil {
		return true
	}
	for _, term := range pod.Spec.Affinity.NodeAffinity.RequiredDuringSchedulingIgnoredDuringExecution.NodeSelectorTerms {
		matches := true
		for _, expr := range term.MatchExpressions {
			value, has := labels[expr.Key]
			switch expr.Operator {
			case corev1.NodeSelectorOpExists:
				matches = matches && has
			case corev1.NodeSelectorOpDoesNotExist:
				matches = matches && !has
			case corev1.NodeSelectorOpIn:
				matches = matches && has && slices.Contains(expr.Values, value)
			case corev1.NodeSelectorOpNotIn:
				matches = matches && !(has && slices.Contains(expr.Values, value))
			default:
				matches = false
			}
		}
		if matches {
			return true
		}
	}
	return false
}
