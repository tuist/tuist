/*
 * Tuist Wrapped: the WrappedWorld hook.
 *
 * One fixed, full-screen canvas sits behind the page and draws a single
 * cloud of particles in 3D. stage.js is the world itself (stops, scroll,
 * camera, the frame loop); world-gl.js draws it, on plain WebGL2. Without
 * WebGL2 the page shows its DOM title on a plain background
 * (`data-state="static"`).
 *
 * Development only: `?playground` opens the controls,
 * `?tier=1..3` forces a device tier.
 */

import { copyTextToClipboard } from "../../../shared/js/clipboard.js";
import { createWorld } from "./world-gl.js";

const WrappedWorld = {
  mounted() {
    // A bfcache restore mounts hooks again without destroying the old
    // instance; tear it down so two loops don't share the page.
    this.el.wrappedTeardown?.();
    this.el.wrappedTeardown = () => this.teardown();
    this.setupShare();
    // Safari doesn't focus buttons on tap. Focus reveals the cache note.
    for (const button of this.el.querySelectorAll("#cache dt button")) {
      button.onclick = () => button.focus({ preventScroll: true });
    }
    this.show();
  },

  setupShare() {
    const trigger = this.el.querySelector('[aria-controls="wrapped-share"]');
    const dialog = this.el.querySelector("#wrapped-share");
    const url = dialog.querySelector("input");
    const copy = dialog.querySelector('[type="submit"]');
    const label = copy.querySelector("span");
    const error = dialog.querySelector('[role="alert"]');
    let timer;
    let request;
    const reset = () => {
      clearTimeout(timer);
      request = null;
      copy.disabled = false;
      copy.removeAttribute("data-copied");
      label.textContent = "Copy link";
      error.textContent = "";
    };

    trigger.disabled = false;
    trigger.onclick = () => {
      reset();
      dialog.showModal();
    };
    dialog.querySelector(".noora-dismiss-icon").onclick = () => dialog.close();
    dialog.onclick = (event) => {
      if (event.target === dialog) dialog.close();
    };
    url.onclick = () => url.select();
    dialog.onsubmit = async (event) => {
      event.preventDefault();
      if (copy.disabled) return;
      reset();
      copy.disabled = true;
      const pending = copyTextToClipboard(url.value, { container: dialog });
      request = pending;
      const copied = await pending.then(
        () => true,
        () => false,
      );
      if (!dialog.open || pending !== request) return;
      copy.disabled = false;
      if (copied) {
        copy.focus({ preventScroll: true });
        copy.setAttribute("data-copied", "");
        label.textContent = "Copied";
        timer = setTimeout(reset, 2000);
      } else {
        url.select();
        error.textContent = "Couldn’t copy the link. Copy the selected URL manually.";
      }
    };
  },

  async show() {
    let world = null;
    try {
      // A canvas keeps the context it first gave out, and teardown gives
      // that one up, so every world gets a canvas of its own.
      const old = this.el.querySelector('canvas[data-part="world"]');
      const canvas = old.cloneNode(false);
      old.replaceWith(canvas);
      world = createWorld(this.el, canvas);
    } catch (error) {
      console.error(error);
    }
    // No WebGL2: the DOM title on the page's plain background.
    if (!world) return (this.el.dataset.state = "static");
    this.world = world;
    // Its shaders compile while the page goes on (see able in world-gl.js):
    // if they turn out not to, it gives way to the same plain page.
    world.failed = () => {
      if (this.world !== world) return;
      this.teardown();
      this.el.dataset.state = "static";
    };

    if (this.el.hasAttribute("data-dev") && new URLSearchParams(window.location.search).has("playground")) {
      const { mountPlayground } = await import("./playground.js");
      if (this.world === world) this.removePlayground = mountPlayground(world);
    }
  },

  teardown() {
    this.removePlayground?.();
    this.removePlayground = null;
    this.world?.destroy();
    this.world = null;
    delete this.el.dataset.state;
  },

  destroyed() {
    this.teardown();
  },
};

export default WrappedWorld;
