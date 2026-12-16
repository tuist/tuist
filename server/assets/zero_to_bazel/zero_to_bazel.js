// Zero to Bazel's pages stand apart from the dashboard: only the LiveView
// client, so a run's progress streams in. The pages carry no styles yet.
import "phoenix_html";
import { Socket } from "phoenix";
import { LiveSocket } from "phoenix_live_view";

const csrfToken = document.querySelector("meta[name='csrf-token']")?.getAttribute("content");

// The landing page is static; only the flow pages mount a LiveView.
if (document.querySelector("[data-phx-main]")) {
  // Same fallback as the dashboard (assets/app/app.js): WebSocket first, long
  // polling behind proxies that drop it; never on localhost, where dev-server
  // restarts would pin the client to long polling.
  const liveSocket = new LiveSocket("/live", Socket, {
    longPollFallbackMs: window.location.host.startsWith("localhost") ? undefined : 30000,
    params: { _csrf_token: csrfToken },
  });
  liveSocket.connect();
  window.liveSocket = liveSocket;
}
