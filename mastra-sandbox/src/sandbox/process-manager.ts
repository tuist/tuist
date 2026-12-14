/**
 * Tuist Process Manager
 *
 * Implements SandboxProcessManager over Tuist's detached sandbox commands:
 * `POST .../commands` starts one (with `env`, `cwd`, `stdin` and a timeout),
 * `GET .../commands/:id/logs` streams its output as ND-JSON until its exit,
 * `POST .../stdin` feeds it and `POST .../cancel` stops its process group.
 * Commands run with `bash -l` on Linux and macOS, survive the client, and can
 * run for up to six hours.
 */

import { randomUUID } from 'node:crypto';

import { ProcessHandle, SandboxProcessManager } from '@mastra/core/workspace';
import type { CommandResult, ProcessInfo, SpawnProcessOptions } from '@mastra/core/workspace';

import { TuistSandboxAPIError } from '../client.js';
import type { TuistClient, TuistCommandRecord } from '../client.js';
import type { TuistSandbox } from './index.js';

export const LOG_PREFIX = '[TuistSandbox]';

// The API's longest command timeout. Without one it stops a command after an
// hour; Mastra lets background processes run until they are killed.
export const MAX_COMMAND_TIMEOUT_MS = 21_600_000;
// The API accepts at most 256 KiB of stdin per request.
const STDIN_CHUNK_BYTES = 256 * 1024;

/**
 * A command started with `stdin: true` is reported as running until its stdin
 * is closed, even after its process exits: the server's stdin feeder waits for
 * its `stdin_closed` marker. The wrapped command marks its own stdin closed
 * when it ends, so its exit is reported at once. Remove once the server ends
 * the feeder when the command exits.
 */
function closingStdinOnExit(command: string): string {
  return `(\n${command}\n)\n__tuist_status=$?\n[ -n "\${TUIST_COMMAND_ID-}" ] && : > "$HOME/.cache/tuist/commands/$TUIST_COMMAND_ID/stdin_closed" 2>/dev/null\nexit $__tuist_status\n`;
}

/** Exit codes for commands that ended without one, as a shell would report them. */
function exitCodeOf(status: TuistCommandRecord['status'], exitCode: number | null | undefined): number {
  if (exitCode != null) return exitCode;
  switch (status) {
    case 'timed_out':
      return 124;
    case 'cancelled':
      return 143;
    default:
      // `lost`: the process is gone without an exit code, such as after the guest restarted.
      return -1;
  }
}

/**
 * A Tuist sandbox command as a Mastra ProcessHandle. The pid is the
 * command's ID. Not exported: created by {@link TuistProcessManager.spawn}.
 */
class TuistProcessHandle extends ProcessHandle {
  readonly pid: string;

  readonly #client: TuistClient;
  readonly #sandboxId: string;
  readonly #startTime = Date.now();
  readonly #stdin: boolean;
  readonly #reads = new AbortController();
  readonly #done: Promise<void>;
  #exitCode: number | undefined;
  #timedOut = false;
  #killed = false;
  #failure: string | undefined;
  #stdinOffset = 0;
  #stdinQueue: Promise<void> = Promise.resolve();
  #timer: NodeJS.Timeout | undefined;

  constructor({
    client,
    sandboxId,
    commandId,
    stdin,
    options,
    aborted,
  }: {
    client: TuistClient;
    sandboxId: string;
    commandId: string;
    stdin: boolean;
    options: SpawnProcessOptions;
    /** The command was never started because its signal had already fired. */
    aborted?: boolean;
  }) {
    super(options);
    this.pid = commandId;
    this.#client = client;
    this.#sandboxId = sandboxId;
    this.#stdin = stdin;
    if (aborted) {
      this.#killed = true;
      this.#finish(exitCodeOf('cancelled', null));
      this.#done = Promise.resolve();
    } else {
      this.#done = this.#stream();
      if (options.timeout !== undefined && options.timeout < MAX_COMMAND_TIMEOUT_MS) {
        this.#timer = setTimeout(() => void this.#expire(), options.timeout);
      }
    }
  }

