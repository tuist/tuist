import { randomBytes } from 'node:crypto';
import { setTimeout as sleep } from 'node:timers/promises';
import type { Call, Result } from './tools.js';
import type { Sandbox } from './sandboxes.js';

// The device scripts of pi-sandbox/src/simulator.ts, which follow `Tuist.Sandboxes.Devices`
// (server/lib/tuist/sandboxes/devices.ex) and `tuist sandbox screenshot`. Keep them in step.
// Values reach the scripts only as environment variables. A device is `booted`, or a booted
// device's whole name or UDID (`iPhone 1` must not match `iPhone 17`).
const unsupported = 3;
const notBooted = 4;
const deviceNotFound = 5;
const appNotFound = 6;
const inputUnavailable = 7;
const elementNotFound = 8;
// The longer side of a screenshot the model gets, as MCP's `get_sandbox_screenshot` sends it.
const maxSide = 1600;

const prelude = `
set -u
[ "$(uname)" = Darwin ] || exit ${unsupported}
`;

// simctl waits a long time for the screen of a device that is not booted before it fails, so the
// capture checks first.
const requireBooted = `
booted="$(xcrun simctl list devices booted | grep '(Booted)')"
if [ "$TUIST_DEVICE" = booted ]; then [ -n "$booted" ] || exit ${notBooted}
else printf '%s\\n' "$booted" | grep -qF -e "    $TUIST_DEVICE (" -e "($TUIST_DEVICE)" || exit ${notBooted}; fi
`;

const resolveUdid = `
axe=/opt/axe/axe
[ -x "$axe" ] || exit ${inputUnavailable}
udid="$(xcrun simctl list devices booted | sed -nE 's/^ +(.*) \\(([0-9A-F-]{36})\\) \\(Booted\\).*/\\1|\\2/p' | while IFS='|' read -r name id; do
  if [ "$TUIST_DEVICE" = booted ] || [ "$TUIST_DEVICE" = "$name" ] || [ "$TUIST_DEVICE" = "$id" ]; then echo "$id"; break; fi
done)"
[ -n "$udid" ] || exit ${notBooted}
`;

const screenshotScript = `${prelude}${requireBooted}
png="$(mktemp /tmp/tuist-screenshot.XXXXXX)"; jpg="$png.jpg"
trap 'rm -f "$png" "$jpg"' EXIT
xcrun simctl io "$TUIST_DEVICE" screenshot --type=png "$png" >&2 || exit 1
sips -Z ${maxSide} -s format jpeg -s formatOptions 80 "$png" --out "$jpg" >&2 || exit 1
sips -g pixelWidth -g pixelHeight "$jpg" | awk '/pixelWidth/ {w=$2} /pixelHeight/ {h=$2} END {print w, h}'
base64 < "$jpg"
`;

// A booted device of that name (or UDID) is reused. Otherwise the shut-down one on the newest
// runtime of its platform (iOS, tvOS, watchOS or visionOS) boots: the image has a device of each name per runtime, so booting by name is
// ambiguous. Without a device, the newest Pro iPhone, as the server's background boot picks.
const bootScript = `${prelude}
if [ -z "\${TUIST_DEVICE:-}" ]; then
  TUIST_DEVICE="$(xcrun simctl list devices available | sed -nE 's/^ +(iPhone ([0-9]+) Pro) \\([0-9A-F-]{36}\\).*/\\2|\\1/p' | sort -t'|' -k1,1rn | head -1 | cut -d'|' -f2)"
  [ -n "$TUIST_DEVICE" ] || exit ${deviceNotFound}
fi
pick() { xcrun simctl list devices available -j | /opt/homebrew/bin/jq -r --arg n "$TUIST_DEVICE" --arg s "$1" \\
  '.devices | to_entries | map(select(.key | test("SimRuntime.(iOS|tvOS|watchOS|xrOS)-"))) | sort_by(.key | sub("^.*SimRuntime.[A-Za-z]+-"; "") | split("-") | map(tonumber)) | reverse
   | .[].value[] | select((.name == $n or .udid == $n) and .state == $s) | "\\(.udid) \\(.name)"' | head -1; }
device="$(pick Booted)"
if [ -z "$device" ]; then
  device="$(pick Shutdown)"
  [ -n "$device" ] || exit ${deviceNotFound}
  xcrun simctl boot "\${device%% *}" >&2 || exit 1
  xcrun simctl bootstatus "\${device%% *}" -b >/dev/null 2>&1
fi
printf '%s' "$device"
`;

