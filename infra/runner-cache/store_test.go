package cachevolumes

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

type memoryBackend struct {
	parents                   map[string]string
	attached, sealed, deleted int
	failSeal                  bool
	// sealErr and deleteErr, when set, are what Seal and Delete return.
	sealErr, deleteErr error
	sealCalls          int
}

func (b *memoryBackend) Attach(_ context.Context, slot Slot, path string) error {
	b.attached++
	if slot.ParentID != "" {
		return os.CopyFS(path, os.DirFS(b.parents[slot.ParentID]))
	}
	return nil
}
func (*memoryBackend) Measure(Slot, string) (int64, int64, error) { return 100, 1000, nil }
func (b *memoryBackend) Seal(slot Slot, path string) error {
	b.sealCalls++
	if b.sealErr != nil {
		return b.sealErr
	}
	if b.failSeal {
		return errors.New("storage unavailable")
	}
	b.sealed++
	b.parents[slot.ID] = path
	return nil
}
func (b *memoryBackend) Delete(_ Slot, _ string) error {
	if b.deleteErr != nil {
		return b.deleteErr
	}
	b.deleted++
	return nil
}
func identity(id string) Identity {
	return Identity{ID: id, Account: 1, Scope: strings.Repeat("a", 64), CanPublish: true}
}

const first = "00000000-0000-0000-0000-000000000001"
const second = "00000000-0000-0000-0000-000000000002"
const third = "00000000-0000-0000-0000-000000000003"
const fourth = "00000000-0000-0000-0000-000000000004"
const fifth = "00000000-0000-0000-0000-000000000005"

func newStore(t *testing.T) (*Store, *memoryBackend) {
	t.Helper()
	b := &memoryBackend{parents: map[string]string{}}
	s, err := Open(t.TempDir(), b)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { s.Close() })
	return s, b
}
func TestParallelJobsCloneWarmParentAndCannotMutateEachOther(t *testing.T) {
	s, b := newStore(t)
	if warm, err := s.Acquire(context.Background(), identity(first), "p1", "u1"); err != nil || warm {
		t.Fatal(warm, err)
	}
	slots, _ := s.slots()
	path := s.activePath(slots[0])
	os.WriteFile(filepath.Join(path, "cache"), []byte("trusted"), 0600)
	done := func(string, string) (bool, error) { return true, nil }
	if err := s.Reconcile(done, func(Slot, bool) (string, error) { return "seal", nil }); err != nil {
		t.Fatal(err)
	}
	for i, id := range []string{second, third} {
		x := identity(id)
		x.ParentID = first
		x.BaseGeneration = 1
		x.ImageDigest = strings.Repeat("a", 40)
		x.ContentDigest = strings.Repeat("b", 64)
		uid := []string{"u2", "u3"}[i]
		if warm, err := s.Acquire(context.Background(), x, "p"+uid, uid); err != nil || !warm {
			t.Fatal(warm, err)
		}
	}
	slots, _ = s.slots()
	paths := map[string]string{}
	for _, slot := range slots {
		paths[slot.ID] = s.activePath(slot)
	}
	os.WriteFile(filepath.Join(paths[second], "cache"), []byte("PR changes"), 0600)
	for _, id := range []string{first, third} {
		data, _ := os.ReadFile(filepath.Join(paths[id], "cache"))
		if string(data) != "trusted" {
			t.Fatal("shared writable cache")
		}
	}
	if b.attached != 3 {
		t.Fatal("missing clone")
	}
}
func TestTeardownFenceOverridesRemoteDeleteAndAPIErrors(t *testing.T) {
	s, b := newStore(t)
	s.Acquire(context.Background(), identity(first), "p", "u")
	if err := s.Reconcile(func(string, string) (bool, error) { return false, nil }, func(Slot, bool) (string, error) { return "delete", nil }); err != nil {
		t.Fatal(err)
	}
	if b.deleted != 0 {
		t.Fatal("deleted live writer")
	}
	if err := s.Reconcile(func(string, string) (bool, error) { return false, errors.New("API down") }, func(Slot, bool) (string, error) { t.Fatal("reported absence"); return "delete", nil }); err == nil {
		t.Fatal("ignored API error")
	}
	if b.deleted != 0 {
		t.Fatal("deleted on API failure")
	}
}
func TestRestartAndRetryPreserveLeaseAndWarmResult(t *testing.T) {
	s, b := newStore(t)
	s.Acquire(context.Background(), identity(first), "p", "u")
	reopened, err := Open(s.path, b)
	if err != nil {
		t.Fatal(err)
	}
	defer reopened.Close()
	if warm, err := reopened.Acquire(context.Background(), identity(first), "p", "u"); err != nil || warm {
		t.Fatal("changed cold result on retry", warm, err)
	}
	if b.attached != 1 {
		t.Fatal("attached twice")
	}
	done := func(string, string) (bool, error) { return true, nil }
	b.failSeal = true
	if err := reopened.Reconcile(done, func(Slot, bool) (string, error) { return "seal", nil }); err == nil {
		t.Fatal("ignored failed snapshot")
	}
	slots, _ := reopened.slots()
	if slots[0].State != "active" {
		t.Fatal("published failed snapshot")
	}
	b.failSeal = false
	if err := reopened.Reconcile(done, func(Slot, bool) (string, error) { return "seal", nil }); err != nil {
		t.Fatal(err)
	}
}