  get exitCode(): number | undefined {
    return this.#exitCode;
  }

  async wait(): Promise<CommandResult> {
    await this.#done;
    const exitCode = this.#exitCode ?? -1;
    return {
      success: exitCode === 0,
      exitCode,
      stdout: this.stdout,
      stderr: this.#failure ? `${this.stderr}${this.stderr ? '\n' : ''}${this.#failure}` : this.stderr,
      executionTimeMs: Date.now() - this.#startTime,
      killed: this.#killed,
      timedOut: this.#timedOut,
    };
  }

  async kill(): Promise<boolean> {
    if (this.#exitCode !== undefined) return false;
    // Set before the cancel: the log stream can read its exit line, and
    // `wait()` return, before the cancel answers.
    this.#killed = true;
    let command: TuistCommandRecord;
    try {
      command = await this.#client.request<TuistCommandRecord>(
        'POST',
        `/${this.#sandboxId}/commands/${this.pid}/cancel`,
      );
    } catch {
      this.#killed = false;
      return false;
    }
    // The answer, not the handle's state, says whether this cancel ended it.
    if (command.status !== 'running' && command.status !== 'cancelled') {
      this.#killed = false;
      return false;
    }
    // The cancel answers the command's final state; output after it is not
    // worth waiting for, so stop reading and finish now.
    if (command.status !== 'running') {
      this.#finish(exitCodeOf(command.status, command.exit_code));
      this.#reads.abort();
    }
    return true;
  }

  /**
   * The server kills a command at its `timeout_ms` only on a 15-second
   * check, so the handle cancels it on time itself.
   */
  async #expire(): Promise<void> {
    if (this.#exitCode !== undefined) return;
    this.#timedOut = true;
    await this.#client.request('POST', `/${this.#sandboxId}/commands/${this.pid}/cancel`).catch(() => {});
    this.#finish(exitCodeOf('timed_out', null));
    this.#reads.abort();
  }

  sendStdin(data: string): Promise<void> {
    return this.#writeStdin(Buffer.from(data, 'utf-8'), false);
  }

  closeStdin(): Promise<void> {
    if (this.#exitCode !== undefined || !this.#stdin) return Promise.resolve();
    return this.#writeStdin(Buffer.alloc(0), true);
  }

  #writeStdin(bytes: Buffer, close: boolean): Promise<void> {
    const write = async () => {
      if (this.#exitCode !== undefined) {
        throw new Error(`${LOG_PREFIX} Process ${this.pid} has already exited with code ${this.#exitCode}`);
      }
      if (!this.#stdin) {
        throw new Error(`${LOG_PREFIX} Process ${this.pid} was spawned with stdinMode 'ignore'`);
      }
      const path = `/${this.#sandboxId}/commands/${this.pid}/stdin`;
      // `offset` makes a retried write append once.
      for (let start = 0; start < bytes.byteLength; start += STDIN_CHUNK_BYTES) {
        const part = bytes.subarray(start, start + STDIN_CHUNK_BYTES);
        await this.#client.request('POST', path, {
          body: { data: part.toString('base64'), offset: this.#stdinOffset },
        });
        this.#stdinOffset += part.byteLength;
      }
      if (close) {
        try {
          await this.#client.request('POST', path, { body: { close: true, offset: this.#stdinOffset } });
        } catch (error) {
          // The command ended, and with it its stdin.
          if (!(error instanceof TuistSandboxAPIError && error.code === 'stdin_closed')) throw error;
        }
      }
    };
    // Writes go out in order, each continuing the offset the last one reached.
    const queued = this.#stdinQueue.then(write);
    this.#stdinQueue = queued.catch(() => {});
    return queued;
  }

  async #stream(): Promise<void> {
    try {
      for await (const line of this.#client.logs(this.#sandboxId, this.pid, this.#reads.signal)) {
        if (line.type === 'stdout') this.emitStdout(line.data);
        else if (line.type === 'stderr') this.emitStderr(line.data);
        else if (line.type === 'exit') {
          // A client-side timeout cancels the command, which reports `cancelled`.
          if (line.status === 'timed_out') this.#timedOut = true;
          this.#finish(exitCodeOf(this.#timedOut ? 'timed_out' : line.status, line.exit_code));
          return;
        }
      }
    } catch (error) {
      if (this.#exitCode !== undefined) return;
      this.#failure = `${LOG_PREFIX} Lost the command's output: ${error instanceof Error ? error.message : String(error)}`;
      this.#finish(-1);
    }
  }

  #finish(exitCode: number): void {
    if (this.#exitCode !== undefined) return;
    this.#exitCode = exitCode;
    clearTimeout(this.#timer);
    // Newer @mastra/core releases wait on this to drop a spawn's abort listener.
    (this as { notifyExited?: () => void }).notifyExited?.();
  }
}

