// The simulator page's workspace: dragging the divider between the device and
// the panel (or its arrow keys) sets the panel's width, which the browser
// remembers for every simulator.
import { bindInspectorResize } from "./BuildTimelineResize.mjs";

const STORAGE_KEY = "tuist:simulator-panel-width";

const savedWidth = () => {
  try {
    return Number(localStorage.getItem(STORAGE_KEY)) || undefined;
  } catch {
    return undefined;
  }
};

const saveWidth = (width) => {
  try {
    localStorage.setItem(STORAGE_KEY, Math.round(width));
  } catch {
    // Without storage the width lasts until the page closes.
  }
};

export default {
  mounted() {
    this.abort = new AbortController();
    this.resize = bindInspectorResize(this.el.querySelector('[data-part="panel-divider"]'), {
      availableWidth: () => this.el.clientWidth,
      setWidth: (width) => this.el.style.setProperty("--simulator-panel-width", `${width}px`),
      // The Network card's header needs this much.
      minWidth: 320,
      // The device card's narrowest useful width and the gap beside it.
      reservedWidth: 400,
      defaultWidth: () => 380,
      initialWidth: savedWidth(),
      onResize: saveWidth,
      signal: this.abort.signal,
    });
    this.resizeObserver = new ResizeObserver(() => this.resize());
    this.resizeObserver.observe(this.el);
  },

  // A patch drops the width, which the server doesn't render.
  updated() {
    this.resize();
  },

  destroyed() {
    this.abort?.abort();
    this.resizeObserver?.disconnect();
  },
};
