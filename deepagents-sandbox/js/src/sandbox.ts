import {
  BaseSandbox,
  type ExecuteResponse,
  type FileDownloadResponse,
  type FileOperationError,
  type FileUploadResponse,
  type GlobResult,
  type GrepResult,
  type LsResult,
  type ReadResult,
} from 'deepagents';
import { randomUUID } from 'node:crypto';
import {
  TuistSandboxAPIError,
  TuistSandboxClient,
  type TuistSandboxClientOptions,
} from './client.js';

/** A sandbox as the Tuist API returns it. */
export type TuistSandboxRecord = {
  id: string;
  state: string;
  platform?: 'linux' | 'darwin';
  template: string;
  vcpus: number;
  memory_mb: number;
  workspace_gb: number;
  expires_at?: string | null;
};

/** What a new sandbox boots, as `POST .../sandboxes` takes it. */
export type TuistSandboxCreateOptions = TuistSandboxClientOptions & {
  /** `linux` (default) or `darwin`: a macOS VM on Apple silicon with Xcode. */
  platform?: 'linux' | 'darwin';
  /** macOS: the exact Xcode version, such as `26.1.1`. Implies `darwin`. */
  xcodeVersion?: string;
  /** macOS: the macOS release, such as `macos-27`. */
  osVersion?: string;
  /** macOS: a GitHub `owner/name` connected to the account, booted from its prebuild. */
  repository?: string;
  template?: string;
  vcpus?: number;
  memoryMb?: number;
  workspaceGb?: number;
  guaranteedVcpus?: number;
  /** Seconds it runs after each create or resume before it is paused and archived (default two hours, at most a day). */
  lifetimeSeconds?: number;
  /** Default command timeout in seconds; `0` is the API's six-hour maximum. Defaults to 30 minutes. */
  timeout?: number;
};

export type TuistSandboxConnectOptions = TuistSandboxClientOptions & { timeout?: number };

const DEFAULT_TIMEOUT_SECONDS = 30 * 60;
const MAX_TIMEOUT_MS = 21_600_000;
// A start waits this long for a short command and answers with its output.
const START_WAIT_SECONDS = 10;
// A command's script travels as one environment string (128 KiB on Linux).
const INLINE_COMMAND_BYTES = 96 * 1024;
// `PUT .../files` takes at most 50 MiB; larger writes go through `uploads`.
const FILES_ENDPOINT_MAX_BYTES = 50 * 1024 * 1024;
const ARTIFACT_PREFIXES = ['/large_tool_results/', '/conversation_history/', '/blobs/'];
const DARWIN_ARTIFACT_ROOT = '/tmp/deepagents';

/**
 * Deep Agents backend backed by a Tuist sandbox: a Linux microVM, or a macOS
 * VM with Xcode and the iOS Simulator.
 *
 * `execute()` runs detached sandbox commands, so commands can run for hours
 * and a short one answers in one request. `uploadFiles()` and
 * `downloadFiles()` move raw bytes through the Sandboxes API's file
 * endpoints, which `write`, `edit` and `readRaw` build on.
 */
export class TuistSandbox extends BaseSandbox {
  readonly client: TuistSandboxClient;
  readonly #id: string;
  #record: TuistSandboxRecord;
  readonly #timeout: number;

  constructor({
    sandbox,
    client,
    timeout = DEFAULT_TIMEOUT_SECONDS,
  }: {
    sandbox: TuistSandboxRecord;
    client: TuistSandboxClient;
    timeout?: number;
  }) {
    super();
    this.client = client;
    this.#id = sandbox.id;
    this.#record = sandbox;
    this.#timeout = timeout;
  }

  /** Creates a sandbox and resolves once it runs (Linux in about a second, macOS in seconds to a minute). */
  static async create(options: TuistSandboxCreateOptions = {}): Promise<TuistSandbox> {
    const { token, accountHandle, baseURL, fetch, timeout, ...shape } = options;
    const client = new TuistSandboxClient({ token, accountHandle, baseURL, fetch });
    const body = Object.fromEntries(
      Object.entries({
        platform: shape.platform,
        xcode_version: shape.xcodeVersion,
        os_version: shape.osVersion,
        repository: shape.repository,
        template: shape.template,
        vcpus: shape.vcpus,
        memory_mb: shape.memoryMb,
        workspace_gb: shape.workspaceGb,
        guaranteed_vcpus: shape.guaranteedVcpus,
        lifetime_seconds: shape.lifetimeSeconds,
      }).filter(([, value]) => value !== undefined),
    );
    const sandbox = await client.json<TuistSandboxRecord>('POST', '', { json: body });
    return new TuistSandbox({ sandbox, client, ...(timeout !== undefined ? { timeout } : {}) });
  }

