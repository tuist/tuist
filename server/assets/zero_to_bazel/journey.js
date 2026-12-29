const journeys = new WeakMap();
const scenes = [
  "intro",
  "github",
  "model",
  "repository",
  "review",
  "checkout",
  "reference",
  "migrate",
  "build",
  "test",
  "parity",
  "control",
  "cache",
  "verified",
  "publishing",
  "published",
  "failed",
];

// Each grain keeps its position on a twisting sheet as the camera moves through it.
const vertex = `#version 300 es
precision highp float;
uniform float time, scene, sweep, pixel;
uniform vec2 pointer;
out vec4 ink;
float random(uint n) {
  n ^= n >> 16; n *= 0x7feb352du; n ^= n >> 15; n *= 0x846ca68bu; n ^= n >> 16;
  return float(n) / 4294967296.;
}
void main() {
  uint id = uint(gl_VertexID) * 5u;
  float u = random(id), v = random(id+1u), dust = random(id+2u);
  float grain = random(id+3u), noise = random(id+4u) - .5;
  float phase = scene*1.63 + time*.16;
  float a = 6.283185*u + time*(.065+.022*v) + sweep*.48;
  float fold = 3.*a + 4.8*v + phase + .64*sin(2.*a-time*.23);
  float z = sin(fold) * .6 + .4*cos(a+phase);
  float r = .61 + .49*v + .17*cos(fold) + .09*sin(2.*a-phase) + .035*sin(8.*a+v*12.+time*.24);
  r += noise*(.025 + .72*pow(dust,5.) + .32*abs(sweep));
  float tilt = .3*sin(phase+.8) + .18;
  vec2 p = vec2(cos(a)*r, sin(a)*r + tilt*cos(a) + .12*sin(fold));
  p *= (1. + .14*z + .15*sweep) * mix(vec2(1.,.96),vec2(.97,1.32),smoothstep(0.,2.,scene));
  p += pointer*(.035+.045*z);
  vec2 d = p-pointer;
  p += d*.52*exp(-24.*dot(d,d));
  float light = .5+.5*sin(fold+.9+v*2.);
  vec3 color = mix(vec3(.055,.31,.105),vec3(.26,.63,.28),light);
  color = mix(color,vec3(.65,.84,.31),smoothstep(.68,1.,v)*light);
  gl_Position = vec4(p,0.,1.);
  gl_PointSize = pixel * (.78+1.18*grain*grain+.48*z+2.7*pow(dust,24.));
  ink = vec4(color, (.42+.5*grain)*smoothstep(.28,.63,length(p)));
}`;
const fragment = `#version 300 es
precision mediump float;
in vec4 ink;
out vec4 color;
void main() {
  color = vec4(ink.rgb,ink.a*(1.-smoothstep(.28,.5,length(gl_PointCoord-.5))));
}`;

function renderer(canvas) {
  const gl = canvas.getContext("webgl2", { antialias: false, depth: false });
  if (!gl) return;
  const program = gl.createProgram();
  for (const [type, source] of [
    [gl.VERTEX_SHADER, vertex],
    [gl.FRAGMENT_SHADER, fragment],
  ]) {
    const shader = gl.createShader(type);
    gl.shaderSource(shader, source);
    gl.compileShader(shader);
    gl.attachShader(program, shader);
    gl.deleteShader(shader);
  }
  gl.linkProgram(program);
  if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
    gl.deleteProgram(program);
    return;
  }
  gl.useProgram(program);
  gl.enable(gl.BLEND);
  gl.blendFuncSeparate(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA, gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
  const uniform = (name) => gl.getUniformLocation(program, name);
  const time = uniform("time"),
    scene = uniform("scene"),
    sweep = uniform("sweep"),
    pointer = uniform("pointer"),
    pixel = uniform("pixel");
  let count;
  return {
    resize() {
      const scale = Math.min(devicePixelRatio, 2);
      canvas.width = Math.round(canvas.clientWidth * scale);
      canvas.height = Math.round(canvas.clientHeight * scale);
      count = Math.min(260000, Math.round(canvas.clientWidth * canvas.clientHeight * 0.24));
      gl.viewport(0, 0, canvas.width, canvas.height);
      gl.uniform1f(pixel, scale);
    },
    draw(t, index, pulse, cursor) {
      gl.clear(gl.COLOR_BUFFER_BIT);
      gl.uniform1f(time, t);
      gl.uniform1f(scene, index);
      gl.uniform1f(sweep, pulse);
      gl.uniform2fv(pointer, cursor);
      gl.drawArrays(gl.POINTS, 0, count);
    },
    destroy() {
      gl.deleteProgram(program);
    },
  };
}

