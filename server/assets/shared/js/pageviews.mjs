// Counts the pages people view on tuist.dev's marketing and documentation
// pages (and, with its own copy, struo.run): after a page renders, it sends
// the page URL and `document.referrer` to the server, which keeps the site,
// path, referring site and campaign. No cookie, storage or identifier is
// used, so views and visits are counted, never unique people. A click on a
// "Talk to us" booking link is counted the same way, by the page it was
// clicked on. See TuistWeb.Marketing.PageviewController.

export const PAGEVIEWS_ENDPOINT = "/api/marketing/pageviews";

// Where "Talk to us" links book a call.
const BOOKING_HOSTS = ["cal.tuist.dev"];

/**
 * The beacon body for a view of `url` reached from `referrer`.
 */
export function pageviewBody(url, referrer) {
  return JSON.stringify({ u: url, r: referrer || "" });
}

/**
 * The beacon body for a click on a booking link on the page at `url`, or null
 * when `href` is not a booking link.
 */
export function bookingClickBody(href, url) {
  let target;
  try {
    target = new URL(href, url);
  } catch {
    return null;
  }
  if (!BOOKING_HOSTS.includes(target.hostname)) return null;
  return JSON.stringify({ u: url, k: "talk_to_us" });
}

export function initPageviews({ endpoint = PAGEVIEWS_ENDPOINT, win = globalThis.window } = {}) {
  // Automated browsers say so; they are not readers.
  if (!win || win.navigator.webdriver) return false;

  const post = (body) => {
    // A string body goes as text/plain, which needs no CORS preflight.
    if (win.navigator.sendBeacon?.(endpoint, body)) return;
    win.fetch?.(endpoint, { method: "POST", body, keepalive: true, credentials: "omit" }).catch(() => {});
  };
  const send = (url, referrer) => post(pageviewBody(url, referrer));

  // A click, not a hover: prefetching or a crawler following the link sends
  // nothing. `auxclick` covers the middle button opening a new tab.
  const onClick = (event) => {
    const link = event.target instanceof win.Element ? event.target.closest("a[href]") : null;
    const body = link && bookingClickBody(link.getAttribute("href"), win.location.href);
    if (body) post(body);
  };

  const start = () => {
    let current = win.location.href;
    send(current, win.document.referrer);
    win.document.addEventListener("click", onClick, true);
    win.document.addEventListener("auxclick", onClick, true);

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
