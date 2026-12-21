/*
 * Sandboxes page "Your agent starts where CI left off" exchange. Once the
 * conversation reaches the center, each message shows a typing indicator
 * before its bubble lands, iMessage style, and the agent's answer then gets
 * the terminal's copy sweep along its border. The steps are driven through
 * data-phase on each message (see #sandboxes-chat in cache.css). Reduced
 * motion leaves both bubbles in place from the start.
 */
const STEPS = [
  { from: "you", typing: 900 },
  { pause: 500 },
  { from: "agent", typing: 1500 },
  { pause: 300, sweep: true },
];

export const SandboxChat = {
  mounted() {
    if (window.matchMedia("(prefers-reduced-motion: reduce)").matches) return;

    const message = (from) => this.el.querySelector(`[data-from="${from}"]`);
    this.timers = [];
    this.el.setAttribute("data-animating", "");

    const play = () => {
      let at = 0;
      for (const step of STEPS) {
        if (step.from) {
          const el = message(step.from);
          this.timers.push(setTimeout(() => el.setAttribute("data-phase", "typing"), at));
          at += step.typing;
          this.timers.push(setTimeout(() => el.setAttribute("data-phase", "sent"), at));
        } else {
          at += step.pause;
          if (step.sweep) {
            this.timers.push(setTimeout(() => message("agent").setAttribute("data-swept", ""), at));
          }
        }
      }
    };

    // Half the conversation must cross the midpoint below the sticky navbar.
    // Use pixels: IntersectionObserver resolves percentage margins against width.
    this.observe = () => {
      this.observer?.disconnect();
      const navbar = document.getElementById("marketing-navbar")?.offsetHeight ?? 0;
      const inset = Math.floor((window.innerHeight - navbar) / 2);
      const threshold = Math.min(0.5, inset / this.el.offsetHeight);
      this.observer = new IntersectionObserver(
        ([entry]) => {
          if (!entry.isIntersecting || entry.intersectionRatio < threshold) return;
          this.observer.disconnect();
          window.removeEventListener("resize", this.observe);
          play();
        },
        { rootMargin: `0px 0px -${inset}px`, threshold },
      );
      this.observer.observe(this.el);
    };
    window.addEventListener("resize", this.observe);
    this.observe();
  },

  destroyed() {
    window.removeEventListener("resize", this.observe);
    this.observer?.disconnect();
    this.timers?.forEach(clearTimeout);
  },
};
