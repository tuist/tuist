/*
 * Sandboxes page use cases: one terminal whose command follows the selected
 * use case. While the use cases fit below the navbar, it pins (see
 * #sandboxes-use-cases in cache.css) and scrolling through the track selects
 * each use case in turn; choosing one scrolls to its place in the track.
 */
export const SandboxExamples = {
  mounted() {
    const terminal = this.el.querySelector('[data-part="example"]');
    const body = terminal.querySelector('[data-part="body"]');
    const command = body.querySelector('[data-part="label"]');
    const copy = terminal.querySelector("[data-clipboard-value]");
    const stage = this.el.querySelector('[data-part="stage"]');
    const examples = stage.querySelector('[data-part="examples"]');
    const choices = examples.querySelector('[data-part="choices"]');
    const inputs = Array.from(this.el.querySelectorAll("input"));
    body.dataset.longestCommand = inputs.map((input) => input.value).reduce((a, b) => (a.length >= b.length ? a : b));
    command.setAttribute("aria-live", "polite");

    let stageTop = 0;
    let scrollIndex = -1;
    const motion = window.matchMedia("(prefers-reduced-motion: reduce)");

    // One highlight slides to the selected row (see #sandboxes-examples in
    // cache.css), so moving between use cases reads as one motion.
    const moveHighlight = () => {
      const row = this.el.querySelector("input:checked").closest("label");
      choices.style.setProperty("--highlight-top", `${row.offsetTop}px`);
      choices.style.setProperty("--highlight-height", `${row.offsetHeight}px`);
    };

    const showCommand = () => {
      const selected = this.el.querySelector("input:checked");
      moveHighlight();
      if (command.textContent.trim() === selected.value) return;
      command.textContent = selected.value;
      copy.dataset.clipboardValue = selected.value;
      if (!motion.matches) {
        command.animate(
          [
            { opacity: 0, transform: "translateY(6px)", filter: "blur(2px)" },
            { opacity: 1, transform: "none", filter: "none" },
          ],
          { duration: 260, easing: "cubic-bezier(0.23, 1, 0.32, 1)" },
        );
      }
    };

    // The track's scroll range, and the viewport offset where the pinned
    // stage holds still.
    const range = () => this.el.offsetHeight - stage.offsetHeight;

    const followScroll = () => {
      this.frame = null;
      if (!this.el.hasAttribute("data-pinned")) return;
      const progress = (stageTop - this.el.getBoundingClientRect().top) / range();
      const index = Math.min(inputs.length - 1, Math.max(0, Math.floor(progress * inputs.length)));
      if (index === scrollIndex) return;
      scrollIndex = index;
      inputs[index].checked = true;
      showCommand();
    };

    this.onScroll = () => {
      this.frame ??= requestAnimationFrame(followScroll);
    };

    // Side by side, the stage pins with the use cases and terminal centred
    // below the navbar, letting the title above them scroll away; stacked,
    // it pins only when the title and examples fit together.
    this.layout = () => {
      const navbar = document.getElementById("marketing-navbar")?.offsetHeight ?? 0;
      const room = window.innerHeight - navbar;
      const sideBySide = terminal.getBoundingClientRect().top < choices.getBoundingClientRect().bottom;
      const above = examples.getBoundingClientRect().top - stage.getBoundingClientRect().top;
      const height = examples.offsetHeight + (sideBySide ? 0 : above);
      const inset = Math.max(0, (room - height) / 2);
      stageTop = navbar + inset - (sideBySide ? above : 0);
      this.el.style.setProperty("--stage-top", `${stageTop}px`);
      this.el.toggleAttribute("data-pinned", height <= room);
      moveHighlight();
      scrollIndex = -1;
      this.onScroll();
    };

    this.onChange = () => {
      showCommand();
      const index = inputs.findIndex((input) => input.checked);
      const top = this.el.getBoundingClientRect().top;
      // Only while pinned, where scrolling within the track moves nothing on
      // screen; elsewhere the choice holds until the scroll reaches the track.
      if (!this.el.hasAttribute("data-pinned") || top > stageTop || top + range() < stageTop) return;
      scrollIndex = index;
      const offset = (range() * (index + 0.5)) / inputs.length;
      window.scrollTo({ top: window.scrollY + top - stageTop + offset, behavior: "instant" });
    };

    this.el.addEventListener("change", this.onChange);
    window.addEventListener("scroll", this.onScroll, { passive: true });
    window.addEventListener("resize", this.layout);
    this.resizeObserver = new ResizeObserver(this.layout);
    this.resizeObserver.observe(stage);
    showCommand();
    this.layout();
    // Place the highlight before it starts sliding, so it never slides in on load.
    requestAnimationFrame(() => choices.setAttribute("data-ready", ""));
  },

  destroyed() {
    this.el.removeEventListener("change", this.onChange);
    window.removeEventListener("scroll", this.onScroll);
    window.removeEventListener("resize", this.layout);
    this.resizeObserver.disconnect();
    if (this.frame) cancelAnimationFrame(this.frame);
  },
};
