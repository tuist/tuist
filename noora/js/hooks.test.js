// @vitest-environment happy-dom
import { afterEach, describe, expect, it, vi } from "vitest";
import { NooraFilterValueForm, NooraNumberStepper } from "./hooks.js";

let hook;
afterEach(() => {
  vi.useRealTimers();
  hook?.destroyed();
  hook = undefined;
  document.body.innerHTML = "";
});

// The stepper Noora.Filter renders for number filters.
const mount = (value) => {
  document.body.innerHTML = `<div id="stepper">
    <button type="button" data-step="down">-</button>
    <div data-part="value">
      <input type="number" name="value" value="${value}" min="0" step="1" />
      <span data-part="reels"></span>
    </div>
    <button type="button" data-step="up">+</button>
  </div>`;
  hook = { ...NooraNumberStepper, el: document.getElementById("stepper") };
  hook.mounted();
};

const input = () => document.querySelector("input");
const type = (value) => {
  input().value = value;
  input().dispatchEvent(new Event("input", { bubbles: true }));
};
// Each strip's position: which of its 20 lines is on show.
const positions = () =>
  [...document.querySelectorAll('[data-part="reel"]')].map((reel) =>
    Number(reel.style.getPropertyValue("--i")),
  );

describe("NooraNumberStepper", () => {
  it("shows the value at once when it mounts", () => {
    mount("305");
    expect(positions()).toEqual([3, 0, 5]);
  });

  it("rolls changed digits forward when the number rises, past 9", () => {
    mount("299");
    type("300");
    // 2→3 and 9→0 both move one line on; 9→0 does not roll back nine.
    expect(positions()).toEqual([3, 10, 10]);
  });

  it("rolls changed digits back when the number falls", () => {
    mount("300");
    type("299");
    // 0→9 snaps to the strip's second 0 (line 10), then moves down one
    // line to 9 instead of rolling up nine.
    expect(positions()).toEqual([2, 9, 9]);
  });

  it("steps the input with its buttons and keeps its minimum", () => {
    mount("1");
    document.querySelector('[data-step="up"]').click();
    expect(input().value).toBe("2");
    expect(positions()).toEqual([2]);

    document.querySelector('[data-step="down"]').click();
    document.querySelector('[data-step="down"]').click();
    document.querySelector('[data-step="down"]').click();
    expect(input().value).toBe("0");
  });

  it("keeps stepping while a button is held, and stops on release", () => {
    vi.useFakeTimers();
    mount("10");
    const up = document.querySelector('[data-step="up"]');
    const press = (type) =>
      up.dispatchEvent(new PointerEvent(type, { bubbles: true, button: 0 }));

    press("pointerdown");
    expect(input().value).toBe("11");
    vi.advanceTimersByTime(399);
    expect(input().value).toBe("11");
    vi.advanceTimersByTime(1);
    expect(input().value).toBe("12");
    vi.advanceTimersByTime(1000);
    const held = Number(input().value);
    expect(held).toBeGreaterThan(20);

    window.dispatchEvent(new PointerEvent("pointerup"));
    // The press's own click doesn't step again.
    up.dispatchEvent(new MouseEvent("click", { bubbles: true, detail: 1 }));
    vi.advanceTimersByTime(1000);
    expect(Number(input().value)).toBe(held);
  });

  it("stops stepping when the pointer leaves the button", () => {
    vi.useFakeTimers();
    mount("10");
    const down = document.querySelector('[data-step="down"]');
    down.dispatchEvent(
      new PointerEvent("pointerdown", { bubbles: true, button: 0 }),
    );
    down.dispatchEvent(new PointerEvent("pointerleave"));
    vi.advanceTimersByTime(1000);
    expect(input().value).toBe("9");
  });

  it("rebuilds the columns when the number gains a digit", () => {
    mount("99");
    type("100");
    expect(positions()).toEqual([1, 0, 0]);
  });
});

describe("NooraFilterValueForm", () => {
  it("enables Apply only while the value field holds more than whitespace", () => {
    document.body.innerHTML = `<form id="form">
      <input type="text" name="value" value="" />
      <button type="submit">Apply</button>
    </form>`;
    hook = { ...NooraFilterValueForm, el: document.getElementById("form") };
    hook.mounted();
    const apply = document.querySelector("button");

    expect(apply.disabled).toBe(true);
    type("AppCore");
    expect(apply.disabled).toBe(false);
    type("   ");
    expect(apply.disabled).toBe(true);
  });
});
