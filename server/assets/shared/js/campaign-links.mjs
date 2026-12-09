// Carries a visit's campaign parameters (utm_*, ref) along links within the
// site, so a sign-up a few pages after landing still knows where the visit
// came from, and makes every link to a partner site (struo.run, the "Talk to
// us" calendar) leave with a campaign, so struo.run and Cal.com bookings know
// it too. Untagged arrivals carry only the referring host on same-origin
// links. Nothing is stored on the visitor's device.
// The server counts the landing and stores the campaign at sign-up; see
// TuistWeb.Plugs.AttributionPlug.

const CAMPAIGN_PARAMS = ["utm_source", "utm_medium", "utm_campaign", "utm_content", "utm_term", "ref"];

// The production site. Partner links are tagged only there, so self-hosted
// and staging pages send no referrals.
const SITE = "tuist.dev";

// Sites whose links always carry a campaign. struo.run reports its landings
// to tuist.dev (PageviewController) and Cal.com keeps the utm_* parameters
// with each booking.
const PARTNER_HOSTS = ["struo.run", "cal.tuist.dev"];

const hasCampaign = (url) => CAMPAIGN_PARAMS.some((name) => url.searchParams.has(name));
const normalizeHost = (host) => host.replace(/^www\./, "");

function externalReferrerHost(referrer, page) {
  let url;
  try {
    url = new URL(referrer);
  } catch {
    return null;
  }

  const host = normalizeHost(url.hostname);
  if (
    !["http:", "https:"].includes(url.protocol) ||
    host === normalizeHost(page.hostname) ||
    host.length > 200 ||
    !/^[a-z0-9-]+(\.[a-z0-9-]+)*$/.test(host)
  ) {
    return null;
  }

  return host;
}

/**
 * The URL to navigate to instead of `href` from `pageUrl`, or null to leave
 * the link alone. A link within the site gets the visit's campaign or external
 * referring host unless it names a campaign of its own. A partner link gets
 * the visit's campaign over its own tags; from a page without one, it keeps its own tags or is
 * tagged as a cross-site referral from that page. Other sites and jumps
 * within the page are left alone.
 */
export function carryCampaign(href, pageUrl, referrer = "") {
  const page = new URL(pageUrl);

  let target;
  try {
    target = new URL(href, page);
  } catch {
    return null;
  }

  const partner = PARTNER_HOSTS.includes(target.hostname) && normalizeHost(page.hostname) === SITE;
  if (target.origin !== page.origin && !partner) return null;
  // A visit sent here by the partner site (its cross-site tag) is not a
  // campaign to hand back to that site, which would credit itself.
  const returning = partner && page.searchParams.get("utm_source") === target.hostname.replace(/^www\./, "");
  const campaign = returning ? [] : CAMPAIGN_PARAMS.filter((name) => page.searchParams.has(name));
  // A partner link's own tags only name its placement; the visit's campaign
  // is the first touch and replaces them.
  if (hasCampaign(target) && !(partner && campaign.length > 0)) return null;
  if (
    target.origin === page.origin &&
    target.pathname === page.pathname &&
    target.search === "" &&
    target.hash !== ""
  ) {
    return null;
  }

  if (campaign.length > 0) {
    for (const name of CAMPAIGN_PARAMS) target.searchParams.delete(name);
    for (const name of campaign) target.searchParams.set(name, page.searchParams.get(name));
    // `ref` is this site's shorthand for the source; partners read utm_source.
    if (partner && !target.searchParams.has("utm_source")) {
      target.searchParams.set("utm_source", target.searchParams.get("ref"));
      target.searchParams.delete("ref");
    }
  } else if (partner) {
    target.searchParams.set("utm_source", SITE);
    target.searchParams.set("utm_medium", "referral");
    target.searchParams.set("utm_campaign", "cross-site");
    target.searchParams.set("utm_content", page.pathname);
  } else {
    const host = externalReferrerHost(referrer, page);
    if (!host) return null;
    target.searchParams.set("utm_source", host);
    target.searchParams.set("utm_medium", "referral");
  }
  return target.toString();
}

export function initCampaignLinks(doc = document) {
  // Rewrite the link just before the browser follows it. `pointerdown` also
  // covers middle clicks and the context menu's "open in new tab".
  const rewrite = (event) => {
    const link = event.target instanceof Element ? event.target.closest("a[href]") : null;
    if (!link) return;
    const carried = carryCampaign(link.getAttribute("href"), doc.location.href, doc.referrer);
    if (carried) link.setAttribute("href", carried);
  };

  doc.addEventListener("pointerdown", rewrite, true);
  doc.addEventListener("click", rewrite, true);
}
