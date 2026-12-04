const PlaceCursorAtEnd = {
  mounted() {
    const input = this.el;
    input.focus();

    if (
      input.type === "text" ||
      input.type === "email" ||
      input.type === "password" ||
      input.tagName === "TEXTAREA"
    ) {
      const length = input.value.length;
      input.setSelectionRange(length, length);
    }
  },
};

// Snaps a digit strip to a position without the roll.
const snapReel = (reel, index) => {
  reel.dataset.snap = "";
  reel.style.setProperty("--i", String(index));
  reel.getBoundingClientRect();
  delete reel.dataset.snap;
};

// Shows text as an odometer, the way the tuist.dev/globe counters do: each
// digit is a clipped column holding a strip of 0-9 twice over, slid to the
// digit on show; other characters, such as a decimal point, sit still. When
// the number rises every changed digit rolls up (9 to 0 is one notch on),
// and when it falls they roll down. A strip about to run off either end
// first snaps to the same digit on its other copy. Columns are rebuilt, and
// show the value at once, only when the number's shape changes.
const setReels = (el, text) => {
  const chars = Array.from(text);
  const isDigit = (char) => /\d/.test(char);
  const shape = chars.map((char) => (isDigit(char) ? "#" : char)).join("");
  const digits = chars.filter(isDigit);

  if (el.dataset.shape !== shape) {
    el.dataset.shape = shape;
    el.replaceChildren(
      ...chars.map((char) => {
        const column = document.createElement("span");
        column.dataset.part = "char";
        if (!isDigit(char)) {
          column.textContent = char;
          return column;
        }
        column.dataset.digit = "";
        const reel = document.createElement("span");
        reel.dataset.part = "reel";
        for (let i = 0; i < 20; i++) {
          const glyph = document.createElement("span");
          glyph.textContent = String(i % 10);
          reel.appendChild(glyph);
        }
        column.appendChild(reel);
        return column;
      }),
    );
    el.querySelectorAll('[data-part="reel"]').forEach((reel, index) =>
      snapReel(reel, Number(digits[index])),
    );
    el.dataset.value = text;
    return;
  }

  const rising = Number(text) >= Number(el.dataset.value);
  el.dataset.value = text;
  el.querySelectorAll('[data-part="reel"]').forEach((reel, index) => {
    const target = Number(digits[index]);
    const current = Number(reel.style.getPropertyValue("--i")) || 0;
    const shown = current % 10;
    let next = current;
    if (target !== shown && rising) {
      next = current + ((target - shown + 10) % 10);
      if (next >= 20) {
        snapReel(reel, current - 10);
        next -= 10;
      }
    } else if (target !== shown) {
      next = current - ((shown - target + 10) % 10);
      if (next < 0) {
        snapReel(reel, current + 10);
        next += 10;
      }
    }
    reel.style.setProperty("--i", String(next));
  });
};

