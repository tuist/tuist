import assert from "node:assert/strict";
import test from "node:test";
import CastleToken from "./CastleToken.mjs";

test("holds duplicate submits, renews tokens on retry and never sends a stale token on failure", async () => {
  let count = 0;
  globalThis.document = { createElement: () => ({}), head: { appendChild: (script) => script.onload() } };
  globalThis.window = {
    Castle: {
      configure: ({ pk }) => ({
        async createRequestToken() {
          if (++count === 3) throw new Error("blocked");
          return `${pk}-${count}`;
        },
      }),
    },
  };
  const field = { value: "" };
  const sent = [];
  const form = {
    addEventListener(_, handler) {
      this.submit = () => handler({ preventDefault() {}, stopImmediatePropagation() {} });
    },
    removeEventListener() {},
    requestSubmit() {
      this.submit();
      sent.push(field.value);
    },
  };
  const hook = Object.create(CastleToken);
  hook.el = { closest: () => form, querySelector: () => field, dataset: { publishableKey: "pk" } };
  hook.mounted();
  await Promise.all([form.submit(), form.submit()]);
  assert.equal(field.value, "");
  await form.submit();
  await form.submit();
  const inFlight = form.submit();
  hook.destroyed();
  await inFlight;
  assert.deepEqual(sent, ["pk-1", "pk-2", ""]);
});
