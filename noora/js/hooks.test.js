// @vitest-environment happy-dom
import { afterEach, describe, expect, it, vi } from "vitest";
import { NooraFilterNumber, NooraFilterValueForm } from "./hooks.js";

let hooks = [];
afterEach(() => {
  hooks.forEach((hook) => hook.destroyed());
  hooks = [];
  document.body.innerHTML = "";
});

const mountHook = (definition, id) => {
  const hook = { ...definition, el: document.getElementById(id) };
  hook.mounted();
  hooks.push(hook);
  return hook;
};

const type = (input, value) => {
  input.value = value;
  input.dispatchEvent(new Event("input", { bubbles: true }));
};

describe("NooraFilterNumber", () => {
  // The value form Noora.Filter renders for a duration filter in milliseconds.
  const mount = () => {
    document.body.innerHTML = `<form id="form">
      <div id="number" data-unit="milliseconds" data-integer="true">
        <input data-part="number-input" type="text" />
        <input type="hidden" name="value" value="" />
        <div data-part="suggestions" role="listbox"></div>
      </div>
      <button type="submit">Apply</button>
    </form>`;
    mountHook(NooraFilterValueForm, "form");
    mountHook(NooraFilterNumber, "number");
  };
  const field = () => document.querySelector('[data-part="number-input"]');
  const value = () => document.querySelector('[name="value"]').value;
  const options = () =>
    [...document.querySelectorAll('[data-part="suggestion"]')].map((option) => [
      option.textContent,
      option.hasAttribute("data-highlighted"),
    ]);
  const apply = () => document.querySelector('[type="submit"]');

  it("submits the highlighted reading of the text, in the filter's unit", () => {
    mount();
    expect(apply().disabled).toBe(true);

    type(field(), "5");
    expect(options()).toEqual([
      ["5 s", true],
      ["5 min", false],
      ["5 h", false],
      ["5 ms", false],
    ]);
    expect(value()).toBe("5000");
    expect(apply().disabled).toBe(false);

    field().dispatchEvent(
      new KeyboardEvent("keydown", { key: "ArrowDown", bubbles: true }),
    );
    expect(value()).toBe("300000");
    field().dispatchEvent(
      new KeyboardEvent("keydown", { key: "ArrowUp", bubbles: true }),
    );
    field().dispatchEvent(
      new KeyboardEvent("keydown", { key: "ArrowUp", bubbles: true }),
    );
    expect(value()).toBe("5");
  });

  it("disables Apply and says what it reads when the text means nothing", () => {
    mount();
    type(field(), "1m 30s");
    expect(value()).toBe("90000");

    type(field(), "soon");
    expect(options()).toEqual([]);
    expect(
      document.querySelector('[data-part="suggestions-empty"]').textContent,
    ).toBe("Try 90s, 5m, or 1h 30m");
    expect(value()).toBe("");
    expect(apply().disabled).toBe(true);
  });

  it("applies a suggestion when it's clicked", () => {
    mount();
    const submit = vi.fn((event) => event.preventDefault());
    document.getElementById("form").addEventListener("submit", submit);

    type(field(), "2");
    document.querySelectorAll('[data-part="suggestion"]')[1].click();
    expect(value()).toBe("120000");
    expect(submit).toHaveBeenCalledOnce();
  });
});

describe("NooraFilterValueForm", () => {
  it("enables Apply only while the value field holds more than whitespace", () => {
    document.body.innerHTML = `<form id="form">
      <input type="text" name="value" value="" />
      <button type="submit">Apply</button>
    </form>`;
    mountHook(NooraFilterValueForm, "form");
    const input = document.querySelector("input");
    const apply = document.querySelector("button");

    expect(apply.disabled).toBe(true);
    type(input, "AppCore");
    expect(apply.disabled).toBe(false);
    type(input, "   ");
    expect(apply.disabled).toBe(true);
  });
});
