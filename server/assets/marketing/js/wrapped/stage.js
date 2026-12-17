/*
 * Tuist Wrapped: the stage, everything about the world that does not depend
 * on how it is drawn.
 *
 * The page is one cloud of particles in a 3D world (see presets.js for the
 * world's data and scenes.js for the point clouds). The DOM stays the
 * content layer: each `[data-scene]` section names a stop. A stop has a
 * formation, the place every particle takes there, a camera, and a lamp
 * that lights it. The scroll position decides where the world is between
 * two stops: the same particles leave one formation for the next, circling
 * the axis on the way (or, into a place that `parts`, each half of the
 * cloud straight to its side), while the camera and the lamp move between
 * the stops' own. Nothing is ever swapped in or cut to. A stop may have a walk:
 * its section is taller, and scrolling it first moves the camera through
 * the formation before the way to the next stop starts. A walk goes along a
 * line or along a path of keys (see `stationed`), may grow the world about
 * a point on the way, so the camera gets into something far smaller than
 * it is, and may hold the section's text back until it is nearly done.
 * A section's figures may be
 * markers, which the stage stands on its formation's outline (see `mark`).
 *
 * The cloud is always moving: a formation turns about its axis, or, if it
 * is a funnel, its particles run down its wall into its eye. All of it
 * drifts, and a flow field keeps picking up patches of the cloud and
 * carrying them off before they return to their place. Scrolling stirs all
 * of it: scroll speed turns the cloud, hurries the funnel's particles on
 * (or back, scrolling up), hands most of the cloud to the flow field and
 * widens the lens, then lets everything settle. The pointer does the same
 * around itself, and swings the lamp and the rays toward it.
 *
 * Each frame the stage works out where the scroll, the pointer and the
 * clock have put the world, as a plain description with the values of the
 * shaders' shared uniforms (see shaders.js), and hands it to a renderer to
 * paint. A renderer extends Stage and implements:
 *
 *   init()                    everything that lives in the GL context
 *   resize(width, height)     the drawing buffer's size, in device pixels
 *   uploadPoints(points, wanted)   stage a worker's points between frames
 *   upload(points, surface, foam, relief, solids, buffer)
 *                             a formation's points, and, if it has them,
 *                             the mesh of its solid surface, the
 *                             pictures of its foam and its ridges, and
 *                             the triangles of its solid bodies, to the GPU
 *   dispose(name, formation)  and back
 *   uploadTitle(canvas)       the rasterised title as a texture
 *   disposeTitle(texture)     and back
 *   paint(frame)              one frame
 *   teardown()                what init() made
 *   able()                    whether it can paint yet (its programs may
 *                             still be compiling)
 *
 * Only the stops around the camera hold a formation; the rest are
 * generated when the camera gets close and freed when it leaves. A worker
 * lays them out (see layout.js), ahead of the scroll, so the page never
 * stands still for one: the camera waits at the last place it can be until
 * the next is there. Devices are sorted into tiers that scale the particle
 * count and pixel ratio, and a slow device steps down further at runtime.
 */

import { Layouts, layOut } from "./layout.js";
import { PLACES, RENDER } from "./presets.js";
import { EDGES, RULES, SOLIDS, SURFACES, WALLS, hourglassStripe } from "./scenes.js";

// Point budget and pixel ratio per device tier. Tier 0 is no WebGL2. A
// phone is tier 1 and has a screen of three pixels to the point: the title
// is drawn on the canvas, so below two it reads as out of focus.
const TIERS = {
  1: { level: 1, points: 0.3, dpr: 2 },
  2: { level: 2, points: 0.6, dpr: 1.5 },
  3: { level: 3, points: 1, dpr: 2 },
};

// The share of a stop's unit of travel that is its walk, if it has one.
// The rest is the way to the next stop.
const WALK = 0.5;
// The last logo grains leave for the recap this far into the transition.
const RECAP_STAGGER = 0.18;
// A figure's marker: the places along its formation where the outline is
// looked at for the room its text needs, from one end to the other, and
// the share of the canvas's width the line to it always leaves the text.
const MARKER_OUTLINE = Array.from({ length: 21 }, (_, i) => i / 10 - 1);
const MARKER_ROOM = 0.3;

const WHITE = [0.93, 0.94, 1.0];
const PURPLE = [0.5, 0.33, 1.0];
export const TITLE_COLOR = [0.94, 0.93, 0.91];
// The moment reduced-motion visitors see, in seconds of drift.
const STILL_TIME = 12.3;

