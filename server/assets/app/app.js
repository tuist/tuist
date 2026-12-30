// If you want to use Phoenix channels, run `mix help phx.gen.channel`
// to get started and then uncomment the line below.
// import "./user_socket.js"

// You can include dependencies in two ways.
//
// The simplest option is to put them in assets/vendor and
// import them using relative paths:
//
//     import "../vendor/some-package.js"
//
// Alternatively, you can `npm install some-package --prefix assets` and import
// them using a path starting with the package name:
//
//     import "some-package"
//

// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html";
// Establish Phoenix Socket and LiveView configuration.
import { Socket } from "phoenix";
import { LiveSocket } from "phoenix_live_view";
import topbar from "./js/vendor/topbar.js";
import Noora from "noora";
import "./app.css";
import ThemeSwitcher, { ThemeToggle, observeThemeChanges } from "./js/ThemeSwitcher.js";
import ImageFallback from "./js/ImageFallback.js";
import CheckGraph from "./js/CheckGraph.mjs";
import CheckLog from "./js/CheckLog.mjs";
import CheckTimeline from "./js/CheckTimeline.mjs";
import PageFavicon from "./js/PageFavicon.mjs";
import JSONInput from "./js/JSONInput.mjs";
import DashboardSearch from "./js/DashboardSearch.mjs";
import DeeplinkValidation from "./js/DeeplinkValidation.js";
import Clipboard from "./js/Clipboard.js";
import BundleSizeSunburstChartLegend from "./js/BundleSizeSunburstChartLegend.js";
import VideoPlayer from "./js/VideoPlayer.js";
import BuildTimeline from "./js/BuildTimeline.js";
import TimelineSeek from "./js/TimelineSeek.js";
import BlurOnClick from "./js/BlurOnClick.js";
import ScrollIntoView from "./js/ScrollIntoView.js";
import SnapshotCompare from "./js/SnapshotCompare.js";
import SnapshotFullscreen from "./js/SnapshotFullscreen.js";
import StopPropagationOnDrag from "./js/StopPropagationOnDrag.js";
import StopRowNavigate from "./js/StopRowNavigate.js";
import SelectSlackChannelPopup from "./js/SelectSlackChannelPopup.js";
import PublicProjectCTABanner from "./js/PublicProjectCTABanner.js";
import TextAttachmentContent from "./js/hooks/TextAttachmentContent.js";
import SubmitOnCmdEnter from "./js/SubmitOnCmdEnter.js";
import CopyToClipboard from "./js/CopyToClipboard.js";
import DownloadAsFile from "./js/DownloadAsFile.js";
import ScrollToTail from "./js/ScrollToTail.js";
import RunnerMetricsHighlight from "./js/RunnerMetricsHighlight.js";
import RunnerShellTerminal from "./js/RunnerShellTerminal.js";
import RunnerVNCClient from "./js/RunnerVNCClient.js";
import RunnerVNCFullscreen from "./js/RunnerVNCFullscreen.js";
import SimulatorFeed from "./js/SimulatorFeed.js";
import SimulatorNetwork from "./js/SimulatorNetwork.js";
import SimulatorPanel from "./js/SimulatorPanel.js";
import SimulatorScreen from "./js/SimulatorScreen.js";
import DesktopScreen from "./js/DesktopScreen.js";
import Turnstile from "./js/Turnstile.js";
import CastleToken from "./js/CastleToken.mjs";
import RadarSession from "./js/RadarSession.mjs";
import { setupQueryMemory } from "./js/QueryMemory.js";
import { trackBrowserSessionPath } from "./js/BrowserSessionPath.mjs";
import { getUserLocale } from "./js/UserLocale.js";
import { getUserTimezone } from "./js/UserTimezone.js";
import { GoogleOneTap } from "../shared/js/hooks/google-one-tap.js";
import { initPasskeys, PasskeyLogin } from "./js/Passkeys.js";
import { initAnalytics } from "../shared/js/analytics.js";
import { registerNavigationTools, registerWebMCPTools } from "../shared/js/webmcp.mjs";
import { copyTextToClipboard } from "../shared/js/clipboard.js";

let csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content");
let cspNonce = document.querySelector("meta[name='csp-nonce']").getAttribute("content");

