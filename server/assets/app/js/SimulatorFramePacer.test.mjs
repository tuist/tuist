import { test } from "node:test";
import assert from "node:assert/strict";
import { SimulatorFramePacer } from "./SimulatorFramePacer.mjs";

// Frames captured every 16.7 ms on a clock 5000 ms ahead, arriving after 30 ms,
// except every fourth frame, which the network holds up for 25 ms more.
function feed(pacer, count) {
  const shown = [];
  let next = 0;
  for (let refresh = 0; refresh < count * 17 + 200; refresh += 1) {
    while (next < count) {
      const captured = 5000 + next * 16.7;
      const arrived = next * 16.7 + 30 + (next % 4 === 3 ? 25 : 0);
      if (arrived > refresh) break;
      pacer.add(next, captured, arrived);
      next += 1;
    }
    const frame = pacer.frameDueBy(refresh);
    if (frame !== null) shown.push({ frame, at: refresh });
  }
  return shown;
}

test("frames held up by the network still show at their capture spacing", () => {
  // The first late frame arrives before the pacer has seen any jitter, so it can be skipped; after that none are.
  const shown = feed(new SimulatorFramePacer(() => {}), 240).filter((entry) => entry.frame >= 60);
  const gaps = shown.slice(1).map((entry, index) => entry.at - shown[index].at);
  assert.deepEqual(
    shown.map((entry) => entry.frame),
    Array.from({ length: 180 }, (_, index) => index + 60),
  );
  assert.ok(Math.max(...gaps) <= 18, `largest gap ${Math.max(...gaps)} ms`);
  assert.ok(Math.min(...gaps) >= 15, `smallest gap ${Math.min(...gaps)} ms`);
});

test("jitter beyond the cap shows late instead of delaying every frame", () => {
  const pacer = new SimulatorFramePacer(() => {});
  for (let i = 0; i < 60; i += 1) pacer.add(i, i * 16.7, i * 16.7 + 30 + (i % 10 === 9 ? 500 : 0));
  assert.ok(pacer.delay <= 60, `delay ${pacer.delay} ms`);
});

test("a slow first frame does not delay the frames after it past the cap", () => {
  const pacer = new SimulatorFramePacer(() => {});
  pacer.add(0, 0, 400);
  for (let i = 1; i < 30; i += 1) pacer.add(i, i * 100, i * 100 + 30);
  assert.ok(pacer.delay <= 60, `delay ${pacer.delay} ms`);
});

test("frames that are never shown are released, oldest first", () => {
  const released = [];
  const pacer = new SimulatorFramePacer((frame) => released.push(frame));
  for (let i = 0; i < 12; i += 1) pacer.add(i, i * 16.7, i * 16.7 + 30);
  assert.deepEqual(released, [0, 1, 2, 3]);
});
