import assert from "node:assert/strict";
import test from "node:test";
import RadarSession from "./RadarSession.mjs";

// A sign-up form whose browser runs `createRadarSession`, and the session or
// error that reached the server, one per submit let through.
function form(createRadarSession, { errorField = true, scriptBlocked = false } = {}) {
  const sent = [];
  const session = { value: "" };
  const error = errorField ? { value: "" } : null;
  const fields = { "[name='radar-session']": session, "[name='radar-session-error']": error };
  const listeners = {};

  globalThis.window = scriptBlocked ? {} : { Radar: () => ({ createRadarSession }) };

  const element = {
    addEventListener: (type, listener) => (listeners[type] = listener),
    removeEventListener() {},
    requestSubmit: () => element.submit(),
    submit() {
      let held = false;
      listeners.submit({ preventDefault: () => (held = true), stopImmediatePropagation() {}, submitter: null });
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

  return { submit: () => element.submit(), focus: () => listeners.focusin(), sent };
}

const settled = () => new Promise((resolve) => setTimeout(resolve, 10));

const microtasks = async () => {
  for (let i = 0; i < 10; i++) await Promise.resolve();
};

test("the session starts with the form, and a corrected sign-up reuses it", async () => {
  let created = 0;
  const { submit, sent } = form(async () => ({ radarSession: { id: `rse_${++created}` } }));
  await settled();
  assert.equal(created, 1);

  submit();
  submit();
  await settled();
  assert.deepEqual(sent, [["rse_1", ""]]);

  submit();
  await settled();
  assert.deepEqual(sent, [
    ["rse_1", ""],
    ["rse_1", ""],
  ]);
});

test("a session over a minute old is replaced, on return to the form or on submit", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout", "Date"] });
  let created = 0;
  const { submit, focus, sent } = form(async () => ({ radarSession: { id: `rse_${++created}` } }));

  t.mock.timers.tick(59_000);
  focus();
  await microtasks();
  assert.equal(created, 1);

  t.mock.timers.tick(1000);
  focus();
  await microtasks();
  assert.equal(created, 2);

  t.mock.timers.tick(60_000);
  submit();
  await microtasks();
  assert.deepEqual(sent, [["rse_3", ""]]);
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

test("the wait for a Stripe that never answers counts from when the form opened", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout", "Date"] });
  const { submit, sent } = form(() => new Promise(() => {}));

  t.mock.timers.tick(3000);
  submit();
  t.mock.timers.tick(1999);
  await microtasks();
  assert.deepEqual(sent, []);

  t.mock.timers.tick(1);
  await microtasks();
  assert.deepEqual(sent, [["", "timeout"]]);
});

test("a session that took longer than the wait is still used by a later submit", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout", "Date"] });
  const { submit, sent } = form(
    () => new Promise((resolve) => setTimeout(() => resolve({ radarSession: { id: "rse_1" } }), 8000)),
  );
  await microtasks();

  t.mock.timers.tick(8000);
  submit();
  await microtasks();
  assert.deepEqual(sent, [["rse_1", ""]]);
});

test("the sign-up says when Stripe's script is blocked", async () => {
  globalThis.document = {
    createElement: () => ({}),
    head: { appendChild: (script) => script.onerror() },
  };
  const { submit, sent } = form(null, { scriptBlocked: true });

  submit();
  await settled();
  assert.deepEqual(sent, [["", "script_failed"]]);
});

test("a failure after a session does not send the old session again", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout", "Date"] });
  const answers = [{ radarSession: { id: "rse_1" } }, { error: { message: "network" } }];
  const { submit, sent } = form(async () => answers.shift());

  submit();
  await microtasks();
  t.mock.timers.tick(60_000);
  submit();
  await microtasks();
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
