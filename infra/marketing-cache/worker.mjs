import { marketingPath, preferredLocale } from "./routes.mjs";

const fills = new Map();
const policy = "content-security-policy";
const storedAt = "x-tuist-stored-at";

function eligible(request) {
  const h = request.headers;
  return ["GET", "HEAD"].includes(request.method) && !new URL(request.url).search &&
    !["cookie", "authorization", "range", "upgrade", "if-match", "if-none-match", "if-modified-since", "if-unmodified-since"].some(k => h.has(k)) &&
    !/no-cache|no-store|max-age=0/i.test(h.get("cache-control") ?? "") &&
    h.get("x-tuist-known-bot") !== "true" && !h.get("x-tuist-bot-category") &&
    !request.cf?.verifiedBotCategory && !request.cf?.botManagement?.verifiedBot &&
    /^(?:text\/html|\*\/\*)(?:,|;|$)/i.test(h.get("accept") ?? "*/*") && !/markdown|text\/plain/i.test(h.get("accept"));
}

function nonce(headers) {
  return headers.get(policy)?.match(/'nonce-([a-zA-Z0-9+/]{32})'/)?.[1];
}

async function fill(cache, key, url) {
  // No caller-controlled headers, cookies, redirects or ordinary CDN cache.
  const response = await fetch(url, {
    cache: "no-store", redirect: "manual",
    headers: { accept: "text/html", "accept-language": "en", "x-tuist-marketing-template": "1" },
  });
  const h = response.headers;
  const token = nonce(h);
  if (response.status !== 200 || h.get("x-tuist-marketing-cache") !== "v1" || h.has("set-cookie") ||
      !/^text\/html(?:;|$)/i.test(h.get("content-type")) || h.get("cache-control") !== "public, max-age=0, must-revalidate" ||
      h.has("cloudflare-cdn-cache-control") || h.has("cdn-cache-control") ||
      h.get("vary")?.includes("*") || !token) return { response };

  const html = await response.text();
  const headers = new Headers(h);
  for (const name of ["content-length", "content-encoding", "etag", "last-modified", "age", "date", "x-request-id", "server-timing", "cf-cache-status", "x-tuist-marketing-cache", "vary"]) headers.delete(name);
  if (!html.includes(token) || /data-phx-session|name="csrf-token"|name="_csrf_token"[^>]*value="[^"]+"/.test(html)) {
    headers.set("cache-control", "private, no-store");
    return { response: new Response(html, { headers }) };
  }
  headers.set(storedAt, String(Date.now()));
  headers.set("cache-control", "public, max-age=3600");
  const template = { html, headers: [...headers] };
  try {
    await cache.put(key, new Response(html, { headers }));
  } catch (error) {
    console.error("Marketing cache write failed", error.message);
  }
  return { template };
}

function deliver(template, method, status) {
  console.info({ marketingCache: status });
  const headers = new Headers(template.headers);
  const old = nonce(headers);
  const fresh = btoa(String.fromCharCode(...crypto.getRandomValues(new Uint8Array(24))));
  headers.set(policy, headers.get(policy).replaceAll(old, fresh));
  headers.delete(storedAt);
  headers.delete("age");
  headers.delete("content-length");
  headers.set("cache-control", "private, no-store");
  headers.set("x-tuist-marketing-cache", status);
  return new Response(method === "HEAD" ? null : template.html.replaceAll(old, fresh), { headers });
}

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    if (url.origin !== "https://tuist.dev" || !marketingPath(url.pathname)) return fetch(request);
    const active = env.STAGE === "full" || (env.STAGE === "canary" && url.pathname === "/about");
    if (!active || !eligible(request)) return fetch(request, { cache: "no-store" });
    if (url.pathname === "/") {
      const locale = preferredLocale(request.headers.get("accept-language") ?? "");
      if (locale !== "en") return new Response(null, { status: 302, headers: { location: `/${locale}`, "cache-control": "private, no-store" } });
    }

    const key = `${url.origin}/__marketing/${env.VERSION.id}${url.pathname}`;
    let cache, hit;
    try {
      cache = await caches.open("marketing-html");
      hit = await cache.match(key);
    } catch (error) {
      console.error("Marketing cache lookup failed", error.message);
      return fetch(request, { cache: "no-store" });
    }
    const ttl = url.pathname === "/" || /^\/[a-z]{2,3}(?:_\w+)?$/.test(url.pathname) ? 60 : 900;
    const stale = hit && Date.now() - Number(hit.headers.get(storedAt)) >= ttl * 1000;
    if (hit && !stale) return deliver({ html: await hit.text(), headers: hit.headers }, request.method, "HIT");

    // Only plain data can cross Worker request contexts. A private response
    // belongs to its initiating request and must never be returned to waiters.
    let pending = fills.get(key);
    const owner = !pending;
    if (owner) {
      pending = fill(cache, key, url.href).finally(() => fills.delete(key));
      fills.set(key, pending);
      ctx.waitUntil(pending.then(() => {}, error => console.error("Marketing fill failed", error.message)));
    }
    if (hit) return deliver({ html: await hit.text(), headers: hit.headers }, request.method, "STALE");
    const { template, response } = await pending;
    if (template) return deliver(template, request.method, owner ? "MISS" : "COALESCED");
    if (!owner) return fetch(request, { cache: "no-store" });
    return request.method === "HEAD" ? new Response(null, response) : response;
  },
};