// Steps the number input inside its element with the buttons that carry
// data-step="up" or "down". stepUp and stepDown keep the input's min, max,
// and step, and treat an empty field as 0. The input event lets forms and
// LiveView see the change like typing. The value's digits roll as it
// changes, in the element's data-part="reels".
//
// Pressing a button steps once; holding it steps again after 400ms and then
// faster, down to every 30ms, until the pointer lifts or leaves the button.
// While it repeats, the element carries data-holding, so the digits change without rolling.
// A click from the keyboard (detail 0) steps once; a pointer's click is
// skipped, since its press already stepped.
const NooraNumberStepper = {
  mounted() {
    this.input = () => this.el.querySelector('input[type="number"]');
    this.reels = this.el.querySelector('[data-part="reels"]');
    this.render = () => setReels(this.reels, this.input().value);

    const step = (direction) => {
      const input = this.input();
      if (direction === "up") input.stepUp();
      else input.stepDown();
      input.dispatchEvent(new Event("input", { bubbles: true }));
    };

    this.stopRepeat = () => {
      clearTimeout(this.repeat);
      this.repeat = undefined;
      delete this.el.dataset.holding;
    };

    this.onPointerDown = (event) => {
      const button = event.target.closest("[data-step]");
      if (!button || !this.el.contains(button) || event.button !== 0) return;

      const direction = button.dataset.step;
      step(direction);
      let repeats = 0;
      const next = (delay) => {
        this.repeat = setTimeout(() => {
          this.el.dataset.holding = "";
          step(direction);
          repeats += 1;
          next(Math.max(30, 120 - repeats * 8));
        }, delay);
      };
      this.stopRepeat();
      next(400);
      button.addEventListener("pointerleave", this.stopRepeat, { once: true });
    };

    this.onClick = (event) => {
      const button = event.target.closest("[data-step]");
      if (!button || !this.el.contains(button) || event.detail !== 0) return;
      step(button.dataset.step);
    };

    this.el.addEventListener("pointerdown", this.onPointerDown);
    this.el.addEventListener("click", this.onClick);
    this.el.addEventListener("input", this.render);
    window.addEventListener("pointerup", this.stopRepeat);
    window.addEventListener("pointercancel", this.stopRepeat);
    window.addEventListener("blur", this.stopRepeat);
    this.render();
  },
  updated() {
    this.render();
  },
  destroyed() {
    this.stopRepeat();
    this.el.removeEventListener("pointerdown", this.onPointerDown);
    this.el.removeEventListener("click", this.onClick);
    this.el.removeEventListener("input", this.render);
    window.removeEventListener("pointerup", this.stopRepeat);
    window.removeEventListener("pointercancel", this.stopRepeat);
    window.removeEventListener("blur", this.stopRepeat);
  },
};

// Keeps Noora.Filter's Apply button disabled while the value field is blank,
// which also stops Enter from submitting the form.
const NooraFilterValueForm = {
  mounted() {
    this.sync = () => {
      const input = this.el.querySelector('[name="value"]');
      const submit = this.el.querySelector('[type="submit"]');
      submit.disabled = input.value.trim() === "";
    };
    this.el.addEventListener("input", this.sync);
    this.sync();
  },
  updated() {
    this.sync();
  },
  destroyed() {
    this.el.removeEventListener("input", this.sync);
  },
};

// Animates a row of Noora.Filter chips when filters are removed: the removed
// chip leaves the layout at once while a copy of it makes a short, quiet exit
// in its place (a fade with an 8px nudge and a light blur), and the others
// slide from where they were into the gap as it goes, with an ease-in-out
// curve because they move on screen.
// Other removed items, such as Clear filters, only fade out. Added and resized
// chips take their place without animating. With reduced motion, nothing
// moves and removed items only fade.
const MOVE = { duration: 200, easing: "cubic-bezier(0.645, 0.045, 0.355, 1)" }; // --ease-in-out-cubic
const EXIT = { duration: 150, easing: "cubic-bezier(0.25, 0.46, 0.45, 0.94)" }; // --ease-out-quad
const filterRows = new WeakMap();

const reducedMotion = () =>
  window.matchMedia?.("(prefers-reduced-motion: reduce)").matches;

// The translation an element is drawn at, such as part way through a slide.
const translation = (el) => {
  const transform = getComputedStyle(el).transform;
  if (!transform || transform === "none") return { x: 0, y: 0 };
  const matrix = new DOMMatrixReadOnly(transform);
  return { x: matrix.e, y: matrix.f };
};

// Whether two elements without an id are the same item re-created, such as
// Clear filters, whose attributes name the filters it clears.
const sameItem = (a, b) =>
  !a.id &&
  a.tagName === b.tagName &&
  a.className === b.className &&
  a.textContent.trim() === b.textContent.trim();

// Keyframes that hide a removed item: chips slide away, other items only fade.
const disappearance = (el, reduce) =>
  !reduce && el.classList.contains("noora-filter")
    ? [
        { opacity: 1, transform: "none", filter: "blur(0)" },
        { opacity: 0, transform: "translateX(-8px)", filter: "blur(2px)" },
      ]
    : [{ opacity: 1 }, { opacity: 0 }];

class FilterRow {
  constructor(row) {
    this.row = row;
    this.positions = new Map();
    this.observer = new MutationObserver((records) =>
      this.update(records.flatMap((record) => [...record.removedNodes])),
    );
    this.observer.observe(row, { childList: true });
    // Chips and the row change size without animating.
    this.resizes = new ResizeObserver(() => this.measure());
    this.resizes.observe(row);
    this.measure();
  }

