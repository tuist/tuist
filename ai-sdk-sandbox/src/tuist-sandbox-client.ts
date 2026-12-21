import { HarnessSandboxAuthenticationError } from '@ai-sdk/harness';

export const TUIST_PROVIDER_ID = 'tuist-sandbox';

/**
 * How to reach the Tuist API. Every field falls back to an environment
 * variable, so a process that has `TUIST_TOKEN` and `TUIST_ACCOUNT_HANDLE`
 * set needs no settings.
 */
export type TuistSandboxSettings = {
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
};

/** A sandbox as the Tuist API returns it. */
export type TuistSandboxRecord = {
  id: string;
  state: string;
  status?: string;
  platform?: 'linux' | 'darwin';
  template: string;
  vcpus: number;
  memory_mb: number;
  workspace_gb: number;
  expires_at?: string | null;
  error_message?: string | null;
};

export type TuistSandboxCommandRecord = {
  id: string;
  status: 'running' | 'exited' | 'timed_out' | 'cancelled' | 'lost';
  exit_code?: number | null;
};

export type TuistSandboxLogLine =
  | { type: 'stdout' | 'stderr'; data: string; offset: number }
  | { type: 'exit'; status: TuistSandboxCommandRecord['status']; exit_code: number | null }
  | { type: 'error'; message: string; code?: string };

/** An error response from the Tuist sandboxes API, with its stable `code`. */
export class TuistSandboxAPIError extends Error {
  readonly status: number;
  readonly code: string | undefined;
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
    super(message);
    this.name = 'TuistSandboxAPIError';
    this.status = status;
    this.code = code;
    this.retryAfter = retryAfter;
  }
}

/**
 * Thin client for `/api/accounts/:account_handle/sandboxes` that the session
 * classes share. Not exported from the package: its shape follows the REST API
 * and may change with it.
 */
export class TuistSandboxClient {
  readonly baseURL: string;
  readonly accountHandle: string;
  readonly #token: NonNullable<TuistSandboxSettings['token']>;
  readonly #fetch: typeof fetch;

  constructor(settings: TuistSandboxSettings = {}) {
    const token = settings.token ?? process.env.TUIST_TOKEN;
    const accountHandle =
      settings.accountHandle ?? process.env.TUIST_ACCOUNT_HANDLE;
    if (!token || !accountHandle) {
      throw new HarnessSandboxAuthenticationError({
        message:
          'Tuist sandbox credentials are missing. Set TUIST_TOKEN to an account token with the account:sandboxes:write scope and TUIST_ACCOUNT_HANDLE to its account, or pass token and accountHandle.',
        sandboxProviderId: TUIST_PROVIDER_ID,
      });
    }
    this.#token = token;
    this.accountHandle = accountHandle;
    this.baseURL = (
      settings.baseURL ??
      process.env.TUIST_URL ??
      'https://tuist.dev'
    ).replace(/\/+$/, '');
    this.#fetch = settings.fetch ?? globalThis.fetch;
  }

  /** URL of a path under the account's sandboxes, such as `/<id>/exec`. */
  url(path: string): string {
    return `${this.baseURL}/api/accounts/${encodeURIComponent(this.accountHandle)}/sandboxes${path}`;
  }

  async authorizationHeader(): Promise<string> {
    const token =
      typeof this.#token === 'string' ? this.#token : await this.#token();
    return `Bearer ${token}`;
  }

  async request<T>(
    method: string,
    path: string,
    { body, abortSignal }: { body?: unknown; abortSignal?: AbortSignal } = {},
  ): Promise<T> {
    const response = await this.#send(method, path, { body, abortSignal });
    if (response.status === 204) return undefined as T;
    return (await response.json()) as T;
  }

  /**
   * Streams a command's output from the given byte offsets until its `exit`
   * line. The server ends a stream after about 50 minutes without one, and
   * proxies on the way cut long streams; this reconnects from the last
   * offsets so callers see one stream.
   */
  async *logs(
    sandboxId: string,
    commandId: string,
    { abortSignal }: { abortSignal?: AbortSignal } = {},
  ): AsyncGenerator<TuistSandboxLogLine> {
    let stdoutOffset = 0;
    let stderrOffset = 0;
    // Drops in a row without a line in between: a stream that keeps failing
    // before it delivers anything is a fault, not a cut.
    let drops = 0;
    while (true) {
      let failure: TuistSandboxAPIError | undefined;
      try {
        const response = await this.#send(
          'GET',
          `/${sandboxId}/commands/${commandId}/logs?stdout_offset=${stdoutOffset}&stderr_offset=${stderrOffset}`,
          { abortSignal },
        );
        for await (const line of readLines(response.body!)) {
          const parsed = JSON.parse(line) as TuistSandboxLogLine;
          drops = 0;
          if (parsed.type === 'stdout') stdoutOffset = parsed.offset;
          if (parsed.type === 'stderr') stderrOffset = parsed.offset;
          if (parsed.type === 'error') {
            failure = new TuistSandboxAPIError({ status: 502, code: parsed.code, message: parsed.message });
            break;
          }
          yield parsed;
          if (parsed.type === 'exit') return;
        }
      } catch (error) {
        if (abortSignal?.aborted || !isDroppedStream(error) || ++drops > LOG_STREAM_RETRIES) throw error;
        await new Promise(resolve => setTimeout(resolve, 1000 * drops));
        continue;
      }
      if (failure) throw failure;
    }
  }

  async #send(
    method: string,
    path: string,
    { body, abortSignal }: { body?: unknown; abortSignal?: AbortSignal },
  ): Promise<Response> {
    const response = await this.#fetch(this.url(path), {
      method,
      headers: {
        authorization: await this.authorizationHeader(),
        accept: 'application/json',
        ...(body !== undefined ? { 'content-type': 'application/json' } : {}),
      },
      ...(body !== undefined ? { body: JSON.stringify(body) } : {}),
      ...(abortSignal ? { signal: abortSignal } : {}),
    });
    if (response.ok) return response;

    const text = await response.text();
    let payload: { code?: string; message?: string } = {};
    try {
      payload = JSON.parse(text);
    } catch {}
    const error = new TuistSandboxAPIError({
      status: response.status,
      code: payload.code,
      message: `Tuist sandbox API ${method} ${path.split('?')[0]} failed with ${response.status}${payload.code ? ` (${payload.code})` : ''}: ${payload.message ?? text}`,
      retryAfter: response.headers.get('retry-after') ?? undefined,
    });
    if (response.status === 401 || response.status === 403) {
      throw new HarnessSandboxAuthenticationError({
        message: `Tuist rejected the sandbox credentials for account "${this.accountHandle}". Use an account token with the account:sandboxes:write scope. ${payload.message ?? ''}`.trim(),
        sandboxProviderId: TUIST_PROVIDER_ID,
        cause: error,
      });
    }
    throw error;
  }
}

const LOG_STREAM_RETRIES = 5;

/**
 * Whether a log stream failed on the way rather than at the server: the
 * connection dropped mid-body (undici's `TypeError: terminated` or `fetch
 * failed`), or a gateway answered the reconnect without the API's error body.
 */
function isDroppedStream(error: unknown): boolean {
  if (error instanceof TypeError) return true;
  return (
    error instanceof TuistSandboxAPIError &&
    error.code === undefined &&
    [502, 503, 504].includes(error.status)
  );
}

async function* readLines(
  body: ReadableStream<Uint8Array>,
): AsyncGenerator<string> {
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
