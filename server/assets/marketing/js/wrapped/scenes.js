/*
 * Tuist Wrapped: point-cloud generators.
 *
 * Every place in the world is a pure function of its preset (see presets.js)
 * and a point count, returning one interleaved Float32Array the renderer
 * uploads as is. Points are in the place's own space, facing +z, where the
 * visitor arrives from; the preset positions the place in the world, and the
 * renderer adds spin, drift, the flow field and fog. Generation is seeded,
 * so a preset always draws the same picture, and points come out in random
 * order, so any prefix of the buffer is an even sample of the whole cloud
 * (that is how lower device tiers draw fewer points).
 *
 * A point's index also gives it a rank from 0 to 1 (see `rank`), and every
 * generator places a point by its rank: a funnel from its mouth to its eye,
 * the rings so that the last ranks are the bark and the others fill the
 * rings from the bark inward. So the cloud keeps its order through a morph:
 * the far end of the funnel becomes the bark, and its wall stacks up inside
 * the bark in the order the camera reaches it on the way in. The racks are
 * the exception: they are given the trunk's points and pair their own with
 * them, so the trunk splits down its main crack into the two rows (see
 * partTrunk).
 *
 * Per point: x, y, z, shade (0..1, how much light it gives back), tint
 * (0 = white, 1 = purple), order (0..1, when the intro reveals it), flow
 * (how much it drifts at rest), and three more numbers: the way the surface
 * it lies on faces, or, on a funnel's wall, the particle's dice (see the
 * maelstrom), or, in a formation of straight lines, the way its line runs
 * (see the hourglass). Nothing here is lit: the renderer's lamp does that, so the
 * light stays where it is while a formation turns under it.
 */

import { getLand } from "../lib/land.js";
import { PLACES } from "./presets.js";

export const STRIDE = 10;

const TAU = Math.PI * 2;

