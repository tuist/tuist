import { BACKGROUND_CONTEXT, withAbortSignal } from '@earendil-works/chord/context';
import type { ExtensionAPI } from '@earendil-works/pi-coding-agent';
import type { RemoteExecutionEnv } from '@earendil-works/pi-env';
import { Type } from 'typebox';

// The device scripts of `Tuist.Sandboxes.Devices` (server/lib/tuist/sandboxes/devices.ex) and
// `tuist sandbox screenshot` (cli/Sources/TuistSandboxCommand), run over the plugin's pi-env
// connection. Values reach the scripts only as environment variables. Keep their device matching
// in step: a device is `booted`, or a booted device's whole name or UDID (`iPhone 1` must not
// match `iPhone 17`).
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
export const bootScript = `${prelude}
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

// A booted iOS, tvOS, watchOS or visionOS simulator as `<udid> <name>`: the one whose whole name or UDID is TUIST_DEVICE, or
// the first one without it. Exits 4 when none matches; it never boots one.
export const bootedScript = `${prelude}
device="$(xcrun simctl list devices booted -j | /opt/homebrew/bin/jq -r --arg n "\${TUIST_DEVICE:-}" \\
  '.devices | to_entries | map(select(.key | test("SimRuntime.(iOS|tvOS|watchOS|xrOS)-"))) | .[].value[]
   | select(.state == "Booted" and ($n == "" or .name == $n or .udid == $n)) | "\\(.udid) \\(.name)"' | head -1)"
[ -n "$device" ] || exit ${notBooted}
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

type Env = () => Promise<RemoteExecutionEnv>;

/** No booted simulator matches the device. */
export class NotBootedError extends Error {}

export async function runDeviceScript(env: RemoteExecutionEnv, script: string, variables: Record<string, string>, signal?: AbortSignal): Promise<string> {
  let stdout = '';
  let stderr = '';
  const result = await env.exec(['/bin/bash', '-c', script], {
    env: variables,
    timeout: 180,
    onOutput: (text, _context, info) => {
      if (info.stream === 'stderr') stderr += text;
      else stdout += text;
    },
  }, signal ? withAbortSignal(signal, BACKGROUND_CONTEXT) : BACKGROUND_CONTEXT);
  if (!result.ok) throw result.error;
  const device = variables.TUIST_DEVICE || 'the default iPhone';
  switch (result.value.exitCode) {
    case 0: return stdout;
    case unsupported: throw new Error('Simulators need a macOS Tuist sandbox. Pick one with /tuist-sandbox.');
    case notBooted: throw new NotBootedError(`No booted simulator matches ${device}. Boot one with sim_boot.`);
    case deviceNotFound: throw new Error(`No simulator named ${device} is available in the sandbox.`);
    case appNotFound: throw new Error('The app is not installed on the simulator, or app_path is not an .app in the sandbox.');
    case inputUnavailable: throw new Error('This sandbox image has no AXe (/opt/axe/axe) for simulator input.');
    case elementNotFound: throw new Error('No element with that accessibility label or identifier appeared within 5 seconds.');
    default: throw new Error(`The simulator command failed (exit ${result.value.exitCode}): ${stderr.trim()}`);
  }
}

const device = Type.Optional(Type.String({ description: 'A booted simulator\'s name or UDID. Defaults to the booted one.' }));
const text = (value: string) => ({ content: [{ type: 'text' as const, text: value }], details: {} });