// Tuist owns the validation scenes. Only the migration scene accepts agent direction.
const illustrations = {
  checkout: ["directory_tree", "connect"],
  reference: ["dependency_graph", "connect"],
  migrate: ["code", "flow"],
  build: ["blocks", "assemble"],
  test: ["tests", "pulse"],
  parity: ["mirrors", "connect"],
  control: ["blocks", "pulse"],
  cache: ["mirrors", "flow"],
  failed: ["blocks", "scatter"],
};

// Sample a fixed destination for each grain only when the illustration changes.
function destination(shape, count, g, i) {
  const { u, v, phase } = g;
  const n = i % count;
  const jitter = (v - 0.5) * 0.035;
  if (shape === "directory_tree" || shape === "dependency_graph") {
    const point = (k) => {
      if (shape === "directory_tree") {
        const depth = Math.floor(Math.log2(k + 1));
        const width = 2 ** depth;
        return [2.6 * ((k + 1.5 - width) / width - 0.5), 1.05 * (depth / Math.floor(Math.log2(count)) - 0.5)];
      }
      const radius = Math.sqrt(k / count);
      return [1.32 * radius * Math.cos(k * 2.4), 0.56 * radius * Math.sin(k * 2.4)];
    };
    const [x, y] = point(n);
    const sample = Math.floor(i / count) % 7;
    if (sample < 4 || !n) {
      const r = (0.04 + 0.09 / Math.sqrt(count)) * Math.sqrt(u);
      return [x + r * Math.cos(phase), y + r * Math.sin(phase)];
    }
    const [a, b] = point(
      shape === "directory_tree" ? Math.floor((n - 1) / 2) : Math.max(0, n - (sample === 4 ? 1 : 3)),
    );
    return [x + (a - x) * u + jitter, y + (b - y) * u + jitter];
  }
  if (shape === "code") {
    const sign = i % 2 ? 1 : -1;
    if (i % 3 === 0) return [0.36 * (u - 0.5) + jitter, 1.04 * (0.5 - u)];
    return [sign * (0.8 - 0.72 * Math.abs(u - 0.5)) + jitter, (u - 0.5) * 0.74 + jitter];
  }
  if (shape === "mirrors") {
    if (i % 3 === 0) return [(u - 0.5) * 1.5, 0.08 * Math.sin(2 * Math.PI * u) + jitter];
    const r = 0.38 + jitter * 3;
    return [(i % 2 ? 0.77 : -0.77) + r * Math.cos(phase), r * Math.sin(phase)];
  }
  if (shape === "blocks" || shape === "tests") {
    const cols = Math.ceil(Math.sqrt(count * 2));
    const rows = Math.ceil(count / cols);
    const gap = Math.min(2.5 / cols, 1.2 / rows);
    const x = (n % cols) - (Math.min(cols, count - Math.floor(n / cols) * cols) - 1) / 2;
    const y = Math.floor(n / cols) - (rows - 1) / 2;
    if (shape === "blocks") return [(x + (u - 0.5) * 0.78) * gap, (y + (v - 0.5) * 0.78) * gap];
    return [(x + 0.32 * Math.cos(phase)) * gap + jitter, (y + 0.32 * Math.sin(phase)) * gap + jitter];
  }
  return [g.logoX, g.logoY];
}

