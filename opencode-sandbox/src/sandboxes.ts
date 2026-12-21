import { posix } from 'node:path';
import {
  createTuistNetworkSandboxSession,
  resumeTuistNetworkSandboxSession,
  TuistSandboxAPIError,
} from '@tuist/ai-sdk-sandbox';
import { hasTuistCredentials, tuistAccounts, tuistLogin, tuistServerURL, tuistToken, type TuistLoginPrompt } from './auth.js';

export type Session = Awaited<ReturnType<typeof createTuistNetworkSandboxSession>>;
export type Platform = 'linux' | 'darwin';

/** What a session remembers about its sandbox, so a later process reconnects to the same disk. */
export type Selection = { sandboxId: string; cwd: string; owned: boolean; platform: Platform; account?: string };

export interface Store {
  get(sessionID: string): Promise<Selection | undefined>;
  set(sessionID: string, selection: Selection): Promise<void>;
}

/** The plugin's options, from `opencode.json`. Environment variables win over them. */
export type Options = {
  /** `macos` or `linux` (`TUIST_SANDBOX_PLATFORM`). Defaults to Linux. */
  platform?: string;
  /** The Tuist account that owns new sandboxes (`TUIST_ACCOUNT_HANDLE`). */
  account?: string;
  /** macOS: the exact Xcode version (`TUIST_SANDBOX_XCODE_VERSION`). */
  xcodeVersion?: string;
  /** macOS: a GitHub `owner/name` connected to the account, checked out at `~/work/<name>`. */
  repository?: string;
  /** Attach every new session to this sandbox instead of creating one (`TUIST_SANDBOX_ID`). */
  sandboxId?: string;
  /** The working directory in the sandbox (`TUIST_SANDBOX_CWD`). */
  cwd?: string;
  /** Minutes without tool calls before a sandbox the plugin created is paused. Defaults to 15; 0 never pauses. */
  idleMinutes?: number;
  /** macOS: start a browser view of a simulator when `sim_boot` boots it. Defaults to true. */
  simulatorView?: boolean;
};

/** A live connection to one session's sandbox. */
export type Sandbox = {
  id: string;
  session: Session;
  platform: Platform;
  cwd: string;
  home: string;
  /** Resolves a path the model gave against the sandbox's working directory and home. */
  resolve(path: string): string;
  /** Runs when the connection is released, such as a simulator view's server. */
  cleanup: (() => Promise<unknown> | unknown)[];
};

export type Choice = { value: string; label: string; description?: string };

/** What the host can show the user. OpenCode 2 uses forms; OpenCode 1 can only show toasts. */
export interface UI {
  /**
   * Shows where to sign in, and the code to check, while a tool waits. Returns a function that hides it.
   * `cancel` stops signing in, for when the user dismisses it.
   */
  signIn(sessionID: string, prompt: TuistLoginPrompt | { url: string; userCode?: undefined; instruction: string }, cancel: () => void): Promise<() => void>;
  /** Lets the user pick one value, or type one when `custom`. Undefined when they dismiss it. */
  choose?(sessionID: string, title: string, choices: Choice[], options?: { custom?: string }): Promise<string | undefined>;
}

// The API's refusals that pass once the sandbox or its node settles, as ai-sdk-sandbox retries them on stop and delete.
const TRANSIENT = new Set(['invalid_state', 'sandbox_busy', 'node_disconnected', 'node_not_connected', 'node_timeout']);

type Open = { selection: Selection; sandbox: Promise<Sandbox>; busy: number; timer?: NodeJS.Timeout };

export function platformOf(value: string | undefined): Platform | undefined {
  if (value === undefined || value === '') return undefined;
  if (value === 'macos' || value === 'darwin') return 'darwin';
  if (value === 'linux') return 'linux';
  throw new Error(`Unknown Tuist sandbox platform "${value}". Use macos or linux.`);
}

/**
 * One sandbox per root session: subagents use their parent's. The selection is stored, so a
 * later OpenCode process reconnects to the same sandbox, resuming it when it was paused.
 */
export class Sandboxes {
  readonly #open = new Map<string, Open>();
  readonly #pending = new Map<string, Promise<Open>>();
  #signIn?: Promise<void>;

  constructor(
    private readonly store: Store,
    private readonly options: Options,
    /** The session whose sandbox a session uses: itself, or the root of a subagent's parents. */
    private readonly root: (sessionID: string) => Promise<string>,
    private readonly ui: UI,
  ) {}

  get platform(): Platform | undefined {
    return platformOf(process.env.TUIST_SANDBOX_PLATFORM || this.options.platform);
  }

  /** Runs `use` with the session's sandbox, connecting first. The idle timer waits for it. */
  async use<T>(sessionID: string, use: (sandbox: Sandbox) => Promise<T>): Promise<T> {
    const key = await this.root(sessionID);
    const open = await this.#connect(key, sessionID);
    open.busy++;
    clearTimeout(open.timer);
    try {
      return await use(await open.sandbox);
    } finally {
      open.busy--;
      this.#schedule(key, open);
    }
  }

