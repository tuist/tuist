// The simulator page's activity timeline. Beside the device, it shows the
// newest entries that fit above the device card's bottom edge, whole, and a
// "Show more" button reveals the rest it loaded; once all of them show, the
// button asks the server for older ones. Stacked under the device on narrow
// screens, it starts with a fixed number of entries.
const STACKED_ENTRIES = 8;
const MIN_ENTRIES = 3;

export default {
  mounted() {
    this.expanded = false;
    this.page = this.el.closest("#simulator");
    this.card = this.el.closest("#simulator-activity-card");
    this.button = this.card.querySelector('[data-part="activity-show-more"]');
    this.onShowMore = () => {
      if (!this.expanded && this.clipped().length > 0) {
        this.expanded = true;
        this.fit();
      } else if (this.el.dataset.hasMore === "true") {
        this.expanded = true;
        this.pushEvent("show_more_activity", {});
      }
    };
    this.button.addEventListener("click", this.onShowMore);
    // The device card changes height once the stream shows the device.
    this.resizeObserver = new ResizeObserver(() => this.fit());
    const deviceCard = this.page.querySelector("#simulator-card");
    if (deviceCard) this.resizeObserver.observe(deviceCard);
    this.fit();
  },

  updated() {
    this.fit();
  },

  destroyed() {
    this.resizeObserver?.disconnect();
    this.button?.removeEventListener("click", this.onShowMore);
  },

  entries() {
    return [...this.el.querySelectorAll('[data-part="activity-item"]')];
  },

  clipped() {
    return this.entries().filter((entry) => entry.dataset.clipped === "true");
  },

  fit() {
    const entries = this.entries();
    entries.forEach((entry) => delete entry.dataset.clipped);
    this.button.hidden = entries.length === 0;

    if (!this.expanded) {
      const workspace = this.page.querySelector('[data-part="workspace"]');
      const deviceCard = this.page.querySelector("#simulator-card");
      const beside = workspace && getComputedStyle(workspace).gridTemplateColumns.split(" ").length > 1;

      if (!beside || !deviceCard || workspace.hidden) {
        entries.slice(STACKED_ENTRIES).forEach((entry) => (entry.dataset.clipped = "true"));
      } else {
        // Drop the oldest shown entry until the card ends where the device does.
        const bottom = deviceCard.getBoundingClientRect().bottom;
        let shown = entries.length;
        while (shown > MIN_ENTRIES && this.card.getBoundingClientRect().bottom > bottom) {
          entries[--shown].dataset.clipped = "true";
        }
      }
    }

    if (this.clipped().length === 0 && this.el.dataset.hasMore !== "true") this.button.hidden = true;
  },
};
