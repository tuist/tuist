// Plays a macOS sandbox's whole screen from simstream's `display` mode
// (infra/simstream/README.md) and sends mouse, scroll and keyboard input
// back. The LiveView pushes `desktop-view` with the gateway WebSocket URL,
// which carries a grant for this page, and simstream's token, sent as the
// subprotocol `token.<token>`. Frames are `[type][payload]`: 1 avcC, 2 key
// frame, 3 delta frame, in AVCC, which WebCodecs decodes.
//
// Printable characters go as text, so the viewer's keyboard layout decides
// what is typed; other keys, and keys pressed with Command or Control, go as
// HID usages, so shortcuts reach the Mac. Cmd+V pastes the viewer's
// clipboard through the Mac's pasteboard.
import { usages as simulatorUsages } from "./SimulatorScreen.js";

const usages = {
  ...simulatorUsages,
  MetaLeft: 0xe3,
  MetaRight: 0xe7,
  ...Object.fromEntries(Array.from({ length: 12 }, (_, index) => [`F${index + 1}`, 0x3a + index])),
};
const maxReopens = 5;
// Pixels a wheel line or page scrolls, for browsers that report those.
const lineHeight = 16;

export default {
  mounted() {
    this.canvas = this.el.querySelector("canvas");
    this.context = this.canvas.getContext("2d");
    this.label = this.el.querySelector('[data-part="status"] [data-part="label"]');
    this.reopens = 0;
    this.listeners = [];

    if (typeof VideoDecoder === "undefined") {
      this.setState("failed", this.el.dataset.statusUnsupported);
      return;
    }

    this.handleEvent("desktop-view", ({ url, token }) => this.connect(url, token));
    this.handleEvent("desktop-failed", ({ message }) => this.setState("failed", message));
    this.installInput();
    this.setState("connecting", this.el.dataset.statusConnecting);
  },

  destroyed() {
    this.closed = true;
    this.socket?.close();
    this.closeDecoder();
    this.listeners.forEach(([target, type, listener]) => target.removeEventListener(type, listener));
  },

  listen(target, type, listener, options) {
    target.addEventListener(type, listener, options);
    this.listeners.push([target, type, listener]);
  },

  setState(state, label) {
    this.el.dataset.state = state;
    if (label !== undefined && this.label) this.label.textContent = label;
  },

  connect(url, token) {
    this.socket?.close();
    const socket = new WebSocket(url, [`token.${token}`]);
    socket.binaryType = "arraybuffer";
    this.socket = socket;
    socket.onmessage = (event) => typeof event.data !== "string" && this.receive(new Uint8Array(event.data));
    socket.onclose = () => {
      if (this.closed || socket !== this.socket) return;
      this.socket = null;
      this.closeDecoder();
      if (this.reopens >= maxReopens) {
        this.setState("failed", this.el.dataset.statusReconnecting);
        return;
      }
      this.reopens += 1;
      this.setState("reconnecting", this.el.dataset.statusReconnecting);
      setTimeout(() => !this.closed && this.pushEvent("reopen", {}), 500 * this.reopens);
    };
  },

  receive(bytes) {
    const type = bytes[0];
    const payload = bytes.subarray(1);
    if (type === 1) {
      this.configure(payload);
    } else if ((type === 2 || type === 3) && this.decoder?.state === "configured") {
      if (type === 3 && this.needsKeyFrame) return;
      this.needsKeyFrame = false;
      this.timestamp = (this.timestamp || 0) + 1;
      this.decoder.decode(
        new EncodedVideoChunk({ type: type === 2 ? "key" : "delta", timestamp: this.timestamp, data: payload }),
      );
    }
  },

  configure(avcC) {
    this.closeDecoder();
    const hex = (byte) => byte.toString(16).padStart(2, "0");
    this.decoder = new VideoDecoder({
      output: (frame) => this.draw(frame),
      error: () => this.socket?.close(),
    });
    this.decoder.configure({
      codec: `avc1.${hex(avcC[1])}${hex(avcC[2])}${hex(avcC[3])}`,
      description: avcC.slice(),
      optimizeForLatency: true,
    });
    this.needsKeyFrame = true;
  },

  closeDecoder() {
    if (this.decoder && this.decoder.state !== "closed") this.decoder.close();
    this.decoder = null;
  },

  draw(frame) {
    const { displayWidth: width, displayHeight: height } = frame;
    if (this.canvas.width !== width || this.canvas.height !== height) {
      this.canvas.width = width;
      this.canvas.height = height;
      this.el.style.setProperty("--desktop-aspect", `${width} / ${height}`);
    }
    this.context.drawImage(frame, 0, 0);
    frame.close();
    if (this.el.dataset.state !== "streaming") {
      this.reopens = 0;
      this.setState("streaming");
    }
  },

  send(message) {
    if (this.socket?.readyState === WebSocket.OPEN) this.socket.send(JSON.stringify(message));
  },

  // The pointer's position on the screen, from 0 to 1.
  point(event) {
    const rect = this.canvas.getBoundingClientRect();
    if (rect.width === 0 || rect.height === 0) return null;
    const clamp = (value) => Math.min(Math.max(value, 0), 1);
    return { x: clamp((event.clientX - rect.left) / rect.width), y: clamp((event.clientY - rect.top) / rect.height) };
  },

  installInput() {
    const mouse = (event, phase, button) => {
      const point = this.point(event);
      if (point) this.send({ t: "mouse", ...point, p: phase, ...(button === undefined ? {} : { b: button }) });
    };

    // Moves are sent once per animation frame at most.
    let pendingMove = null;
    this.listen(this.canvas, "pointermove", (event) => {
      const first = pendingMove === null;
      pendingMove = event;
      if (!first) return;
      requestAnimationFrame(() => {
        const move = pendingMove;
        pendingMove = null;
        mouse(move, 1, this.pressed);
      });
    });
    this.listen(this.canvas, "pointerdown", (event) => {
      if (event.button > 2 || this.pressed !== undefined) return;
      event.preventDefault();
      this.el.focus({ preventScroll: true });
      this.canvas.setPointerCapture(event.pointerId);
      this.pressed = event.button;
      mouse(event, 0, event.button);
    });
    const release = (event, cancelled = false) => {
      if (this.pressed === undefined || (!cancelled && event.button !== this.pressed)) return;
      mouse(event, 2, this.pressed);
      this.pressed = undefined;
    };
    this.listen(this.canvas, "pointerup", (event) => release(event));
    this.listen(this.canvas, "pointercancel", (event) => release(event, true));
    this.listen(this.canvas, "contextmenu", (event) => event.preventDefault());
    this.listen(
      this.canvas,
      "wheel",
      (event) => {
        event.preventDefault();
        const point = this.point(event);
        if (!point) return;
        const scale = event.deltaMode === 1 ? lineHeight : event.deltaMode === 2 ? this.canvas.offsetHeight : 1;
        this.send({ t: "scroll", ...point, dx: event.deltaX * scale, dy: event.deltaY * scale });
      },
      { passive: false },
    );

    const key = (event, down) => {
      if (event.isComposing) return;
      // Paste arrives as a `paste` event with the viewer's clipboard.
      if (event.metaKey && event.code === "KeyV") return;
      const printable = [...event.key].length === 1 && !event.metaKey && !event.ctrlKey;
      if (printable) {
        event.preventDefault();
        if (down) this.send({ t: "text", s: event.key });
        return;
      }
      const usage = usages[event.code];
      if (usage === undefined) return;
      event.preventDefault();
      // Browsers on a Mac send no keyup for a key pressed while Command is
      // down, so a shortcut's key goes down and up at once.
      if (event.metaKey && !event.code.startsWith("Meta")) {
        if (down) [true, false].forEach((d) => this.send({ t: "key", u: usage, d }));
        return;
      }
      if (down) held.add(usage);
      else held.delete(usage);
      this.send({ t: "key", u: usage, d: down });
    };
    // Keys still down when the page loses focus would stay down on the Mac.
    const held = new Set();
    this.listen(this.el, "keydown", (event) => key(event, true));
    this.listen(this.el, "keyup", (event) => key(event, false));
    this.listen(this.el, "blur", () => {
      held.forEach((usage) => this.send({ t: "key", u: usage, d: false }));
      held.clear();
    });
    this.listen(this.el, "paste", (event) => {
      const text = event.clipboardData?.getData("text/plain");
      if (!text) return;
      event.preventDefault();
      this.send({ t: "paste", s: text });
    });
  },
};
