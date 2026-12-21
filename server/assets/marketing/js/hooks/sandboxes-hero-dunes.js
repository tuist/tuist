import { onThemeChange } from "../lib/theme.js";
import { whenInView } from "../lib/in-view.js";

// The four silhouettes stay fixed, as in the launch artwork.
const LAYERS = [
  {
    crest: (u) => 0.36 - 0.08 * Math.sin(Math.PI * (u * 0.9 + 0.05)),
    scale: 0.55,
    radius: 0.75,
    count: 600,
  },
  {
    crest: (u) => 0.6 - 0.19 * u + 0.015 * Math.sin(u * 7),
    scale: 0.72,
    radius: 1.05,
    count: 820,
  },
  {
    crest: (u) => 0.688 + 0.028 * Math.sin(10 * u - 0.7) - 0.095 * smooth(0.83, 1.08, u),
    scale: 0.87,
    radius: 1.35,
    count: 1080,
  },
  {
    crest: (u) => 0.86 + 0.1 * Math.exp(-(((u - 0.62) / 0.17) ** 2)) - 0.08 * smooth(0.74, 1, u),
    scale: 1,
    radius: 1.8,
    count: 1120,
  },
];

const TONES = [
  "--marketing-illustration-neutral-4",
  "--marketing-illustration-neutral-5",
  "--marketing-illustration-neutral-6",
  "--marketing-illustration-neutral-7",
];

// The grain counts and sizes suit a canvas this wide. Narrower canvases get
// finer, fewer grains, so the ridges stay thin instead of clumping.
const FULL_WIDTH = 1200;
const FINEST_GRAIN = 0.65;

// The page-load intro, in seconds: the dunes rise together, the wind lifts
// grains off the crests, then the box emerges from behind the dunes.
const INTRO = { dune: 1.4, windAt: 1.1, wind: 1.6, boxAt: 2.3, box: 1.1 };

// Eases 0 → 1 over `duration` seconds from `start`.
function reveal(t, start, duration) {
  const x = Math.min(1, Math.max(0, (t - start) / duration));
  return 1 - (1 - x) ** 3;
}

function smooth(a, b, x) {
  const t = Math.min(1, Math.max(0, (x - a) / (b - a)));
  return t * t * (3 - 2 * t);
}

