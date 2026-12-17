/*
 * Tuist Wrapped: the playground (`/wrapped?playground`).
 *
 * A panel of sliders over the world's live presets, loaded only when asked
 * for. It edits the same values production reads (see presets.js): rendering
 * values apply on the next frame, a place's generator parameters rebuild its
 * point cloud, and "Copy presets" puts the result on the clipboard as the
 * RENDER and PLACES objects to paste back into presets.js.
 */

import { copyTextToClipboard } from "../../../shared/js/clipboard.js";
import { CONTROLS } from "./presets.js";

function read(object, path) {
  return path.split(".").reduce((value, key) => value[key], object);
}

function write(object, path, value) {
  const keys = path.split(".");
  const last = keys.pop();
  keys.reduce((target, key) => target[key], object)[last] = value;
}

export function mountPlayground(world) {
  const panel = document.createElement("aside");
  panel.id = "wrapped-playground";
  panel.setAttribute("aria-label", "Playground");

  const rebuilds = new Map();
  const group = (name, target, onChange) => {
    const details = document.createElement("details");
    details.open = name === "render";
    const summary = document.createElement("summary");
    summary.textContent = name;
    details.append(summary);
    for (const [path, min, max, step] of CONTROLS[name]) {
      const label = document.createElement("label");
      const caption = document.createElement("span");
      caption.textContent = path.replace(/^params\./, "");
      const input = document.createElement("input");
      Object.assign(input, { type: "range", min, max, step, value: read(target, path) });
      const output = document.createElement("output");
      output.textContent = input.value;
      input.addEventListener("input", () => {
        write(target, path, Number(input.value));
        output.textContent = input.value;
        onChange(path);
      });
      label.append(caption, input, output);
      details.append(label);
    }
    panel.append(details);
  };

  group("render", world.render, () => world.version++);
  for (const name of Object.keys(world.places)) {
    if (!CONTROLS[name]) continue;
    group(name, world.places[name], (path) => {
      world.version++;
      if (!path.startsWith("params.")) return;
      // Regenerating a cloud takes a moment, so wait for the slider to rest.
      clearTimeout(rebuilds.get(name));
      rebuilds.set(
        name,
        setTimeout(() => world.rebuild(name), 120),
      );
    });
  }

  const copy = document.createElement("button");
  copy.type = "button";
  copy.setAttribute("aria-live", "polite");
  copy.textContent = "Copy presets";
  copy.addEventListener("click", async () => {
    const text = `export const RENDER = ${JSON.stringify(world.render, null, 2)};\n\nexport const PLACES = ${JSON.stringify(world.places, null, 2)};\n`;
    try {
      await copyTextToClipboard(text);
      copy.textContent = "Copied";
    } catch {
      copy.textContent = "Couldn’t copy presets";
    }
    setTimeout(() => (copy.textContent = "Copy presets"), 1500);
  });
  panel.append(copy);

  world.el.append(panel);
  return () => {
    rebuilds.forEach((timer) => clearTimeout(timer));
    panel.remove();
  };
}
