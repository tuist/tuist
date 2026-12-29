// Wrangler owns the Worker triggers, not the zone's shared cache ruleset.
import { readdirSync } from "node:fs";
import { locales, pages } from "../../marketing-cache/routes.mjs";

const stage = process.argv[2];
if (!["canary", "full", "bypass"].includes(stage)) throw new Error("Expected canary, full or bypass");
const guides = ["solutions", "runners", "compare", "build-systems"].flatMap(dir =>
  readdirSync(new URL(`../../../server/priv/marketing/agents/${dir}/`, import.meta.url))
    .filter(file => /^[a-z].*\.md$/.test(file))
    .map(file => file === "index.md" ? dir : `${dir}/${file.slice(0, -3)}`));
const paths = stage === "canary" ? ["about"] : [
  "", ...pages, ...guides, "wrapped", "blog/*", "changelog/*", "customers/*", "newsletter/issues/*",
  ...locales.flatMap(locale => [locale, `${locale}/*`]),
];
console.log(JSON.stringify({
  name: "tuist-marketing-cache",
  main: "worker.mjs",
  compatibility_date: "2025-09-01",
  compatibility_flags: ["global_fetch_private_origin"],
  workers_dev: false,
  preview_urls: false,
  observability: { enabled: true, logs: { enabled: true, invocation_logs: false } },
  version_metadata: { binding: "VERSION" },
  vars: { STAGE: stage },
  routes: paths.map(path => ({ pattern: `https://tuist.dev/${path}`, zone_name: "tuist.dev" })),
}, null, 2));
