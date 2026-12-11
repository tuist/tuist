import { BACKGROUND_CONTEXT } from '@earendil-works/chord/context';
import { randomBytes } from 'node:crypto';
import { setTimeout as sleep } from 'node:timers/promises';
import { Worker } from 'node:worker_threads';
import type { ExtensionUIContext } from '@earendil-works/pi-coding-agent';
import {
  allocateImageId,
  decodePrintableKey,
  deleteKittyImage,
  getCapabilities,
  getCellDimensions,
  Image,
  matchesKey,
  truncateToWidth,
  type Component,
  type OverlayHandle,
  type TUI,
  type TuiMouseEvent,
  type TuiMouseEventResult,
} from '@earendil-works/pi-tui';
import WebSocket from 'ws';
import type { FrameResult } from './frame-worker.js';
import type { TuistPiSandbox } from './index.js';
import { bootedScript, bootScript, NotBootedError, runDeviceScript } from './simulator.js';

// serve-sim (https://www.npmjs.com/package/serve-sim) streams a simulator as MJPEG and takes input
// over a WebSocket. It is not on the Mac image, so npx fetches this version (about 3 s the first time).
const SERVE_SIM = 'serve-sim@0.1.49';
const PREFERRED_PORT = 3200;
const WORKERS = 4;

export type SimulatorViewOptions = {
  /** A simulator's name or UDID. The booted one of that name is shown, or it boots. Defaults to the newest Pro iPhone. */
  device?: string;
  maxFps?: number;
  /** Opened by the plugin rather than /sim: the editor keeps focus until a click on the view, and it only shows a booted simulator. */
  background?: boolean;
  /** Cancels the view whether it is still starting or already open. */
  signal?: AbortSignal;
  /** Called once the overlay shows, with controls for the caller. */
  onOpen?: (view: SimulatorViewControl) => void;
};
export type SimulatorViewControl = { udid: string; name: string; focus(): void; close(): void };
/** How the view closed: by the user or the caller, or because the stream ended, such as when the simulator shut down. */
export type SimulatorViewEnd = { udid: string; reason: 'closed' | 'ended'; error?: string };

const prefetches = new WeakMap<TuistPiSandbox, Promise<void>>();

/**
 * Downloads serve-sim into the sandbox's npm cache in the background, so the first view starts as
 * fast as later ones. `--version` exits before serve-sim touches a simulator. Failures are left to
 * the view, which runs the same npx command.
 */
export function prefetchServeSim(sandbox: TuistPiSandbox): void {
  if (prefetches.has(sandbox)) return;
  prefetches.set(sandbox, sandbox.env.exec(
    ['/bin/bash', '-c', `export PATH=/opt/homebrew/bin:$PATH; npx -y ${SERVE_SIM} --version`],
    { timeout: 180 },
    BACKGROUND_CONTEXT,
  ).then(() => {}, () => {}));
}

/** Why this terminal or sandbox cannot show the view, or undefined when it can. */
export function simulatorViewUnavailable(sandbox: TuistPiSandbox): string | undefined {
  if (getCapabilities().images !== 'kitty') return 'The simulator view draws with the Kitty graphics protocol. Use a terminal that supports it, such as Ghostty, kitty or WezTerm.';
  if (!sandbox.session.setPorts || !sandbox.session.getPortEndpoint) return 'The simulator view needs a macOS sandbox.';
  return undefined;
}

/**
 * Starts serve-sim in the macOS sandbox, forwards its port to this machine through the Tuist port
 * tunnel, and redraws its MJPEG stream in an overlay as one Kitty image. Clicks and drags on the
 * image become touches and typed keys become HID key presses. Resolves when the view closes.
 */
