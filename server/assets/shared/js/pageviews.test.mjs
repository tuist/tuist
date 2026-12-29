import { test } from "node:test";
import assert from "node:assert/strict";

import { initPageviews } from "./pageviews.mjs";

function fakeWindow({ href, referrer = "", webdriver = false, prerendering = false }) {
  const listeners = {};
  const documentListeners = {};
  const sent = [];
  const win = {
    location: { href },
    navigator: {
      webdriver,
      sendBeacon: (endpoint, body) => {
        sent.push({ endpoint, ...JSON.parse(body) });
        return true;
      },
    },
    document: {
      referrer,
      prerendering,
      addEventListener: (name, fn) => (documentListeners[name] = fn),
    },
    addEventListener: (name, fn) => (listeners[name] = fn),
  };
  return { win, sent, listeners, documentListeners };
}

test("sends the page and its referrer once rendered", () => {
  const { win, sent } = fakeWindow({
    href: "https://tuist.dev/blog/a?utm_source=x",
    referrer: "https://news.ycombinator.com/",
  });

  assert.equal(initPageviews({ win }), true);
  assert.deepEqual(sent, [
    {
      endpoint: "/api/marketing/pageviews",
      u: "https://tuist.dev/blog/a?utm_source=x",
      r: "https://news.ycombinator.com/",
    },
  ]);
});

test("counts LiveView navigation to another path with the previous page as referrer, but not query patches", () => {
  const { win, sent, listeners } = fakeWindow({ href: "https://tuist.dev/docs/a" });
  initPageviews({ win });

  win.location.href = "https://tuist.dev/docs/a?tab=2#x";
  listeners["phx:navigate"]();
  win.location.href = "https://tuist.dev/docs/b";
  listeners["phx:navigate"]();

  assert.deepEqual(
    sent.map(({ u, r }) => [u, r]),
    [
      ["https://tuist.dev/docs/a", ""],
      ["https://tuist.dev/docs/b", "https://tuist.dev/docs/a"],
    ],
  );
});

test("waits for a prerendered page to be shown", () => {
  const { win, sent, documentListeners } = fakeWindow({ href: "https://tuist.dev/pricing", prerendering: true });
  initPageviews({ win });
  assert.equal(sent.length, 0);

  documentListeners.prerenderingchange();
  assert.equal(sent.length, 1);
});

test("does nothing in automated browsers", () => {
  const { win, sent } = fakeWindow({ href: "https://tuist.dev/", webdriver: true });

  assert.equal(initPageviews({ win }), false);
  assert.equal(sent.length, 0);
});

test("counts a click on a booking link by the page it was clicked on, and no other link", () => {
  const { win, sent, documentListeners } = fakeWindow({ href: "https://tuist.dev/pricing?utm_source=x" });
  class Element {
    constructor(href) {
      this.href = href;
    }
    closest() {
      return this;
    }
    getAttribute() {
      return this.href;
    }
  }
  win.Element = Element;
  initPageviews({ win });
  sent.length = 0;

  documentListeners.click({ target: new Element("https://cal.tuist.dev/team/tuist/tuist?overlayCalendar=true") });
  documentListeners.auxclick({ target: new Element("https://cal.tuist.dev/team/tuist/tuist") });
  documentListeners.click({ target: new Element("/users/register") });
  documentListeners.click({ target: new Element("https://cal.example.com/") });

  assert.deepEqual(sent, [
    { endpoint: "/api/marketing/pageviews", u: "https://tuist.dev/pricing?utm_source=x", k: "talk_to_us" },
    { endpoint: "/api/marketing/pageviews", u: "https://tuist.dev/pricing?utm_source=x", k: "talk_to_us" },
  ]);
});