  /** Reattaches a sandbox, resuming it when paused or restoring it when archived. */
  static async connect(id: string, options: TuistSandboxConnectOptions = {}): Promise<TuistSandbox> {
    const { timeout, ...clientOptions } = options;
    const client = new TuistSandboxClient(clientOptions);
    let sandbox = await client.json<TuistSandboxRecord>('GET', `/${id}`, { retry: true });
    if (sandbox.state !== 'running') {
      sandbox = await client.json<TuistSandboxRecord>('POST', `/${id}/resume`);
    }
    return new TuistSandbox({ sandbox, client, ...(timeout !== undefined ? { timeout } : {}) });
  }

  get id(): string {
    return this.#id;
  }

  get platform(): 'linux' | 'darwin' {
    return this.#record.platform ?? 'linux';
  }

  get record(): TuistSandboxRecord {
    return this.#record;
  }

  /** Pauses the sandbox; files persist and the next command resumes it. */
  async pause(): Promise<void> {
    try {
      this.#record = await this.client.json('POST', `/${this.#id}/pause`);
    } catch (error) {
      // The server pauses idle sandboxes itself, seconds after their last
      // command on hosts shared with CI, so the sandbox may already be paused.
      if (!(error instanceof TuistSandboxAPIError) || error.code !== 'invalid_state') throw error;
      this.#record = await this.client.json<TuistSandboxRecord>('GET', `/${this.#id}`, { retry: true });
      if (!['paused', 'archived'].includes(this.#record.state)) throw error;
    }
  }

  /** Starts the sandbox's lifetime again from now. */
  async extend(lifetimeSeconds?: number): Promise<void> {
    this.#record = await this.client.json('POST', `/${this.#id}/extend`, {
      json: lifetimeSeconds === undefined ? {} : { lifetime_seconds: lifetimeSeconds },
    });
  }

  /** Deletes the sandbox and everything in it. (`delete()` is Deep Agents' file delete.) */
  async kill(): Promise<void> {
    await this.client.request('DELETE', `/${this.#id}`);
  }

  /** Runs a shell command with `bash -l` and resolves with its combined output. */
  async execute(command: string, options: { timeout?: number } = {}): Promise<ExecuteResponse> {
    const seconds = options.timeout ?? this.#timeout;
    const timeoutMs = seconds === 0 ? MAX_TIMEOUT_MS : Math.min(seconds * 1000, MAX_TIMEOUT_MS);
    try {
      return await this.#run(command, timeoutMs);
    } catch (error) {
      if (error instanceof TuistSandboxAPIError && error.status === 401) throw error;
      return { output: `Error executing command: ${(error as Error).message}`, exitCode: 1, truncated: false };
    }
  }

