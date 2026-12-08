import { SandboxError } from '@mastra/core/workspace';

/**
 * How to reach the Tuist API. Every field falls back to an environment
 * variable, so a process that has `TUIST_TOKEN` and `TUIST_ACCOUNT_HANDLE`
 * set needs no settings.
 */
export interface TuistConnectionOptions {
  /**
   * An account token with the `account:sandboxes:write` scope, or a function
   * that returns one, called before each request, for short-lived tokens such
   * as those exchanged from an OIDC identity. Defaults to `TUIST_TOKEN`.
   */
  token?: string | (() => PromiseLike<string>);
  /** The account that owns the sandboxes. Defaults to `TUIST_ACCOUNT_HANDLE`. */
  accountHandle?: string;
  /** The Tuist server. Defaults to `TUIST_URL`, then `https://tuist.dev`. */
  baseURL?: string;
  /** Custom fetch implementation, for example for testing. */
  fetch?: typeof fetch;
}

/** A sandbox as the Tuist API returns it. */
export interface TuistSandboxRecord {
  id: string;
  state: string;
  platform?: 'linux' | 'darwin';
  template: string;
  vcpus: number;
  memory_mb: number;
  workspace_gb: number;
  inserted_at?: string;
  expires_at?: string | null;
  error_message?: string | null;
}

export interface TuistCommandRecord {
  id: string;
  status: 'running' | 'exited' | 'timed_out' | 'cancelled' | 'lost';
  exit_code?: number | null;
}

export type TuistLogLine =
  | { type: 'stdout' | 'stderr'; data: string; offset: number }
  | { type: 'exit'; status: TuistCommandRecord['status']; exit_code: number | null }
  | { type: 'error'; message: string; code?: string };

export interface TuistExecResult {
  exit_code: number | null;
  stdout: string;
  stderr: string;
}

/**
 * An error response from the Tuist sandboxes API. `status` and `code` follow
 * the API (`not_found`, `fleet_busy`, `sandbox_busy`, ...), so Mastra's
 * `_reset()` recognizes a sandbox that is already gone.
 */
export class TuistSandboxAPIError extends SandboxError {
  readonly status: number;
  readonly retryAfter: string | undefined;

  constructor({
    status,
    code,
    message,
    retryAfter,
  }: {
    status: number;
    code?: string;
    message: string;
    retryAfter?: string;
  }) {
    super(message, code ?? `http_${status}`, { status, ...(retryAfter ? { retryAfter } : {}) });
    this.name = 'TuistSandboxAPIError';
    this.status = status;
    this.retryAfter = retryAfter;
  }
}

/**
 * Codes the API answers when it refused a request before running anything:
 * another exec is ending, or the sandbox's node is reconnecting (a server
 * rollout or a node restart, back within seconds). Retrying those is safe.
 */
const REFUSED_CODES = new Set(['sandbox_busy', 'node_not_connected']);
const RETRY_WINDOW_MS = 30_000;

/**
 * Thin client for `/api/accounts/:account_handle/sandboxes`. Its shape
 * follows the REST API and is not part of the package's public surface.
 */
export class TuistClient {
  readonly baseURL: string;
  readonly accountHandle: string;
  readonly #token: NonNullable<TuistConnectionOptions['token']>;
  readonly #fetch: typeof fetch;

  constructor(options: TuistConnectionOptions = {}) {
    const token = options.token ?? process.env.TUIST_TOKEN;
    const accountHandle = options.accountHandle ?? process.env.TUIST_ACCOUNT_HANDLE;
    if (!token || !accountHandle) {
      throw new SandboxError(
        'Tuist sandbox credentials are missing. Set TUIST_TOKEN to an account token with the account:sandboxes:write scope and TUIST_ACCOUNT_HANDLE to its account, or pass token and accountHandle.',
        'MISSING_CREDENTIALS',
      );
    }
    this.#token = token;
    this.accountHandle = accountHandle;
    this.baseURL = (options.baseURL ?? process.env.TUIST_URL ?? 'https://tuist.dev').replace(/\/+$/, '');
    this.#fetch = options.fetch ?? globalThis.fetch;
  }

  /** URL of a path under the account's sandboxes, such as `/<id>/exec`. */
  url(path: string): string {
    return `${this.baseURL}/api/accounts/${encodeURIComponent(this.accountHandle)}/sandboxes${path}`;
  }

