package podagent

import (
	"context"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"time"

	cachevolumes "github.com/tuist/tuist/infra/runner-cache"
	corev1 "k8s.io/api/core/v1"
)

// The server's checkout allocation: the volume identity, its HEAD, and what the
// populator needs to build a master from the job's export.
type checkoutGrant struct {
	cachevolumes.Identity
	CloneURL         string `json:"clone_url"`
	DefaultBranch    string `json:"default_branch"`
	Commit           string `json:"commit"`
	DefaultBranchJob bool   `json:"default_branch_job"`
	MayStartMaster   bool   `json:"may_start_master"`
	VolumeKey        string `json:"volume_key"`
}

// checkout answers a guest's request for its job's checkout volume. The server
// decides the repository from the executed job; the guest only asks. It returns
// a nil response while the server is still waiting for GitHub's execution binding
// and the Pod's wait for it (`cachevolumes.ExecutionWaits`) has not ended.
//
// A macOS 27 guest asks for a block checkout: an ASIF clone Tart hot-plugs as a
// USB disk, from the lineage's ASIF master, since it loses writes to an image
// on its share and a Tahoe guest loses them to an ASIF one there.
func (c *CustomVolumes) checkout(ctx context.Context, pod *corev1.Pod, uid int, block bool, asked time.Time) map[string]any {
	// Without working git the host builds nothing, so the guest should not export.
	if !c.Checkouts.Ready() || (block && (c.Disks == nil || c.Checkouts.Disks == nil)) {
		return map[string]any{"error": "unavailable", "reason": "denied"}
	}
	body := map[string]any{"pod_name": pod.Name, "pod_uid": string(pod.UID), "node_name": c.Node, "architecture": "arm64", "uid": uid}
	if block {
		body["format"] = cachevolumes.FormatASIF
	}
	var grant checkoutGrant
	status, err := c.request(ctx, "checkout", body, &grant)
	if status == http.StatusTooEarly && ctx.Err() == nil && time.Now().Before(c.executionWaits.Deadline(string(pod.UID), asked)) {
		return nil
	}
	if err != nil {
		return map[string]any{"error": "unavailable", "reason": "denied"}
	}
	// A server that ignored the format would grant the other format's lineage.
	if block != (grant.Format == cachevolumes.FormatASIF) {
		c.endUse(ctx, grant.ID, "")
		return map[string]any{"error": "unavailable", "reason": "denied"}
	}
	task := cachevolumes.CheckoutTask{
		Scope: grant.Scope, Generation: grant.Generation, CloneURL: grant.CloneURL, DefaultBranch: grant.DefaultBranch,
		Commit: grant.Commit, DefaultBranchJob: grant.DefaultBranchJob, MayStartMaster: grant.MayStartMaster, Use: grant.ID, VolumeKey: grant.VolumeKey, UID: grant.UID,
		BaseGeneration: grant.BaseGeneration, ImageDigest: grant.ImageDigest, ContentDigest: grant.ContentDigest, Format: grant.Format,
	}
	// The job's branch is a clone of this host's master; the HEAD only restores it.
	identity := grant.Identity
	identity.Kind, identity.CanPublish = cachevolumes.KindCheckout, false
	identity.ParentID, identity.BaseGeneration, identity.ImageDigest, identity.ContentDigest = "", 0, "", ""
	c.rememberCheckout(string(pod.UID), task)
	c.Checkouts.Track(task)
	if c.Checkouts.Master(grant.Scope, grant.Generation) == "" {
		// A lineage this host just refused to start would be refused again: denying
		// it keeps the job from exporting at all.
		if task.BaseGeneration == 0 && c.Checkouts.Refusing(grant.Scope) {
			c.endUse(ctx, grant.ID, cachevolumes.ColdRefused)
			return map[string]any{"error": "unavailable", "reason": "denied"}
		}
		reason := cachevolumes.ColdNoSavedCopy
		if task.BaseGeneration > 0 {
			reason = cachevolumes.ColdNotOnHost
			c.Checkouts.Enqueue(task)
		}
		// No branch can exist, so nothing is admitted or journaled: the use ends now.
		c.endUse(ctx, grant.ID, reason)
		return map[string]any{"error": "unavailable", "reason": "cold"}
	}
	warm, err := c.Store.Acquire(ctx, identity, pod.Name, string(pod.UID))
	switch {
	case errors.Is(err, context.DeadlineExceeded):
		return map[string]any{"error": "unavailable", "reason": "timeout"}
	case errors.Is(err, cachevolumes.ErrCapacity):
		return map[string]any{"error": "unavailable", "reason": "capacity"}
	case err != nil:
		return map[string]any{"error": "unavailable", "reason": "error"}
	}
	response := map[string]any{"id": grant.ID, "directory": grant.Scope, "warm": warm}
	if block {
		// The guest finds the hot-plugged disk by its volume's name.
		response["volume"] = cachevolumes.CheckoutDiskVolumeName
	}
	return response
}

