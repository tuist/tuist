import { numberHint, suggestNumbers } from "./filterNumber.js";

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

// A Noora.Filter number field: people type a value in words, such as "90s",
// "1h 30m", or "2 MB", and pick what it means from the suggestions under the
// field, the way the date picker reads typed ranges. The highlighted
// suggestion's value, in the filter's own unit, fills the hidden input the
// form submits; Enter or a click on a suggestion applies it. The field's
// data-unit names the unit, and data-integer rounds to whole units.
const NooraFilterNumber = {
  mounted() {
    this.field = this.el.querySelector('[data-part="number-input"]');
    this.value = this.el.querySelector('input[name="value"]');
    this.list = this.el.querySelector('[data-part="suggestions"]');
    this.options = {
      unit: this.el.dataset.unit || undefined,
      integer: this.el.dataset.integer === "true",
    };
    this.suggestions = [];

    this.highlight = (index) => {
      this.highlighted = index;
      this.list
        .querySelectorAll('[data-part="suggestion"]')
        .forEach((option, i) => {
          option.toggleAttribute("data-highlighted", i === index);
          option.setAttribute("aria-selected", String(i === index));
        });
      const suggestion = this.suggestions[index];
      if (suggestion)
        this.field.setAttribute(
          "aria-activedescendant",
          `${this.el.id}-suggestion-${index}`,
        );
      else this.field.removeAttribute("aria-activedescendant");
      this.value.value = suggestion ? suggestion.value : "";
      // The form's Apply button follows the value (NooraFilterValueForm).
      this.value.dispatchEvent(new Event("input", { bubbles: true }));
    };

    this.onInput = (event) => {
      if (event.target !== this.field) return;
      const text = this.field.value;
      this.suggestions = suggestNumbers(text, this.options);
      this.field.setAttribute("aria-expanded", String(text.trim() !== ""));
      this.list.replaceChildren(
        ...this.suggestions.map(({ label }, index) => {
          const option = document.createElement("button");
          option.type = "button";
          option.id = `${this.el.id}-suggestion-${index}`;
          option.tabIndex = -1;
          option.dataset.part = "suggestion";
          option.dataset.index = String(index);
          option.setAttribute("role", "option");
          option.textContent = label;
          return option;
        }),
      );
      if (text.trim() && this.suggestions.length === 0) {
        const hint = document.createElement("p");
        hint.dataset.part = "suggestions-empty";
        hint.textContent = numberHint(this.options.unit);
        this.list.append(hint);
      }
      this.highlight(this.suggestions.length > 0 ? 0 : -1);
    };

    this.onKeyDown = (event) => {
      if (event.target !== this.field || this.suggestions.length === 0) return;
      if (event.key !== "ArrowDown" && event.key !== "ArrowUp") return;
      event.preventDefault();
      const count = this.suggestions.length;
      this.highlight(
        (this.highlighted + (event.key === "ArrowDown" ? 1 : -1) + count) %
          count,
      );
    };

    this.onClick = (event) => {
      const option = event.target.closest('[data-part="suggestion"]');
      if (!option) return;
      this.highlight(Number(option.dataset.index));
      this.el.closest("form").requestSubmit();
    };

    this.el.addEventListener("input", this.onInput);
    this.el.addEventListener("keydown", this.onKeyDown);
    this.el.addEventListener("click", this.onClick);
  },
  destroyed() {
    this.el.removeEventListener("input", this.onInput);
    this.el.removeEventListener("keydown", this.onKeyDown);
    this.el.removeEventListener("click", this.onClick);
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
  NooraFilterNumber,
  NooraFilterValueForm,
  NooraFilterChip,
};
