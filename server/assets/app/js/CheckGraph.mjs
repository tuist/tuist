// Everything reachable from `start` over `links`, a Map of id to a Set of ids.
export function reachable(start, links) {
  const seen = new Set([start]);
  const queue = [start];
  for (const id of queue) {
    for (const next of links.get(id) ?? []) {
      if (!seen.has(next)) {
        seen.add(next);
        queue.push(next);
      }
    }
  }
  return seen;
}

function link(links, from, to) {
  if (!links.has(from)) links.set(from, new Set());
  links.get(from).add(to);
}

// The LiveView draws the graph. This highlights what the target under the
// pointer waits for and what waits for it, and keeps the running targets in
// view until the reader scrolls the graph themselves.
export default {
  mounted() {
    this.viewport = this.el.querySelector("[data-part='viewport']");
    this.following = true;
    for (const event of ["wheel", "pointerdown", "keydown"]) {
      this.viewport.addEventListener(event, () => (this.following = false), { passive: true });
    }
    this.el.addEventListener("pointerover", (event) => {
      this.highlight(event.target.closest("[data-part='node']")?.dataset.target);
    });
    this.el.addEventListener("pointerleave", () => this.highlight(undefined));
    this.reveal("instant");
  },

  // A patch drops attributes the server doesn't know about.
  updated() {
    if (this.target !== undefined) this.paint();
    if (this.selected() !== this.chosen) return this.reveal();
    if (this.following) this.reveal();
  },

  highlight(target) {
    if (target === this.target) return;
    this.target = target;
    this.paint();
  },

  paint() {
    const nodes = this.el.querySelectorAll("[data-part='node']");
    const edges = this.el.querySelectorAll("path[data-from]");
    const active = [...nodes].some((node) => node.dataset.target === this.target);
    this.el.toggleAttribute("data-highlighting", active);
    const before = new Map();
    const after = new Map();
    for (const { dataset } of edges) {
      link(before, dataset.to, dataset.from);
      link(after, dataset.from, dataset.to);
    }
    const upstream = active ? reachable(this.target, before) : new Set();
    const downstream = active ? reachable(this.target, after) : new Set();
    for (const node of nodes) {
      const id = node.dataset.target;
      node.toggleAttribute("data-related", upstream.has(id) || downstream.has(id));
    }
    for (const edge of edges) {
      const { from, to } = edge.dataset;
      const related = (upstream.has(from) && upstream.has(to)) || (downstream.has(from) && downstream.has(to));
      edge.toggleAttribute("data-related", related);
    }
  },

  selected() {
    return this.el.querySelector("[data-part='node'][data-selected]")?.id;
  },

  // A log opening next to the graph can cover the target it is of, so choosing
  // one brings it into view.
  reveal(behavior) {
    const all = [...this.el.querySelectorAll("[data-part='node']")];
    this.chosen = this.selected();
    const chosen = all.filter((node) => node.id === this.chosen);
    const failed = all.filter((node) => node.dataset.status === "failed");
    const running = all.filter((node) => node.dataset.status === "running");
    // Without either, the requested target, which everything leads to.
    const last = Math.max(...all.map((node) => node.offsetLeft));
    const nodes =
      [chosen, running, failed].find((some) => some.length > 0) ?? all.filter((node) => node.offsetLeft === last);
    if (nodes.length === 0) return;
    // The same targets again, as each second redraws how long they have run.
    const key = nodes.map((node) => node.id).join();
    if (key === this.revealed) return;
    this.revealed = key;

    const middle = (start, size) =>
      (Math.min(...nodes.map((node) => node[start])) + Math.max(...nodes.map((node) => node[start] + node[size]))) / 2;
    const reduced = window.matchMedia("(prefers-reduced-motion: reduce)").matches;
    this.viewport.scrollTo({
      left: middle("offsetLeft", "offsetWidth") - this.viewport.clientWidth / 2,
      top: middle("offsetTop", "offsetHeight") - this.viewport.clientHeight / 2,
      behavior: behavior ?? (reduced ? "instant" : "smooth"),
    });
  },
};
