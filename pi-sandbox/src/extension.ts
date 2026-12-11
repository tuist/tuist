import { BACKGROUND_CONTEXT, withAbortSignal } from '@earendil-works/chord/context';
import {
  createBashToolDefinition,
  createEditToolDefinition,
  createReadToolDefinition,
  createWriteToolDefinition,
  type BashOperations,
  type ExtensionAPI,
  type ExtensionUIContext,
  type ToolDefinition,
} from '@earendil-works/pi-coding-agent';
import { getOrThrow } from '@earendil-works/pi-durable/env';
import type { TSchema } from 'typebox';
import { hasTuistCredentials, tuistAccounts, tuistLogin, tuistServerURL, tuistToken } from './auth.js';
import { createTuistPiSandbox, resumeTuistPiSandbox, type TuistPiSandbox, type TuistPiSandboxCreateOptions, type TuistPiSandboxResumeOptions } from './index.js';
import { parseSimArgs, prefetchServeSim, showSimulator, simulatorViewUnavailable, type SimulatorViewControl } from './sim-view.js';
import { bootedScript, NotBootedError, registerSimulatorTools, runDeviceScript } from './simulator.js';

const selectionEntry = 'tuist-sandbox';
// Bash commands that may boot a simulator, after which the view opens by itself.
const simulatorCommand = /\b(simctl|xcodebuild|xcrun|tuist|Simulator)\b/;
const loginWidget = 'tuist-login';
type Selection = { sandboxId: string; cwd?: string; owned: boolean; account?: string };

