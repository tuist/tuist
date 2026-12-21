// The live simulator pane: serve-sim runs in the macOS sandbox (one long `tuist sandbox exec`),
// `tuist sandbox port-forward` carries its port to this machine, and each MJPEG frame is redrawn
// over the pane as one reused Kitty image. Clicks and drags become touches, typed keys HID presses.
import { randomBytes } from 'node:crypto';
import { appendFileSync } from 'node:fs';
import { setTimeout as sleep } from 'node:timers/promises';
import { Worker } from 'node:worker_threads';
import WebSocket from 'ws';
import { deleteKittyImage, kittyImage, listeningPort, mjpegFrames, NAMED_KEYS, parseInput, SHIFT, usKey } from './protocol.js';
import { held, hold, stop, tuistJSON, tuistSpawn } from './tuist.js';

// Not on the Mac image, so npx fetches this version (about 3 s the first time).
const SERVE_SIM = 'serve-sim@0.1.49';
const IMAGE_ID = 7301;
const WORKERS = 4;

// A booted iOS simulator as `<udid> <name>`: TUIST_DEVICE's whole name or UDID, else the first
// booted one. Without one booted, the newest Pro iPhone (or TUIST_DEVICE) boots. Exit 3: not macOS.
const deviceScript = `
set -u
[ "$(uname)" = Darwin ] || exit 3
# A viewer whose pane was killed leaves serve-sim running; the first viewer after it stops it.
if [ "\${TUIST_REX_REAP:-}" = 1 ]; then pkill -f serve-sim >/dev/null 2>&1 || true; fi
jq=/opt/homebrew/bin/jq
booted="$(xcrun simctl list devices booted -j | $jq -r --arg n "\${TUIST_DEVICE:-}" \\
  '.devices | to_entries | map(select(.key | test("SimRuntime.iOS-"))) | .[].value[]
   | select(.state == "Booted" and ($n == "" or .name == $n or .udid == $n)) | "\\(.udid) \\(.name)"' | head -1)"
if [ -n "$booted" ]; then printf '%s' "$booted"; exit 0; fi
if [ -z "\${TUIST_DEVICE:-}" ]; then
  TUIST_DEVICE="$(xcrun simctl list devices available | sed -nE 's/^ +(iPhone ([0-9]+) Pro) \\([0-9A-F-]{36}\\).*/\\2|\\1/p' | sort -t'|' -k1,1rn | head -1 | cut -d'|' -f2)"
fi
device="$(xcrun simctl list devices available -j | $jq -r --arg n "$TUIST_DEVICE" \\
  '.devices | to_entries | map(select(.key | test("SimRuntime.iOS-"))) | sort_by(.key | split("iOS-") | last | split("-") | map(tonumber? // 0)) | reverse
   | .[].value[] | select(.name == $n or .udid == $n) | "\\(.udid) \\(.name)"' | head -1)"
[ -n "$device" ] || exit 5
xcrun simctl boot "\${device%% *}" >&2 || exit 1
xcrun simctl bootstatus "\${device%% *}" -b >/dev/null 2>&1
printf '%s' "$device"
`;

