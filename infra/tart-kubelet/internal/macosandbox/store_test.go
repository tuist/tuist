package macosandbox

import (
	"bytes"
	"context"
	"encoding/hex"
	"errors"
	"os"
	"path/filepath"
	"testing"

	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/client-go/kubernetes/fake"
	ktesting "k8s.io/client-go/testing"
)

// fakeVolumes is one APFS container: the store volume exists once created,
// opens only with the passphrase it was created with, and mounts at one path.
type fakeVolumes struct {
	passphrase []byte
	mountedAt  string
	created    int
	deleted    int
	calls      int
}

func (f *fakeVolumes) Mounted(_ context.Context, path string) (bool, error) {
	f.calls++
	return f.mountedAt == path, nil
}

func (f *fakeVolumes) Device(context.Context) (string, error) {
	f.calls++
	if f.passphrase == nil {
		return "", nil
	}
	return "disk3s7", nil
}

func (f *fakeVolumes) Create(_ context.Context, path string, passphrase []byte) error {
	f.passphrase, f.mountedAt = bytes.Clone(passphrase), path
	f.created++
	return nil
}

func (f *fakeVolumes) Delete(_ context.Context, device string) error {
	if device != "disk3s7" {
		return errors.New("no such volume")
	}
	f.passphrase, f.mountedAt = nil, ""
	f.deleted++
	return nil
}

func (f *fakeVolumes) Unlock(_ context.Context, device, path string, passphrase []byte) error {
	if device != "disk3s7" || !bytes.Equal(passphrase, f.passphrase) {
		return errors.New("wrong passphrase")
	}
	f.mountedAt = path
	return nil
}

type storeFixture struct {
	service *Service
	volumes *fakeVolumes
	key     []byte
	fetches int
}

func newStoreFixture(t *testing.T, label string, withControl bool) *storeFixture {
	t.Helper()
	node := &corev1.Node{ObjectMeta: metav1.ObjectMeta{Name: "mac-1", Labels: map[string]string{}}}
	if label != "" {
		node.Labels[StoreLabel] = label
	}
	objects := []runtime.Object{node}
	if withControl {
		objects = append(objects, &corev1.Pod{ObjectMeta: metav1.ObjectMeta{
			Name: "control", Namespace: Namespace, UID: "control-1",
			Labels:      map[string]string{RoleLabel: "control"},
			Annotations: map[string]string{ConfigAnnotation: `{"url":"https://tuist.dev","image":"ghcr.io/tuist/tuist-runner@sha256:abc","template":"macos","key_service_public_key":"cGluCg=="}`},
		}, Spec: corev1.PodSpec{NodeName: "mac-1", ServiceAccountName: ServiceAccount}})
	}
	dir := t.TempDir()
	f := &storeFixture{volumes: &fakeVolumes{}, key: bytes.Repeat([]byte{0xab}, 32)}
	root := filepath.Join(dir, ".macos-sandboxes")
	f.service = &Service{Kube: fake.NewSimpleClientset(objects...), Node: "mac-1", Root: root, Store: &Store{
		Root: root, Images: filepath.Join(dir, ".macos-sandbox-images"), Runtimes: filepath.Join(dir, ".macos-sandbox-runtimes"), Volumes: f.volumes,
		Key: func(_ context.Context, control *corev1.Pod, cfg Config) ([]byte, error) {
			if control.Name != "control" || cfg.KeyServicePublicKey != "cGluCg==" {
				t.Errorf("key fetched with control %q and key-service key %q", control.Name, cfg.KeyServicePublicKey)
			}
			f.fetches++
			return bytes.Clone(f.key), nil
		},
	}}
	return f
}

func write(t *testing.T, path, data string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(data), 0600); err != nil {
		t.Fatal(err)
	}
}

