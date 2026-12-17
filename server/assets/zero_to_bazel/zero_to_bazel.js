// Zero to Bazel has its own socket and no dashboard scripts.
import "phoenix_html";
import { Socket } from "phoenix";
import { LiveSocket } from "phoenix_live_view";
import { BazelJourney, Journey } from "./journey";
import "./journey.css";

const csrfToken = document.querySelector("meta[name='csrf-token']")?.getAttribute("content");

// Paint before the socket connects; the hook adopts the same renderer.
const journeyRoot = document.querySelector(".journey");
if (journeyRoot) Journey.mount(journeyRoot);

// The landing page is static; only the flow pages mount a LiveView.
if (document.querySelector("[data-phx-main]")) {
  // Same fallback as the dashboard (assets/app/app.js): WebSocket first, long
  // polling behind proxies that drop it; never on localhost, where dev-server
  // restarts would pin the client to long polling.
  const liveSocket = new LiveSocket("/live", Socket, {
    longPollFallbackMs: window.location.host.startsWith("localhost") ? undefined : 30000,
    params: { _csrf_token: csrfToken },
    hooks: { BazelJourney },
  });
  liveSocket.connect();
  window.liveSocket = liveSocket;
}