export async function showSimulator(sandboxID, { device, maxFps = 20, account } = {}) {
  if (!process.stdin.isTTY || !process.stdout.isTTY) throw new Error('The simulator view draws over a terminal pane. Run it inside Rex.');
  const out = process.stdout;
  const cleanup = [];
  const status = new StatusLine(out);
  const release = await hold(sandboxID, { account });
  let finished = false;
  let view;
  const finish = async code => {
    if (finished) return;
    finished = true;
    // Release first: a pane that closes quickly still hands the sandbox to the pause, which
    // retries while the commands below wind down. Then stop them together.
    await release().catch(() => {});
    await Promise.all(cleanup.map(step => Promise.resolve().then(step).catch(() => {})));
    process.exit(code);
  };
  for (const signal of ['SIGINT', 'SIGTERM', 'SIGHUP']) process.on(signal, () => void finish(0));
  // Never leave serve-sim or the forward running in the sandbox after a crash.
  process.on('uncaughtException', error => { console.error(error); void finish(1); });

  try {
    status.set(`Finding the simulator in sandbox ${sandboxID.slice(0, 8)}…`);
    const script = Buffer.from(deviceScript).toString('base64');
    const reap = (await held(sandboxID, { others: true })) ? [] : ['--env', 'TUIST_REX_REAP=1'];
    const result = await tuistJSON(['sandbox', 'exec', sandboxID, ...reap, ...(device ? ['--env', `TUIST_DEVICE=${device}`] : []),
      '--timeout', '600', '--', `echo ${script} | base64 -d | bash`], { account, timeout: 11 * 60_000 });
    if (result.exit_code === 3) throw new Error('The simulator view needs a macOS sandbox.');
    if (result.exit_code === 5) throw new Error(`No simulator named ${device ?? 'iPhone Pro'} on this Mac.`);
    if (result.exit_code !== 0) throw new Error(`Finding a simulator failed:\n${String(result.stderr).slice(-1500)}`);
    const booted = String(result.stdout).trim();
    const udid = booted.slice(0, 36);
    const name = booted.slice(37);

    status.set(`Starting serve-sim for ${name}…`);
    // serve-sim refuses a port another view holds, so each view picks its own.
    const preferredPort = 3200 + Math.floor(Math.random() * 800);
    const token = randomBytes(24).toString('hex');
    // The token reaches serve-sim through --env, which the server never stores.
    const server = tuistSpawn(['sandbox', 'exec', sandboxID, '--env', `SERVE_SIM_AUTH_TOKEN=${token}`, '--env', `TUIST_UDID=${udid}`,
      '--timeout', '21600', '--', `export PATH=/opt/homebrew/bin:$PATH; exec npx -y ${SERVE_SIM} -p ${preferredPort} --exit-on-simulator-shutdown "$TUIST_UDID"`],
      { account });
    cleanup.push(() => stop(server));
    await release.track(server.pid);
    const port = await waitFor(server, text => listeningPort(text), 180_000, 'serve-sim');

    status.set(`Forwarding port ${port}…`);
    const forward = tuistSpawn(['sandbox', 'port-forward', sandboxID, `0:${port}`, '--json'], { account });
    cleanup.push(() => stop(forward));
    await release.track(forward.pid);
    // --json prints `local_port` once forwarding starts (pretty-printed over several lines).
    const localPort = await waitFor(forward, text => {
      const match = /\"local_port\"\s*:\s*(\d+)/.exec(text);
      return match ? Number(match[1]) : undefined;
    }, 60_000, 'tuist sandbox port-forward');

    const helper = `http://127.0.0.1:${localPort}/helper/${udid}`;
    const headers = { authorization: `Bearer ${token}` };
    for (let attempt = 0; ; attempt++) {
      const response = await fetch(`${helper}/health`, { headers }).catch(() => undefined);
      await response?.arrayBuffer().catch(() => {});
      if (response?.ok) break;
      if (attempt > 60) throw new Error(`serve-sim did not answer on port ${port}.`);
      await sleep(500);
    }
    const input = new WebSocket(`${helper.replace(/^http/, 'ws')}/ws`, { headers });
    input.on('error', () => {});
    cleanup.push(() => input.close());
    const debug = process.env.TUIST_REX_DEBUG;
    const send = (tag, body) => {
      if (debug) appendFileSync(debug, `${Date.now()} ${tag} ${JSON.stringify(body)}\n`);
      if (input.readyState === WebSocket.OPEN) input.send(Buffer.concat([Buffer.from([tag]), Buffer.from(JSON.stringify(body))]));
    };

    view = new View(out, { name, maxFps, send, quit: () => void finish(0), status });
    cleanup.push(() => view.dispose());
    view.start();
    const stream = new AbortController();
    cleanup.push(() => stream.abort());
    const response = await fetch(`${helper}/stream.mjpeg`, { headers, signal: stream.signal });
    if (!response.ok || !response.body) throw new Error(`The stream answered HTTP ${response.status}.`);
    for await (const jpeg of mjpegFrames(response.body)) view.receive(jpeg);
    view.dispose();
    status.set('The simulator shut down, so the stream ended. Press Enter to close.');
  } catch (error) {
    view?.dispose();
    status.set(`tuist-rex: ${error.message}`, true);
    console.error(`\n${error.message}\n\nPress Enter to close this pane.`);
  }
  // Keep the pane open with the message until the person closes it.
  process.stdin.removeAllListeners('data');
  process.stdin.setRawMode?.(false);
  process.stdin.resume();
  process.stdin.once('data', () => void finish(1));
}

