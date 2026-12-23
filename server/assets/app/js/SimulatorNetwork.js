// The simulator page's Network card. Its waterfall focuses like the build
// timeline's: dragging across it previews the window with its length, and
// letting go asks the server to zoom the waterfall and the list to it. Home
// or a double-click goes back to the whole capture. Hovering near an activity
// line names it beside the time, so names of close ones can't overlap. Hovering
// a request in the list picks out its bar. A HAR export the server prepared
// downloads without leaving the page.
import { bindDragFocus } from "./BuildTimelineFocus.mjs";
import { cursorTimeLabel, timeLabel } from "./BuildTimelineModel.mjs";

// How close, in pixels, the pointer has to be to an activity line to name it.
const MARK_REACH = 6;

export default {
  mounted() {
    this.bindWaterfall();
    this.el.addEventListener("pointerover", () => this.highlight());
    this.el.addEventListener("pointerleave", () => this.highlight());

    this.handleEvent("simulator-network-download", ({ url }) => {
      // The URL answers with Content-Disposition: attachment, so the page stays.
      const link = document.createElement("a");
      link.href = url;
      link.rel = "noopener";
      document.body.appendChild(link);
      link.click();
      link.remove();
    });
  },

  updated() {
    this.bindWaterfall();
    // A patch drops the attributes, which the server doesn't render.
    this.highlight();
  },

  destroyed() {
    this.abort?.abort();
  },

  highlight() {
    const lanes = this.el.querySelector('[data-part="net-wf-lanes"]');
    if (!lanes) return;
    const id = this.el.querySelector('[data-part="net-row"]:hover')?.getAttribute("phx-value-id");
    const bar = id && lanes.querySelector(`[data-request="${CSS.escape(id)}"]`);
    lanes.querySelector("[data-highlighted]")?.removeAttribute("data-highlighted");
    lanes.toggleAttribute("data-highlighting", !!bar);
    bar?.setAttribute("data-highlighted", "");
  },

  // The waterfall comes and goes with the requests, so bind whichever is there.
  bindWaterfall() {
    const waterfall = this.el.querySelector('[data-part="net-waterfall"]');
    if (waterfall === this.waterfall) return;
    this.abort?.abort();
    this.waterfall = waterfall;
    if (!waterfall) return;
    this.abort = new AbortController();
    const signal = this.abort.signal;
    const part = (name) => waterfall.querySelector(`[data-part="${name}"]`);
    const window = () => {
      const from = Number(waterfall.dataset.from);
      return { origin: Number(waterfall.dataset.origin), start: from, span: Number(waterfall.dataset.to) - from };
    };
    const reset = () => this.pushEvent("network_range_clear", {});
    let focusing = false;

    bindDragFocus(waterfall, {
      signal,
      geometry: () => {
        const rect = waterfall.getBoundingClientRect();
        return { ...window(), left: rect.left, width: rect.width };
      },
      preview: (range) => {
        focusing = !!range;
        const selection = part("net-wf-selection");
        selection.hidden = !range;
        if (range) {
          part("net-wf-cursor").hidden = true;
          selection.style.left = `${range.left * 100}%`;
          selection.style.width = `${range.width * 100}%`;
          part("net-wf-duration").textContent = timeLabel(range.span);
        }
      },
      focus: (range) =>
        this.pushEvent("network_range", {
          from: Math.floor(range.start),
          to: Math.ceil(range.start + range.span),
        }),
    });

    const nearestMark = (x, width) => {
      let nearest = null;
      let reach = MARK_REACH;
      for (const mark of waterfall.querySelectorAll('[data-part="net-wf-mark"]')) {
        const distance = Math.abs((Number(mark.dataset.left) / 100) * width - x);
        if (distance <= reach) [nearest, reach] = [mark, distance];
      }
      return nearest;
    };

    const hideCursor = () => (part("net-wf-cursor").hidden = true);
    waterfall.addEventListener(
      "pointermove",
      (event) => {
        if (focusing) return;
        const rect = waterfall.getBoundingClientRect();
        const fraction = Math.max(0, Math.min(1, (event.clientX - rect.left) / rect.width));
        const { origin, start, span } = window();
        const label = part("net-wf-cursor-time");
        part("net-wf-cursor").hidden = false;
        part("net-wf-cursor-line").style.left = `${fraction * 100}%`;
        const x = fraction * rect.width;
        const time = cursorTimeLabel(start - origin + fraction * span);
        const mark = nearestMark(x, rect.width);
        label.textContent = mark ? `${time} · ${mark.dataset.label}` : time;
        label.style.left = `${Math.max(0, Math.min(rect.width - label.offsetWidth, x - label.offsetWidth / 2))}px`;
      },
      { signal },
    );
    waterfall.addEventListener("pointerleave", hideCursor, { signal });
    waterfall.addEventListener("dblclick", reset, { signal });
    waterfall.addEventListener(
      "keydown",
      (event) => {
        if (event.key !== "Home") return;
        event.preventDefault();
        reset();
      },
      { signal },
    );
  },
};