let Hooks = {};
Hooks.GoogleOneTap = GoogleOneTap;
Hooks.ImageFallback = ImageFallback;
Hooks.CheckGraph = CheckGraph;
Hooks.CheckLog = CheckLog;
Hooks.CheckTimeline = CheckTimeline;
Hooks.PageFavicon = PageFavicon;
Hooks.JSONInput = JSONInput;
Hooks.DashboardSearch = DashboardSearch;
Hooks.Clipboard = Clipboard;
Hooks.DeeplinkValidation = DeeplinkValidation;
Hooks.BundleSizeSunburstChartLegend = BundleSizeSunburstChartLegend;
Hooks.VideoPlayer = VideoPlayer;
Hooks.TimelineSeek = TimelineSeek;
Hooks.BuildTimeline = BuildTimeline;
Hooks.BlurOnClick = BlurOnClick;
Hooks.ScrollIntoView = ScrollIntoView;
Hooks.SnapshotCompare = SnapshotCompare;
Hooks.SnapshotFullscreen = SnapshotFullscreen;
Hooks.StopPropagationOnDrag = StopPropagationOnDrag;
Hooks.StopRowNavigate = StopRowNavigate;
Hooks.SelectSlackChannelPopup = SelectSlackChannelPopup;
Hooks.PublicProjectCTABanner = PublicProjectCTABanner;
Hooks.TextAttachmentContent = TextAttachmentContent;
Hooks.SubmitOnCmdEnter = SubmitOnCmdEnter;
Hooks.CopyToClipboard = CopyToClipboard;
Hooks.DownloadAsFile = DownloadAsFile;
Hooks.ScrollToTail = ScrollToTail;
Hooks.RunnerMetricsHighlight = RunnerMetricsHighlight;
Hooks.RunnerShellTerminal = RunnerShellTerminal;
Hooks.RunnerVNCClient = RunnerVNCClient;
Hooks.SimulatorFeed = SimulatorFeed;
Hooks.SimulatorNetwork = SimulatorNetwork;
Hooks.SimulatorPanel = SimulatorPanel;
Hooks.SimulatorScreen = SimulatorScreen;
Hooks.DesktopScreen = DesktopScreen;
Hooks.RunnerVNCFullscreen = RunnerVNCFullscreen;
Hooks.Turnstile = Turnstile;
Hooks.CastleToken = CastleToken;
Hooks.RadarSession = RadarSession;
Hooks.PasskeyLogin = PasskeyLogin;

observeThemeChanges();
Hooks.ThemeSwitcher = ThemeSwitcher;
Hooks.ThemeToggle = ThemeToggle;

// Give WebSocket connections enough time to outlive the ingress timeout and
// retry before falling back. Matching the two timeouts creates a race where a
// slow connection gets permanently pinned to long polling.
const liveSocketFallbackMs = 30000;

// On localhost, the WebSocket drops every time the dev server restarts or the
// live reloader fires. With longpoll fallback enabled, the client gives
// up on WebSocket too quickly and pins itself to longpoll, which then loops
// into `exceeded 10 consecutive reloads. Entering failsafe mode`. See
// https://elixirforum.com/t/liveview-falls-back-to-longpoll-after-dev-server-restart/61736
const browserSessionPath = trackBrowserSessionPath(window);
let liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: window.location.host.startsWith("localhost") ? undefined : liveSocketFallbackMs,
  params: () => ({
    _csrf_token: csrfToken,
    _csp_nonce: cspNonce,
    user_locale: getUserLocale(),
    user_timezone: getUserTimezone(),
    tuist_return_to: browserSessionPath(),
  }),
  hooks: { ...Hooks, ...Noora.Hooks },
});

// Show progress bar on live navigation and form submits
// topbar draws on a canvas and can't resolve var() or light-dark(), so
// resolve the color through a probe element, which the browser evaluates
// against the current color scheme. Resolved on every show so runtime theme
// switches are picked up.
function loadingBarColor() {
  const probe = document.createElement("div");
  probe.style.color = "light-dark(var(--noora-purple-500), var(--noora-purple-400))";
  document.body.appendChild(probe);
  const color = getComputedStyle(probe).color;
  probe.remove();
  return color || "#29d";
}

