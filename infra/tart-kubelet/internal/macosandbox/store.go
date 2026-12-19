package macosandbox

import (
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/pkg/nodekey"
	"github.com/tuist/tuist/infra/tart-kubelet/internal/satoken"
	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/types"
	"k8s.io/client-go/kubernetes"
)

// A host whose Node carries StoreLabel=StoreEncrypted keeps its sandbox store
// on an encrypted APFS volume ("Encrypted store" in macos-sandboxes.md). The
// volume's key is the host's sandbox node key, which the server releases to a
// token bound to the host's control Pod, so a rebooted host's store stays
// locked until the server lets it in, and deleting the key erases it.
const (
	// StoreLabel is set by hand, so it stays outside tuist.dev/, whose Node
	// labels the heartbeat prunes unless tart-kubelet advertises them.
	StoreLabel     = "sandboxes.tuist.dev/macos-store"
	StoreEncrypted = "encrypted"
	// StoreResetAnnotation=true on the Node lets the host delete a store
	// volume the server's key cannot unlock and create a new one. Such a
	// volume's data is already unreadable (its key is gone), but deleting it
	// is still a person's decision. The host removes the annotation after.
	StoreResetAnnotation = "sandboxes.tuist.dev/macos-store-reset"
	storeVolumeName      = "TuistSandboxes"
)

// storeVolumes creates, unlocks and mounts the store's APFS volume
// (store_darwin.go). A variable so tests on other systems substitute a fake.
type storeVolumes interface {
	// Mounted reports whether the store volume is mounted exactly at path.
	Mounted(ctx context.Context, path string) (bool, error)
	// Device names the store volume's device, "" when there is none.
	Device(ctx context.Context) (string, error)
	// Create adds the encrypted volume to the boot container, mounted at path
	// and owned by this process's user.
	Create(ctx context.Context, path string, passphrase []byte) error
	// Unlock unlocks device and mounts it at path.
	Unlock(ctx context.Context, device, path string, passphrase []byte) error
	// Delete deletes the store volume device.
	Delete(ctx context.Context, device string) error
}

// Store opens the encrypted sandbox store before the service touches Root.
type Store struct {
	Root string
	// Images holds the store's Tart image cache on the Data volume, beside the
	// CI store, so seeding keeps cloning template images instead of copying
	// them. They are Tuist's published images, not sandbox data: on stacked
	// images every write of a sandbox lands in its VM's own overlay.asif.
	Images string
	// Runtimes holds the built sandbox runtimes on the Data volume too: they
	// are built from Tuist's source, and keeping them through a conversion
	// spares the host a runtime rebuild (about 15 minutes) before it serves.
	Runtimes string
	Volumes  storeVolumes
	// Key fetches the host's node key with the control Pod's identity.
	Key func(ctx context.Context, control *corev1.Pod, cfg Config) ([]byte, error)
}

// open makes Root the mounted encrypted volume, creating it on a store with
// no sandboxes. It returns errStoreNotConvertible when the plain store still
// holds sandboxes, which keep running there. With reset, a volume the key
// cannot unlock is deleted and created again, and reset reports it did.
func (s *Store) open(ctx context.Context, control *corev1.Pod, cfg Config, reset bool) (wasReset bool, err error) {
	mounted, err := s.Volumes.Mounted(ctx, s.Root)
	if err != nil {
		return false, err
	}
	if !mounted {
		device, err := s.Volumes.Device(ctx)
		if err != nil {
			return false, err
		}
		if device == "" {
			if err := convertible(s.Root); err != nil {
				return false, err
			}
		}
		key, err := s.Key(ctx, control, cfg)
		if err != nil {
			return false, fmt.Errorf("fetch the sandbox store key: %w", err)
		}
		passphrase := []byte(hex.EncodeToString(key))
		clear(key)
		defer clear(passphrase)
		if device != "" {
			if err := s.Volumes.Unlock(ctx, device, s.Root, passphrase); err != nil {
				if !reset {
					return false, fmt.Errorf("unlock the sandbox store: %w", err)
				}
				slog.Warn("deleting the macOS sandbox store volume the node key cannot unlock", "device", device, "error", err)
				if err := s.Volumes.Delete(ctx, device); err != nil {
					return false, fmt.Errorf("delete the sandbox store volume: %w", err)
				}
				device, wasReset = "", true
			}
		}
		if device == "" {
			if err := s.create(ctx, passphrase); err != nil {
				return wasReset, err
			}
		}
		if mounted, err = s.Volumes.Mounted(ctx, s.Root); err != nil {
			return wasReset, err
		} else if !mounted {
			return wasReset, errors.New("the sandbox store volume did not mount at the store")
		}
	}
	return wasReset, s.link()
}

