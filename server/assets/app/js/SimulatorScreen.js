import { SimulatorFramePacer } from "./SimulatorFramePacer.mjs";

// Plays a cloud simulator's simstream view (infra/simstream/README.md) and
// sends input back. The LiveView pushes `simulator-view` with the gateway
// WebSocket URL, which carries a grant for this page, and simstream's token,
// sent as the subprotocol `token.<token>`. Frames are `[type][payload]`:
// 1 avcC, 2 key frame, 3 delta frame, in AVCC, which WebCodecs decodes. The
// page asks for 4 key and 5 delta frames instead, whose payload starts with
// the capture time (big-endian microseconds), and shows them on the display's
// refresh as evenly as they were captured (SimulatorFramePacer.mjs).
// Text frames are JSON: acks, the device's orientation and app log lines.
//
// The framebuffer stays portrait when the device turns and draws the app on
// its side, as a real iPhone's panel does, so the page turns the whole device
// to match and maps pointer positions back onto the unturned screen.

// KeyboardEvent.code (physical position) to HID keyboard usage (page 0x07).
export const usages = (() => {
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
// Degrees the device turns on the page for each orientation simstream reports.
const rotations = { portrait: 0, landscapeLeft: -90, landscapeRight: 90, portraitUpsideDown: 180 };
// Log lines kept on the page; older lines go first.
const maxLogLines = 5_000;
// Android's `logcat -v threadtime`: "12-21 10:40:00.123  4821  4821 I Tag: message".
const logcatLine = /^\d\d-\d\d (\d\d:\d\d:\d\d\.\d{3})\s+\d+\s+\d+\s+([VDIWEFA]) (.*)$/;
// iOS's `log stream --style compact`: "2026-12-21 10:40:00.123 E  App[12:34] message".
const osLogLine = /^\d{4}-\d\d-\d\d (\d\d:\d\d:\d\d\.\d{3})\s+(\w+)\s+(.*)$/;
// Headers `log stream` prints before the first line.
const osLogHeader = /^(Filtering the log data|Timestamp\s+Ty\s)/;

// Splits a log line into its time, its message and, for errors and warnings,
// the tint the runner job log uses.
function parseLogLine(line) {
  const logcat = logcatLine.exec(line);
  if (logcat) {
    const level = logcat[2];
    const annotation = "EFA".includes(level) ? "error" : level === "W" ? "warning" : null;
    return { ts: logcat[1], message: `${level} ${logcat[3]}`, annotation };
  }
  const osLog = osLogLine.exec(line);
  if (osLog) {
    const annotation = osLog[2] === "E" || osLog[2] === "F" ? "error" : null;
    return { ts: osLog[1], message: osLog[3], annotation };
  }
  const now = new Date();
  const ts = `${now.toTimeString().slice(0, 8)}.${String(now.getMilliseconds()).padStart(3, "0")}`;
  return { ts, message: line, annotation: null };
}

export default {
  mounted() {
    this.canvas = this.el.querySelector("canvas");
    this.context = this.canvas.getContext("2d");
    this.frame = this.el.parentElement;
    this.label = this.el.querySelector('[data-part="status"] [data-part="label"]');
    this.reopens = 0;
    this.rotation = 0;
    this.nextId = 1;
    this.acks = new Map();
    this.listeners = [];

    if (typeof VideoDecoder === "undefined") {
      this.setState("failed", this.el.dataset.statusUnsupported);
      return;
    }

    this.handleEvent("simulator-view", ({ url, token }) => this.connect(url, token));
    this.handleEvent("simulator-failed", ({ message }) => this.setState("failed", message));
    this.handleEvent("simulator-status", ({ message }) => this.setState("connecting", message));
    this.handleEvent("simulator-paused", ({ state, message }) => {
      // Let go of the socket first, so its close does not ask to reopen it.
      const socket = this.socket;
      this.socket = null;
      socket?.close();
      this.closeDecoder();
      this.acks.forEach((callback) => callback({ ok: false }));
      this.acks.clear();
      this.setState(state, message);
    });
    this.handleEvent("simulator-logs-select", ({ app, follow }) => {
      if (app && follow) this.followLogs(app);
    });
    this.installInput();
    this.installLogs();
    this.resizeObserver = new ResizeObserver(() => this.layoutFrame());
    this.resizeObserver.observe(this.el);
    this.setState("connecting", this.el.dataset.statusConnecting);
  },

  destroyed() {
    this.closed = true;
    this.socket?.close();
    this.closeDecoder();
    this.resizeObserver?.disconnect();
    clearTimeout(this.typingTimer);
    clearTimeout(this.customAppTimer);
    this.listeners.forEach(([target, type, listener]) => target.removeEventListener(type, listener));
  },

  listen(target, type, listener) {
    target.addEventListener(type, listener);
    this.listeners.push([target, type, listener]);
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

  // Turns the device. A device on its side takes the room of its turned box,
  // which the frame holds for it.
  setOrientation(orientation) {
    if (!(orientation in rotations)) return;
    this.rotation = rotations[orientation];
    this.el.dataset.orientation = orientation;
    this.el.style.setProperty("--simulator-rotation", `${this.rotation}deg`);
    this.layoutFrame();
  },

  layoutFrame() {
    const sideways = Math.abs(this.rotation) === 90;
    this.frame.dataset.sideways = sideways;
    this.frame.style.width = sideways ? `${this.el.offsetHeight}px` : "";
    this.frame.style.height = sideways ? `${this.el.offsetWidth}px` : "";
  },

  saveScreenshot() {
    if (this.el.dataset.state !== "streaming") return;
    // The picture as it looks on the page, turned with the device.
    const { width, height } = this.canvas;
    const sideways = Math.abs(this.rotation) === 90;
    const output = document.createElement("canvas");
    output.width = sideways ? height : width;
    output.height = sideways ? width : height;
    const context = output.getContext("2d");
    context.translate(output.width / 2, output.height / 2);
    context.rotate((this.rotation * Math.PI) / 180);
    context.drawImage(this.canvas, -width / 2, -height / 2);
    const link = document.createElement("a");
    const stamp = new Date().toISOString().replace(/[:.]/g, "-");
    link.download = `${this.el.dataset.screenshotName || "simulator"}-${stamp}.png`;
    link.href = output.toDataURL("image/png");
    link.click();
  },

  connect(url, token) {
    this.socket?.close();
    const socket = new WebSocket(url, [`token.${token}`]);
    socket.binaryType = "arraybuffer";
    this.socket = socket;
    socket.onopen = () => {
      socket.send(JSON.stringify({ t: "hello", timestamps: true }));
      if (this.logApp) this.requestLogs();
    };
    socket.onmessage = (event) =>
      typeof event.data === "string" ? this.receiveText(event.data) : this.receive(new Uint8Array(event.data));
    socket.onclose = () => {
      if (this.closed || socket !== this.socket) return;
      this.socket = null;
      this.closeDecoder();
      this.acks.forEach((callback) => callback({ ok: false }));
      this.acks.clear();
      if (this.logApp) this.setLogState("following", this.logsEl.dataset.statusWaiting);
      if (this.reopens >= maxReopens) {
        this.setState("failed", this.el.dataset.statusReconnecting);
        return;
      }
      this.reopens += 1;
      this.setState("reconnecting", this.el.dataset.statusReconnecting);
      setTimeout(() => !this.closed && this.pushEvent("reopen", {}), 500 * this.reopens);
    };
  },

  receiveText(text) {
    let message;
    try {
      message = JSON.parse(text);
    } catch {
      return;
    }
    if ("ack" in message) {
      this.acks.get(message.ack)?.(message);
      this.acks.delete(message.ack);
    } else if (message.orientation) {
      this.setOrientation(message.orientation);
    } else if (typeof message.log === "string") {
      this.appendLog(message.log);
    } else if (message.logs === "ended" && this.logApp) {
      this.logApp = null;
      this.setLogState("idle", this.logsEl.dataset.statusEnded);
    }
  },

  receive(bytes) {
    const type = bytes[0];
    const payload = bytes.subarray(1);
    if (type === 1) {
      this.configure(payload);
    } else if (type >= 2 && type <= 5 && this.decoder?.state === "configured") {
      const key = type === 2 || type === 4;
      if (!key && this.needsKeyFrame) return;
      this.needsKeyFrame = false;
      let data = payload;
      let timestamp;
      if (type >= 4) {
        if (payload.length <= 8) return;
        timestamp = Number(new DataView(payload.buffer, payload.byteOffset, 8).getBigUint64(0));
        data = payload.subarray(8);
        this.timed = true;
      } else {
        this.timestamp = (this.timestamp || 0) + 1;
        timestamp = this.timestamp;
        this.timed = false;
      }
      this.decoder.decode(new EncodedVideoChunk({ type: key ? "key" : "delta", timestamp, data }));
    }
  },

  configure(avcC) {
    this.closeDecoder();
    const hex = (byte) => byte.toString(16).padStart(2, "0");
    this.decoder = new VideoDecoder({
      output: (frame) => this.present(frame),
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
    this.pacer?.reset();
  },

  // Timed frames wait in the pacer for their refresh; others draw at once.
  present(frame) {
    if (!this.timed) return this.draw(frame);
    this.pacer ||= new SimulatorFramePacer();
    this.pacer.add(frame, frame.timestamp / 1000, performance.now());
    if (!this.refreshing) {
      this.refreshing = true;
      requestAnimationFrame((time) => this.refresh(time));
    }
  },

  refresh(time) {
    // rAF's time is the frame's start; the frame reaches the glass about one refresh later.
    const frame = this.pacer.frameDueBy(time + 16);
    if (frame) this.draw(frame);
    if (this.pacer.isEmpty || this.closed) {
      this.refreshing = false;
      return;
    }
    requestAnimationFrame((next) => this.refresh(next));
  },

  draw(frame) {
    const { displayWidth: width, displayHeight: height } = frame;
    if (this.canvas.width !== width || this.canvas.height !== height) {
      this.canvas.width = width;
      this.canvas.height = height;
      this.el.style.setProperty("--simulator-aspect", `${width} / ${height}`);
      this.el.style.setProperty("--simulator-hw", `${height / width}`);
    }
    this.context.drawImage(frame, 0, 0);
    frame.close();
    if (this.el.dataset.state !== "streaming") {
      this.reopens = 0;
      this.setState("streaming");
    }
  },

  // Sends a message; `onAck` gets simstream's `{ok, error}` once it was taken.
  send(message, onAck) {
    if (this.socket?.readyState !== WebSocket.OPEN) {
      onAck?.({ ok: false });
      return;
    }
    if (onAck) {
      const id = this.nextId++;
      this.acks.set(id, onAck);
      message = { ...message, id };
    }
    this.socket.send(JSON.stringify(message));
  },

  // The pointer's position on the unturned screen, from 0 to 1.
  screenPoint(event) {
    const rect = this.canvas.getBoundingClientRect();
    const width = this.canvas.offsetWidth;
    const height = this.canvas.offsetHeight;
    if (width === 0 || height === 0) return null;
    const angle = (this.rotation * Math.PI) / 180;
    const sx = event.clientX - (rect.left + rect.width / 2);
    const sy = event.clientY - (rect.top + rect.height / 2);
    const dx = sx * Math.cos(angle) + sy * Math.sin(angle);
    const dy = -sx * Math.sin(angle) + sy * Math.cos(angle);
    const clamp = (value) => Math.min(Math.max(value, 0), 1);
    return { x: clamp(dx / width + 0.5), y: clamp(dy / height + 0.5) };
  },

  // Clicks focus the device so keys reach the simulator. The focus ring is
  // kept for keyboard users who tab to it, not shown for these clicks.
  focusScreen() {
    this.el.dataset.pointerFocus = "";
    this.el.focus({ preventScroll: true });
  },

  action(name, extra = {}) {
    this.send({ t: name, ...extra });
    this.focusScreen();
    if (name === "rotate") this.report("rotate", { direction: extra.dir });
    else this.report(name === "appswitcher" ? "app_switcher" : name);
  },

  // Tells the page what the viewer did, for the simulator's activity timeline.
  // Input goes to simstream without passing the server, so this is the only
  // record of it; it never carries what was typed or pasted.
  report(action, details = {}) {
    if (this.el.dataset.state !== "streaming") return;
    this.pushEvent("activity", { action, ...details });
  },

  // A burst of keys is one entry, reported once the keys stop for a moment.
  reportTyping() {
    clearTimeout(this.typingTimer);
    this.typingTimer = setTimeout(() => this.report("type"), 1500);
  },

  installInput() {
    const touch = (event, phase) => {
      const point = this.screenPoint(event);
      if (!point) return;
      // simstream applies touches spaced as `ts` says, however unevenly the network delivers them.
      const message = { t: "touch", x: point.x, y: point.y, p: phase, ts: event.timeStamp };
      if (event.altKey) Object.assign(message, { x2: 1 - point.x, y2: 1 - point.y });
      this.send(message);
    };

    this.listen(this.canvas, "pointerdown", (event) => {
      if (event.button !== 0) return;
      event.preventDefault();
      this.focusScreen();
      this.canvas.setPointerCapture(event.pointerId);
      this.touching = true;
      this.touchStart = this.screenPoint(event);
      touch(event, 0);
    });
    this.listen(this.canvas, "pointermove", (event) => this.touching && touch(event, 1));
    const end = (event) => {
      if (!this.touching) return;
      this.touching = false;
      touch(event, 2);
      // A finger that moved more than a few percent of the screen swiped.
      const point = this.screenPoint(event);
      const start = this.touchStart;
      const moved = point && start ? Math.hypot(point.x - start.x, point.y - start.y) : 0;
      if (event.type === "pointerup") this.report(moved > 0.03 ? "swipe" : "tap");
    };
    this.listen(this.canvas, "pointerup", end);
    this.listen(this.canvas, "pointercancel", end);
    this.listen(this.canvas, "contextmenu", (event) => event.preventDefault());

    // Simulator's own shortcuts for what has no key on an iPhone.
    const deviceShortcut = (event) => {
      if (!event.metaKey) return null;
      if (!event.ctrlKey && !event.shiftKey && event.code === "ArrowLeft") return ["rotate", { dir: "left" }];
      if (!event.ctrlKey && !event.shiftKey && event.code === "ArrowRight") return ["rotate", { dir: "right" }];
      if (event.ctrlKey && !event.shiftKey && event.code === "KeyZ") return ["shake"];
      if (event.ctrlKey && event.shiftKey && event.code === "KeyH") return ["appswitcher"];
      return null;
    };

    const key = (event, down) => {
      const shortcut = deviceShortcut(event);
      if (shortcut) {
        event.preventDefault();
        if (down && !event.repeat) this.action(...shortcut);
        return;
      }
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
      if (down) this.reportTyping();
    };
    this.listen(this.el, "blur", () => delete this.el.dataset.pointerFocus);
    this.listen(this.el, "keydown", (event) => key(event, true));
    this.listen(this.el, "keyup", (event) => key(event, false));
    this.listen(this.el, "paste", (event) => {
      const text = event.clipboardData?.getData("text/plain");
      if (!text) return;
      event.preventDefault();
      this.send({ t: "paste", s: text });
      this.report("paste");
    });

    const page = this.el.closest("#simulator") || document;
    page.querySelectorAll("[data-simulator-button]").forEach((button) =>
      this.listen(button, "click", () => {
        const name = button.dataset.simulatorButton;
        this.send({ t: "button", b: name, d: true });
        this.send({ t: "button", b: name, d: false });
        this.focusScreen();
        this.report("button", { button: name });
      }),
    );
    page.querySelectorAll("[data-simulator-action]").forEach((button) =>
      this.listen(button, "click", () => {
        const { simulatorAction, direction } = button.dataset;
        this.action(simulatorAction, direction ? { dir: direction } : {});
      }),
    );
    const screenshot = page.querySelector("[data-simulator-screenshot]");
    if (screenshot)
      this.listen(screenshot, "click", () => {
        this.report("screenshot");
        this.saveScreenshot();
      });
  },

  // The App log card: follows one app's log, which simstream streams on this
  // page's socket until it is stopped or the page closes.
  installLogs() {
    this.logsCard = document.querySelector('[data-part="logs-card"]');
    this.logsEl = document.querySelector("[data-simulator-logs]");
    if (!this.logsEl || !this.logsCard) return;
    this.logStream = this.logsEl.querySelector('[data-part="log-stream"]');
    this.logEmpty = this.logsEl.querySelector('[data-part="log-empty"]');
    this.logTools = this.logsCard.querySelector('[data-part="logs-tools"]');
    this.logStatus = this.logTools.querySelector('[data-part="logs-status"]');
    this.logControls = this.logTools.querySelector('[data-part="logs-controls"]');
    this.logToggle = this.logTools.querySelector('[data-part="logs-toggle"]');
    // The label is the button's plain span; the icon wrappers carry a data-part.
    this.logToggleLabel = this.logToggle?.querySelector(":scope > span:not([data-part])") || this.logToggle;
    this.logClear = this.logTools.querySelector('[data-part="logs-clear"]');
    this.logPartial = "";
    this.logFilter = "";

    // The custom app form is rendered by LiveView outside `phx-update="ignore"`,
    // so listen on the card rather than binding to the form element directly.
    this.listen(this.logsCard, "submit", (event) => {
      const form = event.target.closest('[data-part="logs-form"]');
      if (!form) return;
      event.preventDefault();
      const app = form.querySelector("input")?.value.trim();
      if (!app) {
        if (!this.logApp) this.setLogState("idle", this.logsEl.dataset.statusMissing);
        return;
      }
      clearTimeout(this.customAppTimer);
      if (app !== this.logApp) this.followLogs(app);
    });
    // The log follows what the person types once they pause, so the field has
    // no Follow button. Only a whole identifier such as `dev.tuist.app` counts,
    // so half-typed ones don't start a log that fails.
    this.listen(this.logsCard, "input", (event) => {
      if (!event.target.closest('[data-part="logs-form"]')) return;
      clearTimeout(this.customAppTimer);
      const app = event.target.value.trim();
      if (!/^[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)+$/.test(app)) return;
      this.customAppTimer = setTimeout(() => {
        if (app !== this.logApp) this.followLogs(app);
      }, 800);
    });

    const search = this.logTools.querySelector('input[data-part="logs-search"]');
    if (search) {
      this.listen(search, "input", () => {
        this.logFilter = search.value.trim().toLowerCase();
        for (const line of this.logStream.children) this.filterLogLine(line);
      });
    }

    const timestamps = this.logTools.querySelector('[data-part="logs-timestamps"]');
    if (timestamps) {
      this.listen(timestamps, "click", () => {
        const show = this.logsEl.dataset.showTimestamps !== "true";
        this.logsEl.dataset.showTimestamps = String(show);
        this.logTools.dataset.showTimestamps = String(show);
      });
    }

    if (this.logToggle) {
      this.listen(this.logToggle, "click", () => {
        if (this.logApp) {
          this.send({ t: "logs", app: null });
          this.lastLogApp = this.logApp;
          this.logApp = null;
          this.setLogState("stopped", this.logsEl.dataset.statusStopped.replace("{app}", this.lastLogApp));
        } else if (this.lastLogApp) {
          this.followLogs(this.lastLogApp, { clear: false });
        }
      });
    }

    if (this.logClear) this.listen(this.logClear, "click", () => this.clearLogs());
  },

  clearLogs() {
    this.logStream.replaceChildren();
    this.logPartial = "";
    this.logEmpty.hidden = false;
  },

  filterLogLine(line) {
    line.hidden = this.logFilter !== "" && !line.textContent.toLowerCase().includes(this.logFilter);
  },

  followLogs(app, { clear = true } = {}) {
    if (!this.logsEl) return;
    this.logApp = app;
    this.lastLogApp = app;
    if (clear) this.clearLogs();
    this.requestLogs();
  },

  requestLogs() {
    const app = this.logApp;
    if (this.socket?.readyState !== WebSocket.OPEN) {
      this.setLogState("following", this.logsEl.dataset.statusWaiting);
      return;
    }
    this.setLogState("following", this.logsEl.dataset.statusFollowing.replace("{app}", app));
    this.send({ t: "logs", app }, ({ ok, error }) => {
      if (ok || this.logApp !== app || this.socket?.readyState !== WebSocket.OPEN) return;
      this.logApp = null;
      this.setLogState("failed", error || this.logsEl.dataset.statusEnded);
    });
  },

  setLogState(state, status) {
    if (!this.logsEl) return;
    this.logsEl.dataset.state = state;
    this.logTools.dataset.state = state;
    if (this.logControls) this.logControls.hidden = !this.lastLogApp;
    if (this.logToggleLabel) {
      this.logToggleLabel.textContent =
        state === "following" ? this.logsEl.dataset.labelStop : this.logsEl.dataset.labelFollow;
    }
    this.logStatus.textContent = status;
    this.logStatus.hidden = !status;
  },

  appendLog(text) {
    if (!this.logStream || !this.logApp) return;
    const viewport = this.logsEl;
    const atBottom = viewport.scrollHeight - viewport.scrollTop - viewport.clientHeight < 24;
    const lines = (this.logPartial + text).split("\n");
    this.logPartial = lines.pop();
    const rows = [];
    for (const line of lines) {
      if (line.trim() === "" || osLogHeader.test(line)) continue;
      const { ts, message, annotation } = parseLogLine(line);
      const row = document.createElement("div");
      row.dataset.part = "log-line";
      if (annotation) row.dataset.annotation = annotation;
      const tsEl = document.createElement("span");
      tsEl.dataset.part = "log-ts";
      tsEl.textContent = ts;
      const messageEl = document.createElement("span");
      messageEl.dataset.part = "log-message";
      messageEl.textContent = message;
      row.append(tsEl, messageEl);
      this.filterLogLine(row);
      rows.push(row);
    }
    if (rows.length === 0) return;
    this.logEmpty.hidden = true;
    this.logStream.append(...rows);
    while (this.logStream.childElementCount > maxLogLines) this.logStream.firstElementChild.remove();
    if (atBottom) viewport.scrollTop = viewport.scrollHeight;
  },
};
