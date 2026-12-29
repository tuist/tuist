// Shows a cloud simulator's frames as evenly as simstream captured them,
// however unevenly the network delivers them; the same jitter buffer as the
// CLI window's SimulatorFramePacer. A frame's transit is when it was ready
// here minus its capture time (which also holds the clock offset between the
// two machines). A frame is due at its capture time plus the shortest transit
// of the last two seconds plus the 95th percentile of the spread above it,
// capped at 60 ms, past which a late frame shows late instead of every frame
// showing late. The delay shrinks by half a millisecond a frame when the
// network calms down and grows at once when it gets worse. Times are in ms.

const windowMs = 2000;
const maxDelayMs = 60;
const maxPending = 8;

export class SimulatorFramePacer {
  constructor(release = (frame) => frame.close?.()) {
    this.release = release;
    this.reset();
  }

  // Adds `frame`, captured at `captured` on simstream's clock and ready at
  // `arrived` on this one's.
  add(frame, captured, arrived) {
    this.transits.push({ arrived, transit: arrived - captured });
    const stale = this.transits.findIndex((entry) => entry.arrived >= arrived - windowMs);
    if (stale > 0) this.transits.splice(0, stale);
    const base = Math.min(...this.transits.map((entry) => entry.transit));
    const spreads = this.transits.map((entry) => entry.transit - base).sort((a, b) => a - b);
    const target = base + Math.min(spreads[Math.floor((spreads.length - 1) * 0.95)], maxDelayMs);
    // A slow first frame, such as the key frame the decoder starts on, must not hold the rest back past the cap.
    const shrunk = this.offset !== null && target < this.offset ? Math.max(target, this.offset - 0.5) : target;
    this.offset = Math.min(shrunk, base + maxDelayMs);
    this.delay = this.offset - base;
    this.pending.push({ frame, due: captured + this.offset });
    while (this.pending.length > maxPending) this.release(this.pending.shift().frame);
  }

  // The newest frame due by `time`, releasing the older ones it replaces.
  frameDueBy(time) {
    let due = null;
    while (this.pending.length && this.pending[0].due <= time) {
      if (due) this.release(due);
      due = this.pending.shift().frame;
    }
    return due;
  }

  get isEmpty() {
    return this.pending.length === 0;
  }

  reset() {
    for (const { frame } of this.pending || []) this.release(frame);
    this.transits = [];
    this.pending = [];
    this.offset = null;
    this.delay = 0;
  }
}
