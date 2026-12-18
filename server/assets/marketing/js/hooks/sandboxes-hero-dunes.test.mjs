import assert from "node:assert/strict";
import test from "node:test";
import { SandboxesHeroDunes } from "./sandboxes-hero-dunes.js";

test("purple and gray grains share every dune on first paint", () => {
  const hero = Object.assign(Object.create(SandboxesHeroDunes), { w: 1200, h: 600, t: 0 });
  hero.layout();

  for (let layer = 0; layer < 4; layer++) {
    const dune = hero.grains.filter((g) => g.layer === layer);
    for (let i = 0; i < 4; i++) {
      const section = dune.filter((g) => Math.floor((4 * g.x) / hero.w) === i);
      assert.ok(section.some((g) => g.purple));
      assert.ok(section.some((g) => !g.purple));
    }
  }
});

test("a phone-wide canvas draws finer sand, not the desktop's grains packed tighter", () => {
  const layout = (w) => {
    const hero = Object.assign(Object.create(SandboxesHeroDunes), { w, h: 332, t: 0 });
    hero.layout();
    return hero;
  };
  const coverage = ({ grains, w }) => grains.reduce((sum, g) => sum + 2 * g.r, 0) / w;
  const largest = ({ grains }) => Math.max(...grains.map((g) => g.r));
  const desktop = layout(1200);
  const phone = layout(384);

  assert.ok(coverage(phone) < coverage(desktop) * 1.1);
  assert.ok(largest(phone) < largest(desktop) * 0.75);
  assert.deepEqual(layout(1600).grains.length, desktop.grains.length);
});

test("only the airborne grains move, downwind from the first frame", () => {
  const hero = Object.assign(Object.create(SandboxesHeroDunes), { w: 1200, h: 600, t: 0 });
  hero.layout();
  const dunes = structuredClone(hero.grains);
  const box = { ...hero.box };
  assert.deepEqual(new Set(hero.air.map((g) => g.purple)), new Set([true, false]));

  for (let frame = 0; frame < 600; frame++) {
    const previous = hero.air.map((g) => g.x);
    hero.update(1 / 60);
    hero.air.forEach((g, i) => {
      assert.ok(g.x > previous[i] || (previous[i] > hero.w - 5 && g.x < 5), "grain reversed in flight");
      assert.ok(g.y > 0 && g.y < hero.h);
    });
  }
  assert.deepEqual(hero.grains, dunes);
  assert.deepEqual(hero.box, box);
});
