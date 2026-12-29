// @vitest-environment happy-dom
import { expect, it, vi } from "vitest";
import DigitInput from "./DigitInput.js";

it("fills the digit input when a grouped sign-in code is pasted with a trailing period", async () => {
  const el = document.createElement("div");
  el.id = "sign-in-code";
  el.dataset.type = "alphabetic";
  el.dataset.onChange = "code-changed";
  el.innerHTML = `<div data-part="root">${Array.from(
    { length: 8 },
    (_, index) => `<input data-part="input" data-index="${index}">`,
  ).join("")}</div>`;
  document.body.append(el);
  const hook = { el, pushEvent: vi.fn() };
  DigitInput.mounted.call(hook);

  try {
    const inputs = [...el.querySelectorAll("input")];
    inputs[0].focus();
    const clipboardData = new DataTransfer();
    clipboardData.setData("text/plain", "WDJB-MJHT.\n");
    inputs[0].dispatchEvent(
      new ClipboardEvent("paste", { clipboardData, cancelable: true }),
    );

    await vi.waitFor(() => {
      expect(inputs.map((input) => input.value)).toEqual([..."WDJBMJHT"]);
      expect(hook.pushEvent).toHaveBeenCalledWith(
        "code-changed",
        expect.objectContaining({ valueAsString: "WDJBMJHT" }),
      );
    });
  } finally {
    hook.pinInput.destroy();
    el.remove();
  }
});