// A drained host converts: its template images move beside the CI store, so
// seeding still clones them, its built runtimes stay ready, and everything
// else is replaced by the volume.
func TestStoreConvertsADrainedHostKeepingItsImages(t *testing.T) {
	f := newStoreFixture(t, StoreEncrypted, true)
	root, images := f.service.Root, f.service.Store.Images
	write(t, filepath.Join(root, "tart", "cache", "content", "sha256", "aa"), "base")
	write(t, filepath.Join(root, "runtimes", "r1", "ready"), "")
	write(t, filepath.Join(root, "config.json"), "{}")

	done, _, err := f.service.tryOpenStore(context.Background())
	if err != nil || !done {
		t.Fatalf("open: done=%v err=%v", done, err)
	}
	if f.volumes.created != 1 || f.volumes.mountedAt != root {
		t.Fatalf("volume created %d times, mounted at %q", f.volumes.created, f.volumes.mountedAt)
	}
	if want := hex.EncodeToString(f.key); string(f.volumes.passphrase) != want {
		t.Fatalf("passphrase %q, want the hex node key", f.volumes.passphrase)
	}
	if target, err := os.Readlink(filepath.Join(root, "tart", "cache")); err != nil || target != images {
		t.Fatalf("cache link %q, %v", target, err)
	}
	if data, err := os.ReadFile(filepath.Join(root, "tart", "cache", "content", "sha256", "aa")); err != nil || string(data) != "base" {
		t.Fatalf("image content through the link: %q, %v", data, err)
	}
	if _, err := os.Stat(filepath.Join(root, "runtimes", "r1", "ready")); err != nil {
		t.Fatalf("the built runtime did not survive the conversion: %v", err)
	}
	if _, err := os.Stat(filepath.Join(root, "config.json")); !os.IsNotExist(err) {
		t.Fatalf("the plain store's configuration is still in the store: %v", err)
	}
}

// After a reboot the volume exists locked: the node key unlocks it, and a
// tart-kubelet restart with the volume mounted fetches no key.
func TestStoreUnlocksAnExistingVolumeWithTheNodeKey(t *testing.T) {
	f := newStoreFixture(t, StoreEncrypted, true)
	ctx := context.Background()
	if done, _, err := f.service.tryOpenStore(ctx); !done || err != nil {
		t.Fatal(err)
	}
	f.volumes.mountedAt = "" // reboot
	if done, _, err := f.service.tryOpenStore(ctx); !done || err != nil {
		t.Fatalf("unlock: %v", err)
	}
	if f.volumes.created != 1 || f.volumes.mountedAt != f.service.Root || f.fetches != 2 {
		t.Fatalf("created %d, mounted at %q, fetched %d keys", f.volumes.created, f.volumes.mountedAt, f.fetches)
	}
	if done, _, err := f.service.tryOpenStore(ctx); !done || err != nil || f.fetches != 2 {
		t.Fatalf("restart: done=%v err=%v fetches=%d", done, err, f.fetches)
	}

	// Removing the label converts no other store, but this one stays in use.
	node, err := f.service.Kube.CoreV1().Nodes().Get(ctx, "mac-1", metav1.GetOptions{})
	if err != nil {
		t.Fatal(err)
	}
	delete(node.Labels, StoreLabel)
	if _, err := f.service.Kube.CoreV1().Nodes().Update(ctx, node, metav1.UpdateOptions{}); err != nil {
		t.Fatal(err)
	}
	f.volumes.mountedAt = ""
	if done, _, err := f.service.tryOpenStore(ctx); !done || err != nil || f.volumes.mountedAt != f.service.Root {
		t.Fatalf("unlabelled host with a volume: done=%v err=%v mounted at %q", done, err, f.volumes.mountedAt)
	}

	f.key = bytes.Repeat([]byte{0xcd}, 32) // another host's key
	f.volumes.mountedAt = ""
	done, locked, err := f.service.tryOpenStore(ctx)
	if done || !locked || err == nil {
		t.Fatalf("a wrong key opened the store: done=%v locked=%v err=%v", done, locked, err)
	}
}