var errStoreNotConvertible = errors.New("the plain sandbox store still holds sandboxes")

// convertible refuses a plain store that holds a sandbox, a warm VM or a disk
// snapshot: those are customer data the volume would hide, so the host is
// drained (archived) first.
func convertible(root string) error {
	records, err := os.ReadDir(filepath.Join(root, "records"))
	if err != nil && !os.IsNotExist(err) {
		return err
	}
	for _, r := range records {
		if strings.HasSuffix(r.Name(), ".json") {
			return errStoreNotConvertible
		}
	}
	vms, err := os.ReadDir(filepath.Join(root, "tart", "vms"))
	if err != nil && !os.IsNotExist(err) {
		return err
	}
	for _, vm := range vms {
		for _, prefix := range []string{sandboxVMPrefix, warmVMPrefix, snapshotVMPrefix} {
			if strings.HasPrefix(vm.Name(), prefix) {
				return errStoreNotConvertible
			}
		}
	}
	return nil
}

// create keeps the plain store's image cache and runtimes and moves the rest
// aside before the volume mounts over Root, then deletes it: guest tools and
// the configuration are rewritten on the volume.
func (s *Store) create(ctx context.Context, passphrase []byte) error {
	for _, d := range s.dataDirs() {
		if err := keep(filepath.Join(s.Root, d.path), d.target); err != nil {
			return err
		}
	}
	aside := s.Root + ".plain"
	if err := os.RemoveAll(aside); err != nil {
		return err
	}
	if err := os.Rename(s.Root, aside); err != nil && !os.IsNotExist(err) {
		return err
	}
	if err := os.MkdirAll(s.Root, 0700); err != nil {
		return err
	}
	// Written before the volume, so a host interrupted while creating it
	// still looks for it after the label is gone.
	if err := os.WriteFile(s.marker(), nil, 0600); err != nil {
		return err
	}
	if err := s.Volumes.Create(ctx, s.Root, passphrase); err != nil {
		return fmt.Errorf("create the sandbox store volume: %w", err)
	}
	slog.Info("created the encrypted macOS sandbox store", "root", s.Root)
	go func() {
		if err := os.RemoveAll(aside); err != nil {
			slog.Warn("delete the plain macOS sandbox store", "path", aside, "error", err)
		}
	}()
	return nil
}

// isMountPoint reports whether path is a volume's root: a device apart from
// its parent directory's.
func isMountPoint(path string) (bool, error) {
	var self, parent syscall.Stat_t
	if err := syscall.Stat(path, &self); err != nil {
		return false, err
	}
	if err := syscall.Stat(filepath.Dir(path), &parent); err != nil {
		return false, err
	}
	return self.Dev != parent.Dev, nil
}

// marker, beside Root on the Data volume, records that this host converted.
func (s *Store) marker() string { return s.Root + ".encrypted" }

// dataDirs are the store's directories that stay on the Data volume, linked
// from the encrypted one: Tart's image cache and the built runtimes.
func (s *Store) dataDirs() []dataDir {
	dirs := []dataDir{{filepath.Join("tart", "cache"), s.Images}}
	if s.Runtimes != "" {
		dirs = append(dirs, dataDir{"runtimes", s.Runtimes})
	}
	return dirs
}

// dataDir is a store directory, relative to Root, and its Data target.
type dataDir struct{ path, target string }

