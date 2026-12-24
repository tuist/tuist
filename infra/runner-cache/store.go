// Package cachevolumes journals private snapshot clones. The server owns cache
// identity, generations, publication and analytics; the agent fences writers.
package cachevolumes

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"sync"
	"time"
)

var component = regexp.MustCompile(`^[a-zA-Z0-9-]{1,128}$`)
var scopePattern = regexp.MustCompile(`^[a-f0-9]{64}$`)
var idPattern = regexp.MustCompile(`^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$`)

type Identity struct {
	ID             string `json:"id"`
	Account        int64  `json:"account_id"`
	Scope          string `json:"scope"`
	ParentID       string `json:"parent_id"`
	BaseGeneration int64  `json:"base_generation"`
	ImageDigest    string `json:"image_digest"`
	ContentDigest  string `json:"content_digest"`
	CanPublish     bool   `json:"can_publish"`
	// ReadOnlyReason is the server's code for why this use cannot save, empty
	// when it may. Agents pass it to the guest for the job log; nothing on the
	// host decides by it.
	ReadOnlyReason string `json:"read_only_reason,omitempty"`
	UID            int    `json:"uid"`
	// Kind is set by the host, never by a guest. A checkout starts from the
	// host-built master of its volume's clear Generation and is never published.
	Kind       string `json:"kind,omitempty"`
	Generation int64  `json:"generation,omitempty"`
	// ManagedKey is set by the host from the request when the key names a
	// Tuist-managed cache (see ManagedKey), never by the server or a guest.
	ManagedKey string `json:"managed_key,omitempty"`
	// Format is set by the host, never by a guest: FormatASIF for a volume its
	// VM gets as a hot-plugged USB disk (APFSImages.Disks), "" for an APFS
	// sparse image in the VM's share. The server keeps a lineage per format.
	Format string `json:"format,omitempty"`
	// Mount is set by the host, never by a guest: MountGuest for a custom
	// volume the job's VM loop-mounts itself, "" for one the host mounts.
	Mount string `json:"mount,omitempty"`
	// VolumeBytes is the capacity the server chose for this use. Zero from a
	// server that predates per-volume sizes.
	VolumeBytes int64 `json:"volume_bytes"`
	// HeadSizeBytes is the measured used bytes of the saved head, or zero when
	// unknown.
	HeadSizeBytes int64 `json:"head_size_bytes"`
}

// DefaultMaxVolumeBytes is the largest volume a host accepts when its agent
// configures no maximum.
const DefaultMaxVolumeBytes = 32_000_000_000

// RequestedVolumeBytes is a guest's requested capacity when it is a whole
// number of decimal GB from 1 to 100, else zero.
func RequestedVolumeBytes(bytes int64) int64 {
	if bytes < 1_000_000_000 || bytes > 100_000_000_000 || bytes%1_000_000_000 != 0 {
		return 0
	}
	return bytes
}

// RequestedSize is the capacity a guest requested. It decodes any JSON value
// and keeps only a valid size, so a malformed one never fails the request.
type RequestedSize int64

func (r *RequestedSize) UnmarshalJSON(data []byte) error {
	bytes, _ := strconv.ParseInt(string(data), 10, 64)
	*r = RequestedSize(RequestedVolumeBytes(bytes))
	return nil
}

// VolumeSize is the size the volume's image is created at: the allocated size,
// or defaultBytes when the server did not send one.
func (i Identity) VolumeSize(defaultBytes int64) int64 {
	if i.VolumeBytes > 0 {
		return i.VolumeBytes
	}
	return defaultBytes
}

// UnmeasuredVolumeBytes is what a job without a measured head is expected to
// write. GrowthBytes is the least a job is expected to add to its head.
const (
	UnmeasuredVolumeBytes = 5_000_000_000
	GrowthBytes           = 2_000_000_000
)

// ExpectedBytes is the space a job's copy is admitted with: the head's used
// bytes plus half again (at least GrowthBytes), else UnmeasuredVolumeBytes,
// never more than the volume. The image keeps its full capacity, so a job can
// write past this into space nothing reserved. The server's placement
// (`Tuist.Runners.CacheVolumes`, `reserved_bytes`) mirrors this; keep them in step.
// A Docker data root reserves its saved bytes plus DockerGrowthBytes.
func (i Identity) ExpectedBytes(defaultBytes int64) int64 {
	if i.Kind == KindDocker {
		return min(i.VolumeSize(defaultBytes), i.HeadSizeBytes+DockerGrowthBytes)
	}
	expected := int64(UnmeasuredVolumeBytes)
	if i.HeadSizeBytes > 0 {
		expected = i.HeadSizeBytes + max(GrowthBytes, i.HeadSizeBytes/2)
	}
	return min(i.VolumeSize(defaultBytes), expected)
}