  items() {
    return [...this.row.children].filter(
      (el) => el.getClientRects().length > 0,
    );
  }

  // Where each item sits in the row, without the slide it may be part way through.
  measure() {
    const origin = this.row.getBoundingClientRect();
    this.positions = new Map(
      this.items().map((el) => {
        const rect = el.getBoundingClientRect();
        const { x, y } = translation(el);
        this.resizes.observe(el);
        return [
          el,
          {
            x: rect.left - origin.left - x,
            y: rect.top - origin.top - y,
            width: rect.width,
            height: rect.height,
          },
        ];
      }),
    );
  }

  update(removed) {
    const origin = this.row.getBoundingClientRect();
    const items = this.items();
    const reduce = reducedMotion();
    const gone = removed.filter(
      (node) =>
        node.nodeType === 1 &&
        this.positions.has(node) &&
        !items.includes(node),
    );
    // LiveView re-creates elements without an id, such as Clear filters,
    // when the row patches. One that replaced an equal element moves on from
    // where that was instead of counting as removed.
    const replacements = new Map();
    for (const el of items) {
      const replaced =
        !el.id &&
        !this.positions.has(el) &&
        gone.find((node) => sameItem(node, el));
      if (!replaced) continue;
      replacements.set(el, replaced);
      gone.splice(gone.indexOf(replaced), 1);
    }
    // Only a removal animates; anything else just takes its new place.
    if (gone.length === 0) {
      this.measure();
      return;
    }

    for (const el of items) {
      const before = this.positions.get(replacements.get(el) ?? el);
      if (!before || reduce || !el.animate) continue;
      const rect = el.getBoundingClientRect();
      const now = translation(el);
      const dx = before.x - (rect.left - origin.left - now.x);
      const dy = before.y - (rect.top - origin.top - now.y);
      if (Math.abs(dx) < 0.5 && Math.abs(dy) < 0.5) continue;
      el.getAnimations().forEach(
        (animation) =>
          animation.id === "noora-filter-move" && animation.cancel(),
      );
      // It starts where it is drawn now, part way through any slide.
      el.animate(
        [
          { transform: `translate(${dx + now.x}px, ${dy + now.y}px)` },
          { transform: "none" },
        ],
        { ...MOVE, id: "noora-filter-move" },
      );
    }

    for (const node of gone) {
      this.resizes.unobserve(node);
      this.exit(node, this.positions.get(node), origin, reduce);
    }

    this.measure();
  }

  // The removed item is already out of the layout; a copy fades out where it was.
  exit(node, last, origin, reduce) {
    if (!node.animate) return;
    const ghost = node.cloneNode(true);
    ghost.removeAttribute("id");
    ghost.removeAttribute("phx-hook");
    ghost.setAttribute("aria-hidden", "true");
    ghost.inert = true;
    Object.assign(ghost.style, {
      position: "fixed",
      left: `${origin.left + last.x}px`,
      top: `${origin.top + last.y}px`,
      width: `${last.width}px`,
      height: `${last.height}px`,
      margin: "0",
      boxSizing: "border-box",
      pointerEvents: "none",
    });
    document.body.appendChild(ghost);
    ghost
      .animate(disappearance(node, reduce), {
        ...EXIT,
        fill: "forwards",
      })
      .finished.catch(() => {})
      .finally(() => ghost.remove());
  }

  disconnect() {
    this.observer.disconnect();
    this.resizes.disconnect();
  }
}

const NooraFilterChip = {
  mounted() {
    this.row = this.el.parentElement;
    if (!this.row || !window.ResizeObserver) return;
    if (!filterRows.has(this.row)) {
      filterRows.set(this.row, new FilterRow(this.row));
    }
  },
  destroyed() {
    const row = this.row && filterRows.get(this.row);
    if (!row) return;
    // After the row has faded out what this patch removed, a row left
    // without chips stops watching.
    setTimeout(() => {
      if (
        filterRows.get(this.row) !== row ||
        this.row.querySelector(".noora-filter")
      )
        return;
      row.disconnect();
      filterRows.delete(this.row);
    });
  },
};

export {
  PlaceCursorAtEnd,
  NooraNumberStepper,
  NooraFilterValueForm,
  NooraFilterChip,
};