// A volume whose key is gone stays locked until a person annotates the Node
// for a reset; then the host deletes it, creates a new one with the current
// key, and removes the annotation.
func TestStoreResetsAVolumeTheKeyCannotUnlockOnlyWhenAsked(t *testing.T) {
	f := newStoreFixture(t, StoreEncrypted, true)
	ctx := context.Background()
	if done, _, err := f.service.tryOpenStore(ctx); !done || err != nil {
		t.Fatal(err)
	}
	f.key = bytes.Repeat([]byte{0xcd}, 32) // the key row was recreated
	f.volumes.mountedAt = ""
	if done, locked, err := f.service.tryOpenStore(ctx); done || !locked || err == nil || f.volumes.deleted != 0 {
		t.Fatalf("unannotated: done=%v locked=%v err=%v deleted=%d", done, locked, err, f.volumes.deleted)
	}

	node, err := f.service.Kube.CoreV1().Nodes().Get(ctx, "mac-1", metav1.GetOptions{})
	if err != nil {
		t.Fatal(err)
	}
	node.Annotations = map[string]string{StoreResetAnnotation: "true"}
	if _, err := f.service.Kube.CoreV1().Nodes().Update(ctx, node, metav1.UpdateOptions{}); err != nil {
		t.Fatal(err)
	}
	if done, _, err := f.service.tryOpenStore(ctx); !done || err != nil {
		t.Fatalf("reset: done=%v err=%v", done, err)
	}
	if f.volumes.deleted != 1 || f.volumes.created != 2 || f.volumes.mountedAt != f.service.Root {
		t.Fatalf("deleted %d, created %d, mounted at %q", f.volumes.deleted, f.volumes.created, f.volumes.mountedAt)
	}
	if want := hex.EncodeToString(f.key); string(f.volumes.passphrase) != want {
		t.Fatalf("new volume's passphrase %q, want the current key", f.volumes.passphrase)
	}
	if node, err = f.service.Kube.CoreV1().Nodes().Get(ctx, "mac-1", metav1.GetOptions{}); err != nil || node.Annotations[StoreResetAnnotation] != "" {
		t.Fatalf("reset annotation left on the Node: %v, %v", node.Annotations, err)
	}

	// A volume the key does unlock is never deleted, annotation or not.
	node.Annotations = map[string]string{StoreResetAnnotation: "true"}
	if _, err := f.service.Kube.CoreV1().Nodes().Update(ctx, node, metav1.UpdateOptions{}); err != nil {
		t.Fatal(err)
	}
	f.volumes.mountedAt = ""
	if done, _, err := f.service.tryOpenStore(ctx); !done || err != nil || f.volumes.deleted != 1 {
		t.Fatalf("unlockable volume: done=%v err=%v deleted=%d", done, err, f.volumes.deleted)
	}
}

// A store that still holds a sandbox, warm VM or disk snapshot stays plain:
// the volume would hide customer data the host is still serving.
func TestStoreKeepsAPlainStoreThatHoldsSandboxes(t *testing.T) {
	for name, path := range map[string]string{
		"record":   filepath.Join("records", "11111111-1111-4111-8111-111111111111.json"),
		"warm VM":  filepath.Join("tart", "vms", warmVMPrefix+"1", "config.json"),
		"snapshot": filepath.Join("tart", "vms", snapshotVMPrefix+"1", "config.json"),
	} {
		t.Run(name, func(t *testing.T) {
			f := newStoreFixture(t, StoreEncrypted, true)
			write(t, filepath.Join(f.service.Root, path), "{}")
			done, locked, err := f.service.tryOpenStore(context.Background())
			if !done || locked || err != nil {
				t.Fatalf("done=%v locked=%v err=%v", done, locked, err)
			}
			if f.volumes.created != 0 || f.fetches != 0 {
				t.Fatalf("created %d volumes, fetched %d keys", f.volumes.created, f.fetches)
			}
			if _, err := os.Stat(filepath.Join(f.service.Root, path)); err != nil {
				t.Fatal(err)
			}
		})
	}
}