// The server accepted the version, but the agent failed or died before it
// recorded that. "keep" is only ever the answer for a published version.
func TestAcceptedVersionIsSealedAndReleasedAfterAFailedSeal(t *testing.T) {
	b, remote := newLocal(t)
	s, err := Open(b.Root, b)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	if _, err := s.Acquire(context.Background(), identity(first), "p", "u"); err != nil {
		t.Fatal(err)
	}
	slots, _ := s.slots()
	slot := slots[0]
	jobWrote(t, s.activePath(slot))
	done := func(string, string) (bool, error) { return true, nil }
	answer := func(action string) Reporter {
		return func(Slot, bool) (string, error) { return action, nil }
	}
	// Installing the local master fails once the upload was accepted.
	masters := filepath.Join(b.Root, "masters", slot.Scope)
	if err := os.WriteFile(masters, nil, 0600); err != nil {
		t.Fatal(err)
	}
	if err := s.Reconcile(done, answer("seal")); err == nil || remote.uploads != 1 {
		t.Fatal(err, remote.uploads)
	}
	// An agent killed before the server's answer arrived also leaves its archive.
	if err := os.WriteFile(b.image(slot)+".zst", []byte("archive"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := s.Reconcile(done, answer("keep")); err != nil {
		t.Fatal(err)
	}
	if slots, _ = s.slots(); slots[0].State != "sealed" {
		t.Fatal("an accepted version stayed", slots[0].State)
	}
	if _, err := os.Stat(b.image(slot)); err != nil {
		t.Fatal("released the branch before its sealed journal was durable", err)
	}
	if err := s.Reconcile(done, answer("keep")); err != nil {
		t.Fatal(err)
	}
	if left, _ := filepath.Glob(b.image(slot) + "*"); len(left) != 0 {
		t.Fatal("kept the branch of an accepted version", left)
	}
	if slots, _ = s.slots(); len(slots) != 1 || slots[0].State != "sealed" || remote.uploads != 1 {
		t.Fatal(slots, remote.uploads)
	}
}

// Sealing any other branch would report an unpublished version as sealed, and
// the server would discard it.
func TestOnlyKeepForAFinishedJobSealsWithoutPublishing(t *testing.T) {
	for _, test := range []struct {
		action string
		done   bool
	}{{"keep", false}, {"hold", true}, {"wait", true}} {
		s, _ := newStore(t)
		s.Acquire(context.Background(), identity(first), "p", "u")
		if err := s.Reconcile(func(string, string) (bool, error) { return test.done, nil }, func(Slot, bool) (string, error) { return test.action, nil }); err != nil {
			t.Fatal(err)
		}
		if slots, _ := s.slots(); slots[0].State != "active" {
			t.Fatal(test, slots[0].State)
		}
	}
}
func TestDiscardedPRCannotBeSealedAndDeletionRequiresAcknowledgement(t *testing.T) {
	s, b := newStore(t)
	x := identity(first)
	x.CanPublish = false
	s.Acquire(context.Background(), x, "p", "u")
	done := func(string, string) (bool, error) { return true, nil }
	if err := s.Reconcile(done, func(Slot, bool) (string, error) { return "seal", nil }); err == nil {
		t.Fatal("sealed PR")
	}
	if b.sealed != 0 {
		t.Fatal("published PR")
	}
	s.Reconcile(done, func(Slot, bool) (string, error) { return "delete", nil })
	slots, _ := s.slots()
	if len(slots) != 1 || slots[0].State != "deleted" {
		t.Fatal("forgot before acknowledgement")
	}
	s.Reconcile(done, func(slot Slot, _ bool) (string, error) {
		if slot.State != "deleted" {
			t.Fatal("wrong report")
		}
		return "forget", nil
	})
	slots, _ = s.slots()
	if len(slots) != 0 {
		t.Fatal("did not finish deletion")
	}
}
func TestLingeringLoopReferenceDelaysSealWithoutFailingReconcile(t *testing.T) {
	s, b := newStore(t)
	s.Acquire(context.Background(), identity(first), "p", "u")
	done := func(string, string) (bool, error) { return true, nil }
	seal := func(Slot, bool) (string, error) { return "seal", nil }
	b.sealErr = ErrReleasePending
	if err := s.Reconcile(done, seal); err != nil {
		t.Fatal(err)
	}
	if slots, _ := s.slots(); slots[0].State != "active" || b.deleted != 0 {
		t.Fatal("gave up a branch that only waits for its loop device", slots[0].State, b.deleted)
	}
	b.sealErr = nil
	if err := s.Reconcile(done, seal); err != nil {
		t.Fatal(err)
	}
	if slots, _ := s.slots(); slots[0].State != "sealed" || b.sealed != 1 {
		t.Fatal(slots[0].State, b.sealed)
	}
}

func TestDiscardWaitingForALingeringLoopReferenceIsNeverSealedAgain(t *testing.T) {
	s, b := newStore(t)
	s.Acquire(context.Background(), identity(first), "p", "u")
	done := func(string, string) (bool, error) { return true, nil }
	seal := func(Slot, bool) (string, error) { return "seal", nil }
	b.sealErr, b.deleteErr = ErrUnchanged, ErrReleasePending
	if err := s.Reconcile(done, seal); err != nil {
		t.Fatal(err)
	}
	// The volume is unmounted now: sealing it again could only fail.
	b.sealErr, b.deleteErr = errors.New("volume not mounted"), nil
	if err := s.Reconcile(done, seal); err != nil {
		t.Fatal(err)
	}
	if slots, _ := s.slots(); slots[0].State != "deleted" || b.deleted != 1 || b.sealCalls != 1 {
		t.Fatal(slots[0].State, b.deleted, b.sealCalls)
	}
}

func TestRejectsTraversalAndCrossPodRetry(t *testing.T) {
	s, _ := newStore(t)
	x := identity(first)
	x.ParentID = "../../escape"
	if _, err := s.Acquire(context.Background(), x, "p", "u"); err == nil {
		t.Fatal("accepted unsafe parent")
	}
	s.Acquire(context.Background(), identity(first), "p", "u")
	if _, err := s.Acquire(context.Background(), identity(first), "other", "other"); err == nil {
		t.Fatal("accepted foreign retry")
	}
}

type blockingBackend struct{ sealing, resume chan struct{} }

func (*blockingBackend) Attach(context.Context, Slot, string) error { return nil }
func (*blockingBackend) Measure(Slot, string) (int64, int64, error) { return 0, 100, nil }
func (b *blockingBackend) Seal(Slot, string) error                  { close(b.sealing); <-b.resume; return nil }
func (*blockingBackend) Delete(Slot, string) error                  { return nil }

func TestSlowSealDoesNotBlockAnotherLease(t *testing.T) {
	b := &blockingBackend{sealing: make(chan struct{}), resume: make(chan struct{})}
	s, err := Open(t.TempDir(), b)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	if _, err := s.Acquire(context.Background(), identity(first), "p1", "u1"); err != nil {
		t.Fatal(err)
	}
	complete := make(chan error, 1)
	go func() {
		complete <- s.Reconcile(func(string, string) (bool, error) { return true, nil }, func(Slot, bool) (string, error) { return "seal", nil })
	}()
	<-b.sealing
	attached := make(chan error, 1)
	go func() { _, err := s.Acquire(context.Background(), identity(second), "p2", "u2"); attached <- err }()
	select {
	case err := <-attached:
		if err != nil {
			t.Error(err)
		}
	case <-time.After(2 * time.Second):
		t.Error("publication blocked unrelated attachment")
	}
	close(b.resume)
	if err := <-complete; err != nil {
		t.Fatal(err)
	}
}
func TestScratchCleanupWaitsForMountsAndNeverFollowsSymlinks(t *testing.T) {
	s, _ := newStore(t)
	if _, err := s.Acquire(context.Background(), identity(first), "p", "u"); err != nil {
		t.Fatal(err)
	}
	outside := t.TempDir()
	os.WriteFile(filepath.Join(outside, "keep"), []byte("safe"), 0600)
	if err := os.Symlink(outside, filepath.Join(s.path, "pods", "orphan")); err != nil {
		t.Fatal(err)
	}
	if err := s.CleanPods(func(string) (bool, error) { return true, nil }); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(s.path, "pods", "u")); err != nil {
		t.Fatal("removed mounted pod", err)
	}
	if _, err := os.Stat(filepath.Join(outside, "keep")); err != nil {
		t.Fatal("followed scratch symlink", err)
	}
	if _, err := os.Lstat(filepath.Join(s.path, "pods", "orphan")); !os.IsNotExist(err) {
		t.Fatal("orphan retained")
	}
}

func TestRejectedAdmissionSurvivesRestartAndReportFailure(t *testing.T) {
	for _, perPod := range []bool{false, true} {
		t.Run(fmt.Sprintf("per-pod-%t", perPod), func(t *testing.T) {
			s, b := newStore(t)
			count := 1
			s.MaxSlots = 1
			if perPod {
				count = 8
				s.MaxSlots = 100
			}
			for i := 1; i <= count; i++ {
				x := identity(fmt.Sprintf("00000000-0000-0000-0000-%012d", i))
				x.Scope = fmt.Sprintf("%064x", i)
				if _, err := s.Acquire(context.Background(), x, "p", "u"); err != nil {
					t.Fatal(err)
				}
			}
			rejected := identity("00000000-0000-0000-0000-000000000099")
			rejected.ParentID = third
			rejected.BaseGeneration = 1
			rejected.ImageDigest = strings.Repeat("a", 40)
			rejected.ContentDigest = strings.Repeat("b", 64)
			if _, err := s.Acquire(context.Background(), rejected, "p", "u"); err == nil {
				t.Fatal("accepted over capacity")
			}
			reopened, err := Open(s.path, b)
			if err != nil {
				t.Fatal(err)
			}
			defer reopened.Close()
			reopened.MaxSlots = 100
			if _, err := reopened.Acquire(context.Background(), rejected, "p", "u"); err == nil {
				t.Fatal("retry attached a rejected lease")
			}
			seen := false
			report := func(slot Slot, _ bool) (string, error) {
				if slot.ID != rejected.ID {
					return "hold", nil
				}
				seen = true
				if slot.State != "deleted" {
					t.Fatalf("rejected lease state = %s", slot.State)
				}
				return "", errors.New("server unavailable")
			}
			gone := func(string, string) (bool, error) { return true, nil }
			if err := reopened.Reconcile(gone, report); err == nil || !seen {
				t.Fatal("rejected allocation was not durably reported")
			}
			if err := reopened.Reconcile(gone, func(slot Slot, _ bool) (string, error) {
				if slot.ID == rejected.ID {
					return "forget", nil
				}
				return "hold", nil
			}); err != nil {
				t.Fatal(err)
			}
			slots, err := reopened.slots()
			if err != nil || len(slots) != count {
				t.Fatalf("rejected journal retained: %v, %v", slots, err)
			}
			if b.attached != count || b.deleted != 0 {
				t.Fatal("storage created or deleted for rejected allocation")
			}
		})
	}
}

type poisonedBackend struct{ memoryBackend }

func (*poisonedBackend) Seal(Slot, string) error { return ErrPoisoned }
func TestPoisonedImageIsDeletedAndAcknowledgedInsteadOfSealed(t *testing.T) {
	b := &poisonedBackend{}
	s, err := Open(t.TempDir(), b)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	if _, err := s.Acquire(context.Background(), identity(first), "p", "u"); err != nil {
		t.Fatal(err)
	}
	done := func(string, string) (bool, error) { return true, nil }
	if err := s.Reconcile(done, func(Slot, bool) (string, error) { return "seal", nil }); err != nil {
		t.Fatal(err)
	}
	if b.deleted != 1 {
		t.Fatal("failed to discard poisoned branch")
	}
	if err := s.Reconcile(done, func(slot Slot, _ bool) (string, error) {
		if slot.State != "deleted" {
			t.Fatal("reported poisoned image as saved", slot.State)
		}
		return "forget", nil
	}); err != nil {
		t.Fatal(err)
	}
	slots, err := s.slots()
	if err != nil || len(slots) != 0 {
		t.Fatal(slots, err)
	}
}

type cancelledAttachBackend struct {
	memoryBackend
	cancel context.CancelFunc
}

func (b *cancelledAttachBackend) Attach(context.Context, Slot, string) error {
	b.cancel()
	return nil
}
func TestCancelledAcquisitionNeverPublishesAndWaitsForWriterFence(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	b := &cancelledAttachBackend{cancel: cancel}
	s, err := Open(t.TempDir(), b)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	if _, err := s.Acquire(ctx, identity(first), "pod", "uid"); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
	slots, err := s.slots()
	if err != nil || len(slots) != 1 || slots[0].State != "allocated" {
		t.Fatal(slots, err)
	}
	if err := s.Reconcile(func(string, string) (bool, error) { return false, nil }, func(Slot, bool) (string, error) { t.Fatal("reported incomplete live allocation"); return "seal", nil }); err != nil {
		t.Fatal(err)
	}
	if b.deleted != 0 || b.sealed != 0 {
		t.Fatal("changed storage before writer fence")
	}
	if err := s.Reconcile(func(string, string) (bool, error) { return true, nil }, func(slot Slot, _ bool) (string, error) {
		if slot.State != "deleted" {
			t.Fatal(slot.State)
		}
		return "forget", nil
	}); err != nil {
		t.Fatal(err)
	}
	slots, err = s.slots()
	if err != nil || len(slots) != 0 || b.deleted != 1 || b.sealed != 0 {
		t.Fatal(slots, b.deleted, b.sealed, err)
	}
}

func TestCleanPodsContinuesAfterOwnerLookupFailure(t *testing.T) {
	s, _ := newStore(t)
	for _, uid := range []string{"missing-owner", "finished"} {
		if err := os.Mkdir(filepath.Join(s.path, "pods", uid), 0755); err != nil {
			t.Fatal(err)
		}
	}
	missing := errors.New("owner missing")
	err := s.CleanPods(func(uid string) (bool, error) {
		if uid == "missing-owner" {
			return false, missing
		}
		return true, nil
	})
	if !errors.Is(err, missing) {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(s.path, "pods", "finished")); !os.IsNotExist(err) {
		t.Fatal("cleanup stopped at another pod's error", err)
	}
	if _, err := os.Stat(filepath.Join(s.path, "pods", "missing-owner")); err != nil {
		t.Fatal("removed unfenced pod", err)
	}
}

func TestCleanupDoesNotBlockAllocationAndRechecksLease(t *testing.T) {
	s, _ := newStore(t)
	if err := os.MkdirAll(filepath.Join(s.path, "pods", "u1"), 0755); err != nil {
		t.Fatal(err)
	}
	checking, release := make(chan struct{}), make(chan struct{})
	finished := make(chan error, 1)
	go func() {
		finished <- s.CleanPods(func(string) (bool, error) { close(checking); <-release; return true, nil })
	}()
	<-checking
	acquired := make(chan error, 1)
	go func() { _, err := s.Acquire(context.Background(), identity(first), "p1", "u1"); acquired <- err }()
	select {
	case err := <-acquired:
		if err != nil {
			t.Error(err)
		}
	case <-time.After(time.Second):
		t.Error("writer-fence lookup blocked allocation")
	}
	close(release)
	if err := <-finished; err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(s.path, "pods", "u1")); err != nil {
		t.Fatal("removed newly acquired mailbox", err)
	}
}

