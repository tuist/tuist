/*
 * Runners and Sandboxes pricing calculator. A platform (Noora button group)
 * and machine (a button group, or a Noora dropdown when there are many) set
 * the hourly rate, the hours slider sets the monthly running time, and the breakdown shows compute, the free minutes credited by their
 * value, and the estimated cost. The server renders the default estimate
 * and the rates in data-platforms, so the section reads fine before this
 * mounts.
 *
 * The figures are odometers (lib/digit-reel.js, as on the pricing page),
 * hidden from assistive tech beside a visually hidden plain-text copy.
 *
 * The hours slider is the tick scrubber from tuist/seed: a row of ticks with
 * a major tick every fifth and the value as one tall purple tick with its
 * label above. Ticks sit on damped springs, so a value change sends a small
 * bounce through the ticks beside it and the label springs into place. The
 * range input lies invisibly on top and stays the control, so keyboard,
 * touch, and screen readers still work. Reduced motion skips the springs.
 */
import { setReel } from "../lib/digit-reel.js";

const usd = new Intl.NumberFormat("en-US", { style: "currency", currency: "USD" });
const SPRING = { stiffness: 220, damping: 18 };
const BUBBLE = { stiffness: 320, damping: 30 };

// The free minutes are credited by their value, never past the compute
// they cover.
export function estimate({ hourly, hours, freeValue }) {
  const compute = hourly * hours;
  const credit = Math.min(compute, freeValue);
  return { compute, credit, total: compute - credit };
}

function step(spring, target, { stiffness, damping }, dt) {
  spring.v += (stiffness * (target - spring.y) - damping * spring.v) * dt;
  spring.y += spring.v * dt;
}

function tickSlider(input, bubble, reduced) {
  const body = input.parentElement;
  const [min, max] = [Number(input.min), Number(input.max)];
  const position = (value) => (value - min) / (max - min);
  const ticks = document.createElement("div");
  const stops = document.createElement("div");
  ticks.dataset.part = "ticks";
  stops.dataset.part = "stops";
  ticks.setAttribute("aria-hidden", "true");
  stops.setAttribute("aria-hidden", "true");
  for (const stop of input.dataset.stops.split(",").map(Number)) {
    const mark = document.createElement("span");
    mark.textContent = String(stop);
    mark.style.left = `${position(stop) * 100}%`;
    stops.append(mark);
  }
  input.after(ticks, stops);

  // About one tick per 8px, in runs of 25 so the major ticks land on the
  // stops below; rebuilt when the slider's width changes.
  let marks = [];
  let springs = [];
  const build = () => {
    const count = Math.max(2, Math.round(ticks.clientWidth / 8 / 25)) * 25 + 1;
    if (count === marks.length) return;
    marks = Array.from({ length: count }, (_, index) => {
      const mark = document.createElement("span");
      if (index % 5 === 0) mark.dataset.major = "";
      return mark;
    });
    springs = marks.map(() => ({ y: 0, v: 0 }));
    ticks.replaceChildren(...marks);
  };

  let selected = -1;
  let frame = 0;
  let last = 0;
  const label = { x: null, v: 0 };
  const labelTarget = () => {
    const tick = marks[selected];
    const half = bubble.offsetWidth / 2;
    return Math.min(Math.max(tick.offsetLeft + tick.offsetWidth / 2, half), body.clientWidth - half);
  };
  const tick = (now) => {
    const dt = Math.min((now - (last || now)) / 1000, 1 / 30) || 1 / 60;
    last = now;
    let moving = false;
    springs.forEach((spring, index) => {
      if (reduced.matches) Object.assign(spring, { y: 0, v: 0 });
      else for (let sub = 0; sub < 2; sub++) step(spring, 0, SPRING, dt / 2);
      if (Math.abs(spring.v) > 0.002 || Math.abs(spring.y) > 0.002) moving = true;
      marks[index].style.setProperty("--lift", spring.y.toFixed(3));
      marks[index].style.setProperty("--tone", Math.min(Math.max(spring.y, 0), 1).toFixed(3));
    });
    const target = labelTarget();
    if (label.x === null || reduced.matches) Object.assign(label, { x: target, v: 0 });
    else {
      const spring = { y: label.x, v: label.v };
      for (let sub = 0; sub < 2; sub++) step(spring, target, BUBBLE, dt / 2);
      Object.assign(label, { x: spring.y, v: spring.v });
      if (Math.abs(spring.v) > 0.05 || Math.abs(target - spring.y) > 0.1) moving = true;
    }
    bubble.style.left = `${label.x}px`;
    frame = moving ? requestAnimationFrame(tick) : 0;
    if (!frame) last = 0;
  };

  const paint = () => {
    const next = Math.round(position(input.valueAsNumber) * (marks.length - 1));
    // A value change sends a subtle bounce through the ticks beside it,
    // capped so a fast drag cannot stack it into a large wave.
    if (selected >= 0 && next !== selected && !reduced.matches) {
      springs.forEach((spring, index) => {
        spring.v = Math.min(spring.v + 4 * Math.exp(-(((index - next) / 2) ** 2)), 4);
      });
    }
    selected = next;
    marks.forEach((mark, index) => mark.toggleAttribute("data-selected", index === selected));
    setReel(bubble, String(input.valueAsNumber));
    if (!frame) frame = requestAnimationFrame(tick);
  };

  build();
  paint();
  const observer = new ResizeObserver(() => {
    build();
    selected = -1;
    paint();
  });
  observer.observe(ticks);
  return {
    paint,
    destroy: () => {
      observer.disconnect();
      cancelAnimationFrame(frame);
    },
  };
}