/** Waits until `parse` finds a value in the child's stdout, failing if it exits first. */
function waitFor(child, parse, timeout, what) {
  return new Promise((resolve, reject) => {
    let text = '';
    let errors = '';
    // Once ready, stop collecting, but keep draining the pipes so the child never blocks on them.
    const done = () => {
      clearTimeout(timer);
      child.stdout.off('data', onOut);
      child.stderr.off('data', onErr);
      child.off('exit', onExit);
      child.stdout.resume();
      child.stderr.resume();
    };
    const onOut = chunk => {
      text += chunk;
      const value = parse(text);
      if (value !== undefined) { done(); resolve(value); }
    };
    const onErr = chunk => { errors = (errors + chunk).slice(-4000); };
    const onExit = code => { done(); reject(new Error(`${what} exited (${code}) before it was ready.\n${(errors || text).slice(-1500)}`)); };
    const timer = setTimeout(() => { done(); reject(new Error(`${what} did not start in ${timeout / 1000} s.\n${errors.slice(-1500)}`)); }, timeout);
    child.stdout.on('data', onOut);
    child.stderr.on('data', onErr);
    child.once('exit', onExit);
  });
}

class StatusLine {
  constructor(out) { this.out = out; }
  set(text, error = false) {
    this.text = text;
    const rows = this.out.rows || 24;
    const line = text.split('\n')[0].slice(0, Math.max(0, (this.out.columns || 80) - 2));
    this.out.write(`\x1b7\x1b[${rows};1H\x1b[2K ${error ? '\x1b[31m' : '\x1b[2m'}${line}\x1b[0m\x1b8`);
    // OSC 7501: Rex shows a spinner on the pane while it starts, an error mark when it fails.
    const state = error ? 'error' : /…$/.test(text) ? 'working' : 'idle';
    this.out.write(`\x1b]7501;state=${state}:app=tuist:msg=${Buffer.from(line).toString('base64')}\x1b\\`);
  }
}

class View {
  constructor(out, { name, maxFps, send, quit, status }) {
    Object.assign(this, { out, name, maxFps, send, quit, status });
    this.cell = { width: 8, height: 16 };
    this.typing = false;
    this.seq = 0;
    this.shownSeq = -1;
    this.lastSent = 0;
    this.received = 0;
    this.shown = 0;
    this.aspect = 9 / 19.5;
    this.workers = [];
    this.idle = [];
    for (let i = 0; i < WORKERS; i++) this.addWorker();
  }

  // A decoder that crashes is replaced, so the view never runs out of them.
  addWorker() {
    const worker = new Worker(new URL('./frame-worker.js', import.meta.url));
    worker.on('message', frame => { this.idle.push(worker); this.show(frame); });
    worker.on('error', error => {
      this.decodeError = error.message;
      this.workers = this.workers.filter(w => w !== worker);
      this.idle = this.idle.filter(w => w !== worker);
      if (!this.disposed) { this.addWorker(); this.next(); }
    });
    this.workers.push(worker);
    this.idle.push(worker);
  }

  start() {
    const { out } = this;
    process.stdin.setRawMode(true);
    process.stdin.setEncoding('utf8');
    process.stdin.resume();
    // Alternate screen, no cursor, SGR mouse with drags, and ask for the cell size in pixels.
    out.write('\x1b[?1049h\x1b[?25l\x1b[2J\x1b[?1000h\x1b[?1002h\x1b[?1006h\x1b[16t');
    let pending = '';
    let lone;
    process.stdin.on('data', data => {
      clearTimeout(lone);
      const { events, rest } = parseInput(pending + data);
      pending = rest;
      for (const event of events) this.handle(event);
      // A lone ESC is the Escape key unless the rest of a sequence follows at once.
      if (pending === '\x1b') lone = setTimeout(() => { pending = ''; this.handle({ type: 'key', name: 'escape' }); }, 40);
    });
    out.on('resize', () => { out.write('\x1b[2J\x1b[16t'); this.layout(); this.redraw(); });
    this.layout();
    this.timer = setInterval(() => this.hint(), 1000);
    this.hint();
  }

  // The image fills the pane above the status line, centered, at the device's aspect.
  layout() {
    const rows = Math.max(4, (this.out.rows || 24) - 1);
    const cols = this.out.columns || 80;
    let imageRows = rows;
    let imageCols = Math.round((rows * this.cell.height * this.aspect) / this.cell.width);
    if (imageCols > cols) {
      imageCols = cols;
      imageRows = Math.max(1, Math.round((cols * this.cell.width) / this.aspect / this.cell.height));
    }
    this.box = { col: Math.floor((cols - imageCols) / 2), row: 0, cols: imageCols, rows: imageRows };
  }