const clamp01 = (v) => Math.min(1, Math.max(0, v));
const mix = (a, b, t) => a + (b - a) * t;
const smooth = (a, b, v) => {
  const t = clamp01((v - a) / (b - a));
  return t * t * (3 - 2 * t);
};
const mix3 = (a, b, t) => [mix(a[0], b[0], t), mix(a[1], b[1], t), mix(a[2], b[2], t)];
const sub = (a, b) => [a[0] - b[0], a[1] - b[1], a[2] - b[2]];
const dot = (a, b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
const cross = (a, b) => [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
const normalize = (a) => {
  const l = Math.hypot(a[0], a[1], a[2]) || 1;
  return [a[0] / l, a[1] / l, a[2] / l];
};

// The nearest and the furthest a view reaches, in world units.
const CLIP = [0.05, 120];

// View-projection matrix (column-major) and the camera's axes.
// `above` is roughly the way up, which is the world's unless the camera looks
// straight up or down.
function cameraMatrix(eye, target, rollDegrees, fovDegrees, aspect, above = [0, 1, 0]) {
  const forward = normalize(sub(target, eye));
  const side = normalize(cross(forward, above));
  const lift = cross(side, forward);
  const roll = (rollDegrees * Math.PI) / 180;
  const cr = Math.cos(roll);
  const sr = Math.sin(roll);
  const right = [side[0] * cr + lift[0] * sr, side[1] * cr + lift[1] * sr, side[2] * cr + lift[2] * sr];
  const up = cross(right, forward);

  const f = 1 / Math.tan((fovDegrees * Math.PI) / 360);
  const [near, far] = CLIP;
  const px = f / aspect;
  const pz = (far + near) / (near - far);
  const pw = (2 * far * near) / (near - far);
  const ex = -dot(right, eye);
  const ey = -dot(up, eye);
  const ez = dot(forward, eye);
  // projection * view, multiplied out: the projection only scales x and y
  // and maps view z to clip z and w.
  const m = new Float32Array(16);
  for (let i = 0; i < 3; i++) {
    m[i * 4] = right[i] * px;
    m[i * 4 + 1] = up[i] * f;
    m[i * 4 + 2] = -forward[i] * pz;
    m[i * 4 + 3] = forward[i];
  }
  m[12] = ex * px;
  m[13] = ey * f;
  m[14] = ez * pz + pw;
  m[15] = -ez;
  return { matrix: m, forward, right, up };
}

// How large a stop's formation is along each axis: its place's scale,
// narrower on a tall screen (which `slim` is 0 on) by `portraitScaleX`, or
// smaller along every axis by `portraitScale`, times how far a walk
// has grown it. A place that has grown is no longer narrowed: by three
// times its size it has its own proportions back.
function sized(stop, slim, grow = 1) {
  const { scale, portraitScale = [stop.place.portraitScaleX ?? 1, 1, 1] } = stop.place;
  const wide = Math.max(slim, smooth(1, 3, grow));
  return scale.map((value, axis) => value * mix(portraitScale[axis], 1, wide) * grow);
}

// Where a stop's camera is, what it looks at and the way up, when `walked`
// of its walk is done. A walk either moves the camera and what it looks at
// along a line (`by`) or takes them through the keys of a path, which are
// given from the formation's pivot, in its own measures. A key holds `at`,
// how much of the walk is done there, and may hold the way up, another
// position for tall screens (`tall`), and `grow`. Between two keys the
// camera follows a smooth curve through them, and so does its way up, so
// the horizon does not rock as it passes a key. It starts and ends at
// rest. It comes to rest at a key in between too, if the key says so
// (`rest`): the camera stops there rather than passing through.
//
// `grow` is how a camera gets into something far smaller than it is: the
// formation is that many times its size by then, grown about its pivot,
// and the camera's way with it. On screen that is the camera closing in
// while it shrinks, and the lens, the lamp and the grains stay as they
// are.
function stationed(stop, walked, slim) {
  const { camera, walk } = stop.place;
  if (!walk?.path) {
    const stride = (walk?.by ?? [0, 0, 0]).map((value) => value * walked);
    return {
      position: camera.position.map((value, i) => value + stride[i]),
      target: camera.target.map((value, i) => value + stride[i]),
      above: camera.above ?? [0, 1, 0],
      grow: 1,
    };
  }
  const keys = walk.path;
  const last = keys.length - 1;
  let i = 0;
  while (i < last - 1 && keys[i + 1].at <= walked) i++;
  const span = keys[i + 1].at - keys[i].at;
  const s = clamp01((walked - keys[i].at) / span);
  const where = (key) => (key.tall ? mix3(key.tall, key.position, slim) : key.position);
  const aim = (key) => (key.tallTarget ? mix3(key.tallTarget, key.target, slim) : key.target);
  // How fast a value changes at a key: as fast as from the key before it
  // to the one after, and not at all at either end.
  const pace = (read, j) =>
    j === 0 || j === last || keys[j].rest
      ? [0, 0, 0]
      : sub(read(keys[j + 1]), read(keys[j - 1])).map((value) => value / (keys[j + 1].at - keys[j - 1].at));
  const curve = (read) => {
    const [p0, p1, m0, m1] = [read(keys[i]), read(keys[i + 1]), pace(read, i), pace(read, i + 1)];
    const [s2, s3] = [s * s, s * s * s];
    return p0.map(
      (value, axis) =>
        (2 * s3 - 3 * s2 + 1) * value +
        (s3 - 2 * s2 + s) * span * m0[axis] +
        (3 * s2 - 2 * s3) * p1[axis] +
        (s3 - s2) * span * m1[axis],
    );
  };
  // It grows by the same share of its size over the same stretch.
  const grow = Math.exp(curve((key) => [Math.log(key.grow ?? 1), 0, 0])[0]);
  const [pivot, size] = [stop.place.position, sized(stop, slim, grow)];
  const from = (local) => local.map((value, axis) => pivot[axis] + value * size[axis]);
  const up = (key) => key.above ?? [0, 1, 0];
  return {
    position: from(curve(where)),
    target: from(curve(aim)),
    above: normalize(curve(up)),
    grow,
  };
}

function detectTier(gl, dev) {
  const forced = dev && Number(new URLSearchParams(window.location.search).get("tier"));
  if (TIERS[forced]) return { tier: forced, forced: true };
  const info = gl.getExtension("WEBGL_debug_renderer_info");
  const renderer = info ? String(gl.getParameter(info.UNMASKED_RENDERER_WEBGL)) : "";
  const phone = window.matchMedia("(pointer: coarse)").matches || Math.min(window.innerWidth, window.innerHeight) < 700;
  if (phone || /swiftshader|llvmpipe|software/i.test(renderer)) return { tier: 1, forced: false };
  if ((navigator.deviceMemory || 8) <= 4 || (navigator.hardwareConcurrency || 8) <= 4)
    return { tier: 2, forced: false };
  return { tier: 3, forced: false };
}

export class Stage {
  constructor(el, canvas, gl) {
    this.el = el;
    this.canvas = canvas;
    this.gl = gl;
    // The playground edits these copies in place.
    this.render = structuredClone(RENDER);
    this.places = structuredClone(PLACES);
    this.stops = [...el.querySelectorAll("[data-scene]")]
      .filter((section) => this.places[section.dataset.scene])
      .map((section) => ({
        name: section.dataset.scene,
        place: this.places[section.dataset.scene],
        section,
        content: section.querySelector('[data-part="content"]'),
        controls: section.querySelectorAll("a, button"),
        // The markers of its figures, which stand on its formation. One
        // that stands over a place on it (`at`) is away until the stage
        // has stood it there: its formation may be a while in coming, and
        // the figures would stand in a heap in the middle until then.
        markers: [...section.querySelectorAll('[data-part="marker"]')].map((el, index) => {
          const away = this.places[section.dataset.scene].markers?.[index]?.at !== undefined;
          el.toggleAttribute("data-away", away);
          return { el, at: "", away };
        }),
        top: 0,
        height: 1,
        presence: -1,
      }));
    this.stops.forEach((stop, index) => {
      // The traces, sand and logos reshape the blinds in the same GPU buffer.
      stop.source = stop.place.generator ? stop : this.stops[index - 1].source;
      stop.source.lastUse = index;
      stop.host = stop.place.parts || stop.place.unrolls ? this.stops[index - 1] : null;
    });
    // A section with a walk is as many screens taller (see wrapped.css).
    for (const { section, place } of this.stops) {
      if (place.walk) section.style.setProperty("--walk", place.walk.screens);
    }
    this.heading = el.querySelector("h1");
    this.bar = el.querySelector('[data-part="bar"]');
    this.music = el.querySelector('[data-part="music"]');
    this.logos = [...el.querySelectorAll('[data-scene="systems"] li svg')];
    this.recap = this.stops.find((stop) => stop.name === "recap");

    const { tier, forced } = detectTier(gl, el.hasAttribute("data-dev"));
    this.tier = TIERS[tier];
    // Share of the particles drawn; a slow device lowers it at runtime.
    this.quality = 1;
    this.adaptive = !forced;
    this.reducedQuery = window.matchMedia("(prefers-reduced-motion: reduce)");
    this.reduced = this.reducedQuery.matches;

    // The particle budget, shared by every formation.
    this.count = Math.round(this.render.particles * this.tier.points);
    this.formations = new Map();
    this.preparing = 0;
    // The worker that lays formations out, the formations it has been
    // asked for, and, for a page that lays them out itself, the points of
    // the one made last (see layOut).
    this.asked = new Map();
    this.kept = { key: null, points: null };
    try {
      this.layouts = new Layouts(() => this.unassisted());
    } catch (_error) {
      this.layouts = null;
    }
    this.title = null;
    this.titleKey = "";
    this.titleToken = 0;
    this.maxTextureSize = 4096;
    // Start on a composed frame for reduced motion. Toggling later holds
    // the current frame instead of jumping back to that starting point.
    this.clock = this.reduced ? STILL_TIME : 0;
    this.time = this.clock;
    this.travel = null;
    this.scrollY = window.scrollY;
    this.velocity = 0;
    this.energy = 0;
    // What scrolling has added up to: a turn about the axis.
    this.twirl = 0;
    // How long a funnel's particles have been running, in seconds at their
    // own speed: scrolling hurries them on, or back.
    this.streamed = this.clock;
    this.pointer = { x: 0, y: 0, tx: 0, ty: 0, k: 0, target: 0 };
    // How far a room that is being wrung has wound on since that started,
    // in radians at its far end (see `wrings` in presets.js).
    this.wound = 0;
    // Seconds the grains of a formation of straight lines have run along
    // them (see u_ran in shaders.js).
    this.ran = this.clock;
    // How long the lines of blinds have swayed, in seconds.
    this.swayed = this.clock;
    this.frames = { count: 0, ms: 0 };
    this.drawnKey = "";
    this.version = 0;
    this.raf = 0;
    this.cleanups = [];
  }

  // A renderer calls this once it can draw.
  boot() {
    this.reset();
    this.layout();
    this.track = this.music.dataset.track;
    if (this.track) {
      this.music.disabled = false;
      this.listen(this.music, "click", () => this.toggleMusic());
      this.cleanups.push(() => (this.music.disabled = true));
    }
    const motion = this.el.querySelector('[data-action="motion"]');
    const tip = this.el.querySelector('#wrapped-motion [data-part="content"]');
    const setReduced = (reduced) => {
      this.reduced = reduced;
      this.pausedAt = reduced && this.travel !== null ? window.scrollY : null;
      motion.setAttribute("aria-pressed", String(reduced));
      tip.textContent = reduced ? "Restore motion" : "Reduce motion";
    };
    setReduced(this.reduced);
    motion.disabled = false;
    this.listen(motion, "click", () => setReduced(!this.reduced));
    this.listen(this.reducedQuery, "change", (event) => setReduced(event.matches));
    this.cleanups.push(() => (motion.disabled = true));

    // Arriving mid-page (a restored scroll position) skips the intro.
    this.intro = this.reduced || window.scrollY > 8 ? 1 : 0;

    const observer = new ResizeObserver(() => {
      this.layout();
      this.draw(0);
    });
    observer.observe(this.el);
    observer.observe(this.recap.content);
    for (const slot of this.recap.content.querySelectorAll("[data-art]")) observer.observe(slot);
    this.cleanups.push(() => observer.disconnect());
    this.listen(window, "resize", () => this.layout());
    this.listen(window, "pointermove", (event) => {
      if (event.pointerType !== "mouse") return;
      this.pointer.tx = (event.clientX / window.innerWidth) * 2 - 1;
      this.pointer.ty = 1 - (event.clientY / window.innerHeight) * 2;
      this.pointer.target = 1;
    });
    this.listen(document.documentElement, "pointerleave", () => {
      this.pointer.target = 0;
    });
    this.listen(document, "visibilitychange", () => (document.hidden ? this.stop() : this.start()));
    this.listen(this.canvas, "webglcontextlost", (event) => {
      event.preventDefault();
      this.stop();
      this.showArticle();
      this.el.dataset.state = "static";
    });
    this.listen(this.canvas, "webglcontextrestored", () => {
      delete this.el.dataset.state;
      this.travel = null;
      this.pausedAt = null;
      this.reset();
      this.layout();
      this.start();
    });

    this.start();
  }

  listen(target, type, handler) {
    target.addEventListener(type, handler);
    this.cleanups.push(() => target.removeEventListener(type, handler));
  }

  async toggleMusic() {
    if (!this.audio) {
      this.audio = new Audio(this.track);
      this.audio.loop = true;
      const context = new AudioContext();
      this.analyser = context.createAnalyser();
      this.analyser.fftSize = 1024;
      this.samples = new Float32Array(this.analyser.fftSize);
      context.createMediaElementSource(this.audio).connect(this.analyser).connect(context.destination);
      const tip = this.el.querySelector('#wrapped-music [data-part="content"]');
      const update = () => {
        this.playing = !this.audio.paused;
        this.music.setAttribute("aria-pressed", String(this.playing));
        tip.textContent = this.playing ? "Disable music" : "Enable music";
        this.version++;
      };
      this.listen(this.audio, "playing", update);
      this.listen(this.audio, "pause", update);
      this.cleanups.push(() => {
        this.audio.pause();
        context.close();
        update();
      });
    }
    if (!this.audio.paused) return this.audio.pause();
    try {
      await Promise.all([this.analyser.context.resume(), this.audio.play()]);
    } catch (error) {
      if (error.name === "AbortError") return;
      this.audio.pause();
      this.music.disabled = true;
      console.error(error);
    }
  }

  musicWave(dt) {
    if (!this.playing) return [0, 0];
    this.analyser.getFloatTimeDomainData(this.samples);
    let power = 0;
    for (const sample of this.samples) power += sample * sample;
    const volume = clamp01(4 * Math.sqrt(power / this.samples.length));
    // Peaks lift the wave immediately, then settle over the following frames.
    this.level = Math.max(volume, (this.level ?? 0) * Math.exp(-5 * dt));
    return [this.audio.currentTime, 0.16 + 1.08 * this.level];
  }

  // A new or restored GL context holds nothing yet.
  reset() {
    this.formations.clear();
    this.forget();
    this.title = null;
    this.titleKey = "";
    this.init();
  }

  layout() {
    const dpr = Math.min(window.devicePixelRatio || 1, this.tier.dpr);
    this.width = Math.max(1, Math.round(this.canvas.clientWidth * dpr));
    this.height = Math.max(1, Math.round(this.canvas.clientHeight * dpr));
    this.dpr = dpr;
    this.resize(this.width, this.height);
    const music = this.music.getBoundingClientRect();
    this.musicBox = [
      Math.round(music.left * dpr),
      this.height - Math.round(music.bottom * dpr),
      Math.round(music.width * dpr),
      Math.round(music.height * dpr),
    ];
    for (const stop of this.stops) {
      stop.top = stop.section.getBoundingClientRect().top + window.scrollY;
      stop.height = Math.max(1, stop.section.offsetHeight);
      if (stop === this.recap) {
        // The last grid can be taller than the viewport. Its own height is
        // the scroll distance; its measured slots move with it as one unit.
        const origin = stop.content.getBoundingClientRect();
        stop.section.style.setProperty("--recap-height", `${origin.height}px`);
        const skipped = stop.content.querySelector('[data-tile="skipped"]');
        const figure = skipped.querySelector("strong").getBoundingClientRect();
        const label = skipped.querySelector("span").getBoundingClientRect();
        this.eyeHeight = (label.bottom - figure.top) / 2;
        this.tileBoxes = Object.keys(stop.place.params).flatMap((name) => {
          const box = stop.content.querySelector(`[data-art="${name}"]`).getBoundingClientRect();
          return [box.left + box.width / 2, box.top - origin.top + box.height / 2, box.width, box.height];
        });
      }
      if (stop.place.systems) {
        // Let the same layout position the grains and their captions, even
        // when the icons wrap onto a second line. Units are screen heights.
        const origin = stop.content.getBoundingClientRect();
        const height = this.height / dpr;
        this.logoBoxes = this.logos.flatMap((logo) => {
          const box = logo.getBoundingClientRect();
          return [
            (box.left + box.width / 2 - origin.left - origin.width / 2) / height,
            0.5 - (box.top + box.height / 2 - origin.top) / height,
            box.width / height,
          ];
        });
      }
    }
    this.aspect = this.width / this.height;
    this.version++;
  }

  // Where the scroll position puts the camera: a stop's index while its
  // section starts, easing to the next index as the section scrolls past.
  // A stop with a walk spends the first WALK of that on the walk, over as
  // many screens of scrolling as the walk has.
  scrollTravel() {
    const y = window.scrollY;
    if (this.reduced && this.pausedAt === y) return this.travel;
    this.pausedAt = null;
    let travel = 0;
    this.stops.forEach((stop, index) => {
      // Anchor navigation rounds fractional section offsets to a CSS pixel.
      if (y < (this.reduced ? Math.round(stop.top) : stop.top)) return;
      const last = index === this.stops.length - 1;
      const screens = stop.place.walk?.screens ?? 0;
      const walk = (stop.height * screens) / (screens + (last ? 1 : 2));
      // Show composed stills instead of flying between scenes. Keep the
      // regional close-ups and the fully opened blinds and logos reachable.
      if (this.reduced) {
        const stills = stop.place.walk?.stills;
        const progress = walk ? clamp01((y - stop.top) / walk) : 0;
        travel = index + (stills ? WALK * stills[Math.round(progress * (stills.length - 1))] : 0);
        return;
      }
      const flown = last ? 0 : smooth(0, 1, (y - stop.top - walk) / (stop.height - walk));
      travel = index + (screens > 0 ? WALK * clamp01((y - stop.top) / walk) + (1 - WALK) * flown : flown);
    });
    return travel;
  }

  // What a stop's formation is laid out from (see layOut): its place's
  // generator and parameters after those of the places it is laid out
  // after, and whether another place is laid out after it.
  job(stop) {
    const chain = [];
    for (let link = stop; link; link = link.host) {
      chain.unshift({ generator: link.place.generator, params: link.place.params });
    }
    const after = this.stops[this.stops.indexOf(stop) + 1];
    return { chain, count: this.count, keep: Boolean(after?.host) };
  }

  // A formation: where every particle stands at one stop. All formations
  // hold the same particles, so the cloud can morph from one into the next.
  // One that is not there yet is laid out here and now, on the page's own
  // thread: `ready` is the way to ask for one without waiting for it.
  formation(stop) {
    const formation = this.formations.get(stop.name);
    if (formation) return formation;
    const { chain, count, keep } = this.job(stop);
    const after = this.stops[this.stops.indexOf(stop) + 1];
    const parts = layOut(chain, count, this.kept, keep && !this.formations.has(after.name));
    // The points kept for it have been used.
    if (this.kept.points !== parts.points) this.kept = { key: null, points: null };
    return this.adopt(stop, parts);
  }

  // Takes what a formation is made of to the GPU.
  adopt(stop, parts, buffer) {
    const formation = this.upload(parts.points, parts.surface, parts.foam, parts.relief, parts.solids, buffer);
    // A funnel's small waves are uniforms (see wallUniforms).
    formation.chop = parts.chop;
    this.formations.set(stop.name, formation);
    this.asked.delete(stop.name);
    this.version++;
    return formation;
  }

  // Whether a stop's formation is there. If it is not, the worker is asked
  // for it, once; a page without a worker lays it out before it answers.
  ready({ source: stop }) {
    if (this.formations.has(stop.name)) return true;
    if (!this.layouts) return Boolean(this.formation(stop));
    if (!this.asked.has(stop.name)) {
      const id = this.layouts.request(this.job(stop), async (parts) => {
        const wanted = () => this.asked.get(stop.name) === id && !this.gl.isContextLost();
        if (!wanted()) return;
        // There is no animation to interrupt until the first scene is ready.
        const buffer = this.travel === null ? null : await this.uploadPoints(parts.points, wanted);
        if (wanted()) this.adopt(stop, parts, buffer);
      });
      this.asked.set(stop.name, id);
    }
    return false;
  }

  // Whatever was asked of the worker is no longer wanted.
  forget() {
    for (const id of this.asked.values()) this.layouts?.cancel(id);
    this.asked.clear();
  }

  // The worker cannot be had: the page lays its formations out itself.
  unassisted() {
    this.forget();
    this.layouts?.close();
    this.layouts = null;
  }

  // The stops the cloud is among when the camera has travelled this far:
  // the one it is at or is leaving, and, once it is on its way, the next.
  among(travel) {
    const index = Math.min(this.stops.length - 1, Math.floor(travel));
    const past = travel - index;
    const leaves = this.stops[index].place.walk ? past > WALK : past > 0;
    return leaves && this.stops[index + 1] ? [this.stops[index], this.stops[index + 1]] : [this.stops[index]];
  }

  // How far the camera may travel toward where the scroll puts it: as far
  // as the formations on its way are there, which are asked for on the
  // way, the nearest first. Nothing if the place it is at, or starts at,
  // is not laid out yet.
  reach(target) {
    const here = this.reduced ? target : (this.travel ?? target);
    // Both are asked for, whether or not the first is there.
    if (this.among(here).filter((stop) => !this.ready(stop)).length > 0) return null;
    const last = this.stops.length - 1;
    let reach = here;
    while (reach < target) {
      const index = Math.min(last, Math.floor(reach));
      if (index === last) return target;
      // It may walk through its stop, and no further without the next.
      const edge = index + (this.stops[index].place.walk ? WALK : 0);
      if (!this.near(this.stops[index + 1].source) || !this.ready(this.stops[index + 1]))
        return Math.min(target, Math.max(reach, edge));
      reach = Math.min(target, index + 1);
    }
    while (reach > target) {
      // On a stop, the way down is into the one before it.
      const index = Math.min(last, Math.ceil(reach) - 1);
      if (index < Math.floor(reach) && (!this.near(this.stops[index].source) || !this.ready(this.stops[index])))
        return reach;
      reach = Math.max(target, index);
    }
    return reach;
  }

  // Stands the markers of a stop's figures on its formation: each on its
  // outline as the camera sees it, which is the point furthest to its side
  // of the formation's sheet where the marker is along it (see EDGES in
  // scenes.js).
  // The camera here is the one at its station (see advance): the sway and
  // the pointer move the view a little, and would move the figures with it.
  // The page places them by --x and --y, hundredths of the canvas's width
  // and height, and draws the line from the outline to the figure longer
  // by --out, hundredths of the width: as far as the outline comes out
  // toward the figure anywhere beside its text, so no text lies on the
  // formation. The line leaves the text MARKER_ROOM of the width.
  // A marker may stand over one part of the formation instead (`at` in the
  // place's `markers`, see the globe): a region's bars, which are as high
  // as they have risen (`rise`). It is as far across the canvas as the
  // middle of the bars' tops and as far down it as the highest of them,
  // so its figure is over the bars, wherever on the land they stand, and
  // clear of them all. Such a one is hidden (`data-away`)
  // until the bars are up, and while the camera sees its region from too
  // far to the side (the place's `markersFacing`), which it does while the
  // region is over the formation's edge or past it, or the region is near
  // the picture's edge, where its bars are coming or going. The formation
  // may have grown by then (`grow`).
  mark(stop, slim, camera, eye, rise, grow, carried = null) {
    const { generator, params, markers = [] } = stop.place;
    if (!EDGES[generator]) return;
    const [at, size, m] = [carried ?? stop.place.position, sized(stop, slim, grow), camera.matrix];
    // Where the camera sees the sheet's leftmost and rightmost points at a
    // place along it: across and down the canvas, in hundredths.
    const seen = (along) => {
      const ends = [
        [Infinity, 0],
        [-Infinity, 0],
      ];
      for (const point of EDGES[generator](params, along, rise)) {
        const [x, y, z] = point.map((value, axis) => at[axis] + value * size[axis]);
        const w = m[3] * x + m[7] * y + m[11] * z + m[15];
        if (w <= 0) continue;
        const across = (0.5 + (0.5 * (m[0] * x + m[4] * y + m[8] * z + m[12])) / w) * 100;
        if (across >= ends[0][0] && across <= ends[1][0]) continue;
        const down = (0.5 - (0.5 * (m[1] * x + m[5] * y + m[9] * z + m[13])) / w) * 100;
        if (across < ends[0][0]) ends[0] = [across, down];
        if (across > ends[1][0]) ends[1] = [across, down];
      }
      return ends;
    };
    const placed = this.el.dataset.state === "ready";
    const screen = `${window.innerWidth}x${window.innerHeight}`;
    // How squarely a region has to face the camera for its figure to show:
    // the cosine of the angle between the way up there and the way to the
    // camera.
    const facing = stop.place.markersFacing ?? 0.04;
    // How near the picture's sides a figure goes out, in hundredths of its
    // width: sooner on a wide screen, where the regions that are leaving
    // crowd together at the side.
    const edge = mix(12, 22, slim);
    let outline = null;
    stop.markers.forEach((marker, index) => {
      const spec = markers[index];
      if (!spec) return;
      const end = spec.side < 0 ? 0 : 1;
      const pointed = spec.at !== undefined;
      if (pointed) {
        const points = EDGES[generator](params, spec.at, rise);
        const out = points[0].map((value, axis) => value * size[axis]);
        const toEye = out.map((value, axis) => eye[axis] - at[axis] - value);
        const far = Math.hypot(...toEye);
        let [sum, tops, down] = [0, 0, Infinity];
        points.forEach((point, which) => {
          const [x, y, z] = point.map((value, axis) => at[axis] + value * size[axis]);
          const w = m[3] * x + m[7] * y + m[11] * z + m[15];
          if (w <= 0) return;
          // The region's foot stands in for its bars only if it has none.
          if (which > 0 || points.length === 1) {
            sum += (0.5 + (0.5 * (m[0] * x + m[4] * y + m[8] * z + m[12])) / w) * 100;
            tops++;
          }
          down = Math.min(down, (0.5 - (0.5 * (m[1] * x + m[5] * y + m[9] * z + m[13])) / w) * 100);
        });
        const across = tops > 0 ? sum / tops : NaN;
        const away = !(
          rise > 0.95 &&
          dot(out, toEye) > facing * Math.hypot(...out) * far &&
          across > edge &&
          across < 100 - edge &&
          down > 8 &&
          down < 96
        );
        if (away !== marker.away) {
          marker.away = away;
          marker.el.toggleAttribute("data-away", away);
        }
        // One that is away keeps its place while it fades.
        const key = `${across.toFixed(1)}|${down.toFixed(1)}`;
        if (away || key === marker.at) return;
        marker.at = key;
        marker.el.style.setProperty("--x", across.toFixed(1));
        marker.el.style.setProperty("--y", down.toFixed(1));
        return;
      }
      const [left, top] = seen(spec.along)[end];
      if (!Number.isFinite(left)) return;
      const key = `${left.toFixed(1)}|${top.toFixed(1)}|${placed && marker.sized === screen}`;
      if (key === marker.at) return;
      marker.at = key;
      marker.el.style.setProperty("--x", left.toFixed(1));
      marker.el.style.setProperty("--y", top.toFixed(1));
      if (!placed) return;
      // How far its text reaches over and under its point, with the note
      // that hangs under it, in hundredths of the canvas's height.
      if (marker.sized !== screen) {
        marker.sized = screen;
        const note = marker.el.querySelector('[data-part="note"]');
        const half = marker.el.offsetHeight / 2;
        const hang = note ? note.offsetHeight + parseFloat(getComputedStyle(note).marginTop) : 0;
        marker.span = [half, half + hang].map((px) => (px / window.innerHeight) * 100 + 1.5);
      }
      // The outline beside that, from one place along the formation to
      // the next: how far out it comes past the marker's point.
      outline ??= MARKER_OUTLINE.map(seen);
      const [from, to] = [top - marker.span[0], top + marker.span[1]];
      let out = 0;
      for (let i = 1; i < outline.length; i++) {
        const [a, b] = [outline[i - 1][end], outline[i][end]];
        if (
          !Number.isFinite(a[0]) ||
          !Number.isFinite(b[0]) ||
          Math.max(a[1], b[1]) < from ||
          Math.min(a[1], b[1]) > to
        )
          continue;
        for (const down of [Math.min(to, Math.max(from, a[1])), Math.min(to, Math.max(from, b[1]))]) {
          const share = a[1] === b[1] ? 0 : (down - a[1]) / (b[1] - a[1]);
          out = Math.max(out, spec.side * (mix(a[0], b[0], share) - left));
        }
      }
      const room = spec.side < 0 ? left : 100 - left;
      out = Math.min(out, Math.max(0, room - MARKER_ROOM * 100));
      marker.el.style.setProperty("--out", out.toFixed(1));
      // A longer line leaves the note less room, and a narrower note is
      // taller: it is measured again once the line has changed this much.
      if (Math.abs(out - (marker.out ?? 0)) > 2) {
        marker.out = out;
        marker.sized = "";
      }
    });
  }

  // Has a formation the scroll will need soon laid out: by the worker, or
  // away from the frames that are busy with the intro.
  prepare(stop) {
    if (this.layouts) return void this.ready(stop);
    if (this.preparing || this.formations.has(stop.name)) return;
    this.preparing = setTimeout(() => {
      this.preparing = 0;
      if (!this.gl.isContextLost()) this.formation(stop);
    }, 300);
  }

  release(name) {
    // What the worker is still making of it is not wanted either.
    if (this.asked.has(name)) {
      this.layouts?.cancel(this.asked.get(name));
      this.asked.delete(name);
    }
    const formation = this.formations.get(name);
    if (!formation) return;
    this.dispose(name, formation);
    this.formations.delete(name);
    this.version++;
  }

  // Uniforms of a funnel's wall (see WALL and onWall in shaders.js).
  wallUniforms(stop) {
    const { params: p, stream } = stop.place;
    const { chop } = this.formation(stop);
    const { streak } = stop.place;
    // The streak starts at the mouth a while after the page has loaded and
    // grows into the funnel.
    const grown = clamp01((this.clock - streak.after[0]) / (streak.after[1] - streak.after[0]));
    const around = (stop.place.scale[0] + stop.place.scale[1]) / 2;
    return {
      u_wall: [p.mouthRadius, p.eyeRadius, p.taper, p.twist],
      u_swell: [p.swell, p.swellArms, p.swellTurns, p.swellPhase],
      u_crest: [p.peak, p.snake, p.ripple, p.skin],
      u_chop: chop,
      u_roll: stop.place.turn + this.twirl,
      u_stream: [this.streamed * stream[0], this.streamed * stream[1]],
      u_streak: [streak.width * Math.PI, streak.at + this.streamed * stream[1], grown * 1.2],
      u_streakLight: streak.light,
      u_hold: stop.place.hold,
      u_spray: [p.spray, p.sprayHeight],
      u_hollow: p.hollow,
      // A slope of one in the ridges' picture is this steep in world
      // units around the funnel and down it.
      u_ridge: [
        p.ridge,
        p.ridgeGather / ((p.mouthRadius + p.eyeRadius) / 2) ** 2,
        p.ridgeGather / (p.length / (2 * Math.PI)) ** 2 / (2 * Math.PI),
      ],
      u_ridgeLook: [p.ridgeHollow, p.ridgeFoam],
      // The dust's measure of the wall: once around the funnel is about
      // this many world units, and so is its length. The stream carries
      // the dust with the particles; its grid repeats every 16 units.
      u_dustAt: [
        (around * (p.mouthRadius + p.eyeRadius)) / 2,
        p.length,
        ((this.streamed * stream[1] * around * (p.mouthRadius + p.eyeRadius)) / 2) % 16,
        (this.streamed * stream[0] * p.length) % 16,
      ],
    };
  }

  // Rasterises a place's title in the page's heading face and uploads it.
  // Tall screens get one word per line.
  async buildTitle(stop, key) {
    const token = ++this.titleToken;
    const style = getComputedStyle(this.heading);
    const lines = this.aspect < 0.9 ? stop.place.title.text.split(" ") : [stop.place.title.text];
    let size = 240;
    const font = (px) => `${style.fontWeight} ${px}px ${style.fontFamily}`;
    try {
      await document.fonts.load(font(size), stop.place.title.text);
    } catch (_error) {
      // The fallback face still draws the title.
    }
    if (token !== this.titleToken || this.gl.isContextLost()) return;

    const canvas = document.createElement("canvas");
    const ctx = canvas.getContext("2d");
    const measure = () => {
      ctx.font = font(size);
      if ("letterSpacing" in ctx) ctx.letterSpacing = `${-0.035 * size}px`;
      return Math.max(...lines.map((line) => ctx.measureText(line).width));
    };
    let width = measure();
    const limit = Math.min(this.maxTextureSize, 4096) * 0.94;
    if (width > limit) {
      size = Math.floor((size * limit) / width);
      width = measure();
    }
    const pad = Math.ceil(size * 0.12);
    canvas.width = Math.ceil(width) + pad * 2;
    canvas.height = Math.ceil(size * (lines.length + 0.12)) + pad * 2;
    measure();
    ctx.fillStyle = "#fff";
    ctx.textAlign = "center";
    ctx.textBaseline = "alphabetic";
    lines.forEach((line, index) => ctx.fillText(line, canvas.width / 2, pad + size * (index + 0.84)));

    if (this.title) this.disposeTitle(this.title.texture);
    this.title = { texture: this.uploadTitle(canvas), key, ratio: canvas.height / canvas.width };
    this.version++;
    // The world now draws the title, so the DOM one can step back.
    this.el.dataset.state = "ready";
  }

  start() {
    if (this.raf || this.gl.isContextLost()) return;
    let last = performance.now();
    const loop = (now) => {
      this.raf = requestAnimationFrame(loop);
      const dt = Math.min((now - last) / 1000, 0.1);
      this.measure(now - last);
      last = now;
      this.draw(dt);
    };
    this.raf = requestAnimationFrame(loop);
  }

  stop() {
    cancelAnimationFrame(this.raf);
    this.raf = 0;
  }

  // A device that cannot hold about 30 frames a second draws fewer points,
  // and then gives up the shafts in the air and the waves' shadows (see
  // `lean` in advance). It keeps its pixel ratio: a stretched canvas blurs
  // the title and turns grains into squares.
  measure(ms) {
    if (this.reduced || !this.adaptive || this.intro < 1 || this.quality <= 0.4) return;
    this.frames.count++;
    this.frames.ms += ms;
    if (this.frames.count < 90) return;
    const average = this.frames.ms / this.frames.count;
    this.frames = { count: 0, ms: 0 };
    if (average > 30) {
      this.quality = Math.max(0.4, this.quality * 0.7);
      this.layout();
    }
  }

  draw(dt) {
    if (this.gl.isContextLost() || this.stops.length === 0) return;
    let able = false;
    try {
      able = this.able();
    } catch (error) {
      return this.fail(error);
    }
    // A renderer that cannot paint yet does not keep the worker waiting.
    if (!able) return void this.reach(this.scrollTravel());
    const frame = this.advance(dt);
    if (frame) this.paint(frame);
    if (frame || this.playing) {
      this.paintWave({ u_wave: this.musicWave(dt), u_white: WHITE, u_purple: PURPLE });
    }
  }

  // The renderer cannot draw this world: whoever made it is told (see
  // world.js), and it stops.
  fail(error) {
    console.error(error);
    this.stop();
    this.failed?.();
  }

  // Moves the world on by `dt` seconds and describes the frame to paint,
  // or returns nothing when the last painted frame still stands.
  advance(dt) {
    const render = this.render;
    const reduced = this.reduced;

    // The camera chasing the scroll, and how fast the page is being
    // scrolled. `velocity` is signed, in screens per second; `energy` rises
    // with any scrolling and takes a moment to settle.
    // It goes no further than the formations on its way are laid out, and
    // nothing moves before the first of them is.
    const target = this.reach(this.scrollTravel());
    if (target === null) return null;
    if (this.travel === null || reduced) this.travel = target;
    else this.travel += (target - this.travel) * Math.min(1, dt * render.damping);
    if (Math.abs(target - this.travel) < 1e-4) this.travel = target;
    const scrolled = (window.scrollY - this.scrollY) / Math.max(1, window.innerHeight);
    this.scrollY = window.scrollY;
    if (reduced) {
      dt = 0;
      this.intro = 1;
      this.velocity = 0;
      this.energy = 0;
      this.pointer.k = 0;
    } else if (dt > 0) {
      this.velocity += (scrolled / dt - this.velocity) * Math.min(1, dt * 8);
      const push = Math.min(1, Math.abs(this.velocity) / 1.5);
      this.energy += (push - this.energy) * Math.min(1, dt * (push > this.energy ? 10 : 1.8));
      this.clock += dt;
      this.time += dt * render.waveSpeed * (1 + render.scrollWave * this.energy);
      // Scrolling turns the cloud, either way.
      this.twirl += dt * this.velocity * render.scrollSpin;
      this.intro = Math.min(1, this.intro + dt / render.intro);
    }
    const pointer = this.pointer;
    const ease = Math.min(1, dt * 4);
    pointer.x += (pointer.tx - pointer.x) * ease;
    pointer.y += (pointer.ty - pointer.y) * ease;
    pointer.k += (pointer.target - pointer.k) * ease;

    // A still world (reduced motion at rest) is not painted again.
    const key = reduced ? [this.travel, Math.max(0, this.scrollY - this.recap.top), this.version].join("|") : "";
    if (reduced && key === this.drawnKey) return null;
    this.drawnKey = key;

    // The two stops around `travel`: the cloud morphs from the first's
    // formation into the second's, and the camera moves between theirs.
    const index = Math.min(this.stops.length - 1, Math.floor(this.travel));
    const next = Math.min(this.stops.length - 1, index + 1);
    const current = this.stops[index];
    const from = current.source;
    // How far the camera has walked through the first stop, and how far
    // the world is on the way from it to the second.
    const past = this.travel - index;
    const walked = current.place.walk ? clamp01(past / WALK) : 0;
    const between = current.place.walk ? clamp01((past - WALK) / (1 - WALK)) : past;
    this.showStops(index, between, walked);
    if (current === this.recap) return this.recapFrame(1);
    const departing = this.stops[next] === this.recap && between > 0;
    if (departing && between >= RECAP_STAGGER) return this.recapFrame(between);

    // Keep the grains still in the logos under the original camera and lamp.
    // IDs are randomly distributed across the marks, so a shrinking prefix
    // leaves all six in place while the recap draws only grains in flight.
    const destination = between === 0 || departing ? current : this.stops[next];
    const to = destination.source;
    const signal = current.place.signal ?? destination.place.signal;
    const gather = current.place.signal ? 1 : between;
    const sand = current.place.sand ?? destination.place.sand;
    const pour = current.place.sand ? 1 : sand ? between : 0;
    const systems = destination.place.systems;
    const converge = current.place.systems ? 1 : systems ? between : 0;
    const split = current.place.systems ? smooth(...systems.split, walked) : 0;
    // The scroll is already eased. Move in by the same proportion for each
    // step of the morph, so the camera never waits for the shape to settle.
    const zoom = sand ? sand.zoom ** (pour - converge) : 1;
    // The neighbouring formations are laid out ahead of the scroll: by the
    // worker at any time, by the page itself only while it is at rest.
    if (between === 0 || this.layouts) {
      const missing = [this.stops[next].source, this.stops[index - 1]?.source].find(
        (stop) => stop && !this.formations.has(stop.name),
      );
      if (missing) this.prepare(missing);
    }
    // The funnel among the two, if there is one. Its particles run on with
    // the clock and on or back with the scroll. They come to a stop while
    // the funnel empties into the next formation, so none starts over at
    // the mouth on its way there.
    const isFunnel = (stop) => Boolean(WALLS[stop.place.generator]);
    const walled = [from, to].find(isFunnel) ?? null;
    if (walled) {
      const emptying = walled === from ? smooth(0.4, 0.75, between) : 0;
      this.streamed += dt * (1 + walled.place.streamScroll * this.velocity) * (1 - emptying);
    }
    const slim = smooth(0.7, 1.3, this.aspect);
    const unrolls = to !== from ? (to.place.unrolls ?? null) : null;
    // Steady the camera as the globe flattens so a lean or a fast scroll
    // can't expose the last row of the blinds. On tall screens the camera
    // starts farther out, so it needs less widening on the way up too.
    const widen = from === to ? 0 : Math.sin(Math.PI * between);
    const drift = (unrolls ? 1 - widen : 1 - 0.92 * smooth(0, 0.6, pour)) * (1 - converge);
    const fov = render.fov + render.travelFov * widen * (unrolls ? slim : 1) + render.scrollFov * this.energy * drift;
    const roll = mix(from.place.camera.roll, to.place.camera.roll, between);
    const focus = mix(from.place.camera.focus, to.place.camera.focus, between);
    // The camera's station on its way between the stops, and the camera
    // itself, which sways about it and leans toward the pointer. A walk
    // moves the first stop's camera, and what it looks at, along with it.
    const leaving = stationed(from, walked, slim);
    const arriving = to === from ? leaving : stationed(to, 0, slim);
    // How far the walk has grown the first stop's formation.
    const grow = leaving.grow;
    const left = leaving.position;
    const arrive = arriving.position;
    const lookAt = mix3(leaving.target, arriving.target, between);
    const station = zoom === 1 ? mix3(left, arrive, between) : mix3(lookAt, left, 1 / zoom);
    const above = normalize(mix3(leaving.above, arriving.above, between));
    const axes = cameraMatrix(station, lookAt, roll, fov, this.aspect, above);
    const sway = reduced ? 0 : render.sway;
    const shiftX = pointer.x * pointer.k * render.parallax + Math.sin(this.clock * 0.17) * sway;
    const shiftY = pointer.y * pointer.k * render.parallax + Math.cos(this.clock * 0.13) * sway * 0.6;
    const eye = station.map((value, i) => value + (axes.right[i] * shiftX + axes.up[i] * shiftY) * drift);
    const camera = cameraMatrix(eye, lookAt, roll, fov, this.aspect, above);
    // The lamp is the stop's own, and moves between the stops' like the
    // camera. It stands beside the station, not the camera, so the light
    // stays where it is while the view sways, and so does the place its
    // beam is aimed at.
    const beside = ([right, up, ahead], of = station, seen = axes) =>
      of.map((value, i) => value + seen.right[i] * right + seen.up[i] * up + seen.forward[i] * ahead);
    const lit = (key) => [from.place.lamp[key], to.place.lamp[key]];
    // The rays, the stops' second light, move between the stops the same
    // way, but not with a walk: they stand where they are while the camera
    // walks through them, beside the place the walk started and as the
    // camera saw it from there.
    const rayed = (key) => [from.place.rays[key], to.place.rays[key]];
    const start = from.place.walk ? stationed(from, 0, slim) : leaving;
    const kept = from === to && Boolean(from.place.walk);
    const post = kept ? start.position : mix3(start.position, arrive, between);
    const started =
      kept || from.place.walk?.path
        ? cameraMatrix(
            post,
            kept ? start.target : mix3(start.target, arriving.target, between),
            roll,
            fov,
            this.aspect,
            start.above,
          )
        : axes;
    const tan = Math.tan((fov * Math.PI) / 360);
    // The pointer swings both lights: the place a beam is aimed at moves
    // toward the place under the pointer, `lightPointer` of the way there.
    const swung = ([right, up, ahead]) => {
      const reach = Math.abs(ahead) * tan * render.lightPointer * pointer.k;
      return [right + pointer.x * reach * this.aspect, up + pointer.y * reach, ahead];
    };
    const raysFrom = beside(mix3(...rayed("position"), between), post, started);
    const rayBeam = normalize(sub(beside(swung(mix3(...rayed("aim"), between)), post, started), raysFrom));
    // They grow with a formation that does, and so does how far they reach.
    const pivot = from.place.position;
    const rays = raysFrom.map((value, i) => pivot[i] + (value - pivot[i]) * grow);
    // A formation that has grown has the camera inside something small,
    // where no ray gets: they would be one shaft as wide as the view.
    // And on the way out of a funnel the camera looks into its dark end,
    // where their shafts would stand in the dark like stripes: they go out
    // for the middle of that way.
    const intoEye = isFunnel(from) ? smooth(0.1, 0.35, between) * (1 - smooth(0.75, 1, between)) : 0;
    const rayLight =
      mix(...rayed("light"), between) * (index === 0 ? this.intro : 1) * (1 - smooth(1.5, 4, grow)) * (1 - intoEye);
    const rayCount = mix(from.place.rays.count ?? render.rayCount, to.place.rays.count ?? render.rayCount, between);
    const rayDark = mix(from.place.rays.dark ?? render.rayDark, to.place.rays.dark ?? render.rayDark, between);
    const rayAngle = mix(...rayed("beam"), between);
    // What the rays see from where they start, a little wider than they
    // reach: the solid bodies in it stand in their light.
    const raysView = cameraMatrix(
      rays,
      rays.map((value, i) => value + rayBeam[i]),
      0,
      Math.min(150, 2 * rayAngle + 4),
      1,
    );
    // A device that has already dropped half its points drops these too.
    const lean = this.quality < 0.6;
    const lamp = beside(mix3(...lit("position"), between));
    const beam = normalize(sub(beside(swung(mix3(...lit("aim"), between))), lamp));

    // The title of the stop the cloud is at, or is leaving.
    const titled = [from, to].find((stop) => stop.place.title);
    // The page lays itself out on the world once the world draws its title
    // (see buildTitle). A page that loads further down has no title to
    // wait for.
    if (!titled && this.el.dataset.state !== "ready") this.el.dataset.state = "ready";
    let title = null;
    if (titled) {
      const spec = titled.place.title;
      const titleKey = `${titled.name}|${spec.text}|${this.aspect < 0.9}`;
      if (this.titleKey !== titleKey) {
        this.titleKey = titleKey;
        this.buildTitle(titled, titleKey);
      }
      const { center, half } = this.titleBox(titled);
      const fade =
        smooth(0.3, 1.5, eye[2] - center[2]) * (titled === this.stops[0] ? smooth(0.35, 0.9, this.intro) : 1);
      if (this.title?.key === titleKey && fade > 0.004) {
        title = { texture: this.title.texture, center, fade, half };
      }
    }

    // A thinner cloud draws larger, brighter points, so every tier is about
    // as bright as the full one.
    const drawn = clamp01(render.density) * this.quality;
    const thin = 1 / Math.max(0.05, drawn * this.tier.points);
    // A formation of straight lines, if one of the two is: its grains run
    // along them with the clock.
    const rule = (stop) => RULES[stop.place.generator]?.(stop.place.params) ?? [0, 0, 0, 0];
    const ruled = [from, to].find((stop) => RULES[stop.place.generator]);
    // The first formation, one of those, is drawn into the second, if the
    // second says so (`pours`, see u_pour in shaders.js). Its grains then
    // run in with the scroll, not on with the clock, which has stopped for
    // them by the time the first of them leaves its line: where a grain is
    // on its way then follows from the scroll alone, either way. And the
    // two formations are carried from where the first stands to where the
    // second does, together and in step with the camera: the one becomes
    // the other in front of it, and the camera passes through neither.
    const pours = to !== from && RULES[from.place.generator] ? (to.place.pours ?? null) : null;
    this.ran += dt * (pours ? 1 - smooth(0, pours.over[0], between) : 1);
    const carried = pours ? mix3(from.place.position, to.place.position, between) : null;
    // Blinds, if one of the two is (see the blinds in scenes.js, and
    // `parting` on its place). The walk through their place parts their
    // lines, and closes them again on the way back: the camera stands
    // still. The opening is as wide as the picture has room for, and
    // rounder on a tall screen (`tall`). The lines along its edges sway
    // with the clock, and on or back with the scroll.
    const slatted = [from, to].find((stop) => stop.place.parting);
    const parting = slatted?.place.parting;
    if (parting) this.swayed += dt * (1 + parting.scroll * this.velocity);
    const slatCamera = slatted?.place.camera;
    const half = slatCamera
      ? Math.hypot(...sub(slatCamera.position, slatCamera.target)) * Math.tan((render.fov * Math.PI) / 360)
      : 0;
    const gap = () => {
      const open = slatted === from ? smooth(parting.over[0], parting.over[1], walked) : 0;
      // Short landscape windows also need the wider opening to clear the copy.
      const room = Math.min(slim, smooth(480, 720, this.height / this.dpr));
      const shape = (key) => mix(parting.tall[key], parting[key], room);
      return [shape("width") * half * this.aspect, shape("height") * open, shape("round"), parting.light];
    };
    // The way they lie: on the ground the formation before them is
    // unrolled into (`ground` in their parameters), which that one
    // becomes on the way to them (`unrolls` on their place).
    const lay = slatted?.place.params.ground;
    // How far the bars of a formation that has them have risen: over a
    // part of the walk through it (`rises`), and not at all before.
    const rise = from.place.rises ? smooth(from.place.rises[0], from.place.rises[1], walked) : 0;
    const rises = (stop, risen) => (stop.place.rises ? [stop.place.params.radius, risen] : [0, 0]);
    // By the camera's station, not by the camera, which sways about it
    // and leans toward the pointer: the figures stand still.
    if (from.markers.length) this.mark(from, slim, axes, station, rise, grow, carried);
    if (to !== from && to.markers.length) this.mark(to, slim, axes, station, 0, 1, carried);
    // Inside it the grains are larger, up to `grain` times, over the part
    // of the walk in `grainOver`: a point is otherwise as fine from near as
    // from three units away, which is finer than anything else on the page
    // once the camera stands still in front of the chip. Larger points are
    // as much brighter, and give that back.
    const grainOver = from.place.walk?.grain ?? [0, 1];
    const pointScale = mix(1, from.place.grain ?? 1, smooth(grainOver[0], grainOver[1], walked));
    const funnel = (stop) => (isFunnel(stop) ? [stop.place.params.mouthZ, stop.place.params.length] : [0, 0]);
    // A funnel does not turn: its particles circle it, and scrolling rolls it.
    // A formation with an up and a down (`level`) is not turned by the
    // scroll either.
    // A formation that parts into the next one has come upright by the
    // time the camera reaches it, and stays so: the scroll turns it on the
    // way in only, so it always parts down the middle of the screen.
    const spin = (stop) => {
      if (isFunnel(stop)) return 0;
      const i = this.stops.indexOf(stop);
      const turned = stop.place.level ? 0 : this.twirl;
      if (!this.stops[i + 1]?.place.parts || i === 0) return this.clock * stop.place.spin + turned;
      const screens = (stop.top - this.stops[i - 1].top) / Math.max(1, window.innerHeight);
      const toGo = reduced ? 0 : Math.max(0, i - this.travel) * screens;
      return this.clock * stop.place.spin - render.scrollSpin * toGo;
    };
    const dusk = ({ place }) => place.dusk ?? [render.duskNear, render.duskFar];
    // The wave that runs out through a formation laid out ahead of time.
    const pulse = ({ place }) =>
      place.pulse
        ? [place.pulse.height, place.pulse.crests, place.pulse.arms, this.clock * place.pulse.speed]
        : [0, 0, 0, 0];
    // How far the camera advances from this stop to the next (see u_lead).
    const advance = left[2] - arrive[2];
    // How the first formation, a room, is wrung into the second, if it is
    // (see u_wring). The second is as wide as its scale across the screen
    // makes it.
    const wrings = to === from ? null : to.place.wrings;
    // Its far end goes on turning for as long as the page stays between
    // the two, and has unwound by the time it comes back.
    if (wrings && between > 0 && between < 1 && !reduced) this.wound += dt * wrings.spin;
    else this.wound *= Math.exp(-4 * dt);
    const girth = sized(to, slim)[0];
    const light = ({ dark, exposure }) => [...(dark || [1, 1]), render.exposure * exposure * Math.sqrt(thin)];
    // The title a formation's lip is thrown across, at its full size.
    const lipTitle = from.place.title ? this.titleBox(from) : null;
    // How much of the two formations' solid bodies is there: the first's
    // go as its particles leave, and the second's come once most of its
    // particles have landed. They stand in the rays' light as much as
    // they are there, unless the device has given the shafts up.
    // Those of a formation another runs out into come as it fills
    // (`body` of its `pours`).
    const bodies = [
      1 - smooth(0.02, to.place.wrings ? 0.06 : to.place.unrolls ? 0.12 : 0.3, between),
      pours ? smooth(pours.body[0], pours.body[1], between) : smooth(0.7, 1, between),
    ];
    const solid = (stop) => Boolean(SOLIDS[stop.place.generator]);
    // So does the water under a funnel's particles, as long as it is
    // there, and with it the title that hangs in the funnel.
    const water = SURFACES[from.place.generator] ? 1 - smooth(0.02, 0.35, between) : 0;
    // Once a formation has grown, the rays start too far off to take a
    // picture of its bodies from.
    const shadows =
      lean || rayLight === 0
        ? 0
        : Math.max(water, solid(from) ? bodies[0] : 0, to !== from && solid(to) ? bodies[1] : 0) *
          (1 - smooth(1.5, 3, grow));

    return {
      render,
      from,
      to,
      // The funnel among them, if there is one.
      walled,
      eye,
      camera,
      fov,
      focus,
      title,
      thin,
      pointScale,
      // How many times as far as usual a grain keeps its full size, and
      // how much of the lens there is (see `grain` in presets.js): the
      // two stops', by how far the world is on the way between them.
      grainReach: mix(from.place.grainReach ?? 1, to.place.grainReach ?? 1, between),
      lens: mix(from.place.lens ?? 1, to.place.lens ?? 1, between),
      count: Math.floor(this.count * drawn * (departing ? 1 - between / RECAP_STAGGER : 1)),
      departing: departing ? this.recapFrame(between) : null,
      // Whether the flow field takes a step this frame.
      flowing: !reduced && dt > 0,
      // How solid the surface under the first formation still is: it thins
      // out as its particles leave for the next one.
      solid: 1 - smooth(0.02, 0.35, between),
      // And how much of the two formations' solid bodies is there.
      bodies,
      // And how much of them stands in the rays' light, and where the
      // rays see them from.
      shadows,
      rays: { matrix: raysView.matrix, eye: rays, cull: render.shadowSide },
      // Uniforms of REST_GLSL: where the particles rest.
      rest: {
        u_viewProj: camera.matrix,
        u_pointer: [pointer.x, pointer.y],
        u_pointerRadius: render.pointerRadius,
        u_aspect: this.aspect,
        u_posA: carried ?? from.place.position,
        u_posB: carried ?? to.place.position,
        u_scaleA: sized(from, slim, grow),
        u_scaleB: sized(to, slim),
        u_spin: [spin(from), spin(to)],
        u_pulseA: pulse(from),
        u_pulseB: pulse(to),
        u_station: station,
        u_duskA: dusk(from),
        u_duskB: dusk(to),
        u_funnelA: funnel(from),
        u_funnelB: funnel(to),
        ...(walled ? this.wallUniforms(walled) : {}),
        u_lightA: light(from.place).map((value, i) => (i === 2 ? value / pointScale : value)),
        u_lightB: light(to.place),
        u_morph: from === to ? 0 : between,
        u_stagger: render.stagger,
        u_flight: render.flight,
        u_lead: advance > 0.01 ? [left[2] - render.lead, 1 / advance] : [0, 0],
        u_turbulence: render.turbulence,
        u_swirl: render.swirl < 0 ? -1 : 1,
        u_part: to.place.parts ? 1 : to.place.straight ? 2 : to.place.unrolls ? 3 : 0,
        // The first formation, a ball, is unrolled into the ground the
        // second lies on (see u_ground in shaders.js).
        u_ground: unrolls ? [...lay.up, sized(from, slim, grow)[0] * from.place.params.radius] : [0, 1, 0, 0],
        u_unroll: unrolls ? [...unrolls.flat, ...unrolls.fades] : [0, 1, 0, 1],
        u_gather: unrolls
          ? [unrolls.gathers[0], unrolls.gathers[1] - unrolls.span, unrolls.span, unrolls.near]
          : [0, 1, 1, 0],
        // Half its length is run by the end of `over`, which is as far as
        // a grain at either end has to come, and as far again as the
        // longest glide takes: every grain is in its place by then.
        u_pour: pours
          ? [
              (rule(from)[3] + pours.glide) * clamp01((between - pours.over[0]) / (pours.over[1] - pours.over[0])),
              pours.reach,
              ...pours.lands,
            ]
          : [0, 0, 0, 0],
        u_glide: pours?.glide ?? 1,
        u_rise: [...rises(from, rise), ...rises(to, to === from ? rise : 0)],
        u_wring: wrings ? [wrings.end, wrings.length, wrings.walls, wrings.turn + this.wound] : [0, 0, 0, 0],
        u_wringB: wrings
          ? [to.place.params.waist * girth, to.place.params.flare * to.place.params.half * girth, wrings.over]
          : [0, 0, 0],
        u_ruleA: rule(from),
        u_ruleB: rule(to),
        u_ran: ruled ? this.ran * ruled.place.flow : 0,
        u_far: ruled?.place.far ?? 1,
        u_wrung: ruled?.place.params.wrung ?? 0,
        // Blinds, if one of the two is, and the way they lie.
        u_slats: [from.place.parting ? 1 : 0, to.place.parting ? 1 : 0, 2 * half, slatted?.place.params.size[1] ?? 0],
        u_signal: signal ? [gather, signal.baseline, signal.height * mix(0.7, 1, slim), signal.density] : [0, 0, 0, 0],
        u_sand: sand
          ? [pour, this.clock * sand.speed, sand.density * thin, slatted.place.params.size[0]]
          : [0, 0, 0, 0],
        u_systems: systems ? [converge, split, systems.density * thin] : [0, 0, 0],
        "u_logoBoxes[0]": systems ? this.logoBoxes : undefined,
        u_gap: parting ? gap() : [1, 0, 1, 1],
        u_ripple: parting
          ? [
              parting.sway.height,
              (2 * Math.PI) / parting.sway.length,
              this.swayed * parting.sway.pace,
              parting.sway.rest,
            ]
          : [0, 0, 0, 0],
        u_layX: lay?.across ?? [1, 0, 0],
        u_layY: lay?.ahead ?? [0, 1, 0],
        u_layZ: lay?.up ?? [0, 0, 1],
        // Its purple stream rides with the grains, and is where the preset
        // says at the moment a page without motion shows.
        u_stripe: ruled
          ? [...hourglassStripe(ruled.place.params), (this.ran - STILL_TIME) * ruled.place.flow]
          : [0, 0, 0, 0],
        u_viewer: eye,
        u_time: this.time,
        u_wave: render.wave * (1 + render.scrollWave * this.energy),
        u_lipAt: lipTitle ? lipTitle.center : [0, 0, 0],
        u_lipHalf: lipTitle ? lipTitle.half : [0, 0],
      },
      // Uniforms of FLOW_GLSL: a little of the cloud flows at rest, most of
      // it while the page scrolls, and whatever the pointer is over.
      field: {
        u_field: [
          mix(render.fieldIdle, render.fieldScroll, this.energy),
          render.fieldStrength,
          render.fieldFrequency,
          this.clock * render.fieldSpeed,
        ],
        u_decay: render.fieldDecay,
        u_stir: render.fieldPointer * pointer.k,
        u_dt: dt,
      },
      // What every renderer's point shader needs besides.
      look: {
        u_eye: eye,
        u_forward: camera.forward,
        u_right: camera.right,
        u_up: camera.up,
        u_lamp: lamp,
        u_beam: [...beam, Math.cos((mix(...lit("beam"), between) * Math.PI) / 180)],
        u_lampReach: mix(...lit("reach"), between),
        // Diffuse the central highlight so all the marks share the same light.
        u_lampLook: [
          mix(render.lampSpill, 1, converge),
          mix(render.lampFill, 1, converge),
          render.lampFlash * (1 - converge),
          render.lampRough,
        ],
        u_lampShadow: lean ? 0 : render.lampShadow,
        u_rays: rays,
        u_rayBeam: [...rayBeam, Math.cos((rayAngle * Math.PI) / 180)],
        u_shadowProj: raysView.matrix,
        u_shadowLook: [shadows, water > 0 ? render.shadowSlack : render.bodyDepth],
        u_clip: CLIP,
        u_rayReach: mix(...rayed("reach"), between) * grow,
        u_rayShade: [render.rayShade * rayLight, Math.max(0.02, render.raySoft)],
        u_gobo: [render.rayPatch * rayLight, rayCount, rayDark, this.clock * render.rayDrift],
        u_tan: [tan * this.aspect, tan],
        u_fog: render.fog,
        u_fogStart: render.fogStart,
        u_reveal: index === 0 ? this.intro : 1,
        // Not where a formation is to keep its outline (`still`).
        u_pointerForce:
          render.pointerForce * pointer.k * (1 - mix(from.place.still ? 1 : 0, to.place.still ? 1 : 0, between)),
        u_white: WHITE,
        u_dust: [
          render.dust,
          render.dustLight * render.exposure * from.place.exposure,
          render.dustCell,
          render.dustTrough,
        ],
        u_purple: PURPLE,
        u_lettersAt: title ? title.center : [0, 0, 0],
        u_lettersHalf: title ? title.half : [0, 0],
        u_lettersFade: title ? title.fade : 0,
      },
      // How much of the cloud's glow is added: close around the grains,
      // and far around them.
      glow: [render.glow, render.glowWide],
      // The shafts of the rays in the air: how bright, from where to
      // where in front of the camera, and at how many places a line of
      // sight is looked at, fewer on a slower device. On a tall screen
      // the funnel's dark middle is most of the picture and lies behind
      // the title, where they read as haze: there they are a quarter as
      // bright.
      shafts: [
        lean ? 0 : render.rayAir * rayLight * mix(0.25, 1, slim),
        render.rayNear,
        render.rayFar,
        18 + 6 * this.tier.level,
      ],
    };
  }

  // On a long jump, don't queue a worker job that the same frame will evict.
  near(source) {
    return this.travel >= this.stops.indexOf(source) - 2.5 && this.travel <= source.lastUse + 2.5;
  }

  // Sections fade on the way between stops, not during a walk through one.
  showStops(index, between, walked) {
    this.stops.forEach((stop, i) => {
      const away = i === index ? between : i === index + 1 ? 1 - between : 1;
      const gone = !stop.place.walk ? 0 : i === index ? Math.round(walked * 100) / 100 : i < index ? 1 : 0;
      if (gone !== (stop.walked ?? 0) && stop.content) {
        stop.walked = gone;
        stop.content.style.setProperty("--walked", gone);
      }
      const reveal = stop.place.walk?.reveal;
      const revealed = !reveal ? 1 : i === index ? smooth(reveal[0], reveal[1], walked) : 0;
      const presence = Math.round((1 - smooth(0.02, stop === this.recap ? 0.45 : 0.2, away)) * revealed * 100) / 100;
      if (presence !== stop.presence && stop.content) {
        stop.presence = presence;
        stop.content.style.setProperty("--presence", presence);
        if (stop === this.recap) {
          this.bar.style.opacity = 1 - presence;
          this.bar.inert = presence === 1;
        }
      }
      const interactive = presence > 0.5 && !(stop.name === "globe" && gone > 0.12);
      if (interactive !== stop.interactive) {
        stop.interactive = interactive;
        for (const control of stop.controls) control.inert = !interactive;
      }
      if (stop === stop.source && !this.near(stop)) this.release(stop.name);
    });
  }

  recapFrame(progress) {
    if (this.el.dataset.state !== "ready") this.el.dataset.state = "ready";
    const offset = Math.max(0, this.scrollY - this.recap.top);
    if (offset !== this.recap.offset) {
      this.recap.offset = offset;
      this.recap.content.style.translate = `0 ${-offset}px`;
    }
    const { cache, sand } = this.places;
    const ran = this.clock * cache.flow;
    return {
      recap: true,
      render: this.render,
      glow: [this.render.glow, this.render.glowWide],
      rest: {
        "u_tiles[0]": this.tileBoxes,
        u_screen: [this.width / this.dpr, this.height / this.dpr],
        u_eyeHeight: this.eyeHeight,
        u_offset: offset,
        u_progress: progress,
        u_stagger: RECAP_STAGGER,
        u_time: this.time,
        u_white: WHITE,
        u_purple: PURPLE,
        u_aspect: this.aspect,
        u_ruleA: RULES.hourglass(cache.params),
        u_stripe: [...hourglassStripe(cache.params), ran],
        u_ran: ran,
        u_wrung: cache.params.wrung,
        u_far: cache.far,
        u_viewer: [0, 0, 20],
        // Camera distance in screen heights, matching the build systems view.
        u_station: [0, 0, 0.5 / Math.tan((this.render.fov * Math.PI) / 360)],
        u_slats: [0, 0, 1, 1],
        u_sand: [1, this.clock * sand.sand.speed, 1, 1],
        u_systems: [1, 1, 1],
        "u_logoBoxes[0]": this.logoBoxes,
      },
    };
  }

  // Where a stop's title stands in the world and its half size there. It
  // is sized from the stop's own camera, so flying in makes it grow. Until
  // its texture is drawn, its height is that of one line of text.
  titleBox(stop) {
    const spec = stop.place.title;
    const center = stop.place.position.map((value, i) => value + spec.position[i]);
    const rest = stop.place.camera.position[2] - center[2];
    const share = this.aspect < 0.9 ? spec.portraitWidth : spec.width;
    const half = share * rest * Math.tan((this.render.fov * Math.PI) / 360) * this.aspect;
    const ratio = this.title?.key.startsWith(`${stop.name}|`) ? this.title.ratio : 0.2;
    return { center, half: [half, half * ratio] };
  }

  // Playground: a place's generator parameters changed.
  rebuild(name) {
    this.release(name);
    this.kept = { key: null, points: null };
    // So did every place laid out after it.
    const index = this.stops.findIndex((stop) => stop.name === name);
    for (let i = index; i < this.stops.length && (i === index || this.stops[i].host); i++) {
      this.release(this.stops[i].name);
    }
  }

  showArticle() {
    for (const stop of this.stops) {
      stop.presence = -1;
      stop.interactive = undefined;
      stop.content.style.removeProperty("--presence");
      for (const control of stop.controls) control.inert = false;
    }
    this.bar.inert = false;
    this.bar.style.opacity = "";
    this.recap.content.style.translate = "";
    this.recap.offset = undefined;
  }

  destroy() {
    this.stop();
    this.showArticle();
    this.titleToken++;
    clearTimeout(this.preparing);
    this.unassisted();
    this.cleanups.forEach((cleanup) => cleanup());
    for (const name of [...this.formations.keys()]) this.release(name);
    if (this.title) this.disposeTitle(this.title.texture);
    this.title = null;
    this.teardown();
  }
}
