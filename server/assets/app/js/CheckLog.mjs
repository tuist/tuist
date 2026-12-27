// Brings the log of a target the reader chose into view: it opens between the
// graph and the table, and either can be taller than the window. A log that
// opened by itself, because its target failed, doesn't move the page.
export default {
  mounted() {
    this.reveal();
  },

  updated() {
    this.reveal();
  },

  reveal() {
    const { chosen } = this.el.dataset;
    if (chosen === this.revealed) return;
    this.revealed = chosen;
    if (!chosen) return;
    const reduced = matchMedia("(prefers-reduced-motion: reduce)").matches;
    this.el.scrollIntoView({ block: "nearest", behavior: reduced ? "auto" : "smooth" });
  },
};