topbar.config({
  shadowColor: "rgba(0, 0, 0, .3)",
});
window.addEventListener("phx:page-loading-start", (_info) => {
  topbar.config({ barColors: { 0: loadingBarColor() } });
  topbar.show(300);
});
window.addEventListener("phx:page-loading-stop", (info) => {
  topbar.hide();
  // The content pane is its own scroll container, so LiveView's document
  // scroll reset on live navigation doesn't reach it. Patches keep their
  // scroll position, matching document behavior.
  if (info.detail?.kind === "redirect") {
    document.querySelector(".layout__content")?.scrollTo(0, 0);
  }

  // Reveal the active tab without scrolling the page to tab bars below the fold.
  for (const bar of document.querySelectorAll(".layout__content .noora-tab-menu-horizontal")) {
    const selected = bar.querySelector(":scope > [data-selected]");
    if (!selected || bar.scrollWidth <= bar.clientWidth) continue;
    const tab = selected.getBoundingClientRect();
    const bounds = bar.getBoundingClientRect();
    if (tab.left < bounds.left || tab.right > bounds.right) {
      bar.scrollBy(tab.left - bounds.left + (tab.width - bounds.width) / 2, 0);
    }
  }
});

// connect if there are any LiveViews on the page
liveSocket.connect();

setupQueryMemory();

document.addEventListener("submit", async (event) => {
  const form = event.target;
  const modal = document.getElementById(form.dataset.recoveryModal);
  if (!modal?.showModal) return;
  event.preventDefault();
  const status = form.querySelector("[data-enrollment-status]");
  const button = event.submitter;
  if (button?.disabled) return;
  if (button) button.disabled = true;
  status.textContent = "";
  try {
    // Keep the controller's CSRF protection, session rotation and no-store
    // response. Plaintext codes live only in the response and this dialog,
    // never in a LiveView session, URL or browser storage.
    const response = await fetch(form.action, { method: "POST", body: new FormData(form) });
    const responseDocument = new DOMParser().parseFromString(await response.text(), "text/html");
    if (!response.ok) {
      status.textContent = responseDocument.querySelector(".noora-alert")?.textContent || form.dataset.error;
      if (button) button.disabled = false;
      return;
    }
    const content = responseDocument.querySelector("#user-security-settings");
    if (!content?.querySelector("#mfa-recovery-codes")) {
      window.location.assign(response.url);
      return;
    }
    // The factor change revoked the socket's session. Keep the settings
    // backdrop frozen until the acknowledgement link loads the new session.
    liveSocket.disconnect();
    const sourceModal = document.getElementById(form.dataset.sourceModal);
    delete sourceModal.dataset.onOpenChange;
    window.dispatchEvent(new CustomEvent("phx:close-modal", { detail: { id: sourceModal.id } }));
    modal.querySelector("[data-recovery-content]").replaceChildren(content);
    modal.addEventListener("cancel", (event) => event.preventDefault());
    modal.addEventListener("keydown", (event) => {
      if (event.key === "Escape") event.preventDefault();
    });
    modal.showModal();
  } catch {
    status.textContent = form.dataset.error;
    if (button) button.disabled = false;
  }
});

document.addEventListener("click", async (event) => {
  const button = event.target.closest("[data-copy-setup-key], [data-copy-recovery-codes]");
  if (!button) return;
  const key = document.getElementById("mfa-setup-key");
  const codes = document.getElementById("mfa-recovery-codes");
  const status = document.querySelector("[data-copy-status]");
  const text = button.hasAttribute("data-copy-setup-key")
    ? key.value
    : Array.from(codes.querySelectorAll("code"), (code) => code.textContent).join("\n");
  status.textContent = "";
  try {
    await copyTextToClipboard(text, { container: button.closest("dialog") || document.body });
    status.textContent = button.dataset.copySuccess;
    button.setAttribute("aria-label", button.dataset.copySuccess);
  } catch {
    if (button.hasAttribute("data-copy-setup-key")) {
      key.focus();
      key.select();
    } else {
      const range = document.createRange();
      range.selectNodeContents(codes);
      window.getSelection().removeAllRanges();
      window.getSelection().addRange(range);
    }
    status.textContent = button.dataset.copyFailure;
  }
});

initAnalytics();
initPasskeys();

registerWebMCPTools();
registerNavigationTools();

// Replace the browser URL without triggering handle_params (which push_patch would do),
// avoiding unnecessary assign_async re-fetches when switching widgets.
window.addEventListener("phx:replace-url", (e) => {
  history.replaceState(history.state, "", e.detail.url);
});

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket;

// Server-triggered `js-exec` events allow executing a server-declared
// %Phoenix.LiveView.JS{} action declared on a given element attribute.
window.addEventListener("phx:js-exec", ({ detail }) => {
  document.querySelectorAll(detail.to).forEach((el) => {
    liveSocket.execJS(el, el.getAttribute(detail.attr));
  });
});
