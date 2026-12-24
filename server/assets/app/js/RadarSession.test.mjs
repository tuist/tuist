import assert from "node:assert/strict";
import test from "node:test";
import RadarSession from "./RadarSession.mjs";

// A sign-up form whose browser runs `createRadarSession`, and the session or
// error that reached the server, one per submit let through.
function form(createRadarSession, { errorField = true } = {}) {
  const sent = [];
  const session = { value: "" };
  const error = errorField ? { value: "" } : null;
  const fields = { "[name='radar-session']": session, "[name='radar-session-error']": error };
  let onSubmit;

  globalThis.window = { Radar: () => ({ createRadarSession }) };

  const element = {
    addEventListener: (_type, listener) => (onSubmit = listener),
    removeEventListener() {},
    requestSubmit: () => element.submit(),
    submit() {
      let held = false;
      onSubmit({ preventDefault: () => (held = true), stopImmediatePropagation() {}, submitter: null });
      if (!held) sent.push([session.value, error?.value]);
    },
  };

  const hook = Object.assign(Object.create(RadarSession), {
    el: {
      closest: () => element,
      querySelector: (selector) => fields[selector],
      dataset: { publishableKey: "pk_test" },
    },
  });
  hook.mounted();

  return { submit: () => element.submit(), sent };
}

const settled = () => new Promise((resolve) => setTimeout(resolve, 10));

test("each submit carries a new session, and a double click sends one", async () => {
  let created = 0;
  const { submit, sent } = form(async () => ({ radarSession: { id: `rse_${++created}` } }));

  submit();
  submit();
  await settled();
  assert.deepEqual(sent, [["rse_1", ""]]);

  submit();
  await settled();
  assert.deepEqual(sent, [
    ["rse_1", ""],
    ["rse_2", ""],
  ]);
});

test("the sign-up goes through without a session when Stripe refuses or fails", async () => {
  const refused = form(async () => ({ error: { message: "invalid key" } }));
  refused.submit();
  await settled();
  assert.deepEqual(refused.sent, [["", "session_failed"]]);

  const failed = form(async () => {
    throw new Error("network");
  });
  failed.submit();
  await settled();
  assert.deepEqual(failed.sent, [["", "session_failed"]]);
});

test("the sign-up stops waiting for a Stripe that never answers", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { submit, sent } = form(() => new Promise(() => {}));

  submit();
  assert.deepEqual(sent, []);

  t.mock.timers.tick(2000);
  for (let i = 0; i < 5; i++) await Promise.resolve();
  assert.deepEqual(sent, [["", "timeout"]]);
});

test("the sign-up says when Stripe's script is blocked", async () => {
  const { submit, sent } = form(async () => ({ radarSession: { id: "rse_1" } }));
  globalThis.window = {};
  globalThis.document = {
    createElement: () => ({}),
    head: { appendChild: (script) => script.onerror() },
  };

  submit();
  await settled();
  assert.deepEqual(sent, [["", "script_failed"]]);
});

test("a failure after a session does not send the old session again", async () => {
  const answers = [{ radarSession: { id: "rse_1" } }, { error: { message: "network" } }];
  const { submit, sent } = form(async () => answers.shift());

  submit();
  await settled();
  submit();
  await settled();
  assert.deepEqual(sent, [
    ["rse_1", ""],
    ["", "session_failed"],
  ]);
});

test("a form without the error field, from an older server, still submits", async () => {
  const { submit, sent } = form(async () => ({ radarSession: { id: "rse_1" } }), { errorField: false });

  submit();
  await settled();
  assert.deepEqual(sent, [["rse_1", undefined]]);
});