export const ComputePricing = {
  mounted() {
    this.platforms = JSON.parse(this.el.dataset.platforms);
    this.platform = this.platforms[0].id;
    // Each platform remembers its own machine across platform switches.
    this.machines = Object.fromEntries(this.platforms.map((p) => [p.id, p.default]));
    this.input = this.el.querySelector('input[type="range"]');
    // LiveView moves a Noora dropdown's label and items out of their portals
    // when a view joins, which these controller-rendered pages never do.
    for (const portal of this.el.querySelectorAll("template[data-phx-portal]")) {
      document.querySelector(portal.dataset.phxPortal)?.replaceChildren(portal.content);
    }

    this.figures = {};
    for (const field of ["compute", "credit", "total"]) {
      const out = this.el.querySelector(`[data-out="${field}"]`);
      const figure = document.createElement("span");
      const readout = document.createElement("span");
      figure.setAttribute("aria-hidden", "true");
      readout.className = "sr-only";
      out.replaceChildren(figure, readout);
      this.figures[field] = { figure, readout };
    }
    // The compute detail is a sentence around two figures. Only the figures
    // are reels, so the words stay ordinary text that can wrap.
    const sentence = document.createElement("span");
    sentence.setAttribute("aria-hidden", "true");
    this.detail = { readout: document.createElement("span") };
    this.detail.readout.className = "sr-only";
    for (const part of this.el.dataset.computeDetail.split(/\{(hours|rate)\}/)) {
      if (part !== "hours" && part !== "rate") sentence.append(part);
      else sentence.append((this.detail[part] = document.createElement("span")));
    }
    this.el.querySelector('[data-out="compute-detail"]').replaceChildren(sentence, this.detail.readout);

    const reduced = window.matchMedia("(prefers-reduced-motion: reduce)");
    this.slider = tickSlider(this.input, this.el.querySelector('[data-out="hours"]'), reduced);
    this.onInput = () => {
      this.slider.paint();
      this.render();
    };
    this.onClick = (event) => {
      const platform = event.target.closest("[data-platform-option]");
      const machine = event.target.closest("[data-machine-option]");
      if (platform) this.platform = platform.dataset.platformOption;
      else if (machine) this.machines[this.platform] = machine.dataset.machineOption;
      else return;
      this.render();
    };
    this.input.addEventListener("input", this.onInput);
    this.el.addEventListener("click", this.onClick);
    this.render();
  },

  render() {
    const platform = this.platforms.find((p) => p.id === this.platform);
    const machine = platform.machines.find((m) => m.id === this.machines[platform.id]);
    const hours = this.input.valueAsNumber;
    const { compute, credit, total } = estimate({ hourly: machine.hourly, hours, freeValue: platform.free_value });

    const press = (item, selected) => {
      item.toggleAttribute("data-selected", selected);
      item.setAttribute("aria-pressed", selected ? "true" : "false");
    };
    this.el
      .querySelectorAll("[data-platform-option]")
      .forEach((item) => press(item, item.dataset.platformOption === platform.id));
    this.el
      .querySelectorAll(`[data-platform="${platform.id}"] button[data-machine-option]`)
      .forEach((item) => press(item, item.dataset.machineOption === machine.id));
    // The dropdown shows the pick as its label and checks it in the list.
    const dropdown = this.el.querySelector(`[data-platform="${platform.id}"] .noora-dropdown`);
    const picked = dropdown?.querySelector(`[data-machine-option="${machine.id}"]`);
    if (picked && !picked.hasAttribute("data-selected")) {
      const previous = dropdown.querySelector("[data-machine-option][data-selected]");
      previous.removeAttribute("data-selected");
      picked.setAttribute("data-selected", "");
      picked.append(previous.querySelector('[data-part="check"]'));
      dropdown.querySelector(`#${dropdown.id}-label-target`).textContent = machine.label;
    }
    this.el
      .querySelectorAll("[data-platform]")
      .forEach((item) => item.toggleAttribute("data-active", item.dataset.platform === platform.id));

    this.el.querySelector('[data-out="spec"]').textContent = machine.spec;
    const rate = `$${machine.hourly.toFixed(3).replace(/0$/, "")}`;
    setReel(this.detail.hours, String(hours));
    setReel(this.detail.rate, rate);
    this.detail.readout.textContent = this.el.dataset.computeDetail
      .replace("{hours}", String(hours))
      .replace("{rate}", rate);
    for (const [field, text] of [
      ["compute", usd.format(compute)],
      ["credit", `${credit ? "−" : ""}${usd.format(credit)}`],
      ["total", usd.format(total)],
    ]) {
      setReel(this.figures[field].figure, text);
      this.figures[field].readout.textContent = text;
    }
  },

  destroyed() {
    this.slider?.destroy();
    this.input.removeEventListener("input", this.onInput);
    this.el.removeEventListener("click", this.onClick);
  },
};