// keep moves the plain store's directory dir to target, a rename on the same
// volume.
func keep(dir, target string) error {
	info, err := os.Lstat(dir)
	if os.IsNotExist(err) || (err == nil && info.Mode()&os.ModeSymlink != 0) {
		return os.MkdirAll(target, 0700)
	}
	if err != nil {
		return err
	}
	if _, err := os.Stat(target); err == nil {
		return os.RemoveAll(dir)
	}
	if err := os.MkdirAll(filepath.Dir(target), 0755); err != nil {
		return err
	}
	return os.Rename(dir, target)
}

// link points each of the store's Data directories at its target.
func (s *Store) link() error {
	for _, d := range s.dataDirs() {
		if err := os.MkdirAll(d.target, 0700); err != nil {
			return err
		}
		dir := filepath.Join(s.Root, d.path)
		if err := os.MkdirAll(filepath.Dir(dir), 0700); err != nil {
			return err
		}
		if target, err := os.Readlink(dir); err == nil && target == d.target {
			continue
		} else if err == nil {
			if err := os.Remove(dir); err != nil {
				return err
			}
		} else if entries, err := os.ReadDir(dir); err == nil && len(entries) > 0 {
			// A store converted before this directory moved to Data keeps
			// its copy on the volume: paused sandboxes may run its runtimes.
			continue
		} else if err := os.RemoveAll(dir); err != nil {
			return err
		}
		if err := os.Symlink(d.target, dir); err != nil {
			return err
		}
	}
	return nil
}

// storeEncrypted reports whether the Node asks to convert to the encrypted
// store.
func storeEncrypted(node *corev1.Node) bool { return node.Labels[StoreLabel] == StoreEncrypted }

// openStore runs before the service takes the store's lock. A plain host
// returns at once. An encrypted one returns once the volume is mounted at
// Root, or a plain store that still holds sandboxes is left as it is. While
// the volume is locked CI is admitted: no sandbox VM can run from a locked
// store, and the sandbox Pods keep their capacity in the scheduler.
func (s *Service) openStore(ctx context.Context) error {
	if s.Store == nil {
		return nil
	}
	for {
		done, locked, err := s.tryOpenStore(ctx)
		s.mu.Lock()
		// Recovery decides readiness once the store is open; until then CI
		// runs only beside a store known to be locked.
		s.ready, s.err = locked && !done, err
		s.mu.Unlock()
		if done {
			return nil
		}
		slog.Warn("macOS sandbox store is locked", "error", err)
		select {
		case <-ctx.Done():
			return nil
		case <-time.After(5 * time.Second):
		}
	}
}

// tryOpenStore reports locked once the host is known to use the encrypted
// store.
func (s *Service) tryOpenStore(ctx context.Context) (done, locked bool, err error) {
	ctx, cancel := context.WithTimeout(ctx, 2*time.Minute)
	defer cancel()
	node, err := s.Kube.CoreV1().Nodes().Get(ctx, s.Node, metav1.GetOptions{})
	if err != nil {
		return false, false, err
	}
	if !storeEncrypted(node) {
		// The label only converts: a host that has the volume keeps using it,
		// or a restart would start an empty store over its sandboxes. The
		// marker tells without diskutil, so a plain host runs nothing new.
		if _, err := os.Stat(s.Store.marker()); os.IsNotExist(err) {
			return true, false, nil
		} else if err != nil {
			return false, false, err
		}
	}
	pods, err := s.Kube.CoreV1().Pods(Namespace).List(ctx, metav1.ListOptions{FieldSelector: "spec.nodeName=" + s.Node})
	if err != nil {
		return false, true, err
	}
	var control *corev1.Pod
	for i := range pods.Items {
		p := &pods.Items[i]
		if p.Spec.NodeName == s.Node && p.Labels[RoleLabel] == "control" && p.Spec.ServiceAccountName == ServiceAccount && p.DeletionTimestamp.IsZero() {
			control = p
		}
	}
	if control == nil {
		return false, true, errors.New("waiting for a control Pod to fetch the store key with")
	}
	var cfg Config
	if err := json.Unmarshal([]byte(control.Annotations[ConfigAnnotation]), &cfg); err != nil {
		return false, true, err
	}
	if err := validateConfig(cfg); err != nil {
		return false, true, err
	}
	if cfg.KeyServicePublicKey == "" {
		return false, true, errors.New("the sandbox configuration names no key-service public key")
	}
	reset, err := s.Store.open(ctx, control, cfg, node.Annotations[StoreResetAnnotation] == "true")
	if reset {
		patch := []byte(`{"metadata":{"annotations":{"` + StoreResetAnnotation + `":null}}}`)
		if _, perr := s.Kube.CoreV1().Nodes().Patch(ctx, s.Node, types.MergePatchType, patch, metav1.PatchOptions{}); perr != nil {
			slog.Warn("remove the macOS sandbox store reset annotation", "error", perr)
		}
	}
	if errors.Is(err, errStoreNotConvertible) {
		slog.Warn("keeping the plain macOS sandbox store until its sandboxes are archived", "root", s.Root)
		return true, false, nil
	}
	if err == nil {
		s.mu.Lock()
		s.encrypted, s.converting = true, false
		s.mu.Unlock()
	}
	return err == nil, true, err
}