const inputScript = `${prelude}${resolveUdid}
run() { out="$("$axe" --output json "$@" --udid "$udid" 2>&1)" && return 0
  case "$out" in *'"elementNotFound"'*) exit ${elementNotFound} ;; esac
  printf '%s\\n' "$out" >&2; exit 1; }
case "$TUIST_INPUT" in
  tap)
    if [ -n "\${TUIST_ID:-}" ]; then run tap --id "$TUIST_ID" --wait-timeout 5
    elif [ -n "\${TUIST_LABEL:-}" ]; then run tap --label "$TUIST_LABEL" --wait-timeout 5
    else run tap -x "$TUIST_X" -y "$TUIST_Y"; fi ;;
  swipe) run swipe --start-x "$TUIST_X" --start-y "$TUIST_Y" --end-x "$TUIST_END_X" --end-y "$TUIST_END_Y" ;;
  type)
    out="$(printf '%s' "$TUIST_TEXT" | "$axe" --output json type --stdin --udid "$udid" 2>&1)" || { printf '%s\\n' "$out" >&2; exit 1; } ;;
  button) run button "$TUIST_BUTTON" ;;
  *) exit 1 ;;
esac
printf '%s' "$udid"
`;

// Reading the tree fails for a moment while an app launches or a screen changes, so it gets three tries.
const describeScript = `${prelude}${resolveUdid}
for attempt in 1 2 3; do
  "$axe" describe-ui --minimal-keys --udid "$udid" && exit 0
  sleep 1
done
exit 1
`;

const launchScript = `${prelude}${requireBooted}
app="\${TUIST_APP_ID:-}"
if [ -n "\${TUIST_APP_PATH:-}" ]; then
  [ -d "$TUIST_APP_PATH" ] || exit ${appNotFound}
  xcrun simctl install "$TUIST_DEVICE" "$TUIST_APP_PATH" >&2 || exit 1
  [ -n "$app" ] || app="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$TUIST_APP_PATH/Info.plist")" || exit 1
fi
xcrun simctl get_app_container "$TUIST_DEVICE" "$app" >/dev/null 2>&1 || exit ${appNotFound}
xcrun simctl launch --terminate-running-process "$TUIST_DEVICE" "$app" >&2 || exit 1
printf '%s' "$app"
`;

async function runDeviceScript(sandbox: Sandbox, script: string, variables: Record<string, string>, signal?: AbortSignal): Promise<string> {
  const result = await sandbox.session.run({ command: script, env: variables, abortSignal: signal });
  const device = variables.TUIST_DEVICE || 'the default iPhone';
  switch (result.exitCode) {
    case 0: return result.stdout;
    case unsupported: throw new Error('Simulators need a macOS Tuist sandbox. Run /tuist-sandbox macos to switch.');
    case notBooted: throw new Error(`No booted simulator matches ${device}. Boot one with sim_boot.`);
    case deviceNotFound: throw new Error(`No simulator named ${device} is available in the sandbox.`);
    case appNotFound: throw new Error('The app is not installed on the simulator, or app_path is not an .app in the sandbox.');
    case inputUnavailable: throw new Error('This sandbox image has no AXe (/opt/axe/axe) for simulator input.');
    case elementNotFound: throw new Error('No element with that accessibility label or identifier appeared within 5 seconds.');
    default: throw new Error(`The simulator command failed (exit ${result.exitCode}): ${result.stderr.trim()}`);
  }
}