// RestoreBytes is the free space restoring the head needs: its archive beside
// the expanded image, twice its used bytes, or twice the volume when unknown.
func (i Identity) RestoreBytes(defaultBytes int64) int64 {
	if i.HeadSizeBytes > 0 {
		return 2 * i.HeadSizeBytes
	}
	return 2 * i.VolumeSize(defaultBytes)
}

const KindCheckout = "checkout"

// FormatASIF is a custom or checkout volume kept as an ASIF image, which Tart
// hot-plugs into its VM as a USB disk (see APFSImages.Disks).
const FormatASIF = "asif"

// CheckoutGrowthBytes is what a checkout clone is admitted with: it shares the
// master's blocks, so only the job's writes to its workspace take new space.
const CheckoutGrowthBytes = 8_000_000_000

type Slot struct {
	Identity
	PodUID        string    `json:"pod_uid"`
	PodName       string    `json:"pod_name"`
	State         string    `json:"state"`
	Warm          bool      `json:"warm"`
	AttachMS      int64     `json:"attach_ms"`
	SizeBytes     *int64    `json:"size_bytes"`
	CapacityBytes *int64    `json:"capacity_bytes"`
	UsedAt        time.Time `json:"used_at"`
	// MountedGeneration is the older generation a branch was cloned from because
	// its base was not on the host, or 0.
	MountedGeneration int64 `json:"mounted_generation,omitempty"`
	// ColdReason is why a warm identity's branch started empty (the Cold*
	// constants), or "".
	ColdReason string `json:"cold_reason,omitempty"`
	// PublishCold is set for one seal when the server lets a branch that started
	// empty replace its lineage's HEAD (the "publish" decision).
	PublishCold bool `json:"-"`
	// Discard is set once the branch is being deleted: a pass that finds its loop
	// device still held by another mount deletes it again instead of sealing it.
	Discard bool `json:"discard,omitempty"`
	// Paths is the JSON array of spellings the branch's .tuist-paths records,
	// set only while it is published; "" means unknown (no or an invalid
	// manifest). A string keeps Slot comparable.
	Paths string `json:"-"`
}

// Backend owns storage operations and must make every operation restart-safe.
// Seal and Delete may run only once both teardown fences have passed.
type Backend interface {
	Attach(context.Context, Slot, string) error
	Measure(Slot, string) (int64, int64, error)
	Seal(Slot, string) error
	Delete(Slot, string) error
}
type leaseLock struct {
	mu    sync.Mutex
	users int
}
type Store struct {
	mu       sync.Mutex
	locks    map[string]*leaseLock
	root     *os.Root
	path     string
	backend  Backend
	MaxSlots int
	// MaxVolumeBytes is the largest volume this host accepts.
	MaxVolumeBytes int64
	// Observe reports every branch deletion as a "delete" phase whose source
	// is why the branch was discarded.
	Observe Observer
}

func Open(path string, backend Backend) (*Store, error) {
	if err := os.MkdirAll(path, 0700); err != nil {
		return nil, err
	}
	root, err := os.OpenRoot(path)
	if err != nil {
		return nil, err
	}
	for _, dir := range []string{"state", "pods"} {
		if err := root.MkdirAll(dir, 0755); err != nil {
			root.Close()
			return nil, err
		}
	}
	return &Store{root: root, path: path, backend: backend, MaxSlots: 100, MaxVolumeBytes: DefaultMaxVolumeBytes, locks: map[string]*leaseLock{}}, nil
}
func (s *Store) Close() error { return s.root.Close() }

// Snapshot returns durable leases for admission recovery.
func (s *Store) Snapshot() ([]Slot, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.slots()
}

