/**
 * Tuist Sandbox Provider
 *
 * A Mastra workspace sandbox backed by Tuist sandboxes: Linux microVMs and
 * macOS VMs on Apple silicon with Xcode and the iOS Simulator. Commands,
 * background processes and files go through the public sandboxes API
 * (`/api/accounts/:account_handle/sandboxes`).
 *
 * @see https://docs.tuist.dev
 */

import type {
  InstructionsOption,
  MastraSandboxOptions,
  ProviderStatus,
  SandboxCloneOptions,
  SandboxFileInput,
  SandboxInfo,
  SandboxNetworking,
} from '@mastra/core/workspace';
import { MastraSandbox, SandboxError, validateSandboxFileMode } from '@mastra/core/workspace';
import type { RequestContext } from '@mastra/core/request-context';

import { TuistClient, TuistSandboxAPIError } from '../client.js';
import type { TuistConnectionOptions, TuistExecResult, TuistSandboxRecord } from '../client.js';
import { TuistSandboxFilesystem } from './filesystem.js';
import { TuistPortForwarder } from './port-forwarder.js';
import { LOG_PREFIX, TuistProcessManager } from './process-manager.js';

/** States a sandbox can be reattached from: `resume` restores a paused or archived one. */
const ATTACHABLE_STATES = new Set(['creating', 'running', 'resuming', 'paused', 'archived']);

/**
 * Refusals the API says to retry: the node is still ending an exec, or its
 * connection to the server dropped and comes back within seconds. A delete
 * that gives up on one leaves the sandbox running.
 */
const TRANSIENT_CODES = new Set([
  'sandbox_busy',
  'node_disconnected',
  'node_not_connected',
  'node_timeout',
  // Another request held the account's sandboxes for a few seconds.
  'account_busy',
]);
const LIFECYCLE_RETRY_MS = 30_000;

