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
import { createTuistPiSandbox, resumeTuistPiSandbox, type TuistPiSandbox } from './index.js';

const selectionEntry = 'tuist-sandbox';
type Selection = { sandboxId: string; cwd?: string; owned: boolean };

export default function tuistPiExtension(pi: ExtensionAPI): void {
  pi.registerFlag('tuist-sandbox', { type: 'string', description: 'Run tools in a Tuist sandbox (macos or linux)' });
  const sandboxId = process.env.TUIST_SANDBOX_ID;
  const cwd = process.env.TUIST_SANDBOX_CWD;
  let platform: string | undefined;
  let selection: Selection | undefined;
  let active = false;
  let open: Promise<TuistPiSandbox> | undefined;
  const remember = (connected: TuistPiSandbox, owned: boolean) => {
    selection = { sandboxId: connected.id, cwd: connected.env.cwd, owned };
    pi.appendEntry(selectionEntry, selection);
  };
  const disconnect = async () => {
    const current = await open?.catch(() => undefined);
    open = undefined;
    if (selection?.owned) await current?.stop();
    else await current?.close();
  };
  const sandbox = () => open ??= (async () => {
    if (selection) {
      try {
        const connected = await resumeTuistPiSandbox({ sandboxId: selection.sandboxId, cwd: selection.cwd });
        if (!selection.cwd) remember(connected, selection.owned);
        return connected;
      } catch (cause) {
        throw new Error(`Could not reconnect to Tuist sandbox ${selection.sandboxId}. Use /tuist-sandbox to pick another.`, { cause });
      }
    }
    if (platform !== undefined && platform !== 'linux' && platform !== 'darwin') {
      throw new Error('Use --tuist-sandbox macos or --tuist-sandbox linux.');
    }
    const connected = await createTuistPiSandbox({ platform, cwd, xcodeVersion: process.env.TUIST_SANDBOX_XCODE_VERSION });
    remember(connected, true);
    return connected;
  })().catch(error => {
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
    register(createReadToolDefinition('/', { operations: { readFile, access } }));
    register(createWriteToolDefinition('/', { operations: { writeFile, mkdir } }));
    register(createEditToolDefinition('/', { operations: { readFile, writeFile, access } }));
    pi.setActiveTools(['read', 'write', 'edit', 'bash']);
  }

  pi.on('session_start', (_event, ctx) => {
    const flag = pi.getFlag('tuist-sandbox');
    const requested = typeof flag === 'string' ? flag : process.env.TUIST_SANDBOX_PLATFORM;
    platform = requested === 'macos' ? 'darwin' : requested;
    const saved = ctx.sessionManager.getEntries().slice().reverse().find(entry =>
      entry.type === 'custom' && entry.customType === selectionEntry);
    selection = saved?.type === 'custom' ? saved.data as Selection : undefined;
    if (sandboxId && (sandboxId !== selection?.sandboxId || (cwd && cwd !== selection.cwd))) {
      selection = { sandboxId, cwd, owned: false };
    }
    if (selection || platform !== undefined) activate();
    if (selection) ctx.ui.setStatus(selectionEntry, `Tuist: ${selection.sandboxId}`);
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
        let connected: TuistPiSandbox;
        if (choice === resume) {
          connected = await sandbox();
        } else {
          const owned = choice !== attach;
          if (owned) {
            connected = await createTuistPiSandbox({
              platform: choice === mac ? 'darwin' : 'linux', cwd, xcodeVersion: process.env.TUIST_SANDBOX_XCODE_VERSION,
            });
          } else {
            const id = await pickExistingSandbox(ctx.ui);
            if (!id) return;
            connected = id === selection?.sandboxId ? await sandbox() : await resumeTuistPiSandbox({ sandboxId: id });
            if (id === selection?.sandboxId) return;
          }
          await disconnect().catch(error => ctx.ui.notify(`Could not release the previous sandbox: ${error}`, 'warning'));
          open = Promise.resolve(connected);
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
  pi.on('before_agent_start', event => active ? ({
    systemPrompt: `${event.systemPrompt}\n\nThe coding tools run in a Tuist sandbox. The host working directory is not mounted there. Use relative paths in the sandbox, or run pwd to discover its working directory.`,
  }) : undefined);
  pi.on('user_bash', () => active ? { operations: bash } : undefined);
  pi.on('session_shutdown', disconnect);
}

async function pickExistingSandbox(ui: ExtensionUIContext) {
  const { TUIST_TOKEN: token, TUIST_ACCOUNT_HANDLE: account, TUIST_URL: base = 'https://tuist.dev' } = process.env;
  if (!token || !account) throw new Error('Set TUIST_TOKEN and TUIST_ACCOUNT_HANDLE before listing sandboxes.');
  const response = await fetch(`${base.replace(/\/+$/, '')}/api/accounts/${encodeURIComponent(account)}/sandboxes`, {
    headers: { authorization: `Bearer ${token}`, accept: 'application/json' },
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

function context(signal?: AbortSignal) {
  return signal ? withAbortSignal(signal, BACKGROUND_CONTEXT) : BACKGROUND_CONTEXT;
}