export function registerSimulatorTools(pi: ExtensionAPI, environment: Env): string[] {
  const run = async (script: string, variables: Record<string, string>, signal?: AbortSignal) =>
    runDeviceScript(await environment(), script, variables, signal);
  const input = (variables: Record<string, string>, signal?: AbortSignal, target?: string) =>
    run(inputScript, { TUIST_DEVICE: target || 'booted', ...variables }, signal);

  pi.registerTool({
    name: 'sim_boot',
    label: 'Boot simulator',
    description: 'Boot an iOS, iPadOS, tvOS, watchOS or visionOS simulator in the macOS sandbox, or return the booted one of that name. Without a device, boots the newest Pro iPhone on the newest runtime.',
    promptSnippet: 'Boot a simulator in the sandbox',
    parameters: Type.Object({ device: Type.Optional(Type.String({ description: 'Device name, such as "iPhone 17 Pro", "iPad Pro 13-inch (M5)", "Apple TV 4K (3rd generation)", "Apple Watch Series 11 (46mm)" or "Apple Vision Pro", or a UDID' })) }),
    async execute(_id, params, signal) {
      const booted = await run(bootScript, params.device ? { TUIST_DEVICE: params.device } : {}, signal);
      return text(`Booted ${booted.slice(37)} (${booted.slice(0, 36)}).`);
    },
  });

  pi.registerTool({
    name: 'sim_screenshot',
    label: 'Simulator screenshot',
    description: `Capture a booted simulator's screen in the sandbox as an image, scaled to at most ${maxSide} pixels on its longer side. Taps take points, not pixels: use sim_describe for element frames.`,
    promptSnippet: 'See the screen of the sandbox\'s simulator',
    parameters: Type.Object({ device }),
    async execute(_id, params, signal) {
      const output = await run(screenshotScript, { TUIST_DEVICE: params.device || 'booted' }, signal);
      const [size = '', ...data] = output.split('\n');
      return {
        content: [
          { type: 'text', text: `Simulator screenshot, ${size.replace(' ', 'x')} pixels.` },
          { type: 'image', data: data.join('').replace(/\s/g, ''), mimeType: 'image/jpeg' },
        ],
        details: {},
      };
    },
  });

  pi.registerTool({
    name: 'sim_describe',
    label: 'Simulator UI',
    description: 'List the accessibility elements on a booted simulator\'s screen, one per line: type, label, id, value and frame as @x,y wxh in points (origin top-left). Use it to find targets for sim_tap.',
    promptSnippet: 'List the on-screen UI elements of the sandbox\'s simulator',
    parameters: Type.Object({ device }),
    async execute(_id, params, signal) {
      const output = await run(describeScript, { TUIST_DEVICE: params.device || 'booted' }, signal);
      return text(describeElements(JSON.parse(output)));
    },
  });

  pi.registerTool({
    name: 'sim_tap',
    label: 'Simulator tap',
    description: 'Tap on a booted simulator: the element with an accessibility id or label (waits up to 5 seconds for it), or the point x,y in points as sim_describe reports them.',
    promptSnippet: 'Tap an element or point on the sandbox\'s simulator',
    promptGuidelines: ['After sim_tap, sim_swipe or sim_type, check the result with sim_describe or sim_screenshot.'],
    parameters: Type.Object({
      id: Type.Optional(Type.String({ description: 'Accessibility identifier' })),
      label: Type.Optional(Type.String({ description: 'Accessibility label' })),
      x: Type.Optional(Type.Number({ description: 'X in points' })),
      y: Type.Optional(Type.Number({ description: 'Y in points' })),
      device,
    }),
    async execute(_id, params, signal) {
      const target: Record<string, string> | undefined = params.id ? { TUIST_ID: params.id } : params.label ? { TUIST_LABEL: params.label }
        : params.x !== undefined && params.y !== undefined ? { TUIST_X: `${params.x}`, TUIST_Y: `${params.y}` } : undefined;
      if (!target) throw new Error('sim_tap needs an id, a label, or both x and y.');
      await input({ TUIST_INPUT: 'tap', ...target }, signal, params.device);
      return text(`Tapped ${params.id ?? params.label ?? `${params.x},${params.y}`}.`);
    },
  });

  pi.registerTool({
    name: 'sim_swipe',
    label: 'Simulator swipe',
    description: 'Swipe on a booted simulator from x,y to end_x,end_y, in points. Swipe up to scroll down.',
    promptSnippet: 'Swipe or scroll on the sandbox\'s simulator',
    parameters: Type.Object({ x: Type.Number(), y: Type.Number(), end_x: Type.Number(), end_y: Type.Number(), device }),
    async execute(_id, params, signal) {
      await input({ TUIST_INPUT: 'swipe', TUIST_X: `${params.x}`, TUIST_Y: `${params.y}`, TUIST_END_X: `${params.end_x}`, TUIST_END_Y: `${params.end_y}` }, signal, params.device);
      return text('Swiped.');
    },
  });

  pi.registerTool({
    name: 'sim_type',
    label: 'Simulator type',
    description: 'Type text into the focused field of a booted simulator. Tap the field first.',
    promptSnippet: 'Type text into the sandbox\'s simulator',
    parameters: Type.Object({ text: Type.String(), device }),
    async execute(_id, params, signal) {
      await input({ TUIST_INPUT: 'type', TUIST_TEXT: params.text }, signal, params.device);
      return text(`Typed ${JSON.stringify(params.text)}.`);
    },
  });

  pi.registerTool({
    name: 'sim_button',
    label: 'Simulator button',
    description: 'Press a hardware button on a booted simulator: home, lock, side-button, siri or apple-pay.',
    promptSnippet: 'Press a hardware button on the sandbox\'s simulator',
    parameters: Type.Object({
      button: Type.Union(['home', 'lock', 'side-button', 'siri', 'apple-pay'].map(value => Type.Literal(value))),
      device,
    }),
    async execute(_id, params, signal) {
      await input({ TUIST_INPUT: 'button', TUIST_BUTTON: params.button }, signal, params.device);
      return text(`Pressed ${params.button}.`);
    },
  });

  pi.registerTool({
    name: 'sim_launch',
    label: 'Simulator launch',
    description: 'Launch an app on a booted simulator, terminating a running copy: an installed app by bundle_id, or an .app built in the sandbox by app_path, which installs it first.',
    promptSnippet: 'Install and launch an app on the sandbox\'s simulator',
    parameters: Type.Object({
      bundle_id: Type.Optional(Type.String({ description: 'Bundle identifier, such as com.example.app' })),
      app_path: Type.Optional(Type.String({ description: 'Path of an .app in the sandbox, such as a Debug-iphonesimulator build product' })),
      device,
    }),
    async execute(_id, params, signal) {
      if (!params.bundle_id && !params.app_path) throw new Error('sim_launch needs a bundle_id or an app_path.');
      // Relative paths resolve against the sandbox's working directory, as the coding tools' do.
      const appPath = params.app_path && (await (await environment()).absolutePath(params.app_path, BACKGROUND_CONTEXT));
      if (appPath && !appPath.ok) throw appPath.error;
      const launched = await run(launchScript, {
        TUIST_DEVICE: params.device || 'booted',
        ...(params.bundle_id ? { TUIST_APP_ID: params.bundle_id } : {}),
        ...(appPath ? { TUIST_APP_PATH: appPath.value } : {}),
      }, signal);
      return text(`Launched ${launched}.`);
    },
  });

  return ['sim_boot', 'sim_screenshot', 'sim_describe', 'sim_tap', 'sim_swipe', 'sim_type', 'sim_button', 'sim_launch'];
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