export default function tuistPiExtension(pi: ExtensionAPI): void {
  pi.registerFlag('tuist-sandbox', { type: 'string', description: 'Run tools in a Tuist sandbox (macos or linux)' });
  pi.registerFlag('tuist-login', { type: 'boolean', description: 'Sign in to Tuist before the session starts' });
  const sandboxId = process.env.TUIST_SANDBOX_ID;
  const cwd = process.env.TUIST_SANDBOX_CWD;
  let platform: string | undefined;
  let selection: Selection | undefined;
  let active = false;
  let open: Promise<TuistPiSandbox> | undefined;
  let ui: ExtensionUIContext | undefined;
  // TUIST_ACCOUNT_HANDLE wins; a signed-in user picks an account once per conversation.
  let account: string | undefined;
  // The code stays above the editor, emphasized, until signing in ends; a notification alone is
  // one dim line in the transcript that is easy to miss.
  const login = async (dialogs: ExtensionUIContext) => {
    try {
      const user = await tuistLogin((message, prompt) => {
        if (!prompt) return dialogs.notify(message, 'info');
        dialogs.notify(`Signing in to Tuist in your browser: ${prompt.url}`, 'info');
        const { theme } = dialogs;
        dialogs.setWidget(loginWidget, [
          theme.fg('muted', 'Tuist sign-in code'),
          `  ${theme.bold(theme.fg('accent', prompt.userCode))}`,
          theme.fg('muted', prompt.instruction),
        ]);
      });
      dialogs.notify(`Signed in to Tuist${user ? ` as ${user}` : ''}.`, 'info');
    } finally {
      dialogs.setWidget(loginWidget, undefined);
    }
  };
  // Signs in and picks the account when the conversation has neither, so a first tool call works.
  const prepare = async (dialogs = ui) => {
    if (!(await hasTuistCredentials())) {
      if (!dialogs || !(await dialogs.confirm('Tuist', 'Sign in to Tuist to use a sandbox?'))) {
        throw new Error('Not signed in to Tuist. Run /tuist-login or set TUIST_TOKEN.');
      }
      await login(dialogs);
    }
    if (process.env.TUIST_ACCOUNT_HANDLE || account) return;
    const accounts = await tuistAccounts();
    const chosen = accounts.length === 1 ? accounts[0] : await dialogs?.select('Tuist account for sandboxes', accounts);
    if (!chosen) throw new Error('Pick a Tuist account with /tuist-sandbox or set TUIST_ACCOUNT_HANDLE.');
    account = chosen;
  };
  const scoped = <T extends { accountHandle?: string }>(options: T): T =>
    process.env.TUIST_ACCOUNT_HANDLE || !account ? options : { ...options, accountHandle: account };
  const remember = (connected: TuistPiSandbox, owned: boolean) => {
    selection = { sandboxId: connected.id, cwd: connected.env.cwd, owned, ...(account ? { account } : {}) };
    pi.appendEntry(selectionEntry, selection);
  };
  // The simulator view: at most one, opened by /sim or by itself once a simulator boots.
  type View = { control?: SimulatorViewControl; abort: AbortController; byUser: boolean; done: Promise<void> };
  let view: View | undefined;
  let autoOpen = process.env.TUIST_SIM_AUTO_OPEN !== '0';
  // Simulators whose view the user closed, or whose background open failed, so the next tool call
  // doesn't reopen it. It clears once no simulator is booted, and with /sim.
  const dismissed = new Set<string>();
  const simulatorCalls = new Set<string>();
  // Cancels the view, including one that is still starting. A close by the user is remembered.
  const closeView = (byUser = false) => {
    if (!view) return;
    view.byUser = byUser;
    view.abort.abort();
  };
  const openView = (dialogs: ExtensionUIContext, connected: TuistPiSandbox, device: string | undefined, maxFps: number | undefined, background: boolean) => {
    const abort = new AbortController();
    const entry: View = { abort, byUser: false, done: Promise.resolve() };
    view = entry;
    entry.done = showSimulator(dialogs, connected, {
      device, maxFps, background, signal: abort.signal,
      onOpen: control => { entry.control = control; },
    }).then(end => {
      // Esc on a view /sim opened closes it without aborting; that is the user's close too.
      if (end.reason === 'closed' && (entry.byUser || !abort.signal.aborted)) dismissed.add(end.udid);
      else if (end.error && !background) dialogs.notify(`The simulator view closed: ${end.error}`, 'warning');
    }, error => {
      if (abort.signal.aborted) {
        // /sim close while a background view was still starting.
        if (entry.byUser && device) dismissed.add(device);
        return;
      }
      if (error instanceof NotBootedError) return;
      dialogs.notify(background ? `The simulator view could not open: ${error}` : String(error), background ? 'warning' : 'error');
      // A background open that failed waits for /sim or the next boot rather than retrying on every tool call.
      if (background && device) dismissed.add(device);
    }).finally(() => {
      if (view === entry) view = undefined;
    });
  };
  // Opens the view of the booted simulator without taking the keyboard. It never boots one, and
  // stays quiet where it can't draw, such as outside Kitty-protocol terminals or on Linux.
  const autoOpenView = async (dialogs: ExtensionUIContext) => {
    const current = open;
    if (!autoOpen || view || !current) return;
    const connected = await current.catch(() => undefined);
    if (!connected || simulatorViewUnavailable(connected)) return;
    const booted = await runDeviceScript(connected.env, bootedScript, {}).catch((error: Error) => error);
    // Once nothing is booted, a closed view may open again on the next boot.
    if (booted instanceof NotBootedError) dismissed.clear();
    if (booted instanceof Error) return;
    const udid = booted.slice(0, 36);
    // The sandbox may have changed, or a view opened, while the check ran.
    if (dismissed.has(udid) || view || !autoOpen || open !== current) return;
    openView(dialogs, connected, udid, undefined, true);
  };
  // Fetches serve-sim as soon as a macOS sandbox connects, but only where the view can open by
  // itself: interactive Pi in a Kitty-protocol terminal with auto-open on.
  let interactive = false;
  const prepareSimulatorView = (connected: TuistPiSandbox) => {
    if (interactive && autoOpen && !simulatorViewUnavailable(connected)) prefetchServeSim(connected);
  };
  const disconnect = async () => {
    const closing = view;
    closeView();
    await closing?.done;
    dismissed.clear();
    const current = await open?.catch(() => undefined);
    open = undefined;
    if (selection?.owned) await current?.stop();
    else await current?.close();
  };
  const sandbox = () => open ??= (async () => {
    await prepare();
    if (selection) {
      try {
        const connected = await resumeTuistPiSandbox(scoped<TuistPiSandboxResumeOptions>({ sandboxId: selection.sandboxId, cwd: selection.cwd }));
        if (!selection.cwd) remember(connected, selection.owned);
        return connected;
      } catch (cause) {
        throw new Error(`Could not reconnect to Tuist sandbox ${selection.sandboxId}. Use /tuist-sandbox to pick another.`, { cause });
      }
    }
    if (platform !== undefined && platform !== 'linux' && platform !== 'darwin') {
      throw new Error('Use --tuist-sandbox macos or --tuist-sandbox linux.');
    }
    const connected = await createTuistPiSandbox(scoped<TuistPiSandboxCreateOptions>({ platform: platform as 'darwin' | 'linux' | undefined, cwd, xcodeVersion: process.env.TUIST_SANDBOX_XCODE_VERSION }));
    remember(connected, true);
    return connected;
  })().then(connected => {
    prepareSimulatorView(connected);
    return connected;
  }, error => {
    open = undefined;
    throw error;
  });

  const bash: BashOperations = {
    async exec(command, _cwd, { signal, timeout, onData }) {
      const { env } = await sandbox();
      const result = await env.exec(command, {
        timeout,
        onOutput: text => onData(Buffer.from(text)),
      }, context(signal));
      if (!result.ok) {
        // Pi's Bash tool recognizes these messages from its local backend.
        if (result.error.code === 'aborted') throw new Error('aborted');
        if (result.error.code === 'timeout') throw new Error(`timeout:${timeout}`);
        throw result.error;
      }
      return result.value;
    },
  };
  const readFile = async (path: string) => Buffer.from(getOrThrow(
    await (await sandbox()).env.readBinaryFile(path, BACKGROUND_CONTEXT),
  ));
  // Pi only detects images in local files. Reading every file twice to sniff it would be costly
  // over the sandbox connection, so only files named like images are checked.
  const detectImageMimeType = async (path: string) =>
    /\.(png|jpe?g|gif|webp)$/i.test(path) ? imageMimeType(await readFile(path)) : null;
  const access = async (path: string) => {
    getOrThrow(await (await sandbox()).env.fileInfo(path, BACKGROUND_CONTEXT));
  };
  const writeFile = async (path: string, content: string) => {
    getOrThrow(await (await sandbox()).env.writeFile(path, content, BACKGROUND_CONTEXT));
  };
  const mkdir = async (path: string) => {
    getOrThrow(await (await sandbox()).env.createDir(path, { recursive: true }, BACKGROUND_CONTEXT));
  };

  function register<P extends TSchema, D, S>(tool: ToolDefinition<P, D, S>) {
    pi.registerTool({
      ...tool,
      async execute(id, args, signal, onUpdate, ctx) {
        const { env } = await sandbox();
        // Resolve ~ and relative paths on the guest before handing them to Pi's host-oriented path resolver.
        const params = args as { path?: string };
        const remoteArgs = params.path === undefined ? args : {
          ...args,
          path: getOrThrow(await env.absolutePath(params.path.replace(/^@/, ''), context(signal))),
        };
        return tool.execute(id, remoteArgs, signal, onUpdate, { ...ctx, cwd: env.cwd });
      },
    });
  }
  function activate() {
    if (active) return;
    active = true;
    register(createBashToolDefinition('/', { operations: bash, exposeSessionEnvironment: false }));
    register(createReadToolDefinition('/', { operations: { readFile, access, detectImageMimeType } }));
    register(createWriteToolDefinition('/', { operations: { writeFile, mkdir } }));
    register(createEditToolDefinition('/', { operations: { readFile, writeFile, access } }));
    const simulatorTools = registerSimulatorTools(pi, async () => (await sandbox()).env);
    pi.setActiveTools(['read', 'write', 'edit', 'bash', ...simulatorTools]);
  }

  pi.on('session_start', async (_event, ctx) => {
    ui = ctx.ui;
    interactive = ctx.mode === 'tui';
    const flag = pi.getFlag('tuist-sandbox');
    const requested = typeof flag === 'string' ? flag : process.env.TUIST_SANDBOX_PLATFORM;
    platform = requested === 'macos' ? 'darwin' : requested;
    const saved = ctx.sessionManager.getEntries().slice().reverse().find(entry =>
      entry.type === 'custom' && entry.customType === selectionEntry);
    selection = saved?.type === 'custom' ? saved.data as Selection : undefined;
    account = selection?.account;
    if (sandboxId && (sandboxId !== selection?.sandboxId || (cwd && cwd !== selection.cwd))) {
      selection = { sandboxId, cwd, owned: false };
    }
    if (selection || platform !== undefined) activate();
    if (selection) ctx.ui.setStatus(selectionEntry, `Tuist: ${selection.sandboxId}`);
    if (pi.getFlag('tuist-login') === true) await login(ctx.ui).catch(error => ctx.ui.notify(String(error), 'error'));
  });

  pi.registerCommand('tuist-login', {
    description: 'Sign in to Tuist; shares the session with the tuist CLI',
    async handler(_args, ctx) {
      try {
        await login(ctx.ui);
      } catch (error) {
        ctx.ui.notify(String(error), 'error');
      }
    },
  });

  pi.registerCommand(selectionEntry, {
    description: 'Pick a Tuist sandbox for this conversation',
    async handler(_args, ctx) {
      if (!ctx.isIdle()) {
        ctx.ui.notify('Wait for the current turn to finish before switching sandboxes.', 'warning');
        return;
      }
      const mac = 'Create a macOS sandbox';
      const linux = 'Create a Linux sandbox';
      const attach = 'Attach to an existing sandbox';
      const resume = selection && `Reconnect to ${selection.sandboxId}`;
      const choice = await ctx.ui.select('Tuist sandbox', [...(resume ? [resume] : []), mac, linux, attach]);
      if (!choice) return;
      try {
        ui = ctx.ui;
        await prepare(ctx.ui);
        let connected: TuistPiSandbox;
        if (choice === resume) {
          connected = await sandbox();
        } else {
          const owned = choice !== attach;
          if (owned) {
            connected = await createTuistPiSandbox(scoped<TuistPiSandboxCreateOptions>({
              platform: choice === mac ? 'darwin' : 'linux', cwd, xcodeVersion: process.env.TUIST_SANDBOX_XCODE_VERSION,
            }));
          } else {
            const id = await pickExistingSandbox(ctx.ui, process.env.TUIST_ACCOUNT_HANDLE || account!);
            if (!id) return;
            connected = id === selection?.sandboxId ? await sandbox() : await resumeTuistPiSandbox(scoped<TuistPiSandboxResumeOptions>({ sandboxId: id }));
            if (id === selection?.sandboxId) return;
          }
          await disconnect().catch(error => ctx.ui.notify(`Could not release the previous sandbox: ${error}`, 'warning'));
          open = Promise.resolve(connected);
          prepareSimulatorView(connected);
          remember(connected, owned);
          activate();
        }
        ctx.ui.setStatus(selectionEntry, `Tuist: ${connected.id}`);
        ctx.ui.notify(`Connected to Tuist sandbox ${connected.id}`, 'info');
      } catch (error) {
        ctx.ui.notify(String(error), 'error');
      }
    },
  });
  pi.registerCommand('sim', {
    description: 'Show the sandbox\'s iOS simulator live: click to tap, type to type. /sim [device] [--fps N], /sim close, /sim auto on|off',
    async handler(args, ctx) {
      const command = args.trim();
      if (command === 'close') {
        closeView(true);
        return;
      }
      const auto = /^auto(?:\s+(on|off))?$/.exec(command);
      if (auto) {
        autoOpen = auto[1] ? auto[1] === 'on' : !autoOpen;
        if (!autoOpen) closeView();
        else void open?.then(prepareSimulatorView, () => {});
        ctx.ui.notify(`The simulator view ${autoOpen ? 'opens by itself when a simulator boots' : 'opens only with /sim'}.`, 'info');
        return;
      }
      if (!active) {
        ctx.ui.notify('Pick a macOS sandbox with /tuist-sandbox first.', 'warning');
        return;
      }
      let device: string | undefined;
      let maxFps: number | undefined;
      try {
        [device, maxFps] = parseSimArgs(command);
      } catch (error) {
        ctx.ui.notify(String(error), 'error');
        return;
      }
      const shown = view?.control;
      if (shown && (!device || device === shown.udid || device === shown.name)) {
        shown.focus();
        return;
      }
      if (view && !shown) {
        ctx.ui.notify('The simulator view is opening.', 'info');
        return;
      }
      const replaced = view;
      closeView();
      try {
        await replaced?.done;
        const connected = await sandbox();
        dismissed.clear();
        openView(ctx.ui, connected, device, maxFps, false);
      } catch (error) {
        ctx.ui.notify(String(error), 'error');
      }
    },
  });
  // A sim_* tool or a bash command that may have booted a simulator opens its view, so the user
  // watches the agent work without running /sim.
  pi.on('tool_execution_start', event => {
    if (event.toolName === 'bash' && simulatorCommand.test(String(event.args?.command ?? ''))) simulatorCalls.add(event.toolCallId);
  });
  pi.on('tool_execution_end', (event, ctx) => {
    const simulator = simulatorCalls.delete(event.toolCallId) || event.toolName.startsWith('sim_');
    if (simulator && active && ctx.mode === 'tui') void autoOpenView(ctx.ui);
  });
  pi.on('before_agent_start', event => active ? ({
    systemPrompt: `${event.systemPrompt}\n\nThe coding tools run in a Tuist sandbox. The host working directory is not mounted there. Use relative paths in the sandbox, or run pwd to discover its working directory.`,
  }) : undefined);
  pi.on('user_bash', () => active ? { operations: bash } : undefined);
  pi.on('session_shutdown', disconnect);
}