function taskParticles(knot) {
  const canvas = document.createElement("canvas");
  knot.append(canvas);
  const ctx = canvas.getContext("2d");
  const inks = ["#76c442", "#43a047", "#31923c", "#237a27", "#195f24"];
  const grains = Array.from({ length: 4000 }, (_, i) => {
    const face = i % inks.length;
    const u = Math.random(),
      v = Math.random();
    return {
      u,
      v,
      logoX: face < 3 ? (u - v + face - 1) / 4 : ((face === 3 ? -1 : 1) * (1 - u)) / 2,
      logoY: face < 3 ? (u + v + (face === 1 ? 1 : 0) - 2) / 4 : (2 * u + v - 1) / 4,
      phase: Math.random() * Math.PI * 2,
      speed: 0.2 + Math.random() * 0.24,
      size: 0.65 + Math.random() * 1.25,
    };
  });
  let previous, changedAt;
  return (time, wave, fragment, visual, paused, tool) => {
    const { shape, motion, intensity, nodes } = visual;
    if (visual !== previous) {
      changedAt = previous ? time : time - 2;
      grains.forEach((g, i) => {
        g.fromX = g.x;
        g.fromY = g.y;
        [g.toX, g.toY] = destination(shape, nodes, g, i);
        if (!previous) {
          g.fromX = g.toX;
          g.fromY = g.toY;
        }
      });
      previous = visual;
    }
    if (paused) changedAt = time - 2;
    const elapsed = time - changedAt;
    const scatter = motion === "scatter" ? intensity * Math.exp(-elapsed * 0.95) : 0;
    const beat = time * (2 + intensity * 3);
    const w = knot.clientWidth,
      h = knot.clientHeight,
      scale = Math.min(devicePixelRatio, 2);
    if (canvas.width !== Math.round(w * scale) || canvas.height !== Math.round(h * scale)) {
      canvas.width = Math.round(w * scale);
      canvas.height = Math.round(h * scale);
      ctx.setTransform(scale, 0, 0, scale, 0, 0);
    }
    ctx.clearRect(0, 0, w, h);
    const age = fragment ? time - fragment.start : Infinity;
    const reveal = Math.min(1, age / 0.45, Math.max(0, (4.8 - age) / 0.65));
    const open = reveal * reveal * (3 - 2 * reveal);
    const center = w / 2 - open * Math.min(w * 0.25, 102);
    const left = center + Math.min(w * 0.2, 86);
    const side = Math.min(h * 0.66, w * 0.32) * (1 + 0.025 * Math.sin(time)) * (shape === "logo" ? 1 : 1 - open * 0.58);
    for (let face = 0; face < inks.length; face++) {
      ctx.fillStyle = scatter > 0.12 || visual.failed ? "#bc6a12" : inks[face];
      for (let i = face; i < grains.length; i += inks.length) {
        const g = grains[i];
        const delay = motion === "assemble" ? (i % nodes) / nodes : g.u;
        const p = Math.min(1, Math.max(0, (elapsed - delay * 0.32) / 0.85));
        const blend = p * p * (3 - 2 * p);
        g.x = g.fromX + (g.toX - g.fromX) * blend;
        g.y = g.fromY + (g.toY - g.fromY) * blend;
        const pulse = motion === "pulse" ? Math.sin(beat - (i % nodes) * 0.8) : 0;
        const flow = motion === "flow" ? Math.sin(beat - g.x * 4) : 0;
        const glow = motion === "connect" ? Math.cos(beat - g.x * 4 - g.y * 3) : pulse + flow;
        const t = (g.phase / (2 * Math.PI) + time * g.speed) % 1;
        const drift = Math.max(0, 1 - t * (motion === "assemble" ? 3 : 6)) ** 2;
        const edge = (i % 2 ? -1 : 1) * w * 0.49;
        // Keep the agent's silhouette. Scan across reads, ripple out from commands and pull edits inward.
        const impulse = wave * h * 0.6;
        const dx = tool === "Read" ? 0.55 : tool === "Bash" ? g.x : tool ? -g.x : Math.sin(g.phase);
        const x = g.x * side + drift * edge + impulse * dx + scatter * Math.sin(g.phase) * h * 1.2;
        const y =
          g.y * side +
          drift * h * 0.22 * Math.sin(12 * t + time + face * 2) +
          flow * intensity * 0.055 * h +
          (wave * 0.2 + scatter * 0.4 + 0.006) * h * Math.cos(g.phase + time);
        const px = center + x;
        const fade = Math.min(1, Math.max(0, (px - left + 12) / 12));
        ctx.globalAlpha = Math.min(1, t * 12, (1 - t) * 10) * (0.82 + 0.17 * glow * intensity) * (1 - open * fade);
        const size = g.size * (1 + 0.55 * glow * intensity);
        ctx.fillRect(px, h / 2 + y, size, size);
      }
    }
    if (!open) return;

    const size = Math.min(15, w / 25, h / 8);
    ctx.font = `500 ${size}px ${getComputedStyle(knot).getPropertyValue("--noora-font-code")}`;
    let remaining = Math.floor(Math.max(0, age - 0.25) * 24);
    ctx.globalAlpha = open;
    for (const [index, line] of fragment.lines.entries()) {
      const y = h / 2 + (index - (fragment.lines.length - 1) / 2) * size * 1.4 + size * 0.35;
      const typed = line.slice(0, remaining);
      ctx.fillStyle = line.startsWith(" ") ? "#244333" : "#187328";
      ctx.fillText(typed, left, y);
      remaining -= line.length + 1;
      if (remaining < 0 || index === fragment.lines.length - 1) {
        ctx.fillStyle = "#43a047";
        if (remaining < 0 || age % 0.9 < 0.5)
          ctx.fillRect(left + ctx.measureText(typed).width + 2, y - size, 2, size + 2);
        break;
      }
    }
  };
}

