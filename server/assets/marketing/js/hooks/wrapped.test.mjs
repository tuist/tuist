import assert from "node:assert/strict";
import test from "node:test";
import { PLACES } from "../wrapped/presets.js";
import { Stage } from "../wrapped/stage.js";

test("reduced motion holds the current frame, then shows complete scenes at rounded mobile anchors", (t) => {
  globalThis.window = { scrollY: 150 };
  t.after(() => delete globalThis.window);
  const stage = Object.assign(Object.create(Stage.prototype), {
    reduced: true,
    travel: 0.32,
    pausedAt: 150,
    stops: [
      { place: PLACES.globe, top: 0, height: 600 },
      { place: PLACES.blinds, top: 600, height: 360 },
      { place: PLACES.systems, top: 960.4, height: 400 },
      { place: PLACES.recap, top: 1360.4, height: 100 },
    ],
  });

  assert.equal(stage.scrollTravel(), 0.32);
  const frames = [151, 170, 600, 880, 960, 1360].map((y) => {
    window.scrollY = y;
    return stage.scrollTravel();
  });
  assert.deepEqual(frames, [0.11, 0.11, 1.5, 1.5, 2.5, 3]);
});

test("jumping from the recap to the start doesn't queue distant formations that would be discarded", () => {
  const requested = new Set();
  const stops = ["globe", "blinds", "signal", "sand", "systems", "recap"].map((name) => ({
    name,
    place: PLACES[name],
  }));
  for (const [index, stop] of stops.entries()) {
    stop.source = stop.place.generator ? stop : stops[1];
    stop.source.lastUse = index;
  }
  const stage = Object.assign(Object.create(Stage.prototype), {
    stops,
    travel: 5,
    ready({ source }) {
      requested.add(source.name);
      return true;
    },
  });

  assert.equal(stage.reach(0), 1);
  assert.deepEqual([...requested], ["recap", "blinds"]);
  stage.travel = 2;
  assert.equal(stage.reach(0), 0);
  assert.ok(requested.has("globe"));
});