export function mulberry32(seed) {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

// A point's rank, from its index: the multiples of the golden ratio fill
// 0 to 1 evenly however many of them are taken.
const rank = (index) => (index * 0.6180339887498949) % 1;

function gaussian(rand) {
  const u = Math.max(rand(), 1e-9);
  return Math.sqrt(-2 * Math.log(u)) * Math.cos(TAU * rand());
}

const clamp01 = (v) => Math.min(1, Math.max(0, v));

// Index of the first cumulative weight above `target`.
function pick(cumulative, target) {
  let lo = 0;
  let hi = cumulative.length - 1;
  while (lo < hi) {
    const mid = (lo + hi) >> 1;
    if (cumulative[mid] > target) hi = mid;
    else lo = mid + 1;
  }
  return lo;
}

/*
 * Maelstrom: the inside of a whirlpool. One continuous water surface is
 * rolled into a funnel that twists away from the viewer into a dark eye, so
 * the walls read as ocean swell, not as loose particles.
 *
 * The water runs: every particle streams down the funnel's wall and around
 * it, through waves that stay where they are. So the funnel is not laid out
 * here. A particle gets the place on the wall it starts out from and its
 * dice, and the shaders work out where the stream has taken it and what
 * the waves do to it there (see onWall in shaders.js). The waves:
 *
 * - Swell: a few large waves that push the wall in and out. The main one
 *   is a spiral ridge with peaked crests, set by the preset, so a wave can
 *   be placed where it rises in front of the title. The shaders work the
 *   swell out themselves, from the preset and from the smaller waves
 *   across the main one, which `maelstromWall` hands them.
 * - Foam: a sum of short waves pushes the particles along the surface by
 *   its gradient. Where that map folds over itself they pile up into thin
 *   bright lines, the way light piles up into caustics on a pool floor.
 *   The short waves mostly roll down the funnel, so the lines follow the
 *   swirl like streaks of foam. `maelstromWall` bakes the map into a
 *   picture of the wall unrolled, which a particle reads where it is.
 *   Every wave has whole numbers of crests around the funnel and along it,
 *   so the picture repeats without a seam.
 * - Ridges: waves between the two in size, with sharp crests, that shape
 *   the wall, gather the particles toward their crests and keep the light
 *   off the hollows between them (see maelstromRelief).
 * - Spray: a few bright particles a crest throws off the surface while
 *   they cross it.
 * - Lip: a thin ribbon of points thrown across the place's title, like the
 *   lip of a wave seen edge on. It is laid out in the title's own measure
 *   (x in half widths and y in half heights from its centre, z in world
 *   units in front of it), so it crosses the same letters on every screen.
 *   Its points are marked by a flow of 3; the renderer keeps them out of
 *   the funnel's wall and stands them at the title (see shaders.js).
 *
 * Under the particles lies the water itself, a solid sheet with the same
 * swell (see maelstromSurface).
 *
 * Per particle of the wall: the place it starts out from (x in radians
 * around the funnel, y along it from 0 at the mouth to 1 at the eye, which
 * is its rank), its height off the surface in world units (z), the shade
 * of the water (the foam it crosses brightens it), no tint (the shaders
 * tint the funnel's purple streak), its order, a flow of 1, and three dice:
 * one for whether a crest throws it off (the lowest go first), one for how
 * far, in spray heights, and one for its pace and its tint.
 */

// The waves of a maelstrom, the same for a preset every time: the short
// ones that fold the surface into foam and the smaller swell across the
// main one.
function maelstromWaves(p) {
  const rand = mulberry32(p.seed);
  // The funnel unrolled is about `around` by `p.length` world units, which
  // turns wavelengths into whole numbers of crests each way.
  const around = TAU * (p.mouthRadius + p.eyeRadius) * 0.5;
  const perU = around / TAU;
  const perS = p.length / TAU;

  const foam = Array.from({ length: Math.max(1, Math.round(p.foamWaves)) }, () => {
    const wavelength = p.foamMin * Math.pow(p.foamMax / p.foamMin, rand());
    // `foamHeading` is the way the waves roll (0 around the funnel, a
    // quarter turn down it), which the foam's lines run across, and
    // `foamSpread` how far (radians) a wave may turn from that.
    const heading = p.foamHeading + (rand() - 0.5) * p.foamSpread;
    const k = Math.round((around / wavelength) * Math.cos(heading));
    const m = Math.round((p.length / wavelength) * Math.sin(heading));
    // The wave vector in world units, and an amplitude that keeps every
    // wavelength folding the surface about as much.
    const qu = k / perU;
    const qs = m / perS;
    return { k, m, qu, qs, a: 1 / Math.max(1e-6, qu * qu + qs * qs), ph: rand() * TAU };
  });
  const bend = Math.sqrt(foam.reduce((sum, w) => sum + (w.a * (w.qu * w.qu + w.qs * w.qs)) ** 2, 0) / 2);
  const push = p.foam / bend;
  const height = foam.reduce((sum, w) => sum + w.a, 0);
  const chop = Array.from({ length: 4 }, (_, j) => ({
    k: Math.floor(rand() * 3),
    m: 2 + Math.floor(rand() * 4),
    a: p.chop / (1 + j * 0.5),
    ph: rand() * TAU,
  }));
  return { foam, push, height, chop, perU, perS };
}

// A point of the lip: somewhere along the line from `lipFrom` to `lipTo`,
// which bends like an S, in a sheet thickest in the middle of its length,
// with a little spray off its top.
function lipPoint(p, rand, out, o) {
  const t = rand();
  const spray = rand() < p.lipSpray;
  let across = gaussian(rand) * p.lipWidth * (0.45 + 0.55 * Math.sin(Math.PI * t));
  if (spray) across -= Math.log(Math.max(rand(), 1e-6)) * p.lipWidth * 2.5;
  const at = (axis) => p.lipFrom[axis] + (p.lipTo[axis] - p.lipFrom[axis]) * t;
  out[o] = at(0);
  out[o + 1] = at(1) + p.lipBend * Math.sin(TAU * (1.2 * t + 0.1)) + across;
  out[o + 2] = at(2) + gaussian(rand) * 0.04;
  out[o + 3] = spray ? 0.4 + rand() * 0.4 : 0.55 + rand() * 0.45;
  out[o + 4] = 0;
  out[o + 5] = 0.35 + rand() * 0.3;
  out[o + 6] = 3;
  out[o + 9] = 1;
}

export function maelstrom(p, count) {
  const rand = mulberry32(p.seed + 1);
  const out = new Float32Array(count * STRIDE);

  for (let i = 0; i < count; i++) {
    const o = i * STRIDE;
    if (rand() < p.lip) {
      lipPoint(p, rand, out, o);
      continue;
    }
    const along = rank(i);
    out[o] = rand() * TAU;
    out[o + 1] = along;
    out[o + 2] = gaussian(rand) * p.thickness;
    // The water between the foam is dim grains.
    out[o + 3] = p.water * (0.5 + rand());
    out[o + 4] = 0;
    // The intro grows the funnel out of its eye, toward the viewer.
    out[o + 5] = clamp01(1 - along) * 0.8 + rand() * 0.2;
    out[o + 6] = 1;
    out[o + 7] = rand();
    out[o + 8] = -Math.log(Math.max(rand(), 1e-6));
    out[o + 9] = rand();
  }
  return out;
}

/*
 * The ridges of a maelstrom: the waves between the swell and the foam in
 * size, the ones that make the wall read as water. Each is a train of
 * sharp crests with round hollows between them that rolls about the way
 * the foam does, so its crests swirl into the eye. Three things keep them
 * from looking ruled: a slow bend of the whole wall warps every train, a
 * train swells and dies along its crests the way a wave group does, and
 * trains of different lengths cross one another.
 *
 * The result is a square picture of the wall unrolled, like the foam's,
 * four numbers a texel: the height, from -1 to 1, its slope around the
 * funnel and down it (a radian of each), and 1. Every wave has whole
 * numbers of crests each way, so the picture repeats without a seam.
 */
function maelstromRelief(p) {
  const rand = mulberry32(p.seed + 101);
  const size = 512;
  const around = TAU * (p.mouthRadius + p.eyeRadius) * 0.5;
  const whole = (crests) => Math.round(crests) || 1;
  const trains = Array.from({ length: Math.max(1, Math.round(p.ridges)) }, () => {
    const wavelength = p.ridgeMin * Math.pow(p.ridgeMax / p.ridgeMin, rand());
    const heading = p.ridgeHeading + (rand() - 0.5) * p.ridgeSpread;
    return {
      k: Math.round((around / wavelength) * Math.cos(heading)),
      m: whole((p.length / wavelength) * Math.sin(heading)),
      // A longer wave is a higher one.
      a: wavelength,
      ph: rand() * TAU,
      // Where along its crests it stands high.
      ek: Math.floor(rand() * 4),
      em: 1 + Math.floor(rand() * 3),
      eph: rand() * TAU,
      bend: 0.6 + 0.8 * rand(),
    };
  });
  const bends = Array.from({ length: 3 }, (_, j) => ({
    k: 1 + Math.floor(rand() * 3),
    m: 1 + Math.floor(rand() * 3),
    a: 1 / (1 + j),
    ph: rand() * TAU,
  }));

  const height = new Float32Array(size * size);
  let mean = 0;
  for (let row = 0; row < size; row++) {
    const s = ((row + 0.5) / size) * TAU;
    for (let column = 0; column < size; column++) {
      const u = ((column + 0.5) / size) * TAU;
      let bend = 0;
      for (const w of bends) bend += w.a * Math.sin(w.k * u + w.m * s + w.ph);
      let h = 0;
      for (const w of trains) {
        const group = 0.5 + 0.5 * Math.sin(w.ek * u + w.em * s + w.eph);
        const phase = w.k * u + w.m * s + w.ph + p.ridgeWarp * w.bend * bend;
        h += w.a * group * group * (1 - 2 * Math.pow(Math.abs(Math.sin(phase * 0.5)), p.ridgePeak));
      }
      height[row * size + column] = h;
      mean += h;
    }
  }
  mean /= size * size;
  let top = 1e-6;
  for (let i = 0; i < height.length; i++) {
    height[i] -= mean;
    top = Math.max(top, Math.abs(height[i]));
  }

  const texels = new Float32Array(size * size * 4);
  const step = (2 * TAU) / size;
  const at = (row, column) => height[((row + size) % size) * size + ((column + size) % size)] / top;
  for (let row = 0; row < size; row++) {
    for (let column = 0; column < size; column++) {
      const o = (row * size + column) * 4;
      texels[o] = at(row, column);
      texels[o + 1] = (at(row, column + 1) - at(row, column - 1)) / step;
      texels[o + 2] = (at(row + 1, column) - at(row - 1, column)) / step;
      texels[o + 3] = 1;
    }
  }
  return { size, texels };
}

/*
 * What the shaders need of a maelstrom's waves besides its preset:
 *
 * - `foam`, a square picture of the wall unrolled, `size` texels each way
 *   (across it once around the funnel, up it from the mouth to the eye),
 *   four numbers a texel (`texels`). A particle that starts out there is pushed
 *   around the funnel (in turns) and along it (in lengths), the surface
 *   is lifted (-1 to 1), and the foam is this bright (0 to 1): as bright
 *   as the map squeezes the surface there (the inverse of its Jacobian
 *   determinant), so the foam is bright and the water between it stays
 *   dim. Solid grains need the dark particles too: they are what makes the
 *   surface hide things behind it.
 * - `chop`, the four smaller waves across the swell, four numbers each:
 *   crests around and along, height, phase.
 * - `relief`, the picture of its ridges (see maelstromRelief).
 *
 * A thinner cloud gets a smaller picture.
 */
export function maelstromWall(p, count) {
  const { foam, push, height, chop, perU, perS } = maelstromWaves(p);
  const size = count > 400000 ? 1024 : 512;
  const waves = foam.length;
  // A wave's phase is a sum of one part around the funnel and one along it,
  // so its sine and cosine come from a table of each.
  const table = (crests, phase) => {
    const sin = new Float32Array(size * waves);
    const cos = new Float32Array(size * waves);
    for (let i = 0; i < size; i++) {
      const at = ((i + 0.5) / size) * TAU;
      foam.forEach((w, j) => {
        sin[i * waves + j] = Math.sin(crests(w) * at + phase(w));
        cos[i * waves + j] = Math.cos(crests(w) * at + phase(w));
      });
    }
    return { sin, cos };
  };
  const around = table(
    (w) => w.k,
    (w) => w.ph,
  );
  const down = table(
    (w) => w.m,
    () => 0,
  );

  const out = new Float32Array(size * size * 4);
  for (let row = 0; row < size; row++) {
    for (let column = 0; column < size; column++) {
      let du = 0;
      let ds = 0;
      let xx = 0;
      let xy = 0;
      let yy = 0;
      let lift = 0;
      for (let j = 0; j < waves; j++) {
        const w = foam[j];
        const su = around.sin[column * waves + j];
        const cu = around.cos[column * waves + j];
        const sd = down.sin[row * waves + j];
        const cd = down.cos[row * waves + j];
        const sin = (su * cd + cu * sd) * w.a;
        const cos = (cu * cd - su * sd) * w.a;
        du += sin * w.qu;
        ds += sin * w.qs;
        xx += cos * w.qu * w.qu;
        xy += cos * w.qu * w.qs;
        yy += cos * w.qs * w.qs;
        lift += cos;
      }
      const squeeze = Math.abs((1 + push * xx) * (1 + push * yy) - push * push * xy * xy);
      const o = (row * size + column) * 4;
      out[o] = (push * du) / perU / TAU;
      out[o + 1] = (push * ds) / perS / TAU;
      out[o + 2] = lift / height;
      out[o + 3] = Math.pow(Math.min(1, p.foamContrast / Math.max(squeeze, 1e-3)), 0.7);
    }
  }
  return {
    foam: { size, texels: out },
    relief: maelstromRelief(p),
    chop: Float32Array.from(chop.flatMap((w) => [w.k, w.m, w.a, w.ph])),
  };
}

/*
 * The water under a maelstrom's foam: the same swell as a solid sheet of
 * triangles, a little behind the particles, so a renderer can draw it
 * black and waves hide what is behind them. The shaders stand it in the
 * swell (see surfacePoint in shaders.js); here it is only the grid, the
 * same for every maelstrom. Per vertex: its place around the funnel, in
 * radians, and along it, from 0 to 1.
 */
export const SURFACE_STRIDE = 2;

export function maelstromSurface() {
  const columns = 128;
  const rows = 192;
  const out = new Float32Array(columns * rows * 6 * SURFACE_STRIDE);
  let o = 0;
  const vertex = (column, row) => {
    out[o++] = (column / columns) * TAU;
    out[o++] = row / rows;
  };
  for (let row = 0; row < rows; row++) {
    for (let column = 0; column < columns; column++) {
      vertex(column, row);
      vertex(column + 1, row);
      vertex(column, row + 1);
      vertex(column + 1, row);
      vertex(column + 1, row + 1);
      vertex(column, row + 1);
    }
  }
  return out;
}

/*
 * Growth rings: concentric particle lines around an empty core, like the
 * cross-section of a trunk. All rings share one lumpy outline; each adds a
 * fine wiggle whose phase drifts from ring to ring, so neighbours almost
 * repeat each other the way real rings do. A few cracks run in from the
 * bark, and one ring is purple.
 *
 * Nothing in it is even, because nothing in wood is. Good years leave wide
 * rings and lean ones crowd together; the wiggle is strong on some sides
 * of the trunk and all but gone on others; and a ring's line comes and
 * goes along its way round, loose where it is faint.
 *
 * Between the lines, part of the dust lies on fine lines, fainter than a
 * ring's and at no regular distance from it, and part is drawn up into
 * fibres: thin strokes along the radius, like the rays of the wood. Most
 * are shorter than a ring is wide and a few run through many; they stand
 * in tufts, lean a little, and fade toward their ends.
 *
 * The cut is not flat. Bands of a few rings stand at different heights,
 * with a step between them, like the terraces of a contour model; the
 * whole face is warped by a few slow folds; and a ring's line stands a
 * little proud of the dust between it and the next. The facets follow, so
 * a lamp from the side lights one side of every step and fold.
 */
const CRACKS = [
  { angle: -1.5, depth: 0.62, width: 0.034 },
  { angle: 2.56, depth: 0.4, width: 0.018 },
  { angle: -0.2, depth: 0.2, width: 0.012 },
  { angle: 0.95, depth: 0.3, width: 0.014 },
  { angle: -2.7, depth: 0.25, width: 0.012 },
];

// The way the main crack runs, from the core out: the line the trunk
// splits along when it opens into the racks.
const SPLIT = CRACKS[0].angle;

export function rings(p, count) {
  const rand = mulberry32(p.seed);
  const out = new Float32Array(count * STRIDE);
  const K = Math.max(2, Math.round(p.rings));
  const spacing = (p.outer - p.inner) / (K - 1);

  const outline = [2, 3, 4, 5].map((f, i) => ({ f, a: [1, 0.55, 0.4, 0.25][i], ph: rand() * TAU }));
  const wiggles = Array.from({ length: 7 }, () => {
    const f = 6 + Math.floor(rand() * 40);
    return { f, a: (0.4 + rand() * 0.6) / (f / 6) ** 0.85, ph: rand() * TAU, drift: (rand() - 0.5) * 0.7 };
  });
  // How far out each ring stands. A run of good years leaves wide rings
  // and lean years crowd theirs together.
  const years = mulberry32(p.seed + 5);
  const climate = [0.9, 2.3, 5.1].map((f) => ({ f, ph: years() * TAU }));
  const widths = Array.from({ length: K - 1 }, (_, k) => {
    let good = 0;
    for (const c of climate) good += Math.sin((k / K) * c.f * TAU + c.ph) / 3;
    return Math.max(0.25, 1 + p.irregularity * (0.9 * good + 0.8 * (years() - 0.5)));
  });
  const grown = widths.reduce((sum, width) => sum + width, 0);
  const radii = new Float32Array(K);
  radii[0] = p.inner;
  for (let k = 1; k < K; k++) radii[k] = radii[k - 1] + (widths[k - 1] / grown) * (p.outer - p.inner);
  // The radius of ring k, which need not be a whole number: between two
  // rings, or past the last.
  const radial = (k) => {
    if (k <= 0) return radii[0] + k * spacing;
    if (k >= K - 1) return radii[K - 1] + (k - (K - 1)) * spacing;
    const i = Math.floor(k);
    return radii[i] + (radii[i + 1] - radii[i]) * (k - i);
  };
  const gapAt = (k) => radial(k + 0.5) - radial(k - 0.5);
  // How rough the trunk is on each side: the wiggle is not the same all
  // the way round.
  const sides = [1, 2, 3].map((f) => ({ f, ph: years() * TAU }));
  const cumulative = new Float32Array(K);
  let total = 0;
  for (let k = 0; k < K; k++) {
    total += radii[k];
    cumulative[k] = total;
  }
  const purple = Math.round(clamp01(p.purpleRing) * (K - 1));
  const cracks = CRACKS.slice(0, Math.round(p.cracks));

  const radiusAt = (theta, k, u) => {
    let lump = 0;
    for (const h of outline) lump += h.a * Math.cos(h.f * theta + h.ph);
    let wiggle = 0;
    for (const w of wiggles) wiggle += w.a * Math.sin(w.f * theta + w.ph + k * w.drift);
    let rough = 0.6;
    for (const side of sides) rough += 0.3 * Math.sin(side.f * theta + side.ph + k * 0.04);
    // The young wood at the bark is the roughest.
    const tremor = p.wiggle * wiggle * Math.max(0.12, rough) * (0.6 + 0.4 * u);
    return radial(k) * (1 + p.lump * (0.55 + 0.45 * u) * lump) + tremor;
  };

  const cracked = (theta, u) => {
    for (let i = 0; i < cracks.length; i++) {
      const c = cracks[i];
      const depth = c.depth * p.crackDepth;
      const inside = (u - (1 - depth)) / depth;
      if (inside <= 0) continue;
      const centre = c.angle + 0.05 * Math.sin(u * 9 + i * 2.1) + 0.016 * Math.sin(u * 37 + i);
      let d = Math.abs(theta - centre) % TAU;
      if (d > Math.PI) d = TAU - d;
      if (d < c.width * p.crackWidth * Math.pow(inside, 0.7)) return true;
    }
    return false;
  };

  // The relief of the cut at a point of ring k: its height, how steeply it
  // rises along the radius, and its slope across the face.
  const lay = mulberry32(p.seed + 77);
  const band = Math.max(1, p.terraceRings);
  const bands = Array.from({ length: Math.ceil((K + 8) / band) + 2 }, () => lay() * 2 - 1);
  const terraceAt = (k) => {
    const at = Math.max(0, k) / band;
    const i = Math.min(bands.length - 2, Math.floor(at));
    // Flat most of the way across a band, and a step into the next.
    const f = clamp01((at - i - 0.3) / 0.4);
    return bands[i] + (bands[i + 1] - bands[i]) * f * f * (3 - 2 * f);
  };
  const folds = Array.from({ length: 3 }, (_, j) => {
    const way = lay() * TAU;
    const crests = (1.6 + lay() * 2.2) / p.outer;
    return { x: Math.cos(way) * crests, y: Math.sin(way) * crests, a: 1 / (1 + j * 0.6), ph: lay() * TAU };
  });
  const relief = (x, y, k) => {
    let h = p.terrace * terraceAt(k);
    const radial = (p.terrace * (terraceAt(k + 0.5) - terraceAt(k - 0.5))) / spacing;
    let gx = 0;
    let gy = 0;
    for (const w of folds) {
      const at = w.x * x + w.y * y + w.ph;
      h += p.warp * w.a * Math.sin(at);
      gx += p.warp * w.a * w.x * Math.cos(at);
      gy += p.warp * w.a * w.y * Math.cos(at);
    }
    return { h, radial, gx, gy };
  };

  // Some rings are bright and most are faint, as in wood.
  const tones = Array.from({ length: K }, () => lay() ** 2);
  // How firm each ring's line is on its way round the trunk (0 to 1): it
  // comes and goes in arcs of its own. The last entry is the halo's.
  const arcs = Array.from({ length: K + 1 }, () =>
    Array.from({ length: 3 }, () => ({ f: 1 + Math.floor(lay() * 9), ph: lay() * TAU })),
  );
  const arcAt = (theta, ring) => {
    let sum = 0;
    for (const h of arcs[ring < 0 ? K : ring]) sum += Math.sin(h.f * theta + h.ph);
    return clamp01(0.5 + sum / 3.2);
  };
  // The fine lines beside each ring's line: how far from it, in rings, and
  // how bright.
  const fines = Array.from({ length: K }, () =>
    Array.from({ length: 1 + Math.floor(lay() * 3) }, () => ({
      at: (lay() - 0.5) * 0.9,
      shade: 0.12 + lay() * 0.3,
    })),
  );
  // The fibres, listed under every ring they cross. Most stand in tufts.
  const tufts = Array.from({ length: 48 }, () => ({
    at: lay() * TAU - Math.PI,
    wide: 0.015 + lay() ** 2 * 0.14,
  }));
  const fibreAt = Array.from({ length: K }, () => []);
  const longest = Math.max(1, p.fibreRings);
  for (let s = Math.max(1, Math.round(p.fibreCount)); s > 0; s--) {
    // Most are short and a few run through many rings.
    const length = 0.4 + (longest - 0.4) * lay() ** 3;
    const from = lay() * (K - 1 + length) - length;
    const tuft = tufts[Math.floor(lay() * tufts.length)];
    const stroke = {
      theta: lay() < 0.7 ? tuft.at + gaussian(lay) * tuft.wide : lay() * TAU - Math.PI,
      from,
      to: from + length,
      // How far round it leans for every ring it crosses, its width (both
      // in radians) and its brightness: most are faint.
      lean: gaussian(lay) * 0.004,
      wide: 0.0005 + lay() ** 2 * 0.002,
      shade: 0.25 + 0.75 * lay() ** 2,
    };
    for (let k = Math.max(0, Math.round(from)); k <= Math.min(K - 1, Math.round(from + length)); k++) {
      fibreAt[k].push(stroke);
    }
  }

  const halo = Math.min(p.halo, 0.9);
  const bark = clamp01(p.bark);
  for (let i = 0; i < count; i++) {
    // The point's rank decides how far out it stands (q, 0 at the core):
    // the last ranks are the outer rings, the highest of them the dust
    // shed past the bark, and the others follow inward, the first rank
    // just inside those outer rings and the last of them at the core.
    const place = rank(i);
    const q = place >= 1 - bark ? place : 1 - bark - place;
    const ring = q < 1 - halo ? pick(cumulative, (q / (1 - halo)) * total) : -1;
    let theta = 0;
    let k = 0;
    let u = 0;
    let sigma = 0;
    let shade = 0;
    let line = false;
    for (let attempt = 0; attempt < 8; attempt++) {
      theta = rand() * TAU - Math.PI;
      if (ring < 0) {
        k = K - 1 + Math.abs(gaussian(rand)) * p.haloWidth;
        sigma = spacing * 0.3;
        shade = 0.1 + rand() * 0.25;
        line = false;
      } else {
        k = ring;
        line = rand() < p.lineShare;
        // Where a line is faint it is loose too: it dissolves into its dust.
        sigma = line ? p.lineWidth * (0.6 + 1.6 * (1 - arcAt(theta, ring))) : gapAt(ring) * 0.42;
        shade = line ? 0.45 + rand() * 0.55 : 0.08 + rand() * 0.2;
        const kind = line ? 1 : rand();
        if (kind < p.fibres) {
          // A fibre that crosses this ring, at a place along it that is in
          // this ring; failing that, the grain stays dust.
          const stroke = fibreAt[ring][Math.floor(rand() * fibreAt[ring].length)];
          const at = ring + rand() - 0.5;
          if (stroke && at >= stroke.from && at <= stroke.to) {
            const along = (at - stroke.from) / (stroke.to - stroke.from);
            theta = stroke.theta + (at - stroke.from) * stroke.lean + gaussian(rand) * stroke.wide;
            k = Math.min(K - 1, Math.max(0, at));
            sigma = 0;
            shade = p.fibreShade * stroke.shade * (0.4 + 0.6 * Math.sin(Math.PI * along));
          }
        } else if (kind < p.fibres + p.fineLines) {
          const fine = fines[ring][Math.floor(rand() * fines[ring].length)];
          k = Math.min(K - 1, Math.max(0, ring + fine.at));
          sigma = p.lineWidth * 0.8;
          shade = fine.shade * (0.5 + rand() * 0.5);
        }
      }
      u = clamp01(k / (K - 1));
      if (!cracked(theta, u)) break;
    }

    // The innermost rings dissolve into the core instead of ending on a line.
    const fade = clamp01((k + 1) / Math.max(1, p.innerFade));
    shade *= Math.pow(fade, 1.6);
    sigma *= 1 + (1 - fade) * 5;
    if (ring >= 0) shade *= 1 - p.ringContrast + p.ringContrast * tones[ring];
    // Brightness wanders along each ring, so arcs catch the light unevenly.
    shade *= 1 - p.arcContrast + p.arcContrast * arcAt(theta, ring) * 1.6;

    let tint = 0;
    if (ring === purple) {
      tint = line ? 1 : p.purpleDust;
      // Its line is as bright all the way round, and no brighter than keeps
      // it purple: more light than that washes it out to pink.
      if (line) shade = p.purpleShade * (0.7 + rand() * 0.3);
    }

    const r = radiusAt(theta, k, u) + gaussian(rand) * sigma;
    const o = i * STRIDE;
    const x = Math.cos(theta) * r;
    const y = Math.sin(theta) * r;
    const land = relief(x, y, k);
    out[o] = x;
    out[o + 1] = y;
    // The trunk is dished: its core sits further away than its bark. On
    // the dish lies the relief, and a line stands proud of its dust.
    out[o + 2] = -p.bowl * (1 - u) + land.h + (line ? p.ridge : -p.ridge * rand()) + gaussian(rand) * 0.008;
    out[o + 3] = clamp01(shade);
    out[o + 4] = tint;
    // The bark comes first: the rings fill from the outside in.
    out[o + 5] = clamp01((1 - u) * 0.9 + rand() * 0.1);
    out[o + 6] = line ? 0.35 : 0.9;
    // The dish faces the viewer, its sides turned toward its axis.
    const dish = p.bowl / (p.outer - p.inner) + land.radial;
    out[o + 7] = -Math.cos(theta) * dish - land.gx;
    out[o + 8] = -Math.sin(theta) * dish - land.gy;
    out[o + 9] = 1;
  }
  return out;
}

/*
 * Racks: an aisle between two rows of Mac mini racks, the machines that
 * run the builds. One rack is laid out after a measured model, in
 * millimetres, x along the row, y toward the aisle and z up: an 18U open
 * frame on a plinth, with twelve Mac mini on four shelves, their fronts
 * toward the aisle; a covered duct under each shelf; a switch, a patch
 * panel and a cable manager at the top; an open lane on its left that the
 * network cords climb, and a power strip on its right. Each mini's two
 * cords are plugged into its back, out of sight, and come forward under
 * its shelf: the network cord into the duct, along it to the lane, up to
 * the manager and across to its port on the switch, and the power cord
 * through the duct to its outlet on the strip.
 *
 * The small things are there too, because they are what makes it a rack:
 * the comb of fingers and the two latches on every cable manager, the plug
 * in every port, the outlets, breakers and meter of the power strip, the
 * bars and rings of the lane, the fins between the minis, the screws.
 *
 * The model leaves as much air over a mini as the mini is high, and from
 * the aisle that reads as empty. So the preset may ask for more shelves
 * than its four (`shelves`): six fill the same frame with every part of
 * the model still there, one shelf close above the other.
 *
 * A rack is a list of parts, each a way to put a point on it, weighed by
 * the room it takes: a face is strewn evenly, with a share of its points
 * on its outline, so its edges read as lines of light; a cord is a line; a
 * mini is a rounded body with the openings of its front cut out of it: two
 * USB-C ports, the status light and the headphone jack. Only what a visitor
 * walking down the aisle can see is strewn: nothing faces the wall behind
 * a rack or the far end of the aisle, and a top or an underside is left
 * out where it is above or below the eye.
 *
 * Some minis are busy: their status light, their cords and their light on the
 * switch are purple. The floor is a current of lines that runs down the
 * aisle, a few of them purple too.
 */
const RACK = {
  unit: 44.45,
  units: 18,
  floor: 60,
  railIn: 225.4,
  postOut: 243.3,
  ear: 241.3,
  rear: [-220, -178],
  front: [-42, 0],
  pitch: 840,
  // Where across a shelf its three minis stand.
  minis: [-144.25, 0, 144.25],
  mini: { w: 127, d: 127, h: 50, r: 19.5, foot: 3.6, ports: 21.6 },
  // The openings in a mini's front, which is toward the aisle, each with
  // where it is across the mini, its width, its height and how round its
  // corners are: two USB-C ports, the status light and the headphone jack.
  // Of these only the light (`light`) is purple on a busy mini.
  light: 2,
  ports: [
    [-38, 2.64, 8.54, 1.31],
    [-22.9, 2.64, 8.54, 1.31],
    [24.3, 1.66, 1.66, 0.82],
    [37.9, 4.06, 4.06, 2.02],
  ],
  // How far in front of the rails the cords run, and a duct's channel.
  cords: 46,
  channel: [2.5, 78],
  strip: { x: [368, 418], y: [8, 58] },
};

// How long the edges of the openings in a mini's front are together.
const portsAround = () => RACK.ports.reduce((sum, [, w, h, r]) => sum + 2 * (w + h) - 8 * r + TAU * r, 0);

// Which opening of a mini's front a point of it is in, x across the mini
// and z above its shelf, with the openings `grown` times their size: its
// number, or -1.
function inPort(x, z, grown) {
  return RACK.ports.findIndex(
    ([px, w, h]) => Math.abs(x - px) < 0.5 * w * grown && Math.abs(z - RACK.mini.ports) < 0.5 * h * grown,
  );
}

// A point on the edge of such an opening, or of any of them if none is
// named, and which opening it is.
function portEdge(rand, grown, index = -1) {
  let i = index;
  if (i < 0) {
    let along = rand() * portsAround();
    i = RACK.ports.findIndex(([, w, h, r]) => (along -= 2 * (w + h) - 8 * r + TAU * r) < 0);
    if (i < 0) i = RACK.ports.length - 1;
  }
  const [px, w, h, r] = RACK.ports[i];
  const [u, v] = roundedOutline(rand(), w * grown, h * grown, r * grown);
  return [px + u, RACK.mini.ports + v, i];
}

// A point on the outline of a rectangle with rounded corners, t of the way
// round it, and the way the outline faces there.
function roundedOutline(t, w, d, r) {
  const fw = w - 2 * r;
  const fd = d - 2 * r;
  const arc = (Math.PI * r) / 2;
  const corner = (cx, cy, from, s) => {
    const a = from + s / r;
    return [cx + r * Math.cos(a), cy + r * Math.sin(a), Math.cos(a), Math.sin(a)];
  };
  let s = t * (2 * fw + 2 * fd + 4 * arc);
  if (s < fw) return [fw / 2 - s, d / 2, 0, 1];
  s -= fw;
  if (s < arc) return corner(-fw / 2, fd / 2, Math.PI / 2, s);
  s -= arc;
  if (s < fd) return [-w / 2, fd / 2 - s, -1, 0];
  s -= fd;
  if (s < arc) return corner(-fw / 2, -fd / 2, Math.PI, s);
  s -= arc;
  if (s < fw) return [-fw / 2 + s, -d / 2, 0, -1];
  s -= fw;
  if (s < arc) return corner(fw / 2, -fd / 2, 1.5 * Math.PI, s);
  s -= arc;
  if (s < fd) return [w / 2, -fd / 2 + s, 1, 0];
  return corner(fw / 2, fd / 2, 0, s - fd);
}

// The parts of one rack. A part's `put(rand, at, side)` writes a point of
// it to `at`: where it is and the way it faces, in the rack's millimetres,
// its shade and flow, and, if it belongs to a mini, which one and how
// purple it turns when that mini is busy. `side` is the side of the aisle
// the rack stands on (-1 left, 1 right), which decides which end of a box
// the visitor sees.
function rackParts(p) {
  const R = RACK;
  const uz = (u) => R.floor + (u - 1) * R.unit;
  const top = uz(R.units + 1);
  const parts = [];
  // What is solid in it: its minis and the shelves they stand on (see
  // rackSolids).
  const solids = [];
  const set = (at, x, y, z, nx, ny, nz, shade, flow) => {
    Object.assign(at, { x, y, z, nx, ny, nz, shade, flow, mini: -1, accent: 0 });
  };

  // A rectangle from `o` along `a` and `b`, facing `n`. `look.fill` is how
  // densely it is strewn, `look.hole` says where it is open, and
  // `look.ends` are the two places along x a box's end can be.
  const face = (o, a, b, n, look) => {
    const la = Math.hypot(...a);
    const lb = Math.hypot(...b);
    const dense = look.detail ? p.detail : 1;
    const edge = 2 * (la + lb) * p.outline * dense;
    const weight = la * lb * look.fill * p.frame * dense + edge;
    parts.push({
      kind: look.detail ? "detail" : "frame",
      weight,
      put(rand, at, side) {
        let u = rand();
        let v = rand();
        let shade = look.shade * (0.55 + 0.45 * rand());
        if (rand() * weight < edge) {
          if (rand() * (la + lb) < la) v = rand() < 0.5 ? 0 : 1;
          else u = rand() < 0.5 ? 0 : 1;
          shade = 0.55 + 0.45 * rand();
        } else if (look.hole) {
          for (let again = 0; again < 5 && look.hole(u * la, v * lb); again++) {
            u = rand();
            v = rand();
          }
        }
        const x = look.ends ? look.ends[side > 0 ? 1 : 0] : o[0] + a[0] * u + b[0] * v;
        set(
          at,
          x,
          o[1] + a[1] * u + b[1] * v,
          o[2] + a[2] * u + b[2] * v,
          look.ends ? side : n[0],
          n[1],
          n[2],
          shade,
          0.3,
        );
      },
    });
  };
  // A box: its face toward the aisle, the end the visitor sees, and its
  // top and underside unless it is `open`.
  const box = (x0, y0, z0, x1, y1, z1, look = {}) => {
    const l = { fill: 1, shade: 0.22, ...look };
    if (l.solid) solids.push({ box: [x0, y0, z0, x1, y1, z1] });
    face([x0, y1, z0], [x1 - x0, 0, 0], [0, 0, z1 - z0], [0, 1, 0], l);
    face([0, y0, z0], [0, y1 - y0, 0], [0, 0, z1 - z0], [1, 0, 0], { ...l, hole: null, ends: [x0, x1] });
    if (l.open) return;
    face([x0, y0, z1], [x1 - x0, 0, 0], [0, y1 - y0, 0], [0, 0, 1], { ...l, hole: null });
    face([x0, y0, z0], [x1 - x0, 0, 0], [0, y1 - y0, 0], [0, 0, -1], { ...l, hole: null });
  };
  // The small things that tell a rack from a shelf of boxes: plugs, latches,
  // outlets, screws. They are strewn `detail` times as densely as the
  // frame, or there would be a handful of particles on each. `small` is a
  // box of them, `mark` the outline of a rectangle on a face toward the
  // aisle, and `screw` a screw head on one.
  const small = (x0, y0, z0, x1, y1, z1, look = {}) =>
    box(x0, y0, z0, x1, y1, z1, { detail: true, shade: 0.4, ...look });
  const mark = (x0, x1, z0, z1, y, shade = 0.5) => {
    face([x0, y, z0], [x1 - x0, 0, 0], [0, 0, z1 - z0], [0, 1, 0], { fill: 0, shade, detail: true });
  };
  const screw = (x, y, z) => {
    parts.push({
      kind: "detail",
      weight: 14 * p.outline * p.detail,
      put(rand, at) {
        const a = rand() * TAU;
        const r = 1.7 * Math.sqrt(rand());
        set(at, x + r * Math.cos(a), y, z + r * Math.sin(a), 0, 1, 0, 0.6 + 0.4 * rand(), 0.2);
      },
    });
  };
  // An RJ45 plug in a port on a face toward the aisle, with its latch and
  // its boot, and where its cord leaves it.
  const rj45 = (x, z) => {
    small(x - 5.6, 2.5, z - 3.9, x + 5.6, 22.5, z + 3.9);
    small(x - 2.4, 7.5, z + 3.9, x + 2.4, 20.5, z + 5.2, { open: true });
    small(x - 6.4, 22.5, z - 5, x + 6.4, 34.5, z + 5);
    return [x, 34.5, z];
  };
  // Openings that repeat across a face: `count` of them `wide`, the first
  // starting at `from` and one every `every`, between two heights.
  const slots = (from, every, wide, count, low, high) => (u, v) => {
    const along = u - from;
    return v > low && v < high && along >= 0 && along < count * every && along % every < wide;
  };
  // A cord along `points`, of the mini it serves.
  const cord = (points, mini, shade) => {
    const lengths = points.slice(1).map((point, i) => Math.hypot(...point.map((value, j) => value - points[i][j])));
    const total = lengths.reduce((sum, length) => sum + length, 0);
    parts.push({
      kind: "cord",
      weight: total * p.cords,
      put(rand, at) {
        let s = rand() * total;
        let i = 0;
        while (i < lengths.length - 1 && s > lengths[i]) s -= lengths[i++];
        const t = s / lengths[i];
        const [a, b] = [points[i], points[i + 1]];
        const spread = () => gaussian(rand) * 1.4;
        set(
          at,
          a[0] + (b[0] - a[0]) * t + spread(),
          a[1] + (b[1] - a[1]) * t + spread(),
          a[2] + (b[2] - a[2]) * t + spread(),
          gaussian(rand) * 0.5,
          1,
          gaussian(rand) * 0.5,
          shade * (0.5 + 0.5 * rand()),
          0.5,
        );
        at.mini = mini;
        at.accent = 1;
      },
    });
  };

  // The plinth, and the frame on it: four posts, the front ones with their
  // rows of square holes, and a frame across their tops.
  box(-360, -312, R.floor - 20, 435, 96, R.floor, { fill: 0.2 });
  const holes = (u, v) => Math.abs(u - 9) < 4.75 && [6.35, 22.25, 38.1].some((h) => Math.abs((v % R.unit) - h) < 4.75);
  for (const sx of [-1, 1]) {
    const [x0, x1] = sx < 0 ? [-R.postOut, -R.railIn] : [R.railIn, R.postOut];
    box(x0, R.front[0], R.floor, x1, R.front[1], top, { open: true, hole: holes, shade: 0.35 });
    box(x0, R.rear[0], R.floor, x1, R.rear[1], top, { open: true, fill: 0.5 });
    box(sx < 0 ? -262 : 230, R.rear[1], top, sx < 0 ? -230 : 262, R.front[0], top + 24, { fill: 0.5 });
  }
  box(-262, R.front[0], top, 262, R.front[1], top + 24);
  box(-262, R.rear[0], top, 262, R.rear[1], top + 24, { fill: 0.5 });
  for (const x of [-200, -66, 66, 200]) screw(x, 0, top + 12);

  // Blanking panels with their vents, the patch panel and the switch with
  // their ports.
  for (const u of [1, 18]) {
    box(-R.ear, 0, uz(u) + 0.4, R.ear, 2.5, uz(u + 1) - 0.4, {
      open: true,
      hole: slots(R.ear - 182, 14.4, 4, 26, 11, R.unit - 11.8),
    });
    for (const sx of [-1, 1]) screw(sx * 233.4, 2.5, uz(u) + 22.4);
  }
  const patch = (u, v) =>
    Math.abs(v - 19) < 7.4 &&
    (slots(R.ear - 206.2, 16.5, 12.4, 12, 0, 99)(u, 1) || slots(R.ear + 12.3, 16.5, 12.4, 12, 0, 99)(u, 1));
  box(-R.ear, 0, uz(17) + 0.4, R.ear, 2.5, uz(18) - 0.4, { open: true, hole: patch });
  const port = (c) => -196 + c * 16.5 + (c >= 6 ? 6 : 0);
  const rows = [uz(16) + 14, uz(16) + 30];
  const ports = (u, v) =>
    [13.6, 29.6].some((h) => Math.abs(v - h) < 4.8) &&
    Array.from({ length: 12 }, (_, c) => port(c)).some((x) => Math.abs(u - R.ear - x) < 5.8);
  box(-220, -170, uz(16) + 1, 220, 0, uz(17) - 1, { fill: 0.4 });
  box(-R.ear, 0, uz(16) + 0.4, R.ear, 2.5, uz(17) - 0.4, { open: true, hole: ports, shade: 0.3 });
  for (const u of [16, 17]) {
    for (const sx of [-1, 1]) for (const z of [uz(u) + 6.8, uz(u + 1) - 6.8]) screw(sx * 233.4, 2.5, z);
  }
  // The patch panel's label strips, and the two uplinks from it down to
  // the switch, with a loop of slack in front of the manager.
  for (const [x0, x1] of [
    [-208, -10],
    [10, 208],
  ])
    mark(x0, x1, uz(18) - 10.4, uz(18) - 4.8, 3.1, 0.3);
  const uplinks = [150, 183];

  // A cable manager: a covered channel with a comb of fingers along its top.
  const manager = (from, to) => {
    const z0 = from + 0.4;
    const z1 = to - 0.4;
    const comb = z1 - 7.5;
    for (const sx of [-1, 1]) box(sx < 0 ? -R.ear : 224, 0, z0, sx < 0 ? -224 : R.ear, 2.5, z1, { open: true });
    box(-R.ear, R.channel[0], z0 + 2.6, R.ear, R.channel[1], comb);
    // The two latches of its cover.
    for (const x of [-150, 150]) mark(x - 9, x + 9, (z0 + comb) / 2 - 4, (z0 + comb) / 2 + 4, R.channel[1] + 1.6);
    // Its two rows of fingers, at the front of the channel and at its back.
    for (const [y, shade] of [
      [R.channel[1], 0.4],
      [R.channel[0] + 6, 0.2],
    ]) {
      face([-R.ear, y, comb], [2 * R.ear, 0, 0], [0, 0, 7.5], [0, 1, 0], {
        fill: 1,
        shade,
        detail: true,
        hole: (along) => (along - 2) % 19.8 > 7,
      });
    }
    return { bottom: z0 + 2.6, top: z1 };
  };
  const upper = manager(uz(14), uz(16));
  uplinks.forEach((x, n) => {
    // They leave the patch panel's twentieth and twenty-second port.
    const from = 18.5 + [7, 9][n] * 16.5;
    const loop = upper.top - 52 - n * 7;
    const [a, b] = [rj45(from, uz(17) + 19.4), rj45(x, rows[1])];
    cord([a, [from, 92, a[2]], [from, 92, loop], [x, 92, loop], [x, 92, rows[1]], b], -1, 0.6);
  });

  // The open lane on the left with its rings, and the power strip on the
  // right with a plug for every mini.
  box(-345, 2.5, R.floor, -R.postOut, 6, upper.top, { open: true, fill: 0.4 });
  box(-345, 6, R.floor, -340, 70, upper.top, { open: true, fill: 0.6 });
  for (const z of [upper.top - 30, R.floor + 40]) box(-262, -20, z, -R.postOut, 2.5, z + 8, { open: true });
  const strip = R.strip;
  box(strip.x[0], strip.y[0], R.floor + 30, strip.x[1], strip.y[1], upper.top, { shade: 0.3 });
  // The strip's two brackets, its two breakers, and its meter with the
  // three lines it reads.
  for (const z of [upper.top - 40, R.floor + 50]) box(R.postOut, -20, z, strip.x[0], 12, z + 6, { open: true });
  for (const z of [upper.top - 52, upper.top - 64]) mark(385, 401, z - 4, z + 4, strip.y[1] + 1.4);
  mark(374, 412, upper.top - 98, upper.top - 76, strip.y[1] + 0.6, 0.8);
  [26, 18, 22].forEach((wide, i) =>
    mark(378, 378 + wide, upper.top - 81.3 - i * 5, upper.top - 80.7 - i * 5, strip.y[1] + 0.6),
  );

  // The shelves, from the top one down, the minis on them and their cords.
  // They share the room between the plinth's blanking panel and the cable
  // manager. The model's four leave as much air over a mini as the mini is
  // high. Up to six do without the air: each still has its cable manager
  // under it, a full rack unit high or what room is left. Seven and eight
  // have no room for one: their cords run under the shelf's front edge.
  const shelves = Math.min(8, Math.max(1, Math.round(p.shelves)));
  const room = (uz(14) - uz(2)) / shelves;
  const M = R.mini;
  const under = Math.min(R.unit, room - M.h - 6);
  const ducted = under >= 24;
  const last = shelves * 3 - 1;
  for (let k = 0; k < shelves; k++) {
    const base = uz(2) + (shelves - 1 - k) * room;
    const zs = base + (ducted ? under : 8);
    const duct = ducted ? manager(base, zs) : null;
    const outlet = (m) => zs - under / 2 + (m - 1) * Math.min(20, under / 2.4);
    for (const sx of [-1, 1]) {
      box(sx < 0 ? -R.ear : 224, 0, zs + 0.4, sx < 0 ? -224 : R.ear, 2.5, zs + 36, { open: true });
      for (const z of [zs + 6.35, zs + 22.2]) screw(sx * 233.4, 2.5, z);
    }
    box(-224, R.rear[1], zs, 224, 0, zs + 2, { fill: 0.5, solid: true });
    box(-224, 0, zs - 6, 224, 2.5, zs + 2, { open: true, shade: 0.3 });
    // The fins that keep a mini in its place on the shelf, and the bar and
    // the ring that hold the cords in the lane at this shelf.
    for (const x of [-216, -72.1, 72.1, 216]) small(x - 1.2, -70, zs + 2, x + 1.2, -30, zs + 20, { open: true });
    box(-252, 6, zs + 39, -248, 62, zs + 46, { open: true });
    box(-340, 62, zs + 39, -248, 66, zs + 46, { open: true });
    R.minis.forEach((cx, m) => {
      const mini = k * 3 + m;
      // Counted from the bottom, a mini has a place of its own in the lane
      // and in the manager, and counted from the top a port on the switch,
      // in its upper row or, past the twelfth, its lower one.
      const up = (shelves - 1 - k) * 3 + m;
      const lane = -333.5 + (69.3 * up) / Math.max(1, last);
      const high = upper.bottom + 6 + (66 * (last - up)) / Math.max(1, last);
      const low = duct ? duct.bottom + 6 + m * 6 : zs - 8 - m * 3;
      const socket = port(mini % 12);
      const row = rows[mini < 12 ? 1 : 0];
      const at = zs + 2 + R.mini.ports;
      const [net, power] = [cx - 10.2, cx - 31.8];
      const c = R.cords;
      // Behind the mini, where its cords go up to its back.
      const behind = -R.mini.d - 14;
      body(cx, -R.mini.d / 2, zs + 2, mini);
      cord(
        [
          rj45(socket, row),
          [socket, c, row],
          [socket, c, high],
          [lane, c, high],
          [lane, c, low],
          [net, c, low],
          [net, behind, low],
          [net, behind, at],
          [net, -R.mini.d, at],
        ],
        mini,
        0.5,
      );
      cord(
        [
          [power, -R.mini.d, at],
          [power, behind, at],
          [power, behind, low],
          [power, c, low],
          [R.ear + 22, c, low],
          [R.ear + 44, c, outlet(m)],
          [330, c, outlet(m)],
        ],
        mini,
        0.3,
      );
      // Its outlet on the strip, and the plug in it.
      mark(376, 410, outlet(m) - 6, outlet(m) + 6, strip.y[1] + 0.4);
      small(338, 35, outlet(m) - 7, strip.x[0], 57, outlet(m) + 7);
      small(330, 41, outlet(m) - 4.5, 338, 51, outlet(m) + 4.5, { open: true });
      // Its light on the switch.
      parts.push({
        kind: "cord",
        weight: 60 * p.cords,
        put(rand, at) {
          set(at, socket + 4.6 + gaussian(rand), 2.6, row + 7.2 + gaussian(rand), 0, 1, 0, 1, 0.2);
          at.mini = mini;
          at.accent = 1;
        },
      });
    });
  }

  // A mini standing at (cx, cy) on a shelf at height z0: its rounded body,
  // which is silver and gives back the most light, with a line of light
  // round its top and its foot, its top, and the openings in its front,
  // which is toward the aisle, each with a rim thrice as dense as the
  // body's own lines, or they would not read from the aisle.
  function body(cx, cy, z0, mini) {
    const round = 2 * (M.w + M.d) - 8 * M.r + 2 * Math.PI * M.r;
    const wall = round * (M.h - M.foot);
    const rim = 2 * round * p.outline;
    const roof = M.w * M.d;
    const holes = 3 * portsAround() * p.ports * p.outline;
    const weight = (wall + rim + roof + holes) * p.minis;
    solids.push({ mini: [cx, cy, z0 + M.foot, z0 + M.h] });
    parts.push({
      kind: "mini",
      weight,
      put(rand, at, side) {
        const pickAt = rand() * (wall + rim + roof + holes);
        if (pickAt >= wall + rim + roof) {
          const [x, z, opening] = portEdge(rand, p.ports);
          set(at, cx + x, cy + M.d / 2, z0 + z, 0, 1, 0, 0.8 + 0.2 * rand(), 0.3);
          at.mini = mini;
          at.accent = opening === R.light ? 1 : 0;
          return;
        }
        if (pickAt >= wall + rim) {
          // The top, inside its rounded corners.
          let x = 0;
          let y = 0;
          for (let again = 0; again < 8; again++) {
            x = (rand() - 0.5) * M.w;
            y = (rand() - 0.5) * M.d;
            const [ax, ay] = [Math.abs(x) - M.w / 2 + M.r, Math.abs(y) - M.d / 2 + M.r];
            if (ax < 0 || ay < 0 || ax * ax + ay * ay < M.r * M.r) break;
          }
          set(at, cx + x, cy + y, z0 + M.h, 0, 0, 1, 0.3 + 0.2 * rand(), 0.3);
          at.mini = mini;
          return;
        }
        let [x, y, nx, ny] = roundedOutline(rand(), M.w, M.d, M.r);
        // The half of it that faces the wall and the far end of the aisle
        // is not seen: its points go to the half that is.
        if (ny <= 0 && nx * side <= 0) [x, y, nx, ny] = [-x, -y, -nx, -ny];
        let z = M.foot + rand() * (M.h - M.foot);
        let shade = 0.35 + 0.3 * rand();
        let accent = 0;
        if (pickAt >= wall) {
          z = rand() < 0.5 ? M.foot : M.h;
          shade = 0.7 + 0.3 * rand();
        } else if (ny > 0.99) {
          // A point in an opening goes to its rim.
          const opening = inPort(x, z, p.ports);
          if (opening >= 0) {
            [x, z] = portEdge(rand, p.ports, opening);
            shade = 0.8 + 0.2 * rand();
            accent = opening === R.light ? 1 : 0;
          }
        }
        set(at, cx + x, cy + y, z0 + z, nx, ny, 0, shade, 0.3);
        at.mini = mini;
        at.accent = accent;
      },
    });
  }

  return { parts, solids, minis: shelves * 3, tier: top + 24 - (R.floor - 20) };
}

// Where a point of a rack is in the aisle, and the way it faces there. The
// rack is the one `rack` places down the row on `side` of the aisle (-1
// left, 1 right) and `level` racks up; `k` is world units to a millimetre.
function inAisle(p, k, tier, side, rack, level, x, y, z, nx, ny, nz) {
  return [
    side * (p.aisle - y * k),
    (z + level * tier) * k,
    -(rack + 0.5) * RACK.pitch * k + side * x * k,
    -side * ny,
    nz,
    side * nx,
  ];
}

// Per corner of a triangle: where it is.
export const SOLID_STRIDE = 3;

/*
 * The racks' solid bodies, as triangles: every mini and the shelf it
 * stands on. They are drawn black under the particles and hide what is
 * well behind them (see SOLID_GLSL in shaders.js), so a mini further down the aisle does not show through a
 * nearer one, and a rack reads as full of machines and not as a cloud. The
 * frame, the cable managers and the cords stay open: they stand out into
 * the aisle, and solid they would hide most of the minis from a visitor
 * who looks down it. A body is a little smaller than the box its
 * particles lie on, so they stand clear of it.
 */
export function rackSolids(p) {
  const { solids, tier } = rackParts(p);
  const k = p.size / 1000;
  const INSET = 3;
  const AROUND = 32;
  const M = RACK.mini;
  const round = Array.from({ length: AROUND }, (_, j) =>
    roundedOutline(j / AROUND, M.w - 2 * INSET, M.d - 2 * INSET, M.r - INSET),
  );
  const out = [];
  for (const side of [-1, 1]) {
    for (let rack = 0; rack < Math.max(1, Math.round(p.racks)); rack++) {
      for (let level = 0; level < Math.max(1, Math.round(p.tiers)); level++) {
        const put = (x, y, z) => out.push(...inAisle(p, k, tier, side, rack, level, x, y, z, 0, 0, 0).slice(0, 3));
        const quad = (a, b, c, d) => [a, b, c, a, c, d].forEach((corner) => put(...corner));
        for (const solid of solids) {
          if (solid.box) {
            const b = solid.box.slice();
            for (let axis = 0; axis < 3; axis++) {
              const [from, to] = [Math.min(b[axis], b[axis + 3]), Math.max(b[axis], b[axis + 3])];
              const inset = Math.min(INSET, 0.45 * (to - from));
              [b[axis], b[axis + 3]] = [from + inset, to - inset];
            }
            const [x0, y0, z0, x1, y1, z1] = b;
            for (const y of [y0, y1]) quad([x0, y, z0], [x1, y, z0], [x1, y, z1], [x0, y, z1]);
            for (const x of [x0, x1]) quad([x, y0, z0], [x, y1, z0], [x, y1, z1], [x, y0, z1]);
            for (const z of [z0, z1]) quad([x0, y0, z], [x1, y0, z], [x1, y1, z], [x0, y1, z]);
            continue;
          }
          const [cx, cy, low, high] = solid.mini;
          const [z0, z1] = [low + INSET, high - INSET];
          round.forEach((a, j) => {
            const b = round[(j + 1) % AROUND];
            const [ax, ay, bx, by] = [cx + a[0], cy + a[1], cx + b[0], cy + b[1]];
            quad([ax, ay, z0], [bx, by, z0], [bx, by, z1], [ax, ay, z1]);
            for (const z of [z0, z1])
              [
                [cx, cy],
                [ax, ay],
                [bx, by],
              ].forEach(([x, y]) => put(x, y, z));
          });
        }
      }
    }
  }
  return new Float32Array(out);
}

// The numbers of `list` in rising order of `key`, which gives each a whole
// number from 0 up to `bins`. Those with the same key keep their order.
function ordered(list, key, bins) {
  const starts = new Uint32Array(bins + 1);
  for (let i = 0; i < list.length; i++) starts[key(list[i]) + 1]++;
  for (let b = 0; b < bins; b++) starts[b + 1] += starts[b];
  const out = new Uint32Array(list.length);
  for (let i = 0; i < list.length; i++) out[starts[key(list[i])]++] = list[i];
  return out;
}

/*
 * Pairs the racks' points with the trunk's, particle by particle, so the
 * trunk opens into the aisle instead of whirling into it. The trunk splits
 * down its main crack and each half becomes the row of racks on its side,
 * the way a pair of doors swings open away from the visitor: a particle
 * keeps its height, the ones at the trunk's outer edge take the near end
 * of their row, and the ones beside the crack run to its far end. So the
 * lowest of the trunk falls to the floor, and no path crosses another.
 *
 * `points` are the racks' points and `side` the side of the crack each
 * particle of the trunk is on. Within a side, both clouds are cut into
 * bands of equal numbers by height, and within a band the trunk's
 * particles, from its edge inward, take the racks' points from the near
 * end back. Any even sample of the trunk stays an even sample of the
 * racks. A particle's order is when it leaves the trunk: the ones beside
 * the crack first, from the bark at the foot of the crack up.
 */
function partTrunk(points, trunk, side, count) {
  const out = new Float32Array(points.length);
  const [nx, ny] = [-Math.sin(SPLIT), Math.cos(SPLIT)];
  const across = (i) => Math.abs(trunk[i * STRIDE] * nx + trunk[i * STRIDE + 1] * ny);
  const height = (i) => trunk[i * STRIDE + 1] * nx - trunk[i * STRIDE] * ny;
  // What a key is measured over: the trunk's width and height, and the
  // racks' height and length.
  let [reach, low, high, floor, roof, near, far] = [
    1e-6,
    Infinity,
    -Infinity,
    Infinity,
    -Infinity,
    Infinity,
    -Infinity,
  ];
  for (let i = 0; i < count; i++) {
    reach = Math.max(reach, across(i));
    low = Math.min(low, height(i));
    high = Math.max(high, height(i));
    floor = Math.min(floor, points[i * STRIDE + 1]);
    roof = Math.max(roof, points[i * STRIDE + 1]);
    near = Math.min(near, -points[i * STRIDE + 2]);
    far = Math.max(far, -points[i * STRIDE + 2]);
  }
  const FINE = 4096;
  const BANDS = 64;
  const STEPS = 256;
  const bin = (value, from, to, bins) =>
    Math.min(bins - 1, Math.max(0, Math.floor(((value - from) / (to - from || 1)) * bins)));
  const band = new Uint8Array(count);
  // A side's numbers by band, and by `within` inside a band.
  const banded = (list, level, within) => {
    ordered(list, level, FINE).forEach((i, place) => {
      band[i] = Math.floor((place * BANDS) / list.length);
    });
    return ordered(list, (i) => band[i] * STEPS + within(i), BANDS * STEPS);
  };
  for (const s of [-1, 1]) {
    const list = new Uint32Array(side.reduce((sum, own) => sum + (own === s ? 1 : 0), 0));
    for (let i = 0, o = 0; i < count; i++) if (side[i] === s) list[o++] = i;
    const from = banded(
      list,
      (i) => bin(height(i), low, high, FINE),
      (i) => STEPS - 1 - bin(across(i), 0, reach, STEPS),
    );
    const to = banded(
      list,
      (i) => bin(points[i * STRIDE + 1], floor, roof, FINE),
      (i) => bin(-points[i * STRIDE + 2], near, far, STEPS),
    );
    from.forEach((i, place) => {
      const o = i * STRIDE;
      out.set(points.subarray(to[place] * STRIDE, (to[place] + 1) * STRIDE), o);
      out[o + 5] = clamp01((0.8 * across(i)) / reach + (0.2 * (height(i) - low)) / (high - low || 1));
    });
  }
  return out;
}

export function racks(p, count, trunk = null) {
  const rand = mulberry32(p.seed);
  const out = new Float32Array(count * STRIDE);
  const { parts, tier, minis } = rackParts(p);
  const cumulative = new Float32Array(parts.length);
  let total = 0;
  parts.forEach((part, i) => {
    total += part.weight;
    cumulative[i] = total;
  });

  // World units to the millimetre, and the aisle's measures in them.
  const k = p.size / 1000;
  const pitch = RACK.pitch * k;
  const row = Math.max(1, Math.round(p.racks));
  const tiers = Math.max(1, Math.round(p.tiers));
  const length = row * pitch;
  const lay = mulberry32(p.seed + 9);
  const busy = Array.from({ length: row * 2 * tiers * minis }, () => lay() < p.busy);

  // The floor's lines: where across the aisle each runs, and how bright it
  // is. The first few keep together and are purple.
  const half = p.aisle + p.floorReach;
  const lines = Array.from({ length: Math.max(1, Math.round(p.floorLines)) }, (_, i) => {
    const purple = i < p.floorPurple;
    return {
      x: purple ? -0.45 * p.aisle + (lay() - 0.5) * 0.3 : (lay() * 2 - 1) * half,
      shade: purple ? 0.5 + 0.4 * lay() : 0.1 + 0.6 * lay() ** 2,
      tint: purple ? 1 : 0,
    };
  });
  // The lines on each side of the aisle's middle, and all of them for a
  // side that has none.
  const linesOn = [-1, 1].map((s) => lines.filter((line) => line.x * s >= 0)).map((own) => (own.length ? own : lines));

  // With a trunk to open (see partTrunk), a particle stays on its side of
  // the trunk's main crack. Without one, on either.
  const sides = new Int8Array(count);
  const [nx, ny] = [-Math.sin(SPLIT), Math.cos(SPLIT)];
  const at = {};
  for (let i = 0; i < count; i++) {
    const o = i * STRIDE;
    let depth = 0;
    const tossed = rand() < 0.5 ? -1 : 1;
    const side = trunk ? (trunk[o] * nx + trunk[o + 1] * ny < 0 ? -1 : 1) : tossed;
    sides[i] = side;
    if (rand() < p.floor) {
      const own = linesOn[side > 0 ? 1 : 0];
      const line = own[Math.floor(rand() * own.length)];
      const z = p.floorAhead - rand() * (length + p.floorAhead + 1);
      // The lines bend together, like a current.
      const bend = (zz) =>
        Math.sin(0.6 * zz + 1.3 + 0.9 * line.x) +
        0.5 * Math.sin(1.4 * zz + 4.1 - 0.6 * line.x) +
        0.25 * Math.sin(3.1 * zz + 2 * line.x);
      const x = line.x + p.floorWave * bend(z) + gaussian(rand) * 0.004;
      out[o] = x;
      out[o + 1] = p.floorRelief * Math.sin(1.1 * x + 0.7 * z) * Math.sin(0.9 * z - 0.4 * x + 2);
      out[o + 2] = z;
      out[o + 3] = line.shade * (0.5 + 0.5 * rand());
      out[o + 4] = line.tint;
      out[o + 6] = 0.8;
      out[o + 7] = -p.floorWave * (bend(z + 0.05) - bend(z - 0.05)) * 2;
      out[o + 8] = 1;
      out[o + 9] = 0.3;
      depth = -z / length;
    } else {
      const rack = Math.floor(rand() * row);
      const level = Math.floor(rand() * tiers);
      let y = 0;
      for (let attempt = 0; attempt < 6; attempt++) {
        parts[pick(cumulative, rand() * total)].put(rand, at, side);
        y = (at.z + level * tier) * k;
        // A top above the eye and an underside below it are not seen.
        if (at.nz > 0.5 ? y < p.eye + 0.15 : at.nz < -0.5 ? y > p.eye - 0.15 : true) break;
      }
      const job = at.mini >= 0 && busy[((rack * 2 + (side > 0 ? 1 : 0)) * tiers + level) * minis + at.mini];
      const [x, , z, nx, ny, nz] = inAisle(p, k, tier, side, rack, level, at.x, at.y, at.z, at.nx, at.ny, at.nz);
      out[o] = x;
      out[o + 1] = y;
      out[o + 2] = z;
      out[o + 3] = at.shade;
      out[o + 4] = job ? at.accent : 0;
      out[o + 6] = at.flow;
      out[o + 7] = nx;
      out[o + 8] = ny;
      out[o + 9] = nz;
      depth = -z / length;
    }
    // The near end of the aisle fills first.
    out[o + 5] = clamp01(0.88 * depth + 0.12 * rand());
  }
  return trunk ? partTrunk(out, trunk, sides, count) : out;
}

/*
 * The cache: an hourglass of grains, wide at both ends and narrow in the
 * middle, which everything runs through.
 *
 * It is a ruled surface: a sheet of straight lines, each leaning the same
 * way round the axis, which is what gives an hourglass its twist. A grain
 * lies on one line and runs along it (see `ruled` in shaders.js), so the
 * sheet flows through its waist and no grain leaves its line. A line is
 * told by where round the waist it crosses it: the waist is wider there
 * or narrower and the line leans more or less, by the same few waves
 * round the axis, so the sheet is folded, and its folds twist with the
 * lines. A fold's crest is bright and dense and its trough dark and thin.
 * A stream of its grains is purple, and runs down it with the rest.
 *
 * Like the other formations it faces +z, where the visitor arrives from:
 * its axis is the way up, tilted over toward the right, which is x.
 *
 * Per point the three more numbers are not the way a surface faces but
 * the way its line runs, for one unit along the axis.
 */
const hourglassAxes = (p) => {
  const [cos, sin] = [Math.cos(p.tilt), Math.sin(p.tilt)];
  // The axis, the way across it in the view, and the way toward the eye.
  return { axis: [sin, cos, 0], across: [cos, -sin, 0], near: [0, 0, 1] };
};

// Its folds: a few waves round the axis, the widest the deepest. How high
// the sheet is on a fold where a line crosses the waist, from -1 to 1.
const hourglassFolds = (rand) => {
  const waves = [3, 5, 8, 13].map((f, i) => ({ f, a: [0.42, 0.36, 0.28, 0.18][i], ph: rand() * TAU }));
  return (phi) => waves.reduce((sum, w) => sum + w.a * Math.sin(w.f * phi + w.ph), 0) / 1.24;
};

// A line of its sheet by how high on a fold it is (0 in a trough, 1 on a
// crest): how far from the axis it crosses the waist, and how far out it
// leans for a unit along the axis.
const hourglassLine = (p, crest) => [
  p.waist * (1 + p.folds * (2 * crest - 1)),
  p.flare * (1 + 0.6 * p.folds * (2 * crest - 1)),
];

export function hourglass(p, count) {
  const rand = mulberry32(p.seed);
  const out = new Float32Array(count * STRIDE);
  const { axis, across, near } = hourglassAxes(p);
  const fold = hourglassFolds(rand);
  const strands = Math.max(1, Math.round(p.strands));
  for (let i = 0; i < count; i++) {
    const o = i * STRIDE;
    const kind = rand();
    // Most of it is the sheet. Some of it is a second sheet inside the
    // first, narrower and steeper, which shows through its troughs, some
    // lies on single lines, which read as strands, and a little is loose.
    const inner = kind < p.inner;
    const strand = !inner && kind < p.inner + p.lines;
    const loose = kind > 1 - p.dust;
    let phi = 0;
    let crest = 0;
    for (let tries = 0; tries < 8; tries++) {
      // A strand is somewhere round the axis, no two as far apart.
      const which = Math.floor(rand() * strands);
      phi = strand ? (Math.abs(Math.sin(which * 12.9898) * 43758.5453) % 1) * TAU : rand() * TAU;
      crest = 0.5 + 0.5 * fold(inner ? phi + 1.3 : phi);
      // The troughs are thin.
      if (rand() < 1 - p.gather * (1 - crest)) break;
    }
    const [across0, lean0] = hourglassLine(p, crest);
    const waist = Math.max(0.02, (inner ? 0.62 : 1) * across0 + gaussian(rand) * (loose ? p.dustSpread : p.skin));
    const lean = (inner ? 0.78 : 1) * lean0;
    const s = (rand() * 2 - 1) * p.half;
    const [cos, sin] = [Math.cos(phi), Math.sin(phi)];
    // Where the line crosses the waist, and the way it runs from there.
    for (let k = 0; k < 3; k++) {
      const out0 = waist * (across[k] * cos + near[k] * sin);
      const run = axis[k] + lean * (near[k] * cos - across[k] * sin);
      out[o + k] = out0 + run * s;
      out[o + 7 + k] = run;
    }
    // The outer sheet may be purple: it is where the purple stream runs
    // (see u_stripe in shaders.js).
    const purple = inner ? 0 : 1;
    const shade = strand ? 1 : loose ? 0.5 : (1 - p.contrast + p.contrast * crest ** 1.4) * (inner ? 0.6 : 1);
    out[o + 3] = clamp01(shade * (0.8 + 0.2 * rand()));
    out[o + 4] = purple;
    // It fills from its waist out to its ends.
    out[o + 5] = clamp01((0.85 * Math.abs(s)) / p.half + 0.15 * rand());
    out[o + 6] = 0.9;
  }
  return out;
}

// What the shaders need of it: its axis and half its length.
const hourglassRule = (p) => [...hourglassAxes(p).axis, p.half];

// And of its purple stream: where round the waist it crosses it, half its
// width and how far it sways to either side, all in radians.
export const hourglassStripe = (p) => [p.purpleAt, p.purple * Math.PI, p.purpleSway];

// The sheet where it is `along` its axis from the waist, as a share of
// half its length: points of it all the way round. A figure's marker
// stands on the one of them that is furthest out as the camera sees it.
export function hourglassEdge(p, along) {
  const { axis, across, near } = hourglassAxes(p);
  const fold = hourglassFolds(mulberry32(p.seed));
  const s = along * p.half;
  return Array.from({ length: 72 }, (_, i) => {
    // The sheet is wrung about the axis (see `ruled` in shaders.js): a
    // line that crosses the waist at one place is here the one that is
    // found this much further round it.
    const phi = (i / 72) * TAU - p.wrung * along;
    const [waist, lean] = hourglassLine(p, 0.5 + 0.5 * fold(phi));
    const [cos, sin] = [Math.cos(phi), Math.sin(phi)];
    return axis.map(
      (value, k) => waist * (across[k] * cos + near[k] * sin) + (value + lean * (near[k] * cos - across[k] * sin)) * s,
    );
  });
}

/*
 * The globe: the world as a ball of dots, dense on the land and thin on
 * the sea. Every region that served the cache has a town of small bars
 * standing on it, on a grid: one bar for every few terabytes (`tbPerBar`),
 * of uneven heights that add up to what the region served (`barUnit` of a
 * radius to the terabyte). A region's bars may be strewn over the land
 * around it instead of standing close together (`spread`). The tall ones are white and the low ones
 * purple. A purple ring runs round each region's foot. The place the
 * preset names (`lat`, `lon`) faces the visitor, and north is up.
 *
 * None of its points drifts or flows (their flow is 0): the ball keeps a
 * round outline. A bar's points are the only ones off the ball, which is
 * how the shaders know them: they hold them down on it until the camera
 * has come closer (see u_rise in shaders.js), so the bars rise out of
 * their regions.
 */
const DEG = Math.PI / 180;
const LAND_W = 1440;
const LAND_H = 720;
let landMask = null;

// Whether a place is on land: the land's outlines (lib/land.js, in tenths
// of a degree) filled into a picture of the world, a row at a time, a
// quarter of a degree to the dot.
function landAt(lat, lon) {
  if (!landMask) {
    landMask = new Uint8Array(LAND_W * LAND_H);
    const rings = getLand();
    for (let row = 0; row < LAND_H; row++) {
      const y = 900 - ((row + 0.5) / LAND_H) * 1800;
      const crossings = [];
      for (const ring of rings) {
        const corners = ring.length / 2;
        for (let i = 0; i < corners; i++) {
          const j = (i + 1) % corners;
          const [x0, y0, x1, y1] = [ring[2 * i], ring[2 * i + 1], ring[2 * j], ring[2 * j + 1]];
          if (y0 > y === y1 > y) continue;
          crossings.push(x0 + ((y - y0) / (y1 - y0)) * (x1 - x0));
        }
      }
      crossings.sort((a, b) => a - b);
      for (let k = 0; k + 1 < crossings.length; k += 2) {
        const from = Math.max(0, Math.ceil(((crossings[k] + 1800) / 3600) * LAND_W - 0.5));
        const to = Math.min(LAND_W - 1, Math.floor(((crossings[k + 1] + 1800) / 3600) * LAND_W - 0.5));
        for (let col = from; col <= to; col++) landMask[row * LAND_W + col] = 1;
      }
    }
  }
  const col = Math.min(LAND_W - 1, Math.floor((((((lon + 180) % 360) + 360) % 360) / 360) * LAND_W));
  const row = Math.min(LAND_H - 1, Math.max(0, Math.floor(((90 - lat) / 180) * LAND_H)));
  return landMask[row * LAND_W + col] === 1;
}

// Where a place on the world is on a ball of radius one, in the globe's
// own space.
function globeFrame(p) {
  const [cos, sin] = [Math.cos(p.lat * DEG), Math.sin(p.lat * DEG)];
  return (lat, lon) => {
    const [la, lo] = [lat * DEG, (lon - p.lon) * DEG];
    const [x, y, z] = [Math.cos(la) * Math.sin(lo), Math.sin(la), Math.cos(la) * Math.cos(lo)];
    return [x, y * cos - z * sin, y * sin + z * cos];
  };
}

// Its regions: the way up at each, two ways across it (east and north),
// its bars, the height of the tallest and how far across and up its ring
// reaches. A region without a figure has no bars. A region's bars stand in
// the cells of a grid that are nearest its middle, give or take `barSpread`
// cells, so a town has a ragged edge and gaps. A region may strew them
// wider instead (`spread`, how far east and west of its middle and how far
// north and south, in radii): then they stand in cells picked from all the
// land within that reach, a few more of them near the middle, on a grid
// that runs with the parallels. It is worked out once for the same
// parameters: the stage asks every frame.
let globeMemo = null;
function globeRegions(p) {
  const key = JSON.stringify(p);
  if (globeMemo?.key === key) return globeMemo.regions;
  const at = globeFrame(p);
  const north = at(90, 0);
  // The way up at a place, east of it and north of it.
  const ground = (up) => {
    let side = [
      north[1] * up[2] - north[2] * up[1],
      north[2] * up[0] - north[0] * up[2],
      north[0] * up[1] - north[1] * up[0],
    ];
    const length = Math.hypot(...side) || 1;
    side = side.map((value) => value / length);
    const fore = [
      up[1] * side[2] - up[2] * side[1],
      up[2] * side[0] - up[0] * side[2],
      up[0] * side[1] - up[1] * side[0],
    ];
    return { up, side, fore };
  };
  const regions = p.regions.map((region, index) => {
    const { up, side, fore } = ground(at(region.lat, region.lon));
    const rand = mulberry32(p.seed + 31 * (index + 1));
    const count = region.tb ? Math.max(1, Math.round(region.tb / p.tbPerBar)) : 0;
    // The cells its bars may stand in, each with its rank and the way up
    // there: the lowest ranks get the bars. Its middle always gets one.
    const cells = [];
    let ring = [p.ringRadius, p.ringRadius];
    if (region.spread && count > 0) {
      const [wide, deep] = region.spread;
      const [columns, rows] = [Math.ceil(wide / p.barPitch), Math.ceil(deep / p.barPitch)];
      for (let i = -columns; i <= columns; i++) {
        for (let j = -rows; j <= rows; j++) {
          const far = Math.hypot((i * p.barPitch) / wide, (j * p.barPitch) / deep);
          const lat = region.lat + (j * p.barPitch) / DEG;
          const lon = region.lon + (i * p.barPitch) / DEG / Math.cos(region.lat * DEG);
          const middle = i === 0 && j === 0;
          if (!middle && (far > 1 || !landAt(lat, lon))) continue;
          cells.push([middle ? -1 : 0.25 * far * far + rand(), at(lat, lon)]);
        }
      }
      ring = [wide + p.ringMargin, deep + p.ringMargin];
    } else if (count > 0) {
      const reach = Math.ceil(Math.sqrt(count / Math.PI) + p.barSpread + 1);
      for (let i = -reach; i <= reach; i++) {
        for (let j = -reach; j <= reach; j++) {
          const [a, b] = [i * p.barPitch, j * p.barPitch];
          const flat = up.map((value, axis) => value + side[axis] * a + fore[axis] * b);
          const far = Math.hypot(...flat);
          cells.push([
            i === 0 && j === 0 ? -1 : Math.hypot(i, j) + rand() * p.barSpread,
            flat.map((value) => value / far),
            Math.hypot(a, b),
          ]);
        }
      }
    }
    cells.sort((one, other) => one[0] - other[0]);
    const taken = cells.slice(0, count);
    if (taken.length > 0 && !region.spread) {
      const radius = Math.max(...taken.map((cell) => cell[2])) + p.barPitch + p.ringMargin;
      ring = [radius, radius];
    }
    // A few are tall and most are low.
    const weights = taken.map(() => 0.15 + 3 * rand() ** 4);
    const all = weights.reduce((sum, weight) => sum + weight, 0) || 1;
    const bars = taken.map((cell, k) => ({ ...ground(cell[1]), height: (p.barUnit * region.tb * weights[k]) / all }));
    return { up, side, fore, bars, ring, tallest: Math.max(0, ...bars.map((bar) => bar.height)) };
  });
  globeMemo = { key, regions };
  return regions;
}

export function globe(p, count) {
  const rand = mulberry32(p.seed);
  const out = new Float32Array(count * STRIDE);
  const at = globeFrame(p);
  const regions = globeRegions(p);
  const bars = regions.flatMap((region) =>
    region.bars.map((bar) => ({ ...bar, low: bar.height < p.barLow * region.tallest })),
  );
  // A bar has as many points as it has faces to cover, and a low one as
  // many as one of the common height, so it is no fainter than the tall
  // ones beside it: `upto` is where each bar's share of them ends.
  const top = p.barWidth ** 2;
  const common = bars.reduce((sum, bar) => sum + bar.height, 0) / Math.max(1, bars.length);
  let all = 0;
  const upto = bars.map((bar) => (all += 4 * p.barWidth * Math.max(bar.height, common) + top));
  // A ring is as wide as its region's town, or `ringRadius` without one,
  // and has as many points as it is long.
  const rings = regions.map((region) => (region.ring[0] + region.ring[1]) / 2);
  const around = rings.reduce((sum, ring) => sum + ring, 0);
  const half = p.barWidth / 2;
  for (let i = 0; i < count; i++) {
    const o = i * STRIDE;
    const kind = rand();
    let [point, facet, shade, tint, order] = [null, null, 1, 0, 0];
    if (kind < p.bars && bars.length > 0) {
      const pick = rand() * all;
      let [from, to] = [0, bars.length - 1];
      while (from < to) {
        const middle = (from + to) >> 1;
        if (upto[middle] < pick) from = middle + 1;
        else to = middle;
      }
      const { up, side, fore, height, low } = bars[from];
      // Its top, or one of its four sides.
      const onTop = rand() < top / (4 * p.barWidth * height + top);
      const face = Math.floor(rand() * 4);
      const along = (rand() * 2 - 1) * half;
      const [a, b] = onTop
        ? [along, (rand() * 2 - 1) * half]
        : face < 2
          ? [face === 0 ? -half : half, along]
          : [along, face === 2 ? -half : half];
      const lift = p.radius + (onTop ? 1 : rand()) * height;
      point = up.map((value, k) => value * lift + side[k] * a + fore[k] * b);
      facet = onTop
        ? up
        : face < 2
          ? side.map((value) => (face === 0 ? -value : value))
          : fore.map((value) => (face === 2 ? -value : value));
      shade = onTop ? 1 : 0.72 + 0.28 * rand();
      tint = low ? 1 : 0;
      // They come with the rest of the ball, not after it as a cloud of
      // their own.
      order = 0.2 + 0.6 * rand();
    } else if (kind < p.bars + p.rings) {
      let pick = rand() * around;
      let which = regions.length - 1;
      for (let k = 0; k < rings.length; k++) {
        pick -= rings[k];
        if (pick <= 0) {
          which = k;
          break;
        }
      }
      const { up, side, fore, ring } = regions[which];
      const angle = rand() * TAU;
      // On the ring. A region without bars has a few inside it too.
      const filled = regions[which].bars.length === 0 && rand() < 0.25;
      const reach = filled ? Math.sqrt(rand()) : 1;
      const [east, northward] = [reach * ring[0] * Math.cos(angle), reach * ring[1] * Math.sin(angle)];
      const flat = up.map((value, k) => value + side[k] * east + fore[k] * northward);
      const length = Math.hypot(...flat);
      point = flat.map((value) => (value / length) * p.radius);
      facet = up;
      tint = 1;
      order = 0.2 + 0.6 * rand();
    } else {
      let [lat, lon, land] = [0, 0, false];
      for (let tries = 0; tries < 40; tries++) {
        lat = Math.asin(rand() * 2 - 1) / DEG;
        lon = rand() * 360 - 180;
        land = landAt(lat, lon);
        // The sea keeps one dot for every few the land has.
        if (land || rand() < p.sea) break;
      }
      facet = at(lat, lon);
      point = facet.map((value) => value * p.radius);
      shade = land ? p.landShade * (0.7 + 0.3 * rand()) : p.seaShade * (0.6 + 0.4 * rand());
      // It fills from its middle out to its poles.
      order = clamp01(0.6 * Math.abs(facet[1]) + 0.2 * rand());
    }
    for (let k = 0; k < 3; k++) {
      out[o + k] = point[k];
      out[o + 7 + k] = facet[k];
    }
    out[o + 3] = shade;
    out[o + 4] = tint;
    out[o + 5] = order;
    // It stands still.
    out[o + 6] = 0;
  }
  return out;
}

// What a marker of a region's figure is stood by (see mark in stage.js):
// the region's foot, and then the tops of its bars when they have risen
// `rise` of the way.
export function globeEdge(p, region, rise = 1) {
  const found = globeRegions(p)[region];
  if (!found) return [];
  return [
    found.up.map((value) => value * p.radius),
    ...found.bars.map((bar) => bar.up.map((value) => value * (p.radius + bar.height * rise))),
  ];
}

// Its solid body: a ball a little smaller than the globe, which hides the
// dots on its far side (see rackSolids).
function globeSolids(p) {
  const [rows, columns, radius] = [24, 48, p.radius * p.core];
  const corner = (row, column) => {
    const [polar, around] = [(row / rows) * Math.PI, (column / columns) * TAU];
    return [
      radius * Math.sin(polar) * Math.cos(around),
      radius * Math.cos(polar),
      radius * Math.sin(polar) * Math.sin(around),
    ];
  };
  const out = [];
  for (let row = 0; row < rows; row++) {
    for (let column = 0; column < columns; column++) {
      const [a, b, c, d] = [
        corner(row, column),
        corner(row, column + 1),
        corner(row + 1, column + 1),
        corner(row + 1, column),
      ];
      for (const point of [a, b, c, a, c, d]) out.push(...point);
    }
  }
  return new Float32Array(out);
}

/*
 * Selective testing: blinds, seen from straight in front. Thin lines of
 * grains run across the picture, one above the other and a `pitch` apart,
 * over more of it than any screen shows. The scroll parts them in the
 * middle, the way two slats of a blind are pulled apart to look through:
 * the lines above the middle bend up and those below it bend down, and
 * the section's figure stands in the opening. The shaders part them (see
 * `slatted` in shaders.js), so the scroll can, and so the opening is as
 * wide as a screen of any shape has room for. The lines left lying are
 * the tests that did not need to run.
 *
 * So a grain here is on its line where the line lies shut: how far across
 * the picture and how far up it, with its line's own number, from 0 to 1,
 * where a point has its height. Its three more numbers are how far off the
 * middle of its line it is, up or down, in world units, whether it stays
 * lit, and how far in front of the lines' plane. A line is brighter along
 * some stretches than others, and a few have a stretch of purple.
 *
 * The lines lie on the ground the globe's walk ends over, and are made of
 * it: they are laid out after the globe, from the globe's dots as they
 * are once the globe is unrolled flat about that place (see `unrolled`,
 * and u_ground in shaders.js). A dot of that ground is given to the line
 * it lies nearest, where it is along it, as long as that line has a grain
 * to spare: so the ground is combed into the lines, and nothing crosses
 * the picture. The remaining dots fill spare slots in globe order so that
 * lower device tiers still sample every line. Only a fraction of these
 * dots light up again, leaving space between the grains.
 */

// Where a dot of the ball the blinds are laid out after is once the ball
// is unrolled flat about the place they lie on (see `ground` in the
// blinds' parameters, and u_ground in shaders.js): how far across from
// that place and how far ahead of it. The dot is given from the ball's
// middle. A dot is as far from that place on the ground as it was over
// the ball.
function unrolled(ground, x, y, z) {
  const far = Math.hypot(x, y, z) || 1;
  const [ux, uy, uz] = ground.up;
  const cosine = Math.min(1, Math.max(-1, (x * ux + y * uy + z * uz) / far));
  const [sx, sy, sz] = [x / far - cosine * ux, y / far - cosine * uy, z / far - cosine * uz];
  const arc = (ground.size * Math.acos(cosine)) / (Math.hypot(sx, sy, sz) || 1);
  const [a, b] = [ground.across, ground.ahead];
  return [arc * (sx * a[0] + sy * a[1] + sz * a[2]), arc * (sx * b[0] + sy * b[1] + sz * b[2])];
}

export function blinds(p, count, globe) {
  const rand = mulberry32(p.seed);
  // An even number of lines, so none lies along the middle of the opening.
  const rows = 2 * Math.round(p.size[1] / p.pitch / 2);
  const [wide, FINE] = [p.size[0], 65535];
  // A line's grains are every `rows`th one: the first of each line, then
  // the second of each, and so on. `owner` is the dot that takes each, and
  // `kept` where along its line it lies already, if it does.
  const owner = new Uint32Array(count);
  const kept = new Uint16Array(count);
  const used = new Uint16Array(rows);
  const room = (row) => (row < count ? Math.floor((count - 1 - row) / rows) + 1 : 0);
  const left = new Uint32Array(count);
  let spare = 0;
  for (let i = 0; i < count; i++) {
    const o = i * STRIDE;
    const [across, ahead] = globe ? unrolled(p.ground, globe[o], globe[o + 1], globe[o + 2]) : [Infinity, 0];
    const row = Math.floor(ahead / p.pitch + rows / 2);
    if (Math.abs(across) < wide / 2 && row >= 0 && row < rows && used[row] < room(row)) {
      const slot = row + used[row]++ * rows;
      owner[slot] = i;
      kept[slot] = 1 + Math.floor((across / wide + 0.5) * (FINE - 1));
    } else left[spare++] = i;
  }
  for (let slot = 0, next = 0; slot < count; slot++) {
    if (Math.floor(slot / rows) >= used[slot % rows]) owner[slot] = left[next++];
  }

  // What is a line's own: its number, how bright it is, the two slow
  // waves its brightness follows along it, and its stretch of purple, if
  // it has one.
  const lines = Array.from({ length: rows }, () => {
    const begins = (rand() - 0.5) * wide;
    return {
      own: rand(),
      shade: p.shade[0] + (p.shade[1] - p.shade[0]) * rand() ** 1.6,
      waves: [0.6 + 1.4 * rand(), rand() * TAU, 2.2 + 3 * rand(), rand() * TAU],
      purple:
        rand() < p.purple
          ? [begins, begins + p.purpleLength[0] + (p.purpleLength[1] - p.purpleLength[0]) * rand()]
          : null,
    };
  });
  const out = new Float32Array(count * STRIDE);
  for (let slot = 0; slot < count; slot++) {
    const row = slot % rows;
    const line = lines[row];
    const x = kept[slot] ? ((kept[slot] - 1) / (FINE - 1) - 0.5) * wide : (rand() - 0.5) * wide;
    const [f1, p1, f2, p2] = line.waves;
    const streak = 0.5 + 0.5 * Math.sin(f1 * x + p1) * Math.sin(f2 * x + p2);
    // Its purple thins out toward both ends of its stretch.
    const into = line.purple ? Math.min(x - line.purple[0], line.purple[1] - x) : -1;
    const o = owner[slot] * STRIDE;
    out[o] = x;
    out[o + 1] = (row + 0.5 - rows / 2) * p.pitch;
    out[o + 2] = line.own;
    out[o + 3] = Math.min(1.5, line.shade * (1 - p.streak + p.streak * streak) * (0.45 + 0.55 * rand()));
    out[o + 4] = into > 0 && rand() < into / 0.3 ? 1 : 0;
    // The ground is combed into the lines from left to right.
    out[o + 5] = clamp01(0.7 * (x / wide + 0.5) + 0.3 * rand());
    // They lie still, but for what the shaders do with them.
    out[o + 6] = 0;
    out[o + 7] = gaussian(rand) * p.thick;
    out[o + 8] = kept[slot] || rank(owner[slot]) < p.fill ? 1 : 0;
    out[o + 9] = (rand() - 0.5) * 0.002;
  }
  return out;
}

// The same body as the first Mac on the shelf, centred and facing the camera.
function singleMini(count) {
  const p = PLACES.racks.params;
  const { parts, solids } = rackParts({ ...p, shelves: 1, outline: 3 });
  const body = parts.find((part) => part.kind === "mini");
  const [cx, cy, base, top] = solids.find((solid) => solid.mini).mini;
  const rand = mulberry32(p.seed);
  const out = new Float32Array(count * STRIDE);
  const at = {};
  for (let o = 0; o < out.length; o += STRIDE) {
    body.put(rand, at, -1);
    out[o] = (at.x - cx) / RACK.mini.w;
    out[o + 1] = (at.z - (base + top) / 2) / RACK.mini.w;
    out[o + 2] = (at.y - cy) / RACK.mini.w;
    out[o + 3] = at.shade;
    out[o + 4] = at.accent;
    out[o + 7] = at.nx;
    out[o + 8] = at.nz;
    out[o + 9] = at.ny;
  }
  return out;
}

// One buffer, with the tile index in the otherwise unused drift channel.
// The remaining shapes are drawn from the grain's id alone, as in the walk.
function recap(budget) {
  const count = Object.values(budget).reduce((sum, n) => sum + n, 0);
  const out = new Float32Array(count * STRIDE);
  let offset = 0;
  Object.entries(budget).forEach(([name, n], tile) => {
    if (name === "rings") {
      const wood = { ...PLACES.rings.params, rings: 14, inner: 0.76, innerFade: 2, lineShare: 0.62, halo: 0 };
      out.set(rings(wood, n), offset);
    }
    if (name === "mini") out.set(singleMini(n), offset);
    if (name === "globe") out.set(globe({ ...PLACES.globe.params, lat: 28, bars: 0, sea: 0.28 }, n), offset);
    if (name === "cache") out.set(hourglass(PLACES.cache.params, n), offset);
    for (let i = 0; i < n; i++, offset += STRIDE) out[offset + 6] = tile;
  });
  return out;
}

export const GENERATORS = { maelstrom, rings, racks, hourglass, globe, blinds, recap };

// The formations whose grains run along straight lines, by generator: the
// axis they run along and half their length (see `ruled` in shaders.js).
export const RULES = { hourglass: hourglassRule };

// And where the markers of their figures stand on them.
export const EDGES = { hourglass: hourglassEdge, globe: globeEdge };

// The solid surfaces under formations that have one, by generator.
export const SURFACES = { maelstrom: maelstromSurface };

export const SOLIDS = { racks: rackSolids, globe: globeSolids };

// What else the shaders need of a funnel, by generator. A formation with
// an entry here is a funnel: the shaders run its particles along its wall.
export const WALLS = { maelstrom: maelstromWall };