// errConvertStore stops the running service so Start reopens the store,
// converting it.
var errConvertStore = errors.New("converting the macOS sandbox store")

// storeConversionCheckTicks is how often, in service ticks (seconds), a
// running plain store checks whether it should convert.
const storeConversionCheckTicks = 10

// storeConversionDue reports whether the Node asks for the encrypted store
// and the plain one has drained, so the service stops to convert it. While
// the Node asks and sandboxes or warm VMs remain, the host takes no new warm
// VMs (WarmHostLabels); the runners-controller's rollout deletes the warm
// Pods it has once the server reports the host empty.
func (s *Service) storeConversionDue(ctx context.Context) (bool, error) {
	s.mu.Lock()
	encrypted := s.encrypted
	s.mu.Unlock()
	if encrypted {
		return false, nil
	}
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	node, err := s.Kube.CoreV1().Nodes().Get(ctx, s.Node, metav1.GetOptions{})
	if err != nil {
		return false, err
	}
	asked := storeEncrypted(node)
	s.mu.Lock()
	s.converting = asked
	s.mu.Unlock()
	if !asked {
		return false, nil
	}
	if err := convertible(s.Root); errors.Is(err, errStoreNotConvertible) {
		return false, nil
	} else if err != nil {
		return false, err
	}
	return true, nil
}

// StoreEncryptedLabel is advertised once the store is the mounted encrypted
// volume, so the runners-controller's rollout can tell a converted host.
const StoreEncryptedLabel = "tuist.dev/macos-sandbox-store-encrypted"

// StoreLabels advertises StoreEncryptedLabel.
func (s *Service) StoreLabels(context.Context) (map[string]string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if !s.encrypted {
		return map[string]string{}, nil
	}
	return map[string]string{StoreEncryptedLabel: "true"}, nil
}

// NodeKey fetches the host's sandbox node key from the server, end to end
// with the pinned key-service key, with a token bound to the control Pod.
// It speaks the hybrid v3 transport and repeats a refused request over v2, so
// a host keeps unlocking its store against a server without v3.
func NodeKey(kube kubernetes.Interface) func(context.Context, *corev1.Pod, Config) ([]byte, error) {
	return func(ctx context.Context, control *corev1.Pod, cfg Config) ([]byte, error) {
		public, err := nodekey.ParseServerPublicKey(cfg.KeyServicePublicKey)
		if err != nil {
			return nil, err
		}
		client := &nodekey.Client{Endpoint: cfg.URL, ServerPublic: public, Tokens: controlTokens{kube: kube, pod: control}, Node: control.Spec.NodeName, Transport: nodekey.TransportV3Fallback, Warn: slog.Warn}
		ctx, cancel := context.WithTimeout(ctx, time.Minute)
		defer cancel()
		key, _, err := client.Fetch(ctx)
		return key, err
	}
}

// controlTokens mints a token for one audience bound to the control Pod.
type controlTokens struct {
	kube kubernetes.Interface
	pod  *corev1.Pod
}

func (t controlTokens) Token(ctx context.Context, audience string) (string, error) {
	minter := &satoken.ClientMinter{Client: t.kube, Audiences: []string{audience}, ExpirationSeconds: 600}
	return minter.Mint(ctx, t.pod)
}