// endUse reports a use that never got a branch as deleted, as reconcile does for
// a branch it removed. coldReason, when set, is why the job got no copy: the
// server records it so a checkout the host could not give counts with a reason.
func (c *CustomVolumes) endUse(ctx context.Context, id, coldReason string) {
	ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 10*time.Second)
	defer cancel()
	body := map[string]any{"id": id, "node_name": c.Node, "state": "deleted", "gone": true, "warm": false, "size_bytes": 0, "capacity_bytes": 0, "attach_ms": nil}
	if coldReason != "" {
		body["cold_reason"] = coldReason
	}
	_, _ = c.request(ctx, "report", body, &struct{}{})
}

func (c *CustomVolumes) rememberCheckout(podUID string, task cachevolumes.CheckoutTask) {
	c.checkoutMu.Lock()
	defer c.checkoutMu.Unlock()
	if c.checkoutJobs == nil {
		c.checkoutJobs = map[string]cachevolumes.CheckoutTask{}
	}
	c.checkoutJobs[podUID] = task
}

// collectCheckout moves a finished job's export out of its share before the share
// is removed, and queues a build from it.
func (c *CustomVolumes) collectCheckout(podUID string) {
	c.checkoutMu.Lock()
	task, ok := c.checkoutJobs[podUID]
	delete(c.checkoutJobs, podUID)
	c.checkoutMu.Unlock()
	if !ok || !c.Checkouts.Ready() {
		return
	}
	c.queueExport(task, filepath.Join(c.Root, "pods", podUID, cachevolumes.CheckoutExportDir), podUID)
}

// queueExport moves an export out of a guest's share and queues a build from it.
// The guest wrote it, so only a real directory is taken, never a link.
func (c *CustomVolumes) queueExport(task cachevolumes.CheckoutTask, src, name string) {
	if info, err := os.Lstat(src); err != nil || !info.IsDir() {
		return
	}
	dst := c.Checkouts.Incoming(name)
	if err := os.MkdirAll(filepath.Dir(dst), 0700); err != nil {
		return
	}
	_ = os.RemoveAll(dst)
	if err := os.Rename(src, dst); err != nil {
		return
	}
	task.Export = dst
	c.Checkouts.Enqueue(task)
}

// PrefetchCheckout restores a checkout HEAD the server listed for this host's
// class before any job asks for it here, so the host's first job of the
// repository clones a master instead of running cold. It reports whether a
// restore was queued.
func (c *CustomVolumes) PrefetchCheckout(task cachevolumes.CheckoutTask) bool {
	if c == nil || !c.Checkouts.Ready() || c.Checkouts.Master(task.Scope, task.Generation) != "" {
		return false
	}
	c.Checkouts.Track(task)
	return c.Checkouts.Enqueue(task)
}

// reserveCheckout holds disk for a master build beside every other image on the
// shared cache filesystem, evicting other checkout masters before refusing.
func (c *CustomVolumes) reserveCheckout(ctx context.Context, bytes uint64) (func(), error) {
	return c.reserveCheckoutRoom(ctx, bytes, true)
}

// spareCheckout holds disk for a prefetched restore from free space only.
func (c *CustomVolumes) spareCheckout(ctx context.Context, bytes uint64) (func(), error) {
	return c.reserveCheckoutRoom(ctx, bytes, false)
}

func (c *CustomVolumes) reserveCheckoutRoom(ctx context.Context, bytes uint64, evict bool) (func(), error) {
	release, err := c.guard(ctx)
	if err != nil {
		return nil, err
	}
	defer release()
	free, err := c.freeBytesLocked()
	if err != nil {
		return nil, err
	}
	// Evict only when it can make the room: a refused build retries every reconcile.
	if evict && free < bytes && free+c.Checkouts.Evictable(c.Space.backend.allocatedBytes) >= bytes {
		c.Checkouts.Evict(func() bool {
			free, err = c.freeBytesLocked()
			return err == nil && free >= bytes
		})
		if free, err = c.freeBytesLocked(); err != nil {
			return nil, err
		}
	}
	if free < bytes {
		return nil, cachevolumes.ErrCapacity
	}
	c.checkoutReserved += bytes
	return func() {
		c.Space.mu.Lock()
		defer c.Space.mu.Unlock()
		c.checkoutReserved -= bytes
	}, nil
}
