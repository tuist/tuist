export const locales = ["ar", "es", "ja", "ka", "ko", "ru", "tr", "yue_Hant", "zh_Hans", "zh_Hant"];
export const pages = [
  "about", "brand", "previews", "pricing", "runners", "sandboxes", "tests",
  "acceptable-use-policy", "community", "cookies", "data-act-addendum", "data-processing-addendum",
  "imprint", "longevity", "openness", "privacy", "security", "service-level-addendum", "terms", "trademark-guidelines",
];

export function marketingPath(path) {
  if (path === "/") return true;
  const parts = path.slice(1).split("/");
  if (locales.includes(parts[0])) {
    parts.shift();
    if (!parts.length) return true;
  } else if (/^\/(?:wrapped|blog\/\d{4}\/\d{2}\/\d{2}\/[\w-]+|changelog\/[\w.-]+|(?:build-systems|compare)(?:\/[\w-]+)?|(?:solutions|runners)\/[\w-]+)$/.test(path)) {
    return !path.endsWith(".xml");
  }
  return (parts.length === 1 && pages.includes(parts[0])) || /^(?:customers\/[\w-]+|newsletter\/issues\/\d+)$/.test(parts.join("/"));
}

// Match TuistWeb.Locale's stable ordering, including Chinese region aliases.
export function preferredLocale(header) {
  let best = "en", weight = 0;
  for (const item of header.split(",")) {
    const match = /^([^;]+?)(?:;\s*q=(0(?:\.\d{0,3})?|1(?:\.0{0,3})?))?$/i.exec(item.trim());
    if (!match) continue;
    const q = Number(match[2] ?? 1);
    if (q <= weight) continue;
    const tag = match[1].trim().replaceAll("_", "-").toLowerCase();
    const [language, script] = tag.split("-").filter(Boolean);
    let locale = /^[a-z]{4}$/.test(script ?? "") ? null : language;
    if (/^yue(?:-|$)/.test(tag)) locale = "yue_Hant";
    if (/^zh-(hans|cn|my|sg)/.test(tag)) locale = "zh_Hans";
    if (/^zh-(hant|hk|mo|tw)/.test(tag)) locale = "zh_Hant";
    if (locale === "en" || locales.includes(locale)) {
      best = locale;
      weight = q;
    }
  }
  return best;
}