  receive(jpeg) {
    this.received++;
    this.pending = jpeg; // the newest frame wins
    this.next();
  }

  next() {
    if (!this.pending || this.throttle) return;
    const wait = this.lastSent + 1000 / this.maxFps - performance.now();
    if (wait > 0) {
      this.throttle = setTimeout(() => { this.throttle = undefined; this.next(); }, wait);
      return;
    }
    const worker = this.idle.pop();
    if (!worker) return;
    const jpeg = this.pending;
    this.pending = undefined;
    this.lastSent = performance.now();
    worker.postMessage({ seq: this.seq++, jpeg, width: this.box.cols * this.cell.width, height: this.box.rows * this.cell.height }, [jpeg.buffer]);
  }

  show(frame) {
    this.next();
    if ('error' in frame || frame.seq < this.shownSeq) return;
    this.shownSeq = frame.seq;
    this.shown++;
    const aspect = frame.sourceWidth / frame.sourceHeight;
    if (Math.abs(aspect - this.aspect) > 0.01) {
      this.aspect = aspect;
      this.layout();
      this.out.write('\x1b[2J');
    }
    this.frame = frame;
    this.redraw();
  }

  redraw() {
    if (!this.frame || this.disposed) return;
    // Frames are large; when the terminal falls behind, skip to the newest once it drains.
    if (this.out.writableNeedDrain) {
      if (!this.waitingForDrain) {
        this.waitingForDrain = true;
        this.out.once('drain', () => { this.waitingForDrain = false; this.redraw(); });
      }
      return;
    }
    const { col, row, cols, rows } = this.box;
    this.out.write(`\x1b[${row + 1};${col + 1}H${kittyImage(IMAGE_ID, this.frame.png, cols, rows)}`);
  }

  hint() {
    const mode = this.typing ? 'typing: keys go to the simulator · Esc stops' : 'click to tap · drag to swipe · i type · h home · q quit';
    const problem = this.decodeError ? ` · decoding failed: ${this.decodeError}` : '';
    this.status.set(`${this.name} · ${mode} · ${this.shown} fps of ${this.received}${problem}`, !!this.decodeError);
    this.decodeError = undefined;
    this.received = this.shown = 0;
  }

  handle(event) {
    if (event.type === 'cell') {
      this.cell = { width: event.width, height: event.height };
      this.layout();
      this.redraw();
      return;
    }
    if (event.type === 'mouse') return this.mouse(event);
    if (event.name === 'interrupt') return this.quit();
    if (this.typing) {
      if (event.name === 'escape') { this.typing = false; this.hint(); return; }
      if (event.name === 'char') {
        const key = usKey(event.char);
        if (key) this.press(key.usage, key.shift);
      } else if (NAMED_KEYS[event.name]) this.press(NAMED_KEYS[event.name]);
      return;
    }
    if (event.name !== 'char') return;
    if (event.char === 'q') this.quit();
    else if (event.char === 'h') this.send(0x04, { button: 'home' });
    else if (event.char === 'i') { this.typing = true; this.hint(); }
  }

  // Cell coordinates to the 0..1 fractions of the screen that serve-sim's touches take.
  mouse(event) {
    if (event.wheel || event.button === 2) return;
    const { col, row, cols, rows } = this.box;
    const x = (event.col - col + 0.5) / cols;
    const y = (event.row - row + 0.5) / rows;
    const inside = x >= 0 && x <= 1 && y >= 0 && y <= 1;
    const type = event.release ? 'end' : event.motion ? 'move' : 'begin';
    if (type === 'begin' && !inside) return;
    if (type !== 'begin' && !this.touching) return;
    this.touching = type !== 'end';
    this.send(0x03, { type, x: Math.min(1, Math.max(0, x)), y: Math.min(1, Math.max(0, y)) });
  }

  press(usage, shift = false) {
    if (shift) this.send(0x06, { type: 'down', usage: SHIFT });
    this.send(0x06, { type: 'down', usage });
    this.send(0x06, { type: 'up', usage });
    if (shift) this.send(0x06, { type: 'up', usage: SHIFT });
  }

  dispose() {
    if (this.disposed) return;
    this.disposed = true;
    clearInterval(this.timer);
    clearTimeout(this.throttle);
    for (const worker of this.workers) void worker.terminate();
    this.out.write(`${deleteKittyImage(IMAGE_ID)}\x1b[?1000l\x1b[?1002l\x1b[?1006l\x1b[?25h\x1b[?1049l`);
    process.stdin.setRawMode?.(false);
  }
}