func TestInUseFollowsTheBranchesThatHoldAScope(t *testing.T) {
	s, _ := newStore(t)
	scope := identity(first).Scope
	if s.InUse(scope) {
		t.Fatal("an empty journal holds a scope")
	}
	if _, err := s.Acquire(context.Background(), identity(first), "p1", "u1"); err != nil {
		t.Fatal(err)
	}
	if !s.InUse(scope) || s.InUse(strings.Repeat("b", 64)) {
		t.Fatal("an active branch does not hold only its own scope")
	}
	if err := s.Reconcile(func(string, string) (bool, error) { return true, nil }, func(Slot, bool) (string, error) { return "delete", nil }); err != nil {
		t.Fatal(err)
	}
	if s.InUse(scope) {
		t.Fatal("a deleted branch still holds its scope")
	}
}

func TestEveryDiscardReportsOneDeleteWithItsReason(t *testing.T) {
	done := func(string, string) (bool, error) { return true, nil }
	for _, test := range []struct {
		name    string
		sealErr error
		action  string
		source  string
	}{
		{name: "server decision", action: "delete", source: DiscardServer},
		{name: "poisoned", sealErr: ErrIncomplete, action: "seal", source: DiscardPoisoned},
		{name: "withheld", sealErr: ErrUnchanged, action: "seal", source: DiscardWithheld},
	} {
		t.Run(test.name, func(t *testing.T) {
			s, b := newStore(t)
			var observed []Observation
			s.Observe = func(o Observation) { observed = append(observed, o) }
			if _, err := s.Acquire(context.Background(), identity(first), "p", "u"); err != nil {
				t.Fatal(err)
			}
			if len(observed) != 0 {
				t.Fatal("attach reported a delete", observed)
			}
			b.sealErr = test.sealErr
			if err := s.Reconcile(done, func(Slot, bool) (string, error) { return test.action, nil }); err != nil {
				t.Fatal(err)
			}
			if len(observed) != 1 || observed[0].Operation != "delete" || observed[0].Source != test.source || observed[0].Err != nil {
				t.Fatal(observed)
			}
			if subject := observed[0].Subject; subject.Use != first || subject.Scope != identity(first).Scope || subject.Kind != KindCustom || subject.Pod != "p" {
				t.Fatal(subject)
			}
			if err := s.Reconcile(done, func(Slot, bool) (string, error) { return "forget", nil }); err != nil {
				t.Fatal(err)
			}
			if len(observed) != 1 {
				t.Fatal("forgetting a deleted branch reported a delete", observed)
			}
		})
	}
}