// Readiness: an unlabelled host decides it in recovery as before, and an
// encrypted host waiting for its key admits CI, since nothing runs from a
// locked store.
func TestStoreReadinessWhileLocked(t *testing.T) {
	plain := newStoreFixture(t, "", true)
	if err := plain.service.openStore(context.Background()); err != nil {
		t.Fatal(err)
	}
	// A plain host runs no diskutil: one that fails must not close CI.
	if plain.service.ready || plain.volumes.calls != 0 || plain.fetches != 0 {
		t.Fatalf("plain host: ready=%v volume calls=%d fetched=%d", plain.service.ready, plain.volumes.calls, plain.fetches)
	}

	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	// Without its Node the host cannot tell a locked store from a plain one
	// still awaiting recovery.
	unknown := newStoreFixture(t, StoreEncrypted, true)
	unknown.service.Kube.(*fake.Clientset).PrependReactor("get", "nodes", func(ktesting.Action) (bool, runtime.Object, error) {
		return true, nil, errors.New("API server unavailable")
	})
	if err := unknown.service.openStore(ctx); err != nil {
		t.Fatal(err)
	}
	if unknown.service.ready {
		t.Fatal("admitted CI without reading the Node")
	}

	waiting := newStoreFixture(t, StoreEncrypted, false)
	if err := waiting.service.openStore(ctx); err != nil {
		t.Fatal(err)
	}
	if !waiting.service.ready || waiting.service.err == nil || waiting.fetches != 0 {
		t.Fatalf("locked host: ready=%v err=%v fetched=%d", waiting.service.ready, waiting.service.err, waiting.fetches)
	}
}

// The plain store is a directory on the Data volume, which diskutil info
// refuses, so it must not count as a mount point; /proc is one on Linux.
func TestIsMountPoint(t *testing.T) {
	if root, err := isMountPoint(t.TempDir()); err != nil || root {
		t.Fatalf("a plain directory: root=%v err=%v", root, err)
	}
	if root, err := isMountPoint("/proc"); err != nil || !root {
		t.Fatalf("/proc: root=%v err=%v", root, err)
	}
}

// A running plain host labelled for the encrypted store converts once its
// sandboxes and warm VMs are gone, without a restart of tart-kubelet: until
// then it keeps serving them and takes no new warm VMs, and afterwards it
// advertises the converted store for the rollout.
func TestStoreConvertsARunningHostOnceItDrains(t *testing.T) {
	f := newStoreFixture(t, "", true)
	ctx := context.Background()
	if done, _, err := f.service.tryOpenStore(ctx); !done || err != nil {
		t.Fatal(err)
	}
	if due, err := f.service.storeConversionDue(ctx); due || err != nil || f.service.converting {
		t.Fatalf("unlabelled host: due=%v err=%v converting=%v", due, err, f.service.converting)
	}

	node, err := f.service.Kube.CoreV1().Nodes().Get(ctx, "mac-1", metav1.GetOptions{})
	if err != nil {
		t.Fatal(err)
	}
	node.Labels[StoreLabel] = StoreEncrypted
	if _, err := f.service.Kube.CoreV1().Nodes().Update(ctx, node, metav1.UpdateOptions{}); err != nil {
		t.Fatal(err)
	}
	warm := filepath.Join(f.service.Root, "tart", "vms", warmVMPrefix+"1", "config.json")
	write(t, warm, "{}")
	if due, err := f.service.storeConversionDue(ctx); due || err != nil || !f.service.converting {
		t.Fatalf("host with a warm VM: due=%v err=%v converting=%v", due, err, f.service.converting)
	}
	f.service.manager, f.service.ready = &Manager{}, true
	if labels, err := f.service.WarmHostLabels(ctx); err != nil || len(labels) != 0 {
		t.Fatalf("a host waiting to convert advertised warm room: %v, %v", labels, err)
	}
	if labels, _ := f.service.StoreLabels(ctx); len(labels) != 0 {
		t.Fatalf("plain host advertised %v", labels)
	}

	if err := os.RemoveAll(filepath.Dir(warm)); err != nil {
		t.Fatal(err)
	}
	if due, err := f.service.storeConversionDue(ctx); !due || err != nil {
		t.Fatalf("drained host: due=%v err=%v", due, err)
	}
	if done, _, err := f.service.tryOpenStore(ctx); !done || err != nil || f.volumes.created != 1 {
		t.Fatalf("convert: done=%v err=%v created=%d", done, err, f.volumes.created)
	}
	if labels, _ := f.service.StoreLabels(ctx); labels[StoreEncryptedLabel] != "true" {
		t.Fatalf("converted host advertised %v", labels)
	}
	if due, err := f.service.storeConversionDue(ctx); due || err != nil || f.service.converting {
		t.Fatalf("converted host: due=%v err=%v converting=%v", due, err, f.service.converting)
	}
}