/** A parameter: its JSON Schema type, description and whether it may be left out. */
export type Parameter = { type: 'string' | 'number'; description?: string; optional?: boolean; enum?: string[] };
export type SimulatorTool = {
  name: string;
  description: string;
  parameters: Record<string, Parameter>;
  execute(sandbox: Sandbox, args: Record<string, unknown>, call: Call): Promise<Result>;
};

const device: Parameter = { type: 'string', optional: true, description: 'A booted simulator\'s name or UDID. Defaults to the booted one.' };
const text = (title: string, output: string): Result => ({ title, output });

export function simulatorTools(options: { view: boolean }): SimulatorTool[] {
  const input = (sandbox: Sandbox, variables: Record<string, string>, call: Call, target?: unknown) =>
    runDeviceScript(sandbox, inputScript, { TUIST_DEVICE: (target as string) || 'booted', ...variables }, call.signal);
  return [
    {
      name: 'sim_boot',
      description: 'Boot an iOS, iPadOS, tvOS, watchOS or visionOS simulator in the macOS sandbox, or return the booted one of that name. Without a device, boots the newest Pro iPhone on the newest runtime. The result includes a link that shows the simulator live in a browser; share it with the user.',
      parameters: { device: { type: 'string', optional: true, description: 'Device name, such as "iPhone 17 Pro", "iPad Pro 13-inch (M5)", "Apple TV 4K (3rd generation)", "Apple Watch Series 11 (46mm)" or "Apple Vision Pro", or a UDID' } },
      async execute(sandbox, args, call) {
        const booted = await runDeviceScript(sandbox, bootScript, args.device ? { TUIST_DEVICE: String(args.device) } : {}, call.signal);
        const [udid, name] = [booted.slice(0, 36), booted.slice(37)];
        let output = `Booted ${name} (${udid}).`;
        if (options.view) {
          call.progress(`Starting a live view of ${name}`);
          const link = await simulatorLink(sandbox, udid, call.signal).catch((error: Error) => error);
          output += link instanceof Error
            ? `\nThe live view could not start: ${link.message}`
            : `\nThe user can watch and control it live at ${link} while OpenCode runs. Share this link with them.`;
          if (!(link instanceof Error)) return { title: `Booted ${name}`, output, metadata: { url: link } };
        }
        return text(`Booted ${name}`, output);
      },
    },
    {
      name: 'sim_screenshot',
      description: `Capture a booted simulator's screen in the sandbox as an image, scaled to at most ${maxSide} pixels on its longer side. Taps take points, not pixels: use sim_describe for element frames.`,
      parameters: { device },
      async execute(sandbox, args, call) {
        const output = await runDeviceScript(sandbox, screenshotScript, { TUIST_DEVICE: (args.device as string) || 'booted' }, call.signal);
        const [size = '', ...data] = output.split('\n');
        return {
          title: 'Simulator screenshot',
          output: `Simulator screenshot, ${size.replace(' ', 'x')} pixels.`,
          images: [{ mime: 'image/jpeg', data: data.join('').replace(/\s/g, '') }],
        };
      },
    },
    {
      name: 'sim_describe',
      description: 'List the accessibility elements on a booted simulator\'s screen, one per line: type, label, id, value and frame as @x,y wxh in points (origin top-left). Use it to find targets for sim_tap.',
      parameters: { device },
      async execute(sandbox, args, call) {
        const output = await runDeviceScript(sandbox, describeScript, { TUIST_DEVICE: (args.device as string) || 'booted' }, call.signal);
        return text('Simulator UI', describeElements(JSON.parse(output)));
      },
    },
    {
      name: 'sim_tap',
      description: 'Tap on a booted simulator: the element with an accessibility id or label (waits up to 5 seconds for it), or the point x,y in points as sim_describe reports them. Check the result with sim_describe or sim_screenshot.',
      parameters: {
        id: { type: 'string', optional: true, description: 'Accessibility identifier' },
        label: { type: 'string', optional: true, description: 'Accessibility label' },
        x: { type: 'number', optional: true, description: 'X in points' },
        y: { type: 'number', optional: true, description: 'Y in points' },
        device,
      },
      async execute(sandbox, args, call) {
        const target: Record<string, string> | undefined = args.id ? { TUIST_ID: String(args.id) } : args.label ? { TUIST_LABEL: String(args.label) }
          : args.x !== undefined && args.y !== undefined ? { TUIST_X: `${args.x}`, TUIST_Y: `${args.y}` } : undefined;
        if (!target) throw new Error('sim_tap needs an id, a label, or both x and y.');
        await input(sandbox, { TUIST_INPUT: 'tap', ...target }, call, args.device);
        return text('Tap', `Tapped ${args.id ?? args.label ?? `${args.x},${args.y}`}.`);
      },
    },
    {
      name: 'sim_swipe',
      description: 'Swipe on a booted simulator from x,y to end_x,end_y, in points. Swipe up to scroll down.',
      parameters: { x: { type: 'number' }, y: { type: 'number' }, end_x: { type: 'number' }, end_y: { type: 'number' }, device },
      async execute(sandbox, args, call) {
        await input(sandbox, { TUIST_INPUT: 'swipe', TUIST_X: `${args.x}`, TUIST_Y: `${args.y}`, TUIST_END_X: `${args.end_x}`, TUIST_END_Y: `${args.end_y}` }, call, args.device);
        return text('Swipe', 'Swiped.');
      },
    },
    {
      name: 'sim_type',
      description: 'Type text into the focused field of a booted simulator. Tap the field first.',
      parameters: { text: { type: 'string' }, device },
      async execute(sandbox, args, call) {
        await input(sandbox, { TUIST_INPUT: 'type', TUIST_TEXT: String(args.text) }, call, args.device);
        return text('Type', `Typed ${JSON.stringify(args.text)}.`);
      },
    },
    {
      name: 'sim_button',
      description: 'Press a hardware button on a booted simulator: home, lock, side-button, siri or apple-pay.',
      parameters: { button: { type: 'string', enum: ['home', 'lock', 'side-button', 'siri', 'apple-pay'] }, device },
      async execute(sandbox, args, call) {
        await input(sandbox, { TUIST_INPUT: 'button', TUIST_BUTTON: String(args.button) }, call, args.device);
        return text('Button', `Pressed ${args.button}.`);
      },
    },
    {
      name: 'sim_launch',
      description: 'Launch an app on a booted simulator, terminating a running copy: an installed app by bundle_id, or an .app built in the sandbox by app_path, which installs it first.',
      parameters: {
        bundle_id: { type: 'string', optional: true, description: 'Bundle identifier, such as com.example.app' },
        app_path: { type: 'string', optional: true, description: 'Path of an .app in the sandbox, such as a Debug-iphonesimulator build product' },
        device,
      },
      async execute(sandbox, args, call) {
        if (!args.bundle_id && !args.app_path) throw new Error('sim_launch needs a bundle_id or an app_path.');
        const launched = await runDeviceScript(sandbox, launchScript, {
          TUIST_DEVICE: (args.device as string) || 'booted',
          ...(args.bundle_id ? { TUIST_APP_ID: String(args.bundle_id) } : {}),
          ...(args.app_path ? { TUIST_APP_PATH: sandbox.resolve(String(args.app_path)) } : {}),
        }, call.signal);
        return text('Launch', `Launched ${launched}.`);
      },
    },
  ];
}