/**
 * Tuist implementation of SandboxProcessManager: one detached sandbox command
 * per spawned process.
 */
export class TuistProcessManager extends SandboxProcessManager<TuistSandbox> {
  async spawn(command: string, options: SpawnProcessOptions = {}): Promise<ProcessHandle> {
    // A timeout of 0 means none, as in E2B and Daytona. Models pass it for
    // dev servers, and as 0 ms it would kill them at once.
    if (options.timeout !== undefined && options.timeout <= 0) options = { ...options, timeout: undefined };
    const stdin = options.stdinMode !== 'ignore';
    // An already fired signal never starts the command.
    if (options.abortSignal?.aborted) {
      const handle = new TuistProcessHandle({
        client: this.sandbox.client,
        sandboxId: this.sandbox.sandboxId ?? 'unstarted',
        commandId: randomUUID(),
        stdin,
        options,
        aborted: true,
      });
      this._tracked.set(handle.pid, handle);
      return handle;
    }

    // The base spawn wrapper already merged the sandbox env into options.env.
    const env = Object.fromEntries(
      Object.entries(options.env ?? {}).filter((entry): entry is [string, string] => entry[1] !== undefined),
    );
    const cwd = options.cwd ?? this.sandbox.workingDirectory;
    const timeout = options.timeout ?? MAX_COMMAND_TIMEOUT_MS;
    // A client-chosen id makes a retried start answer the first command.
    const body = {
      id: randomUUID(),
      command: stdin ? closingStdinOnExit(command) : command,
      timeout_ms: Math.min(Math.max(Math.ceil(timeout), 1), MAX_COMMAND_TIMEOUT_MS),
      ...(cwd !== undefined ? { cwd } : {}),
      ...(Object.keys(env).length > 0 ? { env } : {}),
      ...(stdin ? { stdin: true } : {}),
    };

    return this.sandbox.retryOnDead(async () => {
      const sandboxId = this.sandbox.sandboxId!;
      const started = await this.sandbox.client.request<TuistCommandRecord>('POST', `/${sandboxId}/commands`, {
        body,
      });
      const handle = new TuistProcessHandle({
        client: this.sandbox.client,
        sandboxId,
        commandId: started.id,
        stdin,
        options,
      });
      this._tracked.set(handle.pid, handle);
      return handle;
    });
  }

  /**
   * The processes this manager spawned. The API lists a sandbox's commands
   * too, but a process another client started has no handle here to read it.
   */
  async list(): Promise<ProcessInfo[]> {
    return Array.from(this._tracked.values()).map(handle => ({
      pid: handle.pid,
      command: handle.command,
      running: handle.exitCode === undefined,
      ...(handle.exitCode !== undefined && { exitCode: handle.exitCode }),
    }));
  }
}
