// Counts the pages people view on tuist.dev's marketing and documentation
// pages (and, with its own copy, struo.run): after a page renders, it sends
// the page URL and `document.referrer` to the server, which keeps the site,
// path, referring site and campaign. No cookie, storage or identifier is
// used, so views and visits are counted, never unique people. See
// TuistWeb.Marketing.PageviewController.

export const PAGEVIEWS_ENDPOINT = "/api/marketing/pageviews";

/**
 * The beacon body for a view of `url` reached from `referrer`.
 */
export function pageviewBody(url, referrer) {
  return JSON.stringify({ u: url, r: referrer || "" });
}

export function initPageviews({ endpoint = PAGEVIEWS_ENDPOINT, win = globalThis.window } = {}) {
  // Automated browsers say so; they are not readers.
  if (!win || win.navigator.webdriver) return false;

  const send = (url, referrer) => {
    const body = pageviewBody(url, referrer);
    // A string body goes as text/plain, which needs no CORS preflight.
    if (win.navigator.sendBeacon?.(endpoint, body)) return;
    win.fetch?.(endpoint, { method: "POST", body, keepalive: true, credentials: "omit" }).catch(() => {});
  };

  const start = () => {
    let current = win.location.href;
    send(current, win.document.referrer);

    // LiveView navigation does not reload the document. Patches that only
    // change the query or the hash stay on the same page and are not views.
    win.addEventListener("phx:navigate", () => {
      const next = win.location.href;
      if (new URL(next).pathname === new URL(current).pathname) return;
      send(next, current);
      current = next;
    });
  };

  // A prerendered page the visitor never opens is not a view: count it when
  // it is activated.
  if (win.document.prerendering) {
    win.document.addEventListener("prerenderingchange", start, { once: true });
  } else {
    start();
  }

  return true;
}