export async function showSimulator(ui: ExtensionUIContext, sandbox: TuistPiSandbox, options: SimulatorViewOptions = {}): Promise<SimulatorViewEnd> {
  const unavailable = simulatorViewUnavailable(sandbox);
  if (unavailable) throw new Error(unavailable);
  const { session, env } = sandbox;
  const { signal } = options;
  const status = options.background ? 'Opening the simulator view…' : 'Starting the simulator view…';
  ui.setStatus('tuist-sim', status);
  const cleanup: (() => unknown)[] = [() => ui.setStatus('tuist-sim', undefined)];
  try {
    // The booted simulator, or that device, comes first. Only /sim boots one, and only when none matches.
    const variables: Record<string, string> = options.device ? { TUIST_DEVICE: options.device } : {};
    const booted = await runDeviceScript(env, bootedScript, variables, signal).catch(error => {
      if (options.background || !(error instanceof NotBootedError)) throw error;
      return runDeviceScript(env, bootScript, variables, signal);
    });
    const udid = booted.slice(0, 36);
    const name = booted.slice(37);
    // Two npx installs of the same package into one cache can collide.
    await prefetches.get(sandbox);
    signal?.throwIfAborted();
    const token = randomBytes(24).toString('hex');
    // The token goes through the environment, never the command line. Without --exit-on-simulator-shutdown
    // a shut-down simulator would leave the server running.
    const server = await session.spawn({
      command: `export PATH=/opt/homebrew/bin:$PATH; exec npx -y ${SERVE_SIM} -p ${PREFERRED_PORT} --exit-on-simulator-shutdown "$TUIST_UDID"`,
      env: { SERVE_SIM_AUTH_TOKEN: token, TUIST_UDID: udid },
      abortSignal: signal,
    });
    cleanup.push(() => server.kill());
    void drain(server.stderr.getReader());
    // serve-sim moves to the next free port when another server holds 3200.
    const port = await listeningPort(server.stdout, signal);
    signal?.throwIfAborted();
    await session.setPorts!([...session.ports, port]);
    cleanup.push(() => session.setPorts!(session.ports.filter(value => value !== port)));
    const { url } = await session.getPortEndpoint!({ port, protocol: 'http' });
    signal?.throwIfAborted();
    const headers = { authorization: `Bearer ${token}` };
    const helper = `${url}helper/${udid}`;
    const started = performance.now();
    for (let attempt = 0; ; attempt++) {
      const response = await fetch(`${helper}/health`, { headers, signal }).catch(() => undefined);
      await response?.arrayBuffer().catch(() => {});
      signal?.throwIfAborted();
      if (response?.ok) break;
      if (attempt > 60) throw new Error(`serve-sim did not answer on port ${port}.`);
      await sleep(500, undefined, { signal });
    }
    const input = new WebSocket(`${helper.replace(/^http/, 'ws')}/ws`, { headers });
    input.on('error', () => {});
    cleanup.push(() => input.close());
    const stream = new AbortController();
    cleanup.push(() => stream.abort());
    // A conversion takes about 85 ms of one core, so one worker tops out near 12 fps.
    const workers = Array.from({ length: WORKERS }, () => new Worker(new URL('./frame-worker.js', import.meta.url)));
    const idle = [...workers];
    cleanup.push(() => Promise.all(workers.map(worker => worker.terminate())));
    ui.setStatus('tuist-sim', undefined);
    signal?.throwIfAborted();

    let handle: OverlayHandle | undefined;
    let ended: string | undefined;
    const closed = await ui.custom<'closed' | 'ended'>((tui, theme, _keybindings, done) => {
      let finished = false;
      const finish = (reason: 'closed' | 'ended') => {
        if (finished) return;
        finished = true;
        signal?.removeEventListener('abort', cancel);
        done(reason);
      };
      const cancel = () => finish('closed');
      signal?.addEventListener('abort', cancel);
      const view = new SimulatorView(tui, {
        title: name,
        maxFps: options.maxFps ?? 30,
        startedIn: performance.now() - started,
        hint: options.background ? 'click to control · Esc returns to Pi · /sim close' : 'Esc closes',
        dim: text => theme.fg('dim', text),
        send: (tag, body) => {
          if (input.readyState === WebSocket.OPEN) input.send(Buffer.concat([Buffer.from([tag]), Buffer.from(JSON.stringify(body))]));
        },
        // A background view hands the keyboard back to Pi; one opened with /sim closes.
        escape: () => options.background ? handle?.unfocus() : finish('closed'),
      });
      for (const worker of workers) {
        worker.on('message', (frame: FrameResult) => {
          idle.push(worker);
          if ('error' in frame) view.fail(`A frame did not decode: ${frame.error}`);
          else view.show(frame);
        });
        worker.on('error', error => view.fail(`Decoding failed: ${error.message}`));
      }
      view.decode = (seq, jpeg, width, height) => {
        const worker = idle.pop();
        if (!worker) return false;
        worker.postMessage({ seq, jpeg, width, height }, [jpeg.buffer as ArrayBuffer]);
        return true;
      };
      // serve-sim exits when the simulator shuts down, which ends the stream and closes the view.
      void (async () => {
        const response = await fetch(`${helper}/stream.mjpeg`, { headers, signal: stream.signal });
        if (!response.ok || !response.body) throw new Error(`HTTP ${response.status}`);
        for await (const jpeg of mjpegFrames(response.body)) view.receive(jpeg);
      })()
        .then(() => 'The stream ended.', error => String(error))
        .then(error => {
          if (stream.signal.aborted) return;
          ended = error;
          finish('ended');
        });
      options.onOpen?.({ udid, name, focus: () => handle?.focus(), close: cancel });
      return view;
    }, {
      overlay: true,
      overlayOptions: () => ({ anchor: 'right-center', width: SimulatorView.width(), maxHeight: '100%', nonCapturing: options.background }),
      onHandle: value => { handle = value; },
    });
    return { udid, reason: closed, ...(ended ? { error: ended } : {}) };
  } finally {
    for (const step of cleanup.reverse()) await Promise.resolve(step()).catch(() => {});
  }
}