  /** The session's stored selection, without connecting. */
  async selection(sessionID: string): Promise<Selection | undefined> {
    const key = await this.root(sessionID);
    return this.#open.get(key)?.selection ?? (await this.store.get(key));
  }

  /** Points the session at a new sandbox on `platform`, or at an existing one, and connects. */
  async switch(sessionID: string, target: { platform: Platform } | { sandboxId: string }): Promise<Sandbox> {
    const key = await this.root(sessionID);
    await this.#pending.get(key)?.catch(() => {});
    const account = await this.#prepare(sessionID, (await this.store.get(key))?.account);
    const sandbox = 'platform' in target
      ? await this.#create(target.platform, account)
      : await this.#resume({ sandboxId: target.sandboxId, cwd: this.#cwd(), account });
    await this.#release(key);
    const selection: Selection = {
      sandboxId: sandbox.id, cwd: sandbox.cwd, owned: 'platform' in target, platform: sandbox.platform, ...(account ? { account } : {}),
    };
    await this.store.set(key, selection);
    const open: Open = { selection, sandbox: Promise.resolve(sandbox), busy: 0 };
    this.#open.set(key, open);
    this.#schedule(key, open);
    return sandbox;
  }

  /** The account the session's sandboxes belong to, signing in and asking for it when needed. */
  async account(sessionID: string): Promise<string | undefined> {
    return this.#prepare(sessionID, (await this.selection(sessionID))?.account);
  }

  /** The account's sandboxes that can be attached, newest first. */
  async recent(sessionID: string): Promise<{ id: string; platform: Platform; state: string; label: string }[]> {
    const account = await this.account(sessionID);
    if (!account) return [];
    const response = await fetch(`${tuistServerURL()}/api/accounts/${encodeURIComponent(account)}/sandboxes`, {
      headers: { authorization: `Bearer ${await tuistToken()}`, accept: 'application/json' },
    });
    if (!response.ok) throw new Error(`Could not list Tuist sandboxes (HTTP ${response.status}).`);
    const { sandboxes } = await response.json() as {
      sandboxes: { id: string; platform: Platform; state: string; template?: string; inserted_at?: string }[];
    };
    return sandboxes.filter(({ state }) => ['running', 'paused', 'archived'].includes(state)).map(({ id, platform, state, template, inserted_at }) => ({
      id, platform, state,
      label: [platform === 'darwin' ? 'macOS' : 'Linux', template, state, inserted_at?.slice(0, 16).replace('T', ' ')].filter(Boolean).join(' · '),
    }));
  }