// serve-sim (https://www.npmjs.com/package/serve-sim) serves a simulator's screen and input as a web
// page. It is not on the Mac image, so npx fetches this version, as pi-sandbox's /sim view does.
const SERVE_SIM = 'serve-sim@0.1.49';
const PREFERRED_PORT = 3200;
const links = new WeakMap<Sandbox, Map<string, Promise<string>>>();

/**
 * Starts serve-sim for the simulator in the macOS sandbox and forwards its port to a loopback port on
 * this machine through the Tuist API. The link carries a random token in its fragment, which serve-sim's
 * page trades for a cookie. The server stops when the simulator shuts down or the sandbox is released.
 */
export function simulatorLink(sandbox: Sandbox, udid: string, signal?: AbortSignal): Promise<string> {
  let started = links.get(sandbox);
  if (!started) links.set(sandbox, started = new Map());
  let link = started.get(udid);
  if (!link) {
    link = startServeSim(sandbox, udid, signal);
    link.catch(() => started.delete(udid));
    started.set(udid, link);
  }
  return link;
}

async function startServeSim(sandbox: Sandbox, udid: string, signal?: AbortSignal): Promise<string> {
  const { session } = sandbox;
  if (!session.setPorts || !session.getPortEndpoint) throw new Error('The live view needs a macOS sandbox.');
  const token = randomBytes(24).toString('hex');
  // The token goes through the environment, never the command line.
  const server = await session.spawn({
    command: `export PATH=/opt/homebrew/bin:$PATH; exec npx -y ${SERVE_SIM} -p ${PREFERRED_PORT} --exit-on-simulator-shutdown "$TUIST_UDID"`,
    env: { SERVE_SIM_AUTH_TOKEN: token, TUIST_UDID: udid },
  });
  const stop = async () => {
    links.get(sandbox)?.delete(udid);
    await Promise.resolve(server.kill()).catch(() => {});
  };
  try {
    void drain(server.stderr.getReader());
    // serve-sim moves to the next free port when another server holds 3200.
    const port = await listeningPort(server.stdout, signal);
    await session.setPorts([...session.ports, port]);
    const { url } = await session.getPortEndpoint({ port, protocol: 'http' });
    for (let attempt = 0; ; attempt++) {
      const response = await fetch(`${url}helper/${udid}/health`, { headers: { authorization: `Bearer ${token}` }, signal }).catch(() => undefined);
      await response?.arrayBuffer().catch(() => {});
      if (response?.ok) break;
      if (attempt > 60) throw new Error(`serve-sim did not answer on port ${port}.`);
      await sleep(500, undefined, { signal });
    }
    sandbox.cleanup.push(stop);
    void server.wait().then(stop, stop);
    return `${url}#token=${token}`;
  } catch (error) {
    await stop();
    throw error;
  }
}