/** `/sim [device] [--fps N]` arguments. */
export function parseSimArgs(args: string): [string | undefined, number | undefined] {
  const fps = /(?:^|\s)--fps[ =](\d+(?:\.\d+)?)/.exec(args);
  const rest = args.replace(/(?:^|\s)--fps[ =]\S+/, '').trim();
  if (/(?:^|\s)--fps\b/.test(args) && !(Number(fps?.[1]) > 0)) throw new Error('--fps takes a number of frames per second above 0.');
  return [rest || undefined, fps ? Number(fps[1]) : undefined];
}

async function listeningPort(stdout: ReadableStream<Uint8Array>, signal?: AbortSignal): Promise<number> {
  const reader = stdout.getReader();
  const decoder = new TextDecoder();
  let text = '';
  const stop = () => void reader.cancel().catch(() => {});
  const deadline = setTimeout(stop, 120_000);
  signal?.addEventListener('abort', stop);
  try {
    while (true) {
      const { value, done } = await reader.read();
      if (done) throw new Error(`serve-sim exited before it listened:\n${text.slice(-2000)}`);
      text += decoder.decode(value, { stream: true });
      // The whitespace after the port keeps a chunk that ends inside it from matching.
      const match = /Local:\s+http:\/\/localhost:(\d+)\s/.exec(text);
      if (match) return Number(match[1]);
    }
  } finally {
    clearTimeout(deadline);
    signal?.removeEventListener('abort', stop);
    // Keep draining so the command's logs never back up.
    void drain(reader);
  }
}

async function drain(reader: ReadableStreamDefaultReader<Uint8Array>): Promise<void> {
  while (!(await reader.read().catch(() => ({ done: true }))).done);
}

// serve-sim writes each part as `--frame`, a Content-Type and Content-Length header, the JPEG, then CRLF.
export async function* mjpegFrames(body: AsyncIterable<Uint8Array>): AsyncGenerator<Uint8Array> {
  let buffer = Buffer.alloc(0);
  for await (const chunk of body) {
    buffer = buffer.length ? Buffer.concat([buffer, chunk]) : Buffer.from(chunk);
    while (true) {
      const end = buffer.indexOf('\r\n\r\n');
      if (end < 0) break;
      const length = /content-length:\s*(\d+)/i.exec(buffer.subarray(0, end).toString('latin1'));
      if (!length) throw new Error('A stream part had no Content-Length.');
      const start = end + 4;
      const stop = start + Number(length[1]);
      if (buffer.length < stop) break;
      yield new Uint8Array(buffer.subarray(start, stop));
      buffer = buffer.subarray(stop);
    }
  }
}