func TestAbandonedAllocationReportsItsDelete(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	b := &cancelledAttachBackend{cancel: cancel}
	s, err := Open(t.TempDir(), b)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	var observed []Observation
	s.Observe = func(o Observation) { observed = append(observed, o) }
	if _, err := s.Acquire(ctx, identity(first), "p", "u"); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
	if err := s.Reconcile(func(string, string) (bool, error) { return true, nil }, func(Slot, bool) (string, error) { return "hold", nil }); err != nil {
		t.Fatal(err)
	}
	if len(observed) != 1 || observed[0].Operation != "delete" || observed[0].Source != DiscardAbandoned || observed[0].Err != nil || observed[0].Subject.Use != first {
		t.Fatal(observed)
	}
}

func TestDeleteWaitingForItsLoopDeviceReportsEachPass(t *testing.T) {
	s, b := newStore(t)
	var observed []Observation
	s.Observe = func(o Observation) { observed = append(observed, o) }
	if _, err := s.Acquire(context.Background(), identity(first), "p", "u"); err != nil {
		t.Fatal(err)
	}
	done := func(string, string) (bool, error) { return true, nil }
	remove := func(Slot, bool) (string, error) { return "delete", nil }
	b.deleteErr = ErrReleasePending
	if err := s.Reconcile(done, remove); err != nil {
		t.Fatal(err)
	}
	b.deleteErr = nil
	if err := s.Reconcile(done, func(Slot, bool) (string, error) { return "seal", nil }); err != nil {
		t.Fatal(err)
	}
	if len(observed) != 2 {
		t.Fatal(observed)
	}
	if observed[0].Source != DiscardServer || Result(observed[0].Err) != "release_pending" {
		t.Fatal(observed[0])
	}
	if observed[1].Source != DiscardPending || observed[1].Err != nil {
		t.Fatal(observed[1])
	}
}