export class Journey {
  static mount(root) {
    if (!journeys.has(root)) journeys.set(root, new Journey(root));
    return journeys.get(root);
  }

  constructor(root) {
    this.root = root;
    this.toggle = root.querySelector("[data-motion-toggle]");
    const canvas = root.querySelector("canvas");
    this.field = renderer(canvas);
    if (!this.field) canvas.classList.add("still");
    this.motion = matchMedia("(prefers-reduced-motion: reduce)");
    this.paused = this.motion.matches || sessionStorage.getItem("bazel-paused") === "true";
    this.cursor = [0, 0];
    this.goal = [0, 0];
    this.time = 0;
    this.wave = 0;
    this.knot = root.querySelector(".particle-knot");
    if (this.knot) this.drawTask = taskParticles(this.knot);
    this.index = this.target = Math.max(0, scenes.indexOf(root.dataset.scene));
    this.step = root.dataset.step;
    this.events = new AbortController();
    const options = { signal: this.events.signal };
    this.toggle.addEventListener(
      "click",
      () => {
        this.paused = !this.paused;
        sessionStorage.setItem("bazel-paused", String(this.paused));
        this.update();
      },
      options,
    );
    this.motion.addEventListener(
      "change",
      () => {
        this.paused = this.motion.matches;
        this.update();
      },
      options,
    );
    document.addEventListener("visibilitychange", () => this.schedule(), options);
    const gather = (event) => {
      const control = event.target.closest(".noora-button,.text-button,input:not([type=checkbox]),select,summary");
      if (!control || this.paused || control.contains(event.relatedTarget)) return;
      const box = control.getBoundingClientRect();
      const line = control.matches("input,select");
      for (let i = 0; i < 48; i++) {
        const dot = document.createElement("i");
        dot.className = "grain";
        const side = i % 2 ? 1 : -1;
        const t = Math.random();
        const x = box.left + box.width * (line ? t : (1 + side) / 2);
        const y = line ? box.bottom : box.top + box.height * t;
        root.querySelector(".particle-surface").append(dot);
        const flight = dot.animate(
          [
            { transform: `translate(${x + side * (50 + 120 * t)}px,${y + 60 * Math.sin(i)}px)`, opacity: 0 },
            { opacity: 0.9, offset: 0.55 },
            { transform: `translate(${x}px,${y}px)`, opacity: 0 },
          ],
          { duration: 550 + 350 * Math.random(), easing: "ease-out" },
        );
        flight.onfinish = flight.oncancel = () => dot.remove();
      }
    };
    root.addEventListener("pointerover", gather, options);
    root.addEventListener("focusin", gather, options);
    root.addEventListener(
      "pointermove",
      (e) => {
        this.goal = [(2 * e.clientX) / innerWidth - 1, 1 - (2 * e.clientY) / innerHeight];
      },
      options,
    );
    root.addEventListener(
      "pointerleave",
      () => {
        this.goal = [0, 0];
      },
      options,
    );
    this.observer = new ResizeObserver(() => {
      this.field?.resize();
      this.draw(0);
    });
    this.observer.observe(canvas);
    this.update();
    this.enter(1);
  }

  enter(direction) {
    if (this.paused) return;
    const pieces = this.root.querySelectorAll(
      "h1,.eyebrow,.intro,.setup-panels > li:not([hidden]) > :not(form),fieldset:not([hidden]) > label,.review-summary,#zero-to-bazel-consent > :not(.actions),.actions > *, .journey-panel > .noora-button, .landing-details, #zero-to-bazel-runs",
    );
    let i = 0;
    for (const piece of pieces) {
      if (!piece.getClientRects().length || piece.closest("[hidden]")) continue;
      piece.animate(
        [
          {
            opacity: 0,
            transform: `perspective(700px) translate3d(${direction * 36}px,22px,-90px) rotateY(${direction * 9}deg)`,
            filter: "blur(7px)",
          },
          { opacity: 1, transform: "none", filter: "blur(0)" },
        ],
        { duration: 680, delay: Math.min(i++, 6) * 55, fill: "backwards", easing: "cubic-bezier(.16,1,.3,1)" },
      );
    }
  }

