// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html";
import { Socket } from "phoenix";
import { LiveSocket } from "phoenix_live_view";
import { hooks as colocatedHooks } from "phoenix-colocated/tuist";
import { Hooks } from "./js/hooks.js";
import { initAnalytics } from "../shared/js/analytics.js";
import { initCampaignLinks } from "../shared/js/campaign-links.mjs";
import { initPageviews } from "../shared/js/pageviews.mjs";
import { registerWebMCPTools } from "../shared/js/webmcp.mjs";
import languageDropdown from "../shared/js/hooks/language-dropdown.js";
import { mountStaticHooks } from "./js/lib/static-hooks.js";
// Individual Noora hooks rather than the prebuilt `noora` runtime: that
// runtime pulls in every hook, including the ECharts-backed chart, and was
// over half of this bundle. The marketing pages render only these.
import NooraCollapsible from "noora/hooks/Collapsible.js";
import NooraDropdown from "noora/hooks/Dropdown.js";
import NooraIconTransition from "noora/hooks/IconTransition.js";
import NooraModal from "noora/hooks/Modal.js";
// Defines the <noora-spinner> and <noora-button-group-indicator> elements.
import "noora/hooks/Spinner.js";
import "noora/hooks/ButtonGroup.js";
import NooraPopover from "noora/hooks/Popover.js";
import NooraScrollArea from "noora/hooks/ScrollArea.js";
import NooraSelect from "noora/hooks/Select.js";
import NooraTable from "noora/hooks/Table.js";
import NooraTabs from "noora/hooks/Tabs.js";
import NooraToggle from "noora/hooks/Toggle.js";
import NooraTooltip from "noora/hooks/Tooltip.js";
import "katex/dist/katex.min.css";
import "./marketing.css";

let csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content");
let cspNonce = document.querySelector("meta[name='csp-nonce']").getAttribute("content");
// Keep this aligned with nginx.ingress.kubernetes.io/proxy-connect-timeout.
const liveSocketFallbackMs = 10000;

const NooraHooks = {
  NooraCollapsible,
  NooraDropdown: languageDropdown(NooraDropdown),
  // Noora.Menu shares the dropdown hook, without the language picker wrapper.
  NooraMenu: NooraDropdown,
  NooraIconTransition,
  NooraModal,
  NooraPopover,
  NooraScrollArea,
  NooraSelect,
  NooraTable,
  NooraTabs,
  NooraToggle,
  NooraTooltip,
};

// Loads a hook on demand, like the KaTeX hook, so its dependencies land in
// their own chunk and only the pages that render it download them. Once the
// module arrives, its callbacks replace this stub on the hook instance.
function lazyHook(load) {
  return {
    mounted() {
      load().then(({ default: hook }) => {
        if (this.lazyHookDestroyed || !this.el.isConnected) return;
        Object.assign(this, hook);
        this.mounted?.();
      });
    },
    destroyed() {
      this.lazyHookDestroyed = true;
    },
  };
}

const hooks = {
  ...NooraHooks,
  ...Hooks,
  NooraDitherWave: lazyHook(() => import("noora/hooks/DitherWave.js")),
  // Dashboard components embedded in the Bazel announcement post: the chart
  // bundles ECharts and the build timeline imports the full Noora runtime.
  NooraChart: lazyHook(() => import("noora/hooks/Chart.js")),
  // Rendered only by the Noora documentation at /noora.
  NooraAvatar: lazyHook(() => import("noora/hooks/Avatar.js")),
  NooraCheckbox: lazyHook(() => import("noora/hooks/Checkbox.js")),
  NooraDatePicker: lazyHook(() => import("noora/hooks/DatePicker/index.js")),
  NooraDigitInput: lazyHook(() => import("noora/hooks/DigitInput.js")),
  PlaceCursorAtEnd: lazyHook(() =>
    import("noora/hooks/hooks.js").then(({ PlaceCursorAtEnd }) => ({ default: PlaceCursorAtEnd })),
  ),
  NooraFilterNumber: lazyHook(() =>
    import("noora/hooks/hooks.js").then(({ NooraFilterNumber }) => ({ default: NooraFilterNumber })),
  ),
  NooraFilterChip: lazyHook(() =>
    import("noora/hooks/hooks.js").then(({ NooraFilterChip }) => ({ default: NooraFilterChip })),
  ),
  NooraFilterValueForm: lazyHook(() =>
    import("noora/hooks/hooks.js").then(({ NooraFilterValueForm }) => ({ default: NooraFilterValueForm })),
  ),
  BuildTimeline: lazyHook(() => import("../app/js/BuildTimeline.js")),
  // The /wrapped world: its renderer and point-cloud generators.
  WrappedWorld: lazyHook(() => import("./js/wrapped/world.js")),
  ...colocatedHooks,
};

let liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: liveSocketFallbackMs,
  // Join/push timeout (default 10s). In dev every dynamic request pays a
  // multi-second code-reloader pass under a global lock, so the first
  // join of a page load can queue 10-25s behind the page's own requests;
  // at the default timeout the client gives up, error-loops, and
  // force-reloads the page, leaving every canvas hook unmounted. 30s lets
  // the join ride out the queue (production joins reply in milliseconds,
  // so the longer ceiling only matters under load, where waiting beats a
  // reload storm anyway).
  timeout: 30000,
  params: { _csrf_token: csrfToken, _csp_nonce: cspNonce },
  hooks,
});
liveSocket.connect();

// The navbar and footer work before (and without) the LiveView join.
mountStaticHooks(hooks, liveSocket);

document.getElementById("home-wrapped-banner")?.addEventListener("phx:hide-end", () => {
  document.getElementById("marketing-home").style.setProperty("--home-banner-height", "0px");
});

// Faro page views, including the ones LiveView navigation produces.
initAnalytics();
initCampaignLinks();
if (globalThis.analytics?.pageviews) initPageviews();

registerWebMCPTools();

window.liveSocket = liveSocket;

// Server-triggered `js-exec` events allow executing a server-declared
// %Phoenix.LiveView.JS{} action declared on a given element attribute.
window.addEventListener("phx:js-exec", ({ detail }) => {
  document.querySelectorAll(detail.to).forEach((el) => {
    liveSocket.execJS(el, el.getAttribute(detail.attr));
  });
});
