// Plays a cloud simulator's simstream view (infra/simstream/README.md) and
// sends input back. The LiveView pushes `simulator-view` with the gateway
// WebSocket URL, which carries a grant for this page, and simstream's token,
// sent as the subprotocol `token.<token>`. Frames are `[type][payload]`:
// 1 avcC, 2 key frame, 3 delta frame, in AVCC, which WebCodecs decodes.

// KeyboardEvent.code (physical position) to HID keyboard usage (page 0x07).
const usages = (() => {
  const map = {};
  "ABCDEFGHIJKLMNOPQRSTUVWXYZ".split("").forEach((letter, index) => (map[`Key${letter}`] = 0x04 + index));
  "1234567890".split("").forEach((digit, index) => (map[`Digit${digit}`] = 0x1e + index));
  Object.assign(map, {
    Enter: 0x28,
    Escape: 0x29,
    Backspace: 0x2a,
    Tab: 0x2b,
    Space: 0x2c,
    Minus: 0x2d,
    Equal: 0x2e,
    BracketLeft: 0x2f,
    BracketRight: 0x30,
    Backslash: 0x31,
    Semicolon: 0x33,
    Quote: 0x34,
    Backquote: 0x35,
    Comma: 0x36,
    Period: 0x37,
    Slash: 0x38,
    CapsLock: 0x39,
    IntlBackslash: 0x64,
    NumpadEnter: 0x58,
    Home: 0x4a,
    PageUp: 0x4b,
    Delete: 0x4c,
    End: 0x4d,
    PageDown: 0x4e,
    ArrowRight: 0x4f,
    ArrowLeft: 0x50,
    ArrowDown: 0x51,
    ArrowUp: 0x52,
    ControlLeft: 0xe0,
    ShiftLeft: 0xe1,
    AltLeft: 0xe2,
    ControlRight: 0xe4,
    ShiftRight: 0xe5,
    AltRight: 0xe6,
  });
  return map;
})();
const leftCommand = 0xe3;
const maxReopens = 5;

export default {
  mounted() {
    this.canvas = this.el.querySelector("canvas");
    this.context = this.canvas.getContext("2d");
    this.label = this.el.querySelector('[data-part="status"] [data-part="label"]');
    this.reopens = 0;

    if (typeof VideoDecoder === "undefined") {
      this.setState("failed", this.el.dataset.statusUnsupported);
      return;
    }

    this.handleEvent("simulator-view", ({ url, token }) => this.connect(url, token));
    this.handleEvent("simulator-failed", ({ message }) => this.setState("failed", message));
    this.installInput();
    this.setState("connecting", this.el.dataset.statusConnecting);
  },

  destroyed() {
    this.closed = true;
    this.socket?.close();
    this.closeDecoder();
    this.buttons?.forEach(([button, listener]) => button.removeEventListener("click", listener));
  },

  setState(state, label) {
    this.el.dataset.state = state;
    if (label !== undefined && this.label) this.label.textContent = label;
    const pill = document.getElementById("simulator-connection");
    if (pill) {
      pill.dataset.state = state;
      const text = this.el.dataset[`label${state[0].toUpperCase()}${state.slice(1)}`];
      const target = pill.querySelector('[data-part="connection-label"]');
      if (text && target) target.textContent = text;
    }
  },

  saveScreenshot() {
    if (this.el.dataset.state !== "streaming") return;
    const link = document.createElement("a");
    const stamp = new Date().toISOString().replace(/[:.]/g, "-");
    link.download = `${this.el.dataset.screenshotName || "simulator"}-${stamp}.png`;
    link.href = this.canvas.toDataURL("image/png");
    link.click();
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
      this.el.style.setProperty("--simulator-aspect", `${width} / ${height}`);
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

  installInput() {
    const touch = (event, phase) => {
      const rect = this.canvas.getBoundingClientRect();
      if (rect.width === 0 || rect.height === 0) return;
      const x = Math.min(Math.max((event.clientX - rect.left) / rect.width, 0), 1);
      const y = Math.min(Math.max((event.clientY - rect.top) / rect.height, 0), 1);
      const message = { t: "touch", x, y, p: phase };
      if (event.altKey) Object.assign(message, { x2: 1 - x, y2: 1 - y });
      this.send(message);
    };

    this.canvas.addEventListener("pointerdown", (event) => {
      if (event.button !== 0) return;
      event.preventDefault();
      this.el.focus({ preventScroll: true });
      this.canvas.setPointerCapture(event.pointerId);
      this.touching = true;
      touch(event, 0);
    });
    this.canvas.addEventListener("pointermove", (event) => this.touching && touch(event, 1));
    const end = (event) => {
      if (!this.touching) return;
      this.touching = false;
      touch(event, 2);
    };
    this.canvas.addEventListener("pointerup", end);
    this.canvas.addEventListener("pointercancel", end);
    this.canvas.addEventListener("contextmenu", (event) => event.preventDefault());

    const key = (event, down) => {
      if (event.metaKey) {
        // Paste arrives as a `paste` event; other Cmd shortcuts go to iOS.
        if (!down || event.code === "KeyV" || event.code.startsWith("Meta")) return;
        const usage = usages[event.code];
        if (usage === undefined) return;
        event.preventDefault();
        [
          [leftCommand, true],
          [usage, true],
          [usage, false],
          [leftCommand, false],
        ].forEach(([u, d]) => this.send({ t: "key", u, d }));
        return;
      }
      const usage = usages[event.code];
      if (usage === undefined || (down && event.repeat)) return;
      event.preventDefault();
      this.send({ t: "key", u: usage, d: down });
    };
    this.el.addEventListener("keydown", (event) => key(event, true));
    this.el.addEventListener("keyup", (event) => key(event, false));
    this.el.addEventListener("paste", (event) => {
      const text = event.clipboardData?.getData("text/plain");
      if (!text) return;
      event.preventDefault();
      this.send({ t: "paste", s: text });
    });

    const page = this.el.closest("#simulator") || document;
    this.buttons = [...page.querySelectorAll("[data-simulator-button]")].map((button) => {
      const listener = () => {
        const name = button.dataset.simulatorButton;
        this.send({ t: "button", b: name, d: true });
        this.send({ t: "button", b: name, d: false });
        this.el.focus({ preventScroll: true });
      };
      button.addEventListener("click", listener);
      return [button, listener];
    });
    const screenshot = page.querySelector("[data-simulator-screenshot]");
    if (screenshot) {
      const listener = () => this.saveScreenshot();
      screenshot.addEventListener("click", listener);
      this.buttons.push([screenshot, listener]);
    }
  },
};