  async #run(command: string, timeoutMs: number): Promise<ExecuteResponse> {
    if (Buffer.byteLength(command) > INLINE_COMMAND_BYTES) {
      // Sourced, so `exit`, `cd` and variables behave as in an inline command.
      const path = `/tmp/.tuist-deepagents-${randomUUID()}.sh`;
      await this.#putFile(path, new TextEncoder().encode(command));
      command = `trap 'rm -f ${path}' EXIT\n. ${path}`;
    }
    const started = await this.client.json<{
      id: string;
      complete?: boolean;
      status: string;
      exit_code: number | null;
      stdout?: string;
      stderr?: string;
      stdout_offset?: number;
      stderr_offset?: number;
    }>('POST', `/${this.#id}/commands`, {
      json: { id: randomUUID(), command, timeout_ms: timeoutMs, wait_seconds: START_WAIT_SECONDS },
      retry: true,
    });
    let stdout = started.stdout ?? '';
    let stderr = started.stderr ?? '';
    let { status, exit_code: exitCode } = started;
    if (!started.complete) {
      for await (const line of this.client.logs(
        this.#id,
        started.id,
        started.stdout_offset ?? 0,
        started.stderr_offset ?? 0,
      )) {
        if (line.type === 'stdout') stdout += line.data;
        else if (line.type === 'stderr') stderr += line.data;
        else if (line.type === 'exit') ({ status, exit_code: exitCode } = line);
      }
    }
    let output = combine(stdout, stderr);
    if (status === 'timed_out') {
      output = combine(output, `Command timed out after ${timeoutMs / 1000} seconds`);
      exitCode ??= 124;
    } else if (status === 'cancelled') {
      exitCode ??= 143;
    } else if (status === 'lost') {
      output = combine(output, 'The command ended without an exit code, for example because the sandbox restarted.');
    }
    return { output, exitCode, truncated: false };
  }

  async uploadFiles(files: Array<[string, Uint8Array]>): Promise<FileUploadResponse[]> {
    const results: FileUploadResponse[] = [];
    for (const [path, content] of files) {
      if (!path.startsWith('/')) {
        results.push({ path, error: 'invalid_path' });
        continue;
      }
      try {
        await this.#putFile(this.#artifactPath(path), content);
        results.push({ path, error: null });
      } catch (error) {
        results.push({ path, error: fileError(error) });
      }
    }
    return results;
  }

  async downloadFiles(paths: string[]): Promise<FileDownloadResponse[]> {
    const results: FileDownloadResponse[] = [];
    for (const path of paths) {
      if (!path.startsWith('/')) {
        results.push({ path, content: null, error: 'invalid_path' });
        continue;
      }
      try {
        const response = await this.client.request(
          'GET',
          `/${this.#id}/files?path=${encodeURIComponent(this.#artifactPath(path))}`,
          { retry: true },
        );
        const content = new Uint8Array(await response.arrayBuffer());
        const expected = response.headers.get('x-tuist-file-size');
        if (expected !== null && Number(expected) !== content.byteLength) {
          throw new Error(`transfer cut: got ${content.byteLength} of ${expected} bytes`);
        }
        results.push({ path, content, error: null });
      } catch (error) {
        results.push({ path, content: null, error: fileError(error) });
      }
    }
    return results;
  }

  // Deep Agents keeps evicted tool results and conversation history under
  // `/large_tool_results/`, `/conversation_history/` and `/blobs/`. macOS's
  // root volume is sealed read-only, so on darwin those paths live under
  // /tmp/deepagents; every file tool maps them.
  #artifactPath(path: string): string {
    return this.platform === 'darwin' && ARTIFACT_PREFIXES.some(prefix => `${path}/`.startsWith(prefix))
      ? DARWIN_ARTIFACT_ROOT + path
      : path;
  }

  override read(filePath: string, offset?: number, limit?: number): Promise<ReadResult> {
    return super.read(this.#artifactPath(filePath), offset, limit);
  }

  override ls(path: string): Promise<LsResult> {
    return super.ls(this.#artifactPath(path));
  }

  override grep(pattern: string, path?: string, glob?: string | null, maxCount?: number | null): Promise<GrepResult> {
    return super.grep(pattern, path === undefined ? path : this.#artifactPath(path), glob, maxCount);
  }

  override glob(pattern: string, path?: string): Promise<GlobResult> {
    return super.glob(pattern, path === undefined ? path : this.#artifactPath(path));
  }

  async #putFile(path: string, content: Uint8Array): Promise<void> {
    if (content.byteLength <= FILES_ENDPOINT_MAX_BYTES) {
      await this.client.request('PUT', `/${this.#id}/files?path=${encodeURIComponent(path)}`, {
        body: content,
        headers: { 'content-type': 'application/octet-stream' },
      });
      return;
    }
    const upload = await this.client.json<{ upload_url: string; download_url: string }>(
      'POST',
      `/${this.#id}/uploads`,
    );
    const put = await fetch(upload.upload_url, { method: 'PUT', body: content });
    if (!put.ok) throw new Error(`upload failed with ${put.status}`);
    const result = await this.#run(
      `set -- ${shellQuote(path)} ${shellQuote(upload.download_url)}\nmkdir -p -- "$(dirname -- "$1")" && curl -fsSL --retry 3 -o "$1" -- "$2"`,
      600_000,
    );
    if (result.exitCode !== 0) throw new Error(`The file transfer failed: ${result.output.trim()}`);
  }
}

function combine(stdout: string, stderr: string): string {
  if (stdout && stderr) return stdout + (stdout.endsWith('\n') ? '' : '\n') + stderr;
  return stdout || stderr;
}

function shellQuote(value: string): string {
  return `'${value.replace(/'/g, `'\\''`)}'`;
}

function fileError(error: unknown): FileOperationError {
  if (error instanceof TuistSandboxAPIError) {
    if (error.status === 401) throw error;
    if (error.code === 'file_not_found') return 'file_not_found';
    if (error.code === 'not_a_file') return 'is_directory';
    if (error.code === 'invalid_request') return 'invalid_path';
  }
  const text = error instanceof Error ? error.message : String(error);
  if (/Permission denied|Operation not permitted|Read-only file system/.test(text)) return 'permission_denied';
  if (/Is a directory/.test(text)) return 'is_directory';
  if (/No such file or directory|Not a directory/.test(text)) return 'file_not_found';
  return text as FileOperationError;
}