  /** Signs in to Tuist when there is no session yet, sharing it with the Tuist CLI. */
  signIn(sessionID: string): Promise<void> {
    return this.#signIn ??= (async () => {
      let hide: Promise<() => void> | undefined;
      const cancelled = new AbortController();
      try {
        await tuistLogin((message, prompt) => {
          // Servers before the device flow give only a URL, in the message.
          const url = prompt?.url ?? /https?:\/\/\S+/.exec(message)?.[0];
          if (url && !hide) hide = this.ui.signIn(sessionID, prompt ?? { url, instruction: message }, () => cancelled.abort());
        }, { signal: cancelled.signal });
      } catch (error) {
        if (cancelled.signal.aborted) throw new Error('Signing in to Tuist was cancelled.');
        throw error;
      } finally {
        await hide?.then(close => close(), () => {});
      }
    })().finally(() => { this.#signIn = undefined; });
  }

  /** Pauses the sandboxes this process created and disconnects from the rest. */
  async close(): Promise<void> {
    await Promise.allSettled([...this.#open.keys()].map(key => this.#release(key)));
  }

  #connect(key: string, sessionID: string): Promise<Open> {
    const current = this.#open.get(key);
    if (current) return Promise.resolve(current);
    let pending = this.#pending.get(key);
    if (!pending) {
      pending = (async () => {
        const stored = await this.store.get(key);
        const attach = process.env.TUIST_SANDBOX_ID || this.options.sandboxId;
        let selection: Selection;
        let sandbox: Sandbox;
        if (stored) {
          const account = await this.#prepare(sessionID, stored.account);
          selection = { ...stored, ...(account ? { account } : {}) };
          try {
            sandbox = await this.#resume(selection);
          } catch (cause) {
            const reason = cause instanceof Error ? cause.message : String(cause);
            throw new Error(`Could not reconnect to Tuist sandbox ${stored.sandboxId} (${reason}). Run /tuist-sandbox to pick another one.`, { cause });
          }
        } else {
          const account = await this.#prepare(sessionID);
          sandbox = attach
            ? await this.#resume({ sandboxId: attach, cwd: this.#cwd(), account })
            : await this.#create(this.platform, account);
          selection = { sandboxId: sandbox.id, cwd: sandbox.cwd, owned: !attach, platform: sandbox.platform, ...(account ? { account } : {}) };
          await this.store.set(key, selection);
        }
        const open: Open = { selection, sandbox: Promise.resolve(sandbox), busy: 0 };
        this.#open.set(key, open);
        return open;
      })().finally(() => this.#pending.delete(key));
      this.#pending.set(key, pending);
    }
    return pending;
  }

  /** Signs in when needed and picks the account: the configured one, the stored one, or the only one. */
  async #prepare(sessionID: string, stored?: string): Promise<string | undefined> {
    if (!(await hasTuistCredentials())) await this.signIn(sessionID);
    const configured = process.env.TUIST_ACCOUNT_HANDLE || this.options.account;
    if (configured) return configured;
    if (stored) return stored;
    const accounts = await tuistAccounts();
    if (accounts.length === 1) return accounts[0];
    if (accounts.length === 0) throw new Error('Your Tuist session has no account that can create sandboxes.');
    const chosen = await this.ui.choose?.(sessionID, 'Tuist account for this session\'s sandbox', accounts.map(value => ({ value, label: value })));
    if (chosen) return chosen;
    throw new Error(`Your Tuist session can use several accounts (${accounts.join(', ')}). Set the plugin's "account" option or TUIST_ACCOUNT_HANDLE to the one that should own the sandboxes.`);
  }

  async #create(platform: Platform | undefined, account: string | undefined): Promise<Sandbox> {
    const { repository } = this.options;
    const session = await createTuistNetworkSandboxSession({
      ...credentials(account),
      platform,
      xcodeVersion: process.env.TUIST_SANDBOX_XCODE_VERSION || this.options.xcodeVersion,
      repository,
    });
    try {
      return await connect(session, this.#cwd() ?? (repository && posix.basename(repository)));
    } catch (error) {
      await Promise.resolve(session.destroy()).catch(() => {});
      throw error;
    }
  }

  async #resume(selection: { sandboxId: string; cwd?: string; account?: string }): Promise<Sandbox> {
    // A sandbox that is still pausing, or whose node is reconnecting, refuses for a few seconds.
    const deadline = Date.now() + 60_000;
    for (let attempt = 1; ; attempt++) {
      try {
        const session = await resumeTuistNetworkSandboxSession({ ...credentials(selection.account), sandboxId: selection.sandboxId });
        return await connect(session, selection.cwd);
      } catch (error) {
        const transient = error instanceof TuistSandboxAPIError && !!error.code && TRANSIENT.has(error.code);
        if (!transient || Date.now() >= deadline) throw error;
        await new Promise(resolve => setTimeout(resolve, Math.min(1000 * attempt, 5000)));
      }
    }
  }

  #cwd() {
    return process.env.TUIST_SANDBOX_CWD || this.options.cwd || undefined;
  }

  #schedule(key: string, open: Open) {
    const minutes = this.options.idleMinutes ?? 15;
    if (open.busy > 0 || minutes <= 0 || this.#open.get(key) !== open) return;
    clearTimeout(open.timer);
    open.timer = setTimeout(() => void this.#release(key).catch(() => {}), minutes * 60_000);
    open.timer.unref();
  }

  /** Pauses the sandbox when the plugin created it; otherwise only disconnects. The next tool call reconnects. */
  async #release(key: string) {
    const open = this.#open.get(key);
    if (!open) return;
    this.#open.delete(key);
    clearTimeout(open.timer);
    const sandbox = await open.sandbox.catch(() => undefined);
    if (!sandbox) return;
    for (const step of sandbox.cleanup.reverse()) await Promise.resolve(step()).catch(() => {});
    if (open.selection.owned) await sandbox.session.stop();
  }
}

// Without TUIST_TOKEN, the session `tuist auth login` and /tuist-login store, read before each
// request so a refreshed access token is picked up.
function credentials(account: string | undefined) {
  const baseURL = tuistServerURL();
  return { baseURL, token: () => tuistToken(baseURL), ...(account ? { accountHandle: account } : {}) };
}

async function connect(session: Session, cwd: string | undefined): Promise<Sandbox> {
  const probe = await session.run({ command: 'uname -s; printf "%s\\n" "$HOME"' });
  const [system, home = '/'] = probe.stdout.trim().split('\n');
  const platform: Platform = system === 'Darwin' ? 'darwin' : 'linux';
  const directory = posix.resolve(session.defaultWorkingDirectory, cwd ?? '.');
  // A configured working directory, such as a repository's checkout, may not exist yet.
  if (directory !== session.defaultWorkingDirectory) {
    const made = await session.run({ command: `mkdir -p ${quote(directory)}` });
    if (made.exitCode !== 0) throw new Error(`Cannot create ${directory} in the sandbox: ${made.stderr.trim()}`);
  }
  return {
    id: session.id,
    session,
    platform,
    cwd: directory,
    home,
    resolve: path => {
      const clean = path.replace(/^@/, '');
      if (clean === '~') return home;
      if (clean.startsWith('~/')) return posix.join(home, clean.slice(2));
      return posix.resolve(directory, clean || '.');
    },
    cleanup: [],
  };
}

export function quote(value: string): string {
  return `'${value.replaceAll("'", "'\\''")}'`;
}