  update() {
    const next = Math.max(0, scenes.indexOf(this.root.dataset.scene));
    if (this.knot) {
      const heading = this.root.querySelector("h1");
      const task = heading.textContent.trim();
      const call = this.knot.dataset.call;
      const scene = this.root.dataset.scene;
      const tool = scene === "migrate" && this.knot.dataset.tool;
      const fallback = { Read: "directory_tree", Bash: "blocks", Write: "code", Edit: "code" }[tool];
      const key = this.knot.dataset.visual || fallback || scene;
      if (key !== this.visualKey) {
        const [shape, motion] = illustrations[scene] || ["logo", "assemble"];
        this.visual =
          scene === "migrate" && this.knot.dataset.visual
            ? JSON.parse(key)
            : { shape: fallback || shape, motion, nodes: 15, intensity: 0.65, failed: scene === "failed" };
        if (this.visualKey && !this.paused) this.wave = this.visual.intensity;
        this.visualKey = key;
      }
      if (!this.paused && this.task && task !== this.task) {
        this.wave = 1;
        for (const item of this.root.querySelectorAll(".task-trail li,h1")) {
          item.animate(
            [
              { opacity: 0, transform: "translateY(32px) scale(.88)", filter: "blur(6px)" },
              { opacity: 1, transform: "translateY(0)", filter: "blur(0)" },
            ],
            { duration: 720, easing: "cubic-bezier(.2,.8,.2,1)" },
          );
        }
      } else if (!this.paused && call && call !== this.call) {
        this.wave = 0.45;
      }
      if (this.paused || !call || task !== this.task) this.fragment = null;
      if (!this.paused && call !== this.call && this.knot.dataset.fragment) {
        this.fragment = { start: this.time, lines: this.knot.dataset.fragment.split("\n") };
      }
      this.tool = call !== this.call ? tool : null;
      this.task = task;
      this.call = call;
    }
    if (this.step !== this.root.dataset.step) {
      this.step = this.root.dataset.step;
      this.root.querySelector("h1")?.focus({ preventScroll: true });
      window.scrollTo({ top: 0, behavior: "instant" });
      this.enter(Math.sign(next - this.target));
    }
    this.target = next;
    this.root.dataset.motionPaused = String(this.paused);
    this.toggle.title = this.paused ? "Resume motion" : "Pause motion";
    this.toggle.setAttribute("aria-label", this.toggle.title);
    if (this.paused) {
      this.wave = 0;
      this.index = next;
      this.root
        .getAnimations({ subtree: true })
        .filter((a) => a instanceof Animation && !a.animationName)
        .forEach((a) => a.cancel());
      this.draw(0);
    }
    this.schedule();
  }

  draw(dt) {
    this.time += dt;
    this.index += (this.target - this.index) * (1 - Math.exp(-dt * 3.8));
    this.cursor.forEach((x, i) => {
      this.cursor[i] += (this.goal[i] - x) * (1 - Math.exp(-dt * 6));
    });
    this.wave *= Math.exp(-dt * 4);
    this.drawTask?.(this.time, this.wave, this.fragment, this.visual, this.paused, this.tool);
    const rhythm =
      this.visual && !this.paused
        ? this.visual.intensity * Math.sin(this.time * (this.visual.motion === "pulse" ? 3 : 1.3)) * 0.14
        : 0;
    this.field?.draw(
      this.time,
      this.index,
      Math.tanh(this.target - this.index) + this.wave * 0.6 + rhythm,
      this.cursor,
    );
  }

  schedule() {
    cancelAnimationFrame(this.frame);
    if (this.paused || document.hidden || (!this.field && !this.drawTask)) return;
    let last = performance.now();
    const tick = (now) => {
      this.draw(Math.min(0.08, (now - last) / 1000));
      last = now;
      this.frame = requestAnimationFrame(tick);
    };
    this.frame = requestAnimationFrame(tick);
  }

  destroy() {
    journeys.delete(this.root);
    cancelAnimationFrame(this.frame);
    this.events.abort();
    this.observer.disconnect();
    this.field?.destroy();
  }
}

export const BazelJourney = {
  mounted() {
    this.journey = Journey.mount(this.el);
  },
  updated() {
    this.journey.update();
  },
  destroyed() {
    this.journey.destroy();
  },
};
