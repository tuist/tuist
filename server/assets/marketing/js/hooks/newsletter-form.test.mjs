import assert from "node:assert/strict";
import { test } from "node:test";
import { NewsletterForm } from "./newsletter-form.js";

// The loader keeps the first Turnstile object it sees, so every test shares
// this one and it acts on the page under test.
let page;
const turnstile = {
  render: (_el, options) => ((page.widget = options), "widget"),
  getResponse: () => page.token,
  reset: () => ((page.token = undefined), (page.resets += 1)),
  remove: () => ((page.token = undefined), (page.widget = null), (page.removed += 1)),
};

// Mounts the hook on a fake form with a fake Turnstile, and records the token
// each submit posts.
function mount({ respond = () => ({ success: true, message: "Check your email" }) } = {}) {
  page = { posted: [], widget: null, token: undefined, removed: 0, resets: 0 };
  const part = () => ({ dataset: {}, hidden: true, textContent: "" });
  const [status, challenge, submit] = [part(), part(), { disabled: false }];

  challenge.dataset.action = "newsletter_signup";
  globalThis.window = { setTimeout, clearTimeout, turnstile };
  globalThis.FormData = class {};
  globalThis.fetch = async () => {
    page.posted.push(page.token);
    return { json: async () => respond() };
  };

  const hook = Object.create(NewsletterForm);
  hook.el = {
    action: "/newsletter",
    dataset: { errorMessage: "Something went wrong", challengeMessage: "Complete the check" },
    addEventListener() {},
    removeEventListener() {},
    reset() {},
    querySelector: (selector) =>
      ({ '[data-part="status"]': status, '[data-part="turnstile"]': challenge })[selector] ?? submit,
  };
  hook.mounted();

  return Object.assign(page, {
    hook,
    status,
    challenge,
    submit: () => hook.handleSubmit({ preventDefault() {} }),
    solve(token) {
      page.token = token;
      page.widget.callback(token);
    },
  });
}

const tick = () => new Promise((resolve) => setImmediate(resolve));

test("waits for the token before posting, and removes the widget after a success", async () => {
  mount();
  const submitted = page.submit();
  await tick();
  assert.deepEqual(page.posted, []);

  page.solve("token");
  await submitted;

  assert.deepEqual(page.posted, ["token"]);
  assert.equal(page.status.textContent, "Check your email");
  assert.equal(page.removed, 1);
  assert.equal(page.resets, 0);

  const again = page.submit();
  await tick();
  assert.equal(page.widget.action, "newsletter_signup");
  page.solve("second-token");
  await again;
  assert.deepEqual(page.posted, ["token", "second-token"]);
});

test("keeps the widget's space after the visitor solves it, until the next attempt", async () => {
  mount({ respond: () => ({ success: false, message: "Too many" }) });
  await page.hook.renderChallenge();
  page.widget["before-interactive-callback"]();
  page.solve("token");
  page.widget["after-interactive-callback"]?.();
  assert.ok("interactive" in page.challenge.dataset);

  await page.submit();
  assert.ok(!("interactive" in page.challenge.dataset));
  assert.equal(page.resets, 1);
});

test("tries the challenge again when it failed before the submit", async () => {
  mount();
  await page.hook.renderChallenge();
  page.widget["error-callback"]();

  const submitted = page.submit();
  await tick();
  assert.deepEqual(page.posted, []);

  page.solve("second-token");
  await submitted;
  assert.deepEqual(page.posted, ["second-token"]);
});

test("posts without a token when the challenge cannot run, so the server decides", async () => {
  for (const callback of ["error-callback", "unsupported-callback"]) {
    mount();
    const submitted = page.submit();
    await tick();
    page.widget[callback]();
    await submitted;
    assert.deepEqual(page.posted, [undefined]);
  }
});

test("points at the checkbox when a submit waits for it, whichever came first", async () => {
  for (const shownFirst of [true, false]) {
    mount();
    await page.hook.renderChallenge();
    if (shownFirst) page.widget["before-interactive-callback"]();
    const submitted = page.submit();
    await tick();
    if (!shownFirst) page.widget["before-interactive-callback"]();
    assert.equal(page.status.textContent, "Complete the check");

    page.solve("token");
    await submitted;
    assert.equal(page.status.textContent, "Check your email");
  }
});