function shellQuote(value: string): string {
  return `'${value.replace(/'/g, `'\\''`)}'`;
}

/**
 * Tuist sandbox provider configuration.
 */
export interface TuistSandboxOptions extends Omit<MastraSandboxOptions, 'processes'>, TuistConnectionOptions {
  /** Logical identifier for this sandbox instance. Tuist names sandboxes itself, so this is not sent. */
  id?: string;
  /**
   * Reattach to an existing Tuist sandbox by its ID (`sandbox.sandboxId`)
   * instead of creating one. `start()` resumes it when paused and restores it
   * when archived. A sandbox that no longer exists is replaced by a new one.
   */
  sandboxId?: string;
  /** `linux` (Firecracker microVM, root) or `darwin` (macOS VM with Xcode, user `runner`). Defaults to `linux`, or `darwin` when `xcodeVersion` or `osVersion` is set. */
  platform?: 'linux' | 'darwin';
  /** macOS: the exact Xcode version, such as `26.1.1`. Implies `darwin`. */
  xcodeVersion?: string;
  /** macOS: the macOS release, such as `macos-27`. Implies `darwin`. */
  osVersion?: string;
  /** macOS: a github.com `owner/name` connected to the account, booted from its prebuild with the default branch at `~/work/<name>`. */
  repository?: string;
  /** Tuist sandbox template name. */
  template?: string;
  /** Linux: 2, 4 or 8 (with 4096, 8192 or 16384 MiB). macOS: 8 (with 8192, 16384 or 24576 MiB). */
  vcpus?: number;
  memoryMb?: number;
  workspaceGb?: number;
  /** Linux: the vCPUs the sandbox is guaranteed while it runs. */
  guaranteedVcpus?: number;
  /** Seconds the sandbox runs after each create or resume before Tuist pauses and archives it. Two hours by default, at most a day. */
  lifetimeSeconds?: number;
  /**
   * How long `start()` keeps asking for a sandbox while every host is busy
   * (`fleet_busy`), in milliseconds, on top of the 25 seconds the server
   * waits on each request. Defaults to 0: fail on the first refusal.
   */
  capacityWaitMs?: number;
  /** Default timeout in milliseconds for `executeCommand()`. Background processes run until killed, at most six hours. */
  timeout?: number;
  /**
   * Custom instructions that override the default instructions returned by
   * `getInstructions()`: a string replaces them, a function receives them.
   */
  instructions?: InstructionsOption;
}

/**
 * Tuist sandbox provider for Mastra workspaces.
 *
 * - Commands and background processes as detached sandbox commands, with
 *   streamed output, env, working directory, stdin and kill
 * - A native filesystem (`sandbox.filesystem`) over the file endpoints
 * - `stop()` pauses, keeping disk and memory; `destroy()` deletes
 * - macOS: members-only HTTPS port URLs (`networking.getPortUrl`) and
 *   loopback port forwards for code (`forwardPort`)
 *
 * @example
 * ```typescript
 * import { Workspace } from '@mastra/core/workspace';
 * import { TuistSandbox } from '@tuist/mastra-sandbox';
 *
 * const sandbox = new TuistSandbox({ platform: 'darwin' });
 * const workspace = new Workspace({ sandbox, filesystem: sandbox.filesystem });
 * ```
 */
export class TuistSandbox extends MastraSandbox<TuistSandboxRecord> {
  readonly id: string;
  readonly name = 'TuistSandbox';
  readonly provider = 'tuist';
  status: ProviderStatus = 'pending';
  readonly nativePipefail = true;

  declare readonly processes: TuistProcessManager;
  readonly filesystem: TuistSandboxFilesystem;
  /** macOS only: Tuist Linux sandboxes forward no ports. */
  declare readonly networking?: SandboxNetworking;

  readonly client: TuistClient;
  readonly platform: 'linux' | 'darwin';

  #record: TuistSandboxRecord | null = null;
  #sandboxId: string | undefined;
  #isRetrying = false;
  readonly #forwarders = new Map<number, TuistPortForwarder>();
  readonly #explicitWorkingDirectory: string | undefined;
  readonly #options: TuistSandboxOptions;

  constructor(options: TuistSandboxOptions = {}) {
    super({ ...options, name: 'TuistSandbox', processes: new TuistProcessManager() });
    this.id = options.id ?? `tuist-sandbox-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 8)}`;
    this.#options = { ...options };
    this.client = new TuistClient(options);
    this.platform = options.platform ?? (options.xcodeVersion || options.osVersion ? 'darwin' : 'linux');
    this.#sandboxId = options.sandboxId;
    this.#explicitWorkingDirectory = options.workingDirectory;
    this.defaultCommandTimeout = options.timeout;
    this.filesystem = new TuistSandboxFilesystem(this);
    if (this.platform === 'darwin') {
      this.networking = {
        getPortUrl: async port => {
          if (!this.#sandboxId) return null;
          try {
            const exposed = await this.client.request<{ url: string }>('PUT', `/${this.#sandboxId}/ports/${port}`);
            return exposed.url;
          } catch {
            return null;
          }
        },
      };
    }
  }

  /**
   * The Tuist sandbox ID, the reattachable VM's ID as distinct from the
   * logical `id`. Persist it and pass it as `sandboxId` to reattach later.
   */
  get sandboxId(): string | undefined {
    return this.#sandboxId;
  }

  /** The sandbox as the Tuist API last returned it. */
  get tuist(): TuistSandboxRecord | null {
    return this.#record;
  }

  // ---------------------------------------------------------------------------
  // Lifecycle
  // ---------------------------------------------------------------------------

  /**
   * Tuist has no lookup by name, so only a configured or previously started
   * `sandboxId` is found. Lookup errors other than not-found propagate:
   * creating a second sandbox on a transient error would be worse.
   */
  protected override async find(): Promise<TuistSandboxRecord | undefined> {
    if (!this.#sandboxId) return undefined;
    try {
      const record = await this.client.request<TuistSandboxRecord>('GET', `/${this.#sandboxId}`);
      return ATTACHABLE_STATES.has(record.state) ? record : undefined;
    } catch (error) {
      if (error instanceof TuistSandboxAPIError && error.status === 404) return undefined;
      throw error;
    }
  }

  protected override async connect(record: TuistSandboxRecord): Promise<void> {
    if (record.state !== 'running') {
      this.logger.debug(`${LOG_PREFIX} Resuming sandbox ${record.id} (state: ${record.state})`);
      const id = record.id;
      await retryTransient(async () => {
        record = await this.client.request<TuistSandboxRecord>('POST', `/${id}/resume`);
      });
    }
    await this.#adopt(record);
  }

  protected override async create(): Promise<void> {
    const o = this.#options;
    const body = Object.fromEntries(
      Object.entries({
        platform: this.platform,
        xcode_version: o.xcodeVersion,
        os_version: o.osVersion,
        repository: o.repository,
        template: o.template,
        vcpus: o.vcpus,
        memory_mb: o.memoryMb,
        workspace_gb: o.workspaceGb,
        guaranteed_vcpus: o.guaranteedVcpus,
        lifetime_seconds: o.lifetimeSeconds,
      }).filter(([, value]) => value !== undefined),
    );
    const started = Date.now();
    let record: TuistSandboxRecord;
    while (true) {
      try {
        record = await this.client.request<TuistSandboxRecord>('POST', '', { body });
        break;
      } catch (error) {
        // Both refusals come before the server creates anything, so asking again is safe.
        const code = error instanceof TuistSandboxAPIError ? error.code : undefined;
        const waitMs = code === 'fleet_busy' ? (o.capacityWaitMs ?? 0) : code === 'account_busy' ? LIFECYCLE_RETRY_MS : -1;
        if (Date.now() - started >= waitMs) throw error;
        this.logger.debug(`${LOG_PREFIX} Create refused with ${code}; asking again`);
        await new Promise(resolve => setTimeout(resolve, 5_000));
      }
    }
    this.logger.debug(`${LOG_PREFIX} Created sandbox ${record.id} for logical ID: ${this.id}`);
    await this.#adopt(record);
  }

  async #adopt(record: TuistSandboxRecord): Promise<void> {
    this.#record = record;
    this.#sandboxId = record.id;
    if (this.#explicitWorkingDirectory === undefined) {
      // Commands start in the sandbox's workspace: /workspace on Linux,
      // ~/work on macOS. Read it from the live sandbox.
      const probe = await this.client.exec(record.id, 'pwd');
      if (probe.exit_code === 0 && probe.stdout.trim()) this.setWorkingDirectory(probe.stdout.trim());
    }
  }

  /**
   * Pause the sandbox. Its disk and memory are kept, and the next command or
   * `start()` resumes it with running processes intact. A paused sandbox is
   * archived after a while and restored from the archive with its files.
   */
  async stop(): Promise<void> {
    this.#closeForwarders();
    if (!this.#sandboxId) return;
    const id = this.#sandboxId;
    await retryTransient(async () => {
      try {
        await this.client.request('POST', `/${id}/pause`);
      } catch (error) {
        // Already paused, archived or gone: stopping is idempotent.
        if (error instanceof TuistSandboxAPIError && (error.code === 'invalid_state' || error.status === 404)) return;
        throw error;
      }
    });
    this.#record = null;
  }

  /** Delete the sandbox and its disk. */
  async destroy(): Promise<void> {
    this.#closeForwarders();
    const id = this.#sandboxId;
    this.#record = null;
    this.#sandboxId = undefined;
    if (!id) return;
    await retryTransient(async () => {
      try {
        await this.client.request('DELETE', `/${id}`);
      } catch (error) {
        if (!(error instanceof TuistSandboxAPIError && error.status === 404)) throw error;
      }
    });
  }

  /**
   * Run `fn`, and when the sandbox turns out to have been deleted underneath
   * it, start a new one and run `fn` once more. A paused sandbox needs no
   * retry: the API resumes it for any command.
   *
   * @internal Used by the process manager and the filesystem.
   */
  async retryOnDead<T>(fn: () => Promise<T>): Promise<T> {
    try {
      return await fn();
    } catch (error) {
      const gone = error instanceof TuistSandboxAPIError && error.status === 404 && error.code === 'not_found';
      if (!gone || this.#isRetrying) throw error;
      this.logger.debug(`${LOG_PREFIX} Sandbox ${this.#sandboxId} is gone; starting a new one`);
      this.#record = null;
      this.#sandboxId = undefined;
      this.status = 'stopped';
      this.#isRetrying = true;
      try {
        await this.ensureRunning();
        return await fn();
      } finally {
        this.#isRetrying = false;
      }
    }
  }

  /**
   * Construct an unstarted sibling `TuistSandbox` with this one's
   * credentials and settings. `idleTimeoutMinutes` sets `lifetimeSeconds`.
   */
  clone(options: SandboxCloneOptions = {}): TuistSandbox {
    const { id: _id, sandboxId: _sandboxId, ...base } = this.#options;
    return new TuistSandbox({
      ...base,
      ...(options.id !== undefined && { id: options.id }),
      ...(options.sandboxId !== undefined && { sandboxId: options.sandboxId }),
      ...(options.env !== undefined && { env: options.env }),
      ...(options.workingDirectory !== undefined && { workingDirectory: options.workingDirectory }),
      ...(options.idleTimeoutMinutes !== undefined && { lifetimeSeconds: options.idleTimeoutMinutes * 60 }),
    });
  }

  // ---------------------------------------------------------------------------
  // Files and ports
  // ---------------------------------------------------------------------------

  /** Write files through the file endpoints, then apply any requested modes in one command. */
  async writeFiles(files: SandboxFileInput[]): Promise<void> {
    for (const file of files) if (file.mode !== undefined) validateSandboxFileMode(file.mode);
    for (const file of files) await this.filesystem.writeFile(file.path, file.content);
    const modes = files.filter(file => file.mode !== undefined);
    if (modes.length === 0) return;
    const script = modes.map(file => `chmod ${file.mode!.toString(8)} -- ${shellQuote(file.path)}`).join(' && ');
    const result = await this.#exec(script);
    if (result.exit_code !== 0) {
      throw new SandboxError(`Failed to set file modes: ${result.stderr.trim()}`, 'EXECUTION_FAILED');
    }
  }

  /**
   * macOS: a loopback URL on this host that forwards to `port` in the
   * sandbox through the Tuist API, authenticated with the account token, for
   * code that calls a server running in the sandbox (`getPortUrl` returns a
   * URL for people, which needs a browser sign-in). Closed by `stop()` and
   * `destroy()`.
   */
  async forwardPort(port: number, { protocol = 'http' }: { protocol?: 'http' | 'ws' } = {}): Promise<string> {
    if (this.platform !== 'darwin') {
      throw new SandboxError(
        'Tuist Linux sandboxes do not forward ports. Create the sandbox with platform \"darwin\".',
        'UNSUPPORTED_FEATURE',
      );
    }
    await this.ensureRunning();
    let forwarder = this.#forwarders.get(port);
    if (!forwarder) {
      forwarder = new TuistPortForwarder({ client: this.client, sandboxId: this.#sandboxId!, port });
      this.#forwarders.set(port, forwarder);
    }
    // The loopback hop is plain; the tunnel to Tuist is TLS.
    return `${protocol}://127.0.0.1:${await forwarder.listening}/`;
  }

  #closeForwarders(): void {
    for (const forwarder of this.#forwarders.values()) forwarder.close();
    this.#forwarders.clear();
  }

  async #exec(command: string): Promise<TuistExecResult> {
    await this.ensureRunning();
    return this.retryOnDead(() => this.client.exec(this.#sandboxId!, command));
  }

  // ---------------------------------------------------------------------------
  // Info & Instructions
  // ---------------------------------------------------------------------------

  async getInfo(): Promise<SandboxInfo> {
    const record = this.#record;
    return {
      id: this.id,
      name: this.name,
      provider: this.provider,
      status: this.status,
      createdAt: record?.inserted_at ? new Date(record.inserted_at) : new Date(),
      ...(record?.expires_at && { timeoutAt: new Date(record.expires_at) }),
      ...(record && {
        resources: { cpuCores: record.vcpus, memoryMB: record.memory_mb, diskMB: record.workspace_gb * 1024 },
      }),
      metadata: {
        platform: this.platform,
        ...(this.#sandboxId && { tuistSandboxId: this.#sandboxId }),
        ...(record && { template: record.template, state: record.state }),
      },
    };
  }

  getInstructions(opts?: { requestContext?: RequestContext }): string {
    const override = this.#options.instructions;
    if (typeof override === 'string') return override;
    const defaultInstructions = this.#defaultInstructions();
    return typeof override === 'function'
      ? override({ defaultInstructions, requestContext: opts?.requestContext })
      : defaultInstructions;
  }

  #defaultInstructions(): string {
    const parts =
      this.platform === 'darwin'
        ? [
            'Tuist macOS sandbox: a macOS virtual machine on Apple silicon with Xcode, the iOS Simulator runtimes, xcodebuild, xcrun simctl, Homebrew, git, curl and node.',
            'Commands run with bash as the user "runner".',
          ]
        : [
            'Tuist Linux sandbox: an Ubuntu virtual machine with git, curl, python3 and node.',
            'Commands run with bash as root.',
          ];
    if (this.workingDirectory) {
      parts.push(
        `Working directory: ${this.workingDirectory}. File tools resolve relative paths from /, so give them absolute paths under it.`,
      );
    }
    parts.push('It has outbound network access, and files persist while it is paused.');
    return parts.join(' ');
  }
}

async function retryTransient(operation: () => Promise<void>): Promise<void> {
  const deadline = Date.now() + LIFECYCLE_RETRY_MS;
  while (true) {
    try {
      return await operation();
    } catch (error) {
      const transient = error instanceof TuistSandboxAPIError && TRANSIENT_CODES.has(error.code);
      if (!transient || Date.now() >= deadline) throw error;
      await new Promise(resolve => setTimeout(resolve, 1000));
    }
  }
}