func (s *Store) activePath(slot Slot) string {
	return filepath.Join(s.path, "pods", slot.PodUID, slot.Scope)
}
func (s *Store) slots() ([]Slot, error) {
	dir, err := s.root.Open("state")
	if err != nil {
		return nil, err
	}
	defer dir.Close()
	names, err := dir.Readdirnames(-1)
	if err != nil {
		return nil, err
	}
	slots := []Slot{}
	for _, name := range names {
		if filepath.Ext(name) != ".json" {
			continue
		}
		b, err := s.root.ReadFile("state/" + name)
		if os.IsNotExist(err) {
			continue
		}
		if err != nil {
			return nil, err
		}
		var slot Slot
		if err = json.Unmarshal(b, &slot); err != nil {
			return nil, err
		}
		// A lease journaled under a larger host maximum stays readable.
		if !valid(slot.Identity, slot.PodName, slot.PodUID, math.MaxInt64) || name != slot.ID+".json" {
			return nil, errors.New("invalid cache journal")
		}
		slots = append(slots, slot)
	}
	return slots, nil
}
func valid(identity Identity, pod, uid string, maxVolumeBytes int64) bool {
	return idPattern.MatchString(identity.ID) && identity.Account > 0 && scopePattern.MatchString(identity.Scope) && component.MatchString(pod) && component.MatchString(uid) && (identity.ParentID == "" || idPattern.MatchString(identity.ParentID)) && identity.UID >= 0 && identity.VolumeBytes >= 0 && identity.VolumeBytes <= kindMaxVolumeBytes(identity, maxVolumeBytes) && identity.HeadSizeBytes >= 0 && validHead(identity) && validKind(identity)
}
func validKind(identity Identity) bool {
	if identity.Format != "" && (identity.Format != FormatASIF || (identity.Kind != "" && identity.Kind != KindCheckout)) {
		return false
	}
	if identity.Mount != "" && (identity.Mount != MountGuest || identity.Kind != "" || identity.Format != "") {
		return false
	}
	switch identity.Kind {
	case "":
		return identity.Generation == 0
	case KindCheckout:
		return identity.Generation >= 0 && identity.BaseGeneration == 0 && !identity.CanPublish
	case KindDocker:
		return identity.Generation == 0
	default:
		return false
	}
}
func validHead(identity Identity) bool {
	if identity.BaseGeneration == 0 {
		return identity.ParentID == "" && identity.ImageDigest == "" && identity.ContentDigest == ""
	}
	return identity.BaseGeneration > 0 && regexp.MustCompile(`^[a-f0-9]{40}$`).MatchString(identity.ImageDigest) && scopePattern.MatchString(identity.ContentDigest)
}
func (s *Store) save(slot Slot) error {
	b, err := json.Marshal(slot)
	if err != nil {
		return err
	}
	name := "state/" + slot.ID + ".json"
	f, err := s.root.OpenFile(name+".tmp", os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0600)
	if err != nil {
		return err
	}
	_, err = f.Write(b)
	if err == nil {
		err = f.Sync()
	}
	closeErr := f.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	if err = s.root.Rename(name+".tmp", name); err != nil {
		return err
	}
	dir, err := s.root.Open("state")
	if err != nil {
		return err
	}
	defer dir.Close()
	return dir.Sync()
}

// Serialize one lease without blocking unrelated attachment behind an upload.
func (s *Store) lock(id string) func() {
	s.mu.Lock()
	lock := s.locks[id]
	if lock == nil {
		lock = &leaseLock{}
		s.locks[id] = lock
	}
	lock.users++
	s.mu.Unlock()
	lock.mu.Lock()
	return func() {
		lock.mu.Unlock()
		s.mu.Lock()
		lock.users--
		if lock.users == 0 {
			delete(s.locks, id)
		}
		s.mu.Unlock()
	}
}
func (s *Store) Acquire(ctx context.Context, identity Identity, pod, uid string) (bool, error) {
	if !valid(identity, pod, uid, s.MaxVolumeBytes) {
		return false, errors.New("invalid identity")
	}
	unlock := s.lock(identity.ID)
	defer unlock()
	s.mu.Lock()
	slot, err := s.allocate(identity, pod, uid)
	s.mu.Unlock()
	if err != nil {
		return false, err
	}
	if slot.State == "active" {
		return slot.Warm, nil
	}
	return s.attach(ctx, slot)
}
func (s *Store) allocate(identity Identity, pod, uid string) (Slot, error) {
	slots, err := s.slots()
	if err != nil {
		return Slot{}, err
	}
	active, perPod := 0, 0
	for _, slot := range slots {
		if slot.ID == identity.ID {
			if slot.PodUID != uid || slot.Scope != identity.Scope || slot.State == "deleted" || slot.State == "sealed" {
				return Slot{}, errors.New("lease mismatch")
			}
			return slot, nil
		}
		if slot.State == "allocated" || slot.State == "active" {
			active++
			if slot.PodUID == uid {
				perPod++
			}
		}
	}
	// A checkout is only acquired once its host-built master exists.
	slot := Slot{Identity: identity, PodName: pod, PodUID: uid, State: "allocated", Warm: identity.BaseGeneration > 0 || identity.Kind == KindCheckout, UsedAt: time.Now().UTC()}
	if active >= s.MaxSlots || perPod >= 8 {
		// The server already allocated this use and pinned its parent. No local
		// storage exists yet, but its deletion acknowledgement must survive a
		// restart or a failed report so the server can release that reference.
		slot.State = "deleted"
		if err = s.save(slot); err != nil {
			return Slot{}, err
		}
		return Slot{}, ErrCapacity
	}
	// Persist the remote resource identity before creating it. A lost response or
	// restart resumes exactly this clone; it never reformats an exposed filesystem.
	if err = s.save(slot); err != nil {
		return Slot{}, err
	}
	return slot, nil
}
func (s *Store) attach(ctx context.Context, slot Slot) (bool, error) {
	if err := ctx.Err(); err != nil {
		return false, err
	}
	start := time.Now()
	if err := s.root.MkdirAll("pods/"+slot.PodUID+"/"+slot.Scope, 0755); err != nil {
		return false, err
	}
	if err := s.backend.Attach(ctx, slot, s.activePath(slot)); err != nil {
		return false, err
	}
	if err := ctx.Err(); err != nil {
		return false, err
	}
	slot.State = "active"
	slot.AttachMS = time.Since(start).Milliseconds()
	if mounted, ok := s.backend.(interface{ MountedGeneration(Slot) int64 }); ok {
		slot.MountedGeneration = mounted.MountedGeneration(slot)
	}
	if cold, ok := s.backend.(interface{ Cold(Slot) bool }); ok && cold.Cold(slot) {
		slot.Warm = false
		if reason, ok := s.backend.(interface{ ColdReason(Slot) string }); ok {
			slot.ColdReason = reason.ColdReason(slot)
		}
	}
	if used, capacity, err := s.backend.Measure(slot, s.activePath(slot)); err == nil {
		slot.SizeBytes, slot.CapacityBytes = &used, &capacity
	}
	if err := ctx.Err(); err != nil {
		return false, err
	}
	if err := s.save(slot); err != nil {
		return false, err
	}
	if err := ctx.Err(); err != nil {
		// A slow journal fsync must not make an expired restoration publishable.
		slot.State = "allocated"
		return false, errors.Join(err, s.save(slot))
	}
	return slot.Warm, nil
}