function mulberry32(seed) {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

function resolveTokenColor(host, name) {
  const probe = document.createElement("span");
  probe.style.position = "absolute";
  probe.style.color = `var(${name})`;
  host.appendChild(probe);
  const color = getComputedStyle(probe).color;
  probe.remove();
  return color;
}

export const SandboxesHeroDunes = {
  mounted() {
    this.canvas = this.el.querySelector("canvas");
    this.ctx = this.canvas.getContext("2d");
    this.dunes = document.createElement("canvas");
    this.isHero = this.el.dataset.illustration === "hero";
    this.t = this.isHero ? 0 : INTRO.boxAt + INTRO.box;
    this.motion = window.matchMedia("(prefers-reduced-motion: reduce)");

    this.logos = this.canvas.querySelectorAll("img");
    this.refreshArtwork = () => {
      this.tones = TONES.map((name) => resolveTokenColor(this.el, name));
      this.accent = resolveTokenColor(this.el, "--noora-purple-400");
      this.boxFill = resolveTokenColor(this.el, "--noora-surface-background-primary");
      if (!this.isHero) {
        this.openBox = this.paintOpenBox();
        this.tiles = Array.from(this.logos, (logo, i) => this.paintTile(logo, i));
      }
      if (this.w) this.paintDunes();
    };
    this.refreshArtwork();
    for (const logo of this.logos) logo.addEventListener("load", this.refreshArtwork);
    this.offThemeChange = onThemeChange(this.refreshArtwork);

    let last;
    const tick = (now) => {
      this.update(Math.min((now - last) / 1000, 0.05));
      last = now;
      this.render();
      this.raf = requestAnimationFrame(tick);
    };
    this.syncMotion = () => {
      cancelAnimationFrame(this.raf);
      if (!this.visible || !this.w) return;
      if (this.motion.matches) {
        this.render();
      } else {
        last = performance.now();
        this.raf = requestAnimationFrame(tick);
      }
    };
    this.motion.addEventListener("change", this.syncMotion);
    this.observer = new ResizeObserver(() => {
      const { clientWidth: w, clientHeight: h } = this.canvas;
      if (this.w === w && this.h === h) return;
      this.w = w;
      this.h = h;
      if (w && h) {
        const dpr = Math.min(window.devicePixelRatio, 2);
        this.canvas.width = w * dpr;
        this.canvas.height = h * dpr;
        this.ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
        this.layout();
        this.paintDunes();
      }
      this.syncMotion();
    });
    this.observer.observe(this.canvas);
    this.stopInView = whenInView(this.canvas, {
      enter: () => {
        this.visible = true;
        this.syncMotion();
      },
      leave: () => {
        this.visible = false;
        this.syncMotion();
      },
    });
  },

  destroyed() {
    this.stopInView();
    this.offThemeChange();
    for (const logo of this.logos) logo.removeEventListener("load", this.refreshArtwork);
    this.motion.removeEventListener("change", this.syncMotion);
    this.observer.disconnect();
    cancelAnimationFrame(this.raf);
  },

  layout() {
    const { w, h } = this;
    const rand = mulberry32(0x5a4d);
    if (this.isHero) {
      this.box = { left: w * 0.54, right: w * 0.86, top: h * 0.47, base: h * 0.745, dx: w * 0.017, dy: h * 0.03 };
    } else {
      const scale = Math.min(w / 560, h / 440);
      // Keep the base below the ridge even when the side flaps limit the width.
      const rim = Math.max(h * 0.46, h * 0.72 - 144 * scale);
      this.box = { rim, scale };
    }
    this.grains = [];
    this.air = [];
    const fill = Math.min(1, w / FULL_WIDTH);
    const grain = Math.max(FINEST_GRAIN, Math.sqrt(fill));
    LAYERS.forEach(({ count, radius, scale, crest }, layer) => {
      // Finer grains cover less of the ridge each, so they thin out less than the width does.
      for (let i = 0; i < (count * fill) / grain; i++) {
        const size = rand();
        const x = rand() * w;
        const face = rand() < 0.17;
        const depth = face ? 7 + 92 * rand() ** 2 : Math.min(10, -Math.log(1 - rand()) * 3);
        this.grains.push({
          layer,
          x,
          y: h * crest(x / w) + depth * scale * grain,
          r: radius * grain * (0.58 + size * 0.84),
          tone: Math.max(0, layer - (rand() < 0.38 ? 1 : 0)),
          purple: rand() < 0.1,
        });
      }
      // Most windborne sand skims the ridge, with a few finer grains higher up.
      for (let i = 0; i < w / 28; i++) {
        const height = rand() ** 2;
        this.air.push({
          layer,
          x: rand() * w,
          height: (9 + height * 84) * scale,
          phase: rand() * 2 * Math.PI,
          r: radius * grain * (0.65 + rand() * 0.35 - height * 0.25),
          tone: layer,
          purple: rand() < 0.1,
          speed: (95 + height * 65 + rand() * 65) * scale,
        });
      }
    });
    this.behind = this.air.filter((g) => g.layer < 2);
    this.inFront = this.air.filter((g) => g.layer >= 2);
    this.update(0);
  },

  // Reduced motion skips the intro and shows the finished scene.
  progress(start, duration) {
    return this.motion?.matches ? 1 : reveal(this.t, start, duration);
  },

  update(dt) {
    this.t += dt;
    // As the wind picks up, grains lift off the crest and gather speed.
    const wind = this.progress(INTRO.windAt, INTRO.wind);
    for (const g of this.air) {
      const { scale, crest } = LAYERS[g.layer];
      const gust = Math.sin(g.x / (115 * scale) - this.t * 2.6);
      g.x += g.speed * (0.3 + 0.7 * wind) * (1 + 0.22 * gust) * dt;
      if (g.x > this.w + g.r) g.x -= this.w + 2 * g.r;
      const drift = Math.sin(g.phase + this.t * 1.6 + gust);
      g.y = this.h * crest(g.x / this.w) - wind * (g.height + scale * (6 * gust + 5 * drift));
    }
  },

  paintDunes() {
    this.dunes.width = this.canvas.width;
    this.dunes.height = this.canvas.height;
    const ctx = this.dunes.getContext("2d");
    ctx.setTransform(this.ctx.getTransform());
    this.drawSand(ctx, this.grains);
    // Both boxes are tucked behind the same foreground ridge.
    this.ridge = new Path2D();
    this.ridge.moveTo(0, 0);
    this.ridge.lineTo(this.w, 0);
    for (let x = this.w; x >= -1; x -= 2) {
      this.ridge.lineTo(x, this.h * LAYERS[2].crest(x / this.w) - 1.5);
    }
    this.render();
  },

  render() {
    const { ctx } = this;
    ctx.clearRect(0, 0, this.w, this.h);
    const dunes = this.progress(0, INTRO.dune);
    if (dunes) {
      ctx.globalAlpha = dunes;
      ctx.drawImage(this.dunes, 0, (1 - dunes) * 16, this.w, this.h);
    }
    const wind = this.motion.matches ? 0 : this.progress(INTRO.windAt, INTRO.wind);
    ctx.globalAlpha = wind;
    if (wind) this.drawSand(ctx, this.behind);
    ctx.save();
    ctx.clip(this.ridge);
    ctx.globalAlpha = 1;
    if (this.isHero) {
      this.drawHeroBox(this.progress(INTRO.boxAt, INTRO.box));
    } else {
      const { rim, scale } = this.box;
      ctx.translate(this.w / 2, rim);
      ctx.scale(scale, scale);
      ctx.drawImage(this.openBox, -260, -116, 520, 260);
      this.tiles.forEach((tile, i) => {
        const side = i === 0 ? -1 : 1;
        const drift = this.motion.matches ? 0 : 5 * Math.sin(this.t * 1.6 + i * 2);
        ctx.drawImage(tile, side * 58 - 54, -160 + drift, 108, 108);
      });
    }
    ctx.restore();
    if (wind) this.drawSand(ctx, this.inFront);
    ctx.globalAlpha = 1;
  },

  drawSand(ctx, grains) {
    const batches = new Map();
    for (const g of grains) {
      const color = g.purple ? this.accent : this.tones[g.tone];
      let path = batches.get(color);
      if (!path) batches.set(color, (path = new Path2D()));
      path.moveTo(g.x + g.r, g.y);
      path.arc(g.x, g.y, g.r, 0, Math.PI * 2);
    }
    for (const [color, path] of batches) {
      ctx.fillStyle = color;
      ctx.fill(path);
    }
  },

  paintTile(logo, index) {
    const canvas = document.createElement("canvas");
    canvas.width = canvas.height = 216;
    const ctx = canvas.getContext("2d");
    ctx.scale(2, 2);
    ctx.translate(54, 54);
    ctx.rotate(index === 0 ? -0.09 : 0.09);
    if (logo.naturalWidth) {
      // The Apple logo asset includes extra space around the silhouette.
      if (index === 0) ctx.drawImage(logo, -47, -31, 94, 68);
      else ctx.drawImage(logo, -26, -26, 52, 52);
      ctx.globalCompositeOperation = "source-in";
      ctx.fillStyle = resolveTokenColor(this.el, "--noora-surface-label-tertiary");
      ctx.fillRect(-48, -48, 96, 96);
    }
    ctx.globalCompositeOperation = "destination-over";
    ctx.roundRect(-47, -47, 94, 94, 16);
    ctx.strokeStyle = this.tones[1];
    ctx.lineWidth = 1.25;
    ctx.stroke();
    ctx.fillStyle = this.boxFill;
    ctx.fill();
    return canvas;
  },

  paintOpenBox() {
    const canvas = document.createElement("canvas");
    canvas.width = 1040;
    canvas.height = 520;
    const ctx = canvas.getContext("2d");
    ctx.scale(2, 2);
    ctx.translate(260, 116);
    ctx.fillStyle = this.boxFill;
    ctx.strokeStyle = this.tones[1];
    ctx.lineWidth = 1.25;
    ctx.lineJoin = "round";
    const panel = (path) => {
      const shape = new Path2D(path);
      ctx.fill(shape);
      ctx.stroke(shape);
    };
    panel("M-128 -32 H128 V0 H-128 Z");
    for (const side of [-1, 1]) {
      ctx.save();
      ctx.scale(side, 1);
      panel("M128 -32 V0 H164 Z");
      panel("M164 0 L128 -32 L188 -99 L254 -102 Z");
      ctx.restore();
    }
    panel("M-178 44 H178 V144 H-178 Z");
    panel("M-164 0 H164 L200 50 Q203 54 198 54 H-198 Q-203 54 -200 50 Z");
    return canvas;
  },

  drawHeroBox(shown) {
    if (!shown) return;
    const { ctx, box } = this;
    const { left, right, dx, dy } = box;
    const rise = (1 - shown) * (box.base - box.top) * 0.35;
    const top = box.top + rise;
    const base = box.base + rise;
    ctx.globalAlpha = shown;
    ctx.lineJoin = "round";
    ctx.fillStyle = this.boxFill;
    ctx.strokeStyle = this.tones[1];
    ctx.lineWidth = 1.2;
    ctx.beginPath();
    ctx.moveTo(left, top);
    ctx.lineTo(left + dx, top - dy);
    ctx.lineTo(right + dx, top - dy);
    ctx.lineTo(right + dx, base - dy);
    ctx.lineTo(right, base);
    ctx.lineTo(left, base);
    ctx.closePath();
    ctx.fill();
    ctx.stroke();
    ctx.beginPath();
    ctx.moveTo(right, top);
    ctx.lineTo(right + dx, top - dy);
    ctx.stroke();
    ctx.strokeStyle = this.tones[3];
    ctx.lineWidth = 1.5;
    ctx.strokeRect(left, top, right - left, base - top);
  },
};