async function pickExistingSandbox(ui: ExtensionUIContext, account: string) {
  const response = await fetch(`${tuistServerURL()}/api/accounts/${encodeURIComponent(account)}/sandboxes`, {
    headers: { authorization: `Bearer ${await tuistToken()}`, accept: 'application/json' },
  });
  if (!response.ok) throw new Error(`Could not list Tuist sandboxes (HTTP ${response.status}).`);
  const { sandboxes } = await response.json() as {
    sandboxes: { id: string; platform: string; state: string; template?: string }[];
  };
  const options = new Map(sandboxes.filter(({ state }) => ['running', 'paused', 'archived'].includes(state))
    .map(({ id, platform, state, template }) => [`${platform === 'darwin' ? 'macOS' : 'Linux'} · ${template ?? 'sandbox'} · ${state} · ${id}`, id]));
  const manual = 'Enter a sandbox ID';
  const choice = await ui.select('Attach to a recent sandbox', [...options.keys(), manual]);
  if (choice === manual) return (await ui.input('Tuist sandbox ID'))?.trim();
  return choice && options.get(choice);
}

export function imageMimeType(bytes: Uint8Array): string | null {
  const ascii = (start: number, end: number) => String.fromCharCode(...bytes.subarray(start, end));
  if (bytes[0] === 0x89 && ascii(1, 4) === 'PNG') return 'image/png';
  if (bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) return 'image/jpeg';
  if (ascii(0, 4) === 'GIF8') return 'image/gif';
  if (ascii(0, 4) === 'RIFF' && ascii(8, 12) === 'WEBP') return 'image/webp';
  return null;
}

function context(signal?: AbortSignal) {
  return signal ? withAbortSignal(signal, BACKGROUND_CONTEXT) : BACKGROUND_CONTEXT;
}
