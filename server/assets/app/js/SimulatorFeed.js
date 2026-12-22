// The simulator page's activity timeline and network requests. Beside the
// device, a feed shows the newest entries that fit above the device card's
// bottom edge, whole, and a "Show more" button reveals the rest it loaded; once
// all of them show, the button sends the list's `data-more-event` for older
// ones. Stacked under the device on narrow screens, it starts with a fixed
// number of entries.
const STACKED_ENTRIES = 8;
const MIN_ENTRIES = 3;

// `feedExpanded` lives on the card, which outlasts the list while a request's
// detail takes its place.
export default {
  mounted() {
    this.page = this.el.closest("#simulator");
    this.card = this.el.closest(".noora-card");
    this.button = this.card.querySelector('[data-part="feed-show-more"]');
    this.onShowMore = () => {
      if (!this.card.feedExpanded && this.clipped().length > 0) {
        this.card.feedExpanded = true;
        this.fit();
      } else if (this.el.dataset.hasMore === "true") {
        this.card.feedExpanded = true;
        this.pushEvent(this.el.dataset.moreEvent, {});
      }
    };
    this.button.addEventListener("click", this.onShowMore);
    // The device card changes height once the stream shows the device, and this
    // card changes when its tab shows or the panel is resized. Fitting changes
    // this card's height, so it waits a frame to stay out of the observer's loop.
    this.resizeObserver = new ResizeObserver(() => {
      cancelAnimationFrame(this.frame);
      this.frame = requestAnimationFrame(() => this.fit());
    });
    this.resizeObserver.observe(this.card);
    const deviceCard = this.page.querySelector("#simulator-card");
    if (deviceCard) this.resizeObserver.observe(deviceCard);
    this.fit();
  },

  updated() {
    this.fit();
  },

  destroyed() {
    this.resizeObserver?.disconnect();
    cancelAnimationFrame(this.frame);
    this.button?.removeEventListener("click", this.onShowMore);
  },

  entries() {
    return [...this.el.children];
  },

  clipped() {
    return this.entries().filter((entry) => entry.dataset.clipped === "true");
  },

  fit() {
    // Behind another tab nothing has a size to fit.
    if (this.card.getClientRects().length === 0) return;
    const entries = this.entries();
    entries.forEach((entry) => delete entry.dataset.clipped);
    this.button.hidden = entries.length === 0;

    if (!this.card.feedExpanded) {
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
