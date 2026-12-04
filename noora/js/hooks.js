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

export { PlaceCursorAtEnd, NooraNumberStepper, NooraFilterValueForm };