type ViewOptions = {
  title: string;
  maxFps: number;
  startedIn: number;
  hint: string;
  dim: (text: string) => string;
  send: (tag: number, body: unknown) => void;
  escape: () => void;
};

// The overlay: a status line above the simulator's screen, which keeps one Kitty image ID, so each
// frame replaces the last instead of stacking images in the terminal.
class SimulatorView implements Component {
  /** Hands a frame to an idle worker; false when every worker is busy. */
  decode?: (seq: number, jpeg: Uint8Array, width: number, height: number) => boolean;
  readonly #tui: TUI;
  readonly #options: ViewOptions;
  readonly #imageId = allocateImageId();
  #image?: Image;
  #cols = 0;
  #rows = 0;
  #pending?: Uint8Array;
  #seq = 0;
  #shownSeq = -1;
  #lastSent = 0;
  #throttle?: NodeJS.Timeout;
  #error?: string;
  // Counters for the status line, over the last second.
  #received = 0;
  #shown = 0;
  #decodeMs = 0;
  #stats = 'waiting for the first frame';
  readonly #timer: NodeJS.Timeout;

  constructor(tui: TUI, options: ViewOptions) {
    this.#tui = tui;
    this.#options = options;
    this.#timer = setInterval(() => {
      const decode = this.#shown ? ` · ${Math.round(this.#decodeMs / this.#shown)} ms to convert` : '';
      this.#stats = `${this.#shown} fps shown of ${this.#received} received${decode} · started in ${(options.startedIn / 1000).toFixed(1)} s`;
      this.#received = this.#shown = this.#decodeMs = 0;
      tui.requestRender();
    }, 1000);
  }

  // The overlay's width in columns: the device's aspect over the terminal's height, at 9:19.5 until
  // the first frame gives the real one.
  static aspect = 9 / 19.5;
  static width(): number {
    const { widthPx, heightPx } = getCellDimensions();
    const rows = Math.max(4, process.stdout.rows - 3);
    return Math.max(10, Math.round((rows * heightPx * SimulatorView.aspect) / widthPx));
  }

  receive(jpeg: Uint8Array): void {
    this.#received++;
    // The newest frame wins: the workers convert while at most one waits, so the last frame of an
    // animation is never dropped by the frame cap.
    this.#pending = jpeg;
    this.#next();
  }

  #next(): void {
    if (!this.#pending || !this.decode || !this.#cols || this.#throttle) return;
    const wait = this.#lastSent + 1000 / this.#options.maxFps - performance.now();
    if (wait > 0) {
      this.#throttle = setTimeout(() => {
        this.#throttle = undefined;
        this.#next();
      }, wait);
      return;
    }
    const { widthPx, heightPx } = getCellDimensions();
    if (this.decode(this.#seq, this.#pending, this.#cols * widthPx, this.#rows * heightPx)) {
      this.#seq++;
      this.#pending = undefined;
      this.#lastSent = performance.now();
    }
  }

  show(frame: Exclude<FrameResult, { error: string }>): void {
    // Workers finish out of order; a frame older than the one on screen is dropped.
    const stale = frame.seq < this.#shownSeq;
    this.#next();
    if (stale) return;
    this.#shownSeq = frame.seq;
    this.#shown++;
    this.#decodeMs += frame.ms;
    const aspect = frame.sourceWidth / frame.sourceHeight;
    if (Math.abs(aspect - SimulatorView.aspect) > 0.01) SimulatorView.aspect = aspect;
    this.#image = new Image(frame.png, 'image/png', { fallbackColor: this.#options.dim }, {
      maxWidthCells: this.#cols,
      maxHeightCells: this.#rows,
      imageId: this.#imageId,
    }, { widthPx: frame.width, heightPx: frame.height });
    this.#tui.requestRender();
  }

  fail(message: string): void {
    this.#error = message;
    this.#tui.requestRender();
  }

  render(width: number): string[] {
    const { widthPx, heightPx } = getCellDimensions();
    this.#rows = Math.max(4, this.#tui.terminal.rows - 3);
    this.#cols = Math.round((this.#rows * heightPx * SimulatorView.aspect) / widthPx);
    // Pi sizes the overlay once, with a phone's aspect, so a wider screen, such as an iPad's or a
    // landscape one, fills the width and gets fewer rows instead of being squashed.
    if (this.#cols > width) {
      this.#cols = width;
      this.#rows = Math.max(1, Math.round((width * widthPx) / SimulatorView.aspect / heightPx));
    }
    // Kick off the first conversion once the size is known.
    queueMicrotask(() => this.#next());
    // The hint comes before the stats, which are cut first in a narrow view.
    const status = this.#error ?? `${this.#options.title} · ${this.#options.hint} · ${this.#stats}`;
    const lines = [truncateToWidth(this.#options.dim(status), width)];
    if (this.#image) lines.push(...this.#image.render(this.#cols + 2));
    else lines.push(...Array.from({ length: this.#rows }, () => ''));
    return lines;
  }

  invalidate(): void {
    this.#image?.invalidate();
  }

  // Cell coordinates to the 0..1 fractions of the screen serve-sim's touches take. The image starts
  // on the row below the status line.
  handleMouse(event: TuiMouseEvent): TuiMouseEventResult | undefined {
    if (!this.#cols || event.button === 'right') return { handled: true };
    // A click on the status line only takes focus, rather than tapping the top of the screen.
    if (event.y < 1 && event.type === 'press') return { focus: true, render: false };
    const x = Math.min(1, Math.max(0, (event.x + 0.5) / this.#cols));
    const y = Math.min(1, Math.max(0, (event.y - 1 + 0.5) / this.#rows));
    const type = { press: 'begin', drag: 'move', release: 'end' }[event.type as string];
    if (!type) return { handled: true };
    this.#options.send(0x03, { type, x, y });
    return type === 'begin' ? { capture: true, focus: true, render: false } : { handled: true, render: false };
  }

  handleInput(data: string): void {
    if (matchesKey(data, 'escape')) {
      this.#options.escape();
      return;
    }
    const named = (['enter', 'backspace', 'tab', 'space', 'right', 'left', 'down', 'up'] as const).find(key => matchesKey(data, key));
    if (named) {
      this.#press(NAMED_KEYS[named]);
      return;
    }
    const text = decodePrintableKey(data) ?? (data.includes('\x1b') ? undefined : data);
    for (const character of text ?? '') {
      const key = usKey(character);
      if (key) this.#press(key.usage, key.shift);
    }
  }

  #press(usage: number, shift = false): void {
    if (shift) this.#options.send(0x06, { type: 'down', usage: SHIFT });
    this.#options.send(0x06, { type: 'down', usage });
    this.#options.send(0x06, { type: 'up', usage });
    if (shift) this.#options.send(0x06, { type: 'up', usage: SHIFT });
  }

  dispose(): void {
    clearInterval(this.#timer);
    clearTimeout(this.#throttle);
    this.#tui.terminal.write(deleteKittyImage(this.#imageId));
  }
}

// HID keyboard usage codes (USB HID Usage Tables, page 7) for a US layout.
const SHIFT = 225;
const NAMED_KEYS = { enter: 40, backspace: 42, tab: 43, space: 44, right: 79, left: 80, down: 81, up: 82 };
const UNSHIFTED = '1234567890-=[]\\;\'`,./';
const SHIFTED = '!@#$%^&*()_+{}|:"~<>?';
const PUNCTUATION_USAGES = [30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 45, 46, 47, 48, 49, 51, 52, 53, 54, 55, 56];

export function usKey(character: string): { usage: number; shift: boolean } | undefined {
  if (/^[a-z]$/.test(character)) return { usage: 4 + character.charCodeAt(0) - 97, shift: false };
  if (/^[A-Z]$/.test(character)) return { usage: 4 + character.charCodeAt(0) - 65, shift: true };
  if (character === ' ') return { usage: 44, shift: false };
  if (character === '\r' || character === '\n') return { usage: 40, shift: false };
  const plain = UNSHIFTED.indexOf(character);
  if (plain >= 0) return { usage: PUNCTUATION_USAGES[plain]!, shift: false };
  const shifted = SHIFTED.indexOf(character);
  if (shifted >= 0) return { usage: PUNCTUATION_USAGES[shifted]!, shift: true };
  return undefined;
}