async function listeningPort(stdout: ReadableStream<Uint8Array>, signal?: AbortSignal): Promise<number> {
  const reader = stdout.getReader();
  const decoder = new TextDecoder();
  let text = '';
  const cancel = () => void reader.cancel().catch(() => {});
  const deadline = setTimeout(cancel, 120_000);
  signal?.addEventListener('abort', cancel);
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
    signal?.removeEventListener('abort', cancel);
    // Keep draining so the command's logs never back up.
    void drain(reader);
  }
}

async function drain(reader: ReadableStreamDefaultReader<Uint8Array>): Promise<void> {
  while (!(await reader.read().catch(() => ({ done: true }))).done);
}

type Element = {
  type?: string;
  AXLabel?: string | null;
  AXUniqueId?: string | null;
  AXValue?: string | null;
  frame?: { x: number; y: number; width: number; height: number };
  children?: Element[];
};

// One line per element that has a label, id or value, indented by depth, after the screen's size.
export function describeElements(roots: Element[] | Element): string {
  const list = Array.isArray(roots) ? roots : [roots];
  const lines: string[] = [];
  const screen = list[0]?.frame;
  if (screen) lines.push(`Screen ${screen.width}x${screen.height} points`);
  const walk = (element: Element, depth: number) => {
    const { AXLabel: label, AXUniqueId: id, AXValue: value, frame } = element;
    const named = label || id || value;
    if (named) {
      const parts = [element.type ?? 'Element'];
      if (label) parts.push(JSON.stringify(label));
      if (id) parts.push(`id=${JSON.stringify(id)}`);
      if (value) parts.push(`value=${JSON.stringify(value)}`);
      if (frame) parts.push(`@${round(frame.x)},${round(frame.y)} ${round(frame.width)}x${round(frame.height)}`);
      lines.push(`${'  '.repeat(depth)}${parts.join(' ')}`);
    }
    for (const child of element.children ?? []) walk(child, named ? depth + 1 : depth);
  };
  list.forEach(root => walk(root, 0));
  return lines.join('\n');
}

const round = (value: number) => Math.round(value * 10) / 10;