  async authorization(): Promise<string> {
    const token = typeof this.#token === 'string' ? this.#token : await this.#token();
    return `Bearer ${token}`;
  }

  async request<T>(
    method: string,
    path: string,
    { body, signal }: { body?: unknown; signal?: AbortSignal } = {},
  ): Promise<T> {
    const response = await this.send(method, path, {
      ...(body !== undefined ? { body: JSON.stringify(body), contentType: 'application/json' } : {}),
      signal,
    });
    if (response.status === 204) return undefined as T;
    return (await response.json()) as T;
  }

  /**
   * Runs a short bash script with `POST .../exec`, which starts in the
   * sandbox's workspace. Output is capped at 1 MiB per stream, so callers keep
   * what they print small. Retried while the API refuses it before running.
   */
  async exec(sandboxId: string, command: string, signal?: AbortSignal): Promise<TuistExecResult> {
    const deadline = Date.now() + RETRY_WINDOW_MS;
    while (true) {
      try {
        // Gateways cut requests at about 100 seconds.
        return await this.request<TuistExecResult>('POST', `/${sandboxId}/exec`, {
          body: { command, timeout_ms: 90_000 },
          signal,
        });
      } catch (error) {
        const refused = error instanceof TuistSandboxAPIError && REFUSED_CODES.has(error.code);
        if (!refused || Date.now() >= deadline) throw error;
        await new Promise(resolve => setTimeout(resolve, 500));
      }
    }
  }

  /**
   * Streams a command's output from the start until its `exit` line. The
   * server ends a stream after a while without one; this reconnects from the
   * last offsets so callers see one stream.
   */
  async *logs(sandboxId: string, commandId: string, signal?: AbortSignal): AsyncGenerator<TuistLogLine> {
    let stdoutOffset = 0;
    let stderrOffset = 0;
    while (true) {
      const response = await this.send(
        'GET',
        `/${sandboxId}/commands/${commandId}/logs?stdout_offset=${stdoutOffset}&stderr_offset=${stderrOffset}`,
        { signal },
      );
      for await (const line of readLines(response.body!)) {
        const parsed = JSON.parse(line) as TuistLogLine;
        if (parsed.type === 'stdout') stdoutOffset = parsed.offset;
        if (parsed.type === 'stderr') stderrOffset = parsed.offset;
        if (parsed.type === 'error') {
          throw new TuistSandboxAPIError({ status: 502, code: parsed.code, message: parsed.message });
        }
        yield parsed;
        if (parsed.type === 'exit') return;
      }
    }
  }

  async send(
    method: string,
    path: string,
    {
      body,
      contentType,
      signal,
    }: { body?: RequestInit['body']; contentType?: string; signal?: AbortSignal } = {},
  ): Promise<Response> {
    const response = await this.#fetch(this.url(path), {
      method,
      headers: {
        authorization: await this.authorization(),
        accept: 'application/json',
        ...(contentType ? { 'content-type': contentType } : {}),
      },
      ...(body !== undefined ? { body } : {}),
      ...(signal ? { signal } : {}),
    });
    if (response.ok) return response;

    const text = await response.text();
    let payload: { code?: string; message?: string } = {};
    try {
      payload = JSON.parse(text);
    } catch {}
    const hint =
      response.status === 401 || response.status === 403
        ? ` Use an account token of "${this.accountHandle}" with the account:sandboxes:write scope.`
        : '';
    throw new TuistSandboxAPIError({
      status: response.status,
      code: payload.code,
      message: `Tuist sandbox API ${method} /sandboxes${path.split('?')[0]} failed with ${response.status}${payload.code ? ` (${payload.code})` : ''}: ${payload.message ?? text}${hint}`,
      retryAfter: response.headers.get('retry-after') ?? undefined,
    });
  }
}

async function* readLines(body: ReadableStream<Uint8Array>): AsyncGenerator<string> {
  const decoder = new TextDecoder();
  let buffer = '';
  for await (const chunk of body) {
    buffer += decoder.decode(chunk, { stream: true });
    let newline: number;
    while ((newline = buffer.indexOf('\n')) !== -1) {
      const line = buffer.slice(0, newline);
      buffer = buffer.slice(newline + 1);
      if (line.trim() !== '') yield line;
    }
  }
  buffer += decoder.decode();
  if (buffer.trim() !== '') yield buffer;
}
