import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { beforeEach, test } from "node:test";
import worker from "./worker.mjs";
import { locales, marketingPath, preferredLocale } from "./routes.mjs";

const token = "aB3/".repeat(8);
const marker = "x-tuist-marketing-cache";
const policy = "content-security-policy";
const origin = (extra = {}, status = 200, body = "") => new Response(`<script nonce="${token}"></script>${body}`, {
  status, headers: {
    [marker]: "v1", [policy]: `script-src 'nonce-${token}'; style-src 'nonce-${token}'`,
    "content-type": "text/html; charset=utf-8", "cache-control": "public, max-age=0, must-revalidate", ...extra,
  },
});
let entries, calls, jobs;
beforeEach(() => {
  entries = new Map();
  calls = [];
  jobs = [];
  globalThis.caches = { open: async () => ({
    match: async key => entries.get(key)?.clone(),
    put: async (key, response) => entries.set(key, response),
  }) };
  globalThis.fetch = async (input, init) => {
    calls.push(new Request(input, init));
    return origin();
  };
});
const visit = (path, headers = {}, method = "GET", id = "a") => worker.fetch(
  new Request(`https://tuist.dev${path}`, { headers, method }),
  { VERSION: { id }, STAGE: "full" }, { waitUntil: p => jobs.push(p) },
);

test("the canary only registers about and every exact production route is eligible", () => {
  const script = fileURLToPath(new URL("../flux/cloudflare-config/marketing-worker.mjs", import.meta.url));
  const routes = stage => JSON.parse(execFileSync(process.execPath, [script, stage])).routes.map(r => r.pattern);
  assert.deepEqual(routes("canary"), ["https://tuist.dev/about"]);
  const full = routes("full");
  assert.ok(full.includes("https://tuist.dev/"));
  assert.equal(new Set(full).size, full.length);
  for (const url of full) {
    assert.notEqual(url, "https://tuist.dev/*");
    if (!url.endsWith("*")) assert.ok(marketingPath(new URL(url).pathname), url);
  }
});

test("one cold render, independent nonces and versioned, locale-specific hits", async () => {
  const responses = await Promise.all(Array.from({ length: 20 }, () => visit("/pricing")));
  assert.equal(calls.length, 1);
  responses.push(await visit("/pricing"));
  assert.equal(responses.at(-1).headers.get(marker), "HIT");
  const tokens = new Set();
  for (const response of responses) {
    const html = await response.text();
    const fresh = html.match(/nonce="([^"]+)"/)[1];
    tokens.add(fresh);
    assert.notEqual(fresh, token);
    assert.equal(response.headers.get(policy), `script-src 'nonce-${fresh}'; style-src 'nonce-${fresh}'`);
    assert.equal(response.headers.get("cache-control"), "private, no-store");
  }
  assert.equal(tokens.size, responses.length);
  assert.equal(await (await visit("/pricing", {}, "HEAD")).text(), "");
  await visit("/ko/pricing");
  await visit("/pricing", {}, "GET", "b");
  assert.equal(calls.length, 3);
});

test("root handles weights, aliases, ties and unsupported languages before lookup", async () => {
  for (const locale of locales) {
    assert.equal(preferredLocale(locale), locale);
    assert.ok(marketingPath(`/${locale}/previews`));
  }
  assert.equal(preferredLocale("de, ko;q=0, en-US;q=0.5, ja;q=0.5"), "en");
  assert.equal(preferredLocale("zh-CN"), "zh_Hans");
  await visit("/");
  assert.equal(calls[0].headers.get("accept-language"), "en");
  const redirect = await visit("/", { "accept-language": "es;q=0.2, zh-TW;q=0.8" });
  assert.equal(redirect.status, 302);
  assert.equal(redirect.headers.get("location"), "/zh_Hant");
  assert.equal(calls.length, 1);
});

test("personalized, crawler, mutation and alternate requests never read or populate the cache", async () => {
  await visit("/about");
  for (const headers of [{ cookie: "tuist_locale=es" }, { authorization: "Bearer x" }, { accept: "text/markdown" }, { "x-tuist-known-bot": "true" }, { range: "bytes=1-10" }]) {
    await visit("/about", headers);
    assert.equal(calls.at(-1).headers.get("x-tuist-marketing-template"), null);
  }
  await visit("/about", {}, "POST");
  assert.equal(calls.at(-1).method, "POST");
  for (const path of ["/about?utm_source=x", "/newsletter/verify", "/download", "/cache", "/globe", "/blog", "/changelog/rss.xml", "/acme/project", "/es/docs", "/es/customers/a/b", "/api/registry/x"]) {
    await visit(path);
    assert.equal(calls.at(-1).url, `https://tuist.dev${path}`);
  }
  assert.equal(entries.size, 1);
});

test("unmarked, stateful, non-HTML, private and failed fills are never shared", async () => {
  for (const args of [[{ [marker]: "" }], [{ "set-cookie": "x=1" }], [{ "cache-control": "private, no-store" }], [{ "content-type": "text/markdown" }], [{ [policy]: "" }], [{}, 500], [{}, 200, "data-phx-session"]]) {
    let count = 0;
    globalThis.fetch = async () => { count++; return origin(...args); };
    const pair = await Promise.all([visit("/tests"), visit("/tests")]);
    assert.equal(count, 2);
    assert.notEqual(pair[0], pair[1]);
    assert.equal(entries.size, 0);
  }
});

test("stale homepage survives failed refresh, then refreshes in the background", async () => {
  await visit("/");
  const stored = [...entries.values()][0];
  stored.headers.set("x-tuist-stored-at", String(Date.now() - 61000));
  globalThis.fetch = async () => origin({}, 503);
  assert.equal((await visit("/")).headers.get(marker), "STALE");
  await Promise.all(jobs);
  globalThis.fetch = async () => origin({}, 200, "updated");
  assert.equal((await visit("/")).headers.get(marker), "STALE");
  await Promise.all(jobs);
  assert.match(await (await visit("/")).text(), /updated/);
});