// Reporter returns hold/wait, seal, keep, delete, or forget. A remote delete
// decision NEVER overrides the local writer fence.
type Reporter func(Slot, bool) (string, error)

func (s *Store) Reconcile(gone func(string, string) (bool, error), report Reporter) error {
	slots, err := s.slots()
	if err != nil {
		return err
	}
	var failures []error
	for _, slot := range slots {
		if err := s.reconcileCurrent(slot.ID, gone, report); err != nil {
			failures = append(failures, fmt.Errorf("%s: %w", slot.ID, err))
		}
	}
	if maintenance, ok := s.backend.(interface{ Maintain() error }); ok {
		failures = append(failures, maintenance.Maintain())
	}
	return errors.Join(failures...)
}
func (s *Store) reconcileCurrent(id string, gone func(string, string) (bool, error), report Reporter) error {
	unlock := s.lock(id)
	defer unlock()
	data, err := s.root.ReadFile("state/" + id + ".json")
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		return err
	}
	var slot Slot
	if err := json.Unmarshal(data, &slot); err != nil {
		return err
	}
	return s.reconcileSlot(slot, gone, report)
}
func (s *Store) reconcileSlot(slot Slot, gone func(string, string) (bool, error), report Reporter) error {
	done, err := gone(slot.PodName, slot.PodUID)
	if err != nil {
		return err
	}
	if slot.State == "allocated" && !done {
		return nil
	}
	// An incomplete allocation can never become a published snapshot.
	if slot.State == "allocated" && done {
		if err = s.discard(&slot, DiscardAbandoned); err != nil {
			return err
		}
		if err = s.save(slot); err != nil || slot.State != "deleted" {
			return err
		}
	}
	if slot.State == "active" || slot.State == "sealed" {
		if used, capacity, err := s.backend.Measure(slot, s.activePath(slot)); err == nil {
			slot.SizeBytes, slot.CapacityBytes = &used, &capacity
		}
	}
	action, err := report(slot, done)
	if err != nil {
		return err
	}
	if !done {
		return s.save(slot)
	}
	if slot.Discard && (action == "seal" || action == "publish") {
		action = "delete"
	}
	switch action {
	case "seal", "publish":
		if slot.State != "active" || !slot.CanPublish {
			return errors.New("invalid seal decision")
		}
		sealed := slot
		sealed.PublishCold = action == "publish"
		if err = s.backend.Seal(sealed, s.activePath(slot)); errors.Is(err, ErrPoisoned) || errors.Is(err, ErrWithheld) {
			reason := DiscardWithheld
			if errors.Is(err, ErrPoisoned) {
				reason = DiscardPoisoned
			}
			if err = s.discard(&slot, reason); err != nil {
				return err
			}
		} else if errors.Is(err, ErrReleasePending) {
			// Verified; it publishes once the other mount releases its loop device.
		} else if err != nil {
			return err
		} else {
			slot.State = "sealed"
		}
	case "delete":
		if err = s.discard(&slot, DiscardServer); err != nil {
			return err
		}
	case "forget":
		if slot.State != "deleted" {
			return errors.New("cannot forget live storage")
		}
		return s.root.Remove("state/" + slot.ID + ".json")
	case "keep":
		// The server only keeps a published version, so a branch still active
		// here lost its seal after the server accepted the upload: the agent
		// died or could not install the master. The next pass releases it.
		if slot.State == "active" {
			slot.State = "sealed"
		} else if slot.State == "sealed" {
			if keeper, ok := s.backend.(interface{ Keep(Slot, string) error }); ok {
				if err = keeper.Keep(slot, s.activePath(slot)); err != nil && !errors.Is(err, ErrReleasePending) {
					return err
				}
			}
		}
	case "hold", "wait":
	default:
		return errors.New("invalid cache decision")
	}
	return s.save(slot)
}

