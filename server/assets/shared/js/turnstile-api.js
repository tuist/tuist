const API_URL = "https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit";
// Global ceiling for how long we wait between the api.js `<script>` being
// appended and its onload callback firing. Well above a slow first-party
// bundle load, comfortably below the point where a user would refresh the
// page on their own. Only relevant when the download finishes but the
// script's own initialization stalls — a network failure surfaces sooner
// through the `<script>` element's error event.
const API_LOAD_TIMEOUT_MS = 10000;

// The api.js callback name Cloudflare invokes via `?onload=`. Cloudflare's
// documented pattern for `render=explicit` under a deferred script tag,
// and the one thing that must be a shared global — `turnstile.render()`
// can't be called until the api.js callback has fired, and the callback
// only fires once for the whole page load.
const ONLOAD_CALLBACK_NAME = "__tuistTurnstileOnLoad";

// Shared, module-level load promise. Every hook mount reads it: if api.js
// is already loading (or loaded), the mount joins the existing wait rather
// than injecting a second `<script>`. Reset to null on a failed load so a
// later mount can retry from a fresh state.
let apiPromise = null;

export function loadApi() {
  if (apiPromise) return apiPromise;

  if (window.turnstile) {
    apiPromise = Promise.resolve(window.turnstile);
    return apiPromise;
  }

  apiPromise = new Promise((resolve, reject) => {
    let timeoutHandle = null;
    const cleanup = () => {
      if (timeoutHandle) window.clearTimeout(timeoutHandle);
      delete window[ONLOAD_CALLBACK_NAME];
    };

    // Cloudflare's `?onload=` is what tells us api.js has finished its own
    // initialization. Using turnstile.ready() alongside `defer` is the
    // combination that threw in the 2026-09-03 outage; this pattern
    // sidesteps it entirely because the callback fires from api.js itself,
    // not from a downstream consumer.
    window[ONLOAD_CALLBACK_NAME] = () => {
      cleanup();
      resolve(window.turnstile);
    };

    const script = document.createElement("script");
    script.src = `${API_URL}&onload=${ONLOAD_CALLBACK_NAME}`;
    script.async = true;
    script.defer = true;
    script.onerror = () => {
      cleanup();
      apiPromise = null;
      reject(new Error("turnstile-api-load-failed"));
    };

    timeoutHandle = window.setTimeout(() => {
      cleanup();
      apiPromise = null;
      reject(new Error("turnstile-api-load-timeout"));
    }, API_LOAD_TIMEOUT_MS);

    document.head.appendChild(script);
  });

  return apiPromise;
}
