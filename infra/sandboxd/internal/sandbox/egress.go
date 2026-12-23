package sandbox

import (
	"context"
	"fmt"

	"github.com/tuist/tuist/infra/sandboxd/internal/egress"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

// SetEgress replaces a sandbox's egress policy (protocol.OpSetEgress). A
// running guest gets it at once; a paused one at its next spawn, which
// applies the policy in its metadata.
func (m *Manager) SetEgress(ctx context.Context, args protocol.SetEgressArgs) (err error) {
	defer func() { m.metrics.observe(protocol.OpSetEgress, err) }()
	if _, err := egress.Parse(args.Egress); err != nil {
		return err
	}
	sb, err := m.get(args.SandboxID)
	if err != nil {
		return err
	}
	sb.opMu.Lock()
	defer sb.opMu.Unlock()
	if !m.current(args.SandboxID, sb) {
		return fmt.Errorf("%w: %s", ErrNotFound, args.SandboxID)
	}
	sb.mu.Lock()
	meta := sb.meta
	running := sb.inst != nil && meta.State == protocol.StateRunning
	sb.mu.Unlock()
	if running {
		if err := m.net.ChangeEgress(ctx, m.namespace(meta.ID), meta.Slot, args.Egress); err != nil {
			return fmt.Errorf("egress policy: %w", err)
		}
	}
	sb.mu.Lock()
	defer sb.mu.Unlock()
	meta = sb.meta
	meta.Egress = args.Egress
	if err := meta.Save(sb.root); err != nil {
		return err
	}
	sb.meta = meta
	m.log.Info("sandbox egress policy changed", "sandbox", meta.ID, "running", running, "open", args.Egress == nil)
	return nil
}

// EgressLog drains traffic into a FrameEgressLog by sandbox, nil when
// there is nothing to send. Records of a namespace whose sandbox is gone
// are dropped.
func (m *Manager) EgressLog(traffic *egress.Log) *protocol.EgressLog {
	byNS, dropped := traffic.Drain()
	if len(byNS) == 0 && len(dropped) == 0 {
		return nil
	}
	frame := &protocol.EgressLog{Type: protocol.FrameEgressLog}
	for _, n := range dropped {
		frame.Dropped += n
	}
	m.mu.Lock()
	for id := range m.sandboxes {
		ns := m.namespace(id)
		if records, lost := byNS[ns], dropped[ns]; len(records) > 0 || lost > 0 {
			if records == nil {
				records = []protocol.EgressRecord{} // A list, never null, on the wire.
			}
			frame.Sandboxes = append(frame.Sandboxes, protocol.EgressLogSandbox{SandboxID: id, Records: records, Dropped: lost})
		}
	}
	m.mu.Unlock()
	return frame
}