// Discard reasons, the source of a "delete" observation.
const (
	// DiscardServer is the server's delete decision: the job did not succeed,
	// its use was discarded, or its volume was cleared.
	DiscardServer = "server"
	// DiscardAbandoned is an allocation whose Pod ended before it attached.
	DiscardAbandoned = "abandoned"
	DiscardPoisoned  = "poisoned"
	DiscardWithheld  = "withheld"
	// DiscardPending retries a deletion that waited for its loop device.
	DiscardPending = "pending"
)

// discard deletes the slot's branch. While another mount still holds its loop
// device the slot keeps its state, marked for a later pass to delete.
func (s *Store) discard(slot *Slot, reason string) error {
	if slot.Discard {
		reason = DiscardPending
	}
	slot.Discard = true
	done := s.Observe.For(*slot).Start("delete", reason)
	err := s.backend.Delete(*slot, s.activePath(*slot))
	done(err)
	if errors.Is(err, ErrReleasePending) {
		return nil
	} else if err != nil {
		return err
	}
	slot.State = "deleted"
	return nil
}

// Clean scratch files only after both pod teardown fences and after all block
// mounts for that pod have been detached. Never traverse a live mount.
func (s *Store) CleanPods(gone func(string) (bool, error)) error {
	slots, err := s.Snapshot()
	if err != nil {
		return err
	}
	mounted := map[string]bool{}
	for _, slot := range slots {
		if slot.State == "active" || slot.State == "allocated" {
			mounted[slot.PodUID] = true
		}
	}
	dir, err := s.root.Open("pods")
	if err != nil {
		return err
	}
	defer dir.Close()
	names, err := dir.Readdirnames(-1)
	if err != nil {
		return err
	}
	var failures []error
	for _, uid := range names {
		if !component.MatchString(uid) || mounted[uid] {
			continue
		}
		done, err := gone(uid)
		if err != nil {
			failures = append(failures, err)
			continue
		}
		if done {
			if err := s.cleanPod(uid); err != nil {
				failures = append(failures, err)
			}
		}
	}
	return errors.Join(failures...)
}

func (s *Store) cleanPod(uid string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	// Allocation may have journaled a lease while the external writer fence was
	// being checked. Keep that mailbox, without holding the lock across API calls.
	slots, err := s.slots()
	if err != nil {
		return err
	}
	for _, slot := range slots {
		if slot.PodUID == uid && (slot.State == "active" || slot.State == "allocated") {
			return nil
		}
	}
	return s.root.RemoveAll("pods/" + uid)
}

// InUse reports whether a job holds, or is attaching, a branch of the scope.
// It answers true when the journal cannot be read.
func (s *Store) InUse(scope string) bool {
	slots, err := s.Snapshot()
	if err != nil {
		return true
	}
	for _, slot := range slots {
		if slot.Scope == scope && (slot.State == "allocated" || slot.State == "active") {
			return true
		}
	}
	return false
}

// kindMaxVolumeBytes is the largest volume the host accepts for the identity:
// a Docker data root always has DockerVolumeBytes, whatever the host's maximum
// for other volumes.
func kindMaxVolumeBytes(identity Identity, maxVolumeBytes int64) int64 {
	if identity.Kind == KindDocker {
		return max(maxVolumeBytes, DockerVolumeBytes)
	}
	return maxVolumeBytes
}
