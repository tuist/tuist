/** How to reach the Tuist API. Every field falls back to an environment variable. */
export type TuistSandboxClientOptions = {
  /** An account token with `account:sandboxes:write`, or a function returning one. Defaults to `TUIST_TOKEN`. */
  token?: string | (() => string | Promise<string>);
  /** The account that owns the sandboxes. Defaults to `TUIST_ACCOUNT_HANDLE`, then `TUIST_ACCOUNT`. */
  accountHandle?: string;
  /** The Tuist server. Defaults to `TUIST_URL`, then `https://tuist.dev`. */
  baseURL?: string;
  fetch?: typeof fetch;
};

/** An error response from the Tuist Sandboxes API, with its stable `code`. */
export class TuistSandboxAPIError extends Error {
  readonly status: number;
  readonly code: string | undefined;
  readonly retryAfter: string | undefined;

  constructor(status: number, code: string | undefined, message: string, retryAfter?: string) {
    super(message);
    this.name = 'TuistSandboxAPIError';
    this.status = status;
    this.code = code;
    this.retryAfter = retryAfter;
  }
}

export type TuistLogLine =
  | { type: 'stdout' | 'stderr'; data: string; offset: number }
  | { type: 'exit'; status: string; exit_code: number | null }
  | { type: 'error'; message: string; code?: string };

// Gateway errors can hide an answer whose effect already happened, so only
// requests safe to send twice retry: reads, and command starts with an `id`.
const RETRY_STATUSES = new Set([502, 504]);
const RETRY_ATTEMPTS = 3;
// Codes for a sandbox node that is briefly unreachable; log reads retry them.
const NODE_UNAVAILABLE_CODES = new Set(['node_disconnected', 'node_not_connected', 'node_timeout', 'host_not_connected']);
const NODE_OUTAGE_ATTEMPTS = 5;
const BUSY_ATTEMPTS = 6;
const sleep = (ms: number) => new Promise(resolve => setTimeout(resolve, ms));

/** Thin client for `/api/accounts/:handle/sandboxes`. */
export class TuistSandboxClient {
  readonly baseURL: string;
  readonly accountHandle: string;
  readonly #token: NonNullable<TuistSandboxClientOptions['token']>;
  readonly #fetch: typeof fetch;

  constructor(options: TuistSandboxClientOptions = {}) {
    const token = options.token ?? process.env.TUIST_TOKEN;
    const accountHandle =
      options.accountHandle ?? process.env.TUIST_ACCOUNT_HANDLE ?? process.env.TUIST_ACCOUNT;
    if (!token || !accountHandle) {
      throw new TuistSandboxAPIError(
        401,
        'unauthorized',
        'Tuist sandbox credentials are missing. Set TUIST_TOKEN to an account token with the account:sandboxes:write scope and TUIST_ACCOUNT_HANDLE to its account, or pass token and accountHandle.',
      );
    }
    this.#token = token;
    this.accountHandle = accountHandle;
    this.baseURL = (options.baseURL ?? process.env.TUIST_URL ?? 'https://tuist.dev').replace(/\/+$/, '');
    this.#fetch = options.fetch ?? globalThis.fetch;
  }

  url(path: string): string {
    return `${this.baseURL}/api/accounts/${encodeURIComponent(this.accountHandle)}/sandboxes${path}`;
  }

  async request(
    method: string,
    path: string,
    {
      json,
      body,
      headers,
      retry = false,
    }: { json?: unknown; body?: Uint8Array; headers?: Record<string, string>; retry?: boolean } = {},
  ): Promise<Response> {
    const attempts = retry ? RETRY_ATTEMPTS : 1;
    let busy = 0;
    for (let attempt = 1; ; attempt++) {
      const token = typeof this.#token === 'string' ? this.#token : await this.#token();
      let response: Response;
      try {
        response = await this.#fetch(this.url(path), {
          method,
          headers: {
            authorization: `Bearer ${token}`,
            accept: 'application/json',
            ...(json !== undefined ? { 'content-type': 'application/json' } : {}),
            ...headers,
          },
          ...(json !== undefined ? { body: JSON.stringify(json) } : body ? { body } : {}),
        });
      } catch (error) {
        if (attempt >= attempts) throw error;
        await sleep(1000 * attempt);
        continue;
      }
      if (RETRY_STATUSES.has(response.status) && attempt < attempts) {
        await response.body?.cancel();
        await sleep(1000 * attempt);
        continue;
      }
      if (response.ok) return response;
      const error = await this.#error(method, path, response);
      // `account_busy` refuses a request without doing any of it while
      // another one holds the account's sandboxes, so any request retries it.
      if (error.code === 'account_busy' && busy < BUSY_ATTEMPTS) {
        await sleep(2000 * ++busy);
        attempt--;
        continue;
      }
      throw error;
    }
  }

  async json<T>(method: string, path: string, options: Parameters<TuistSandboxClient['request']>[2] = {}): Promise<T> {
    const response = await this.request(method, path, options);
    return (response.status === 204 ? undefined : await response.json()) as T;
  }

  /**
   * Yields a command's log lines until its `exit` line. Gateways cut a stream
   * that stays quiet for about two minutes, and the server ends one after 50;
   * this reconnects from the last offsets so callers see one stream.
   */
  async *logs(sandboxId: string, commandId: string, stdoutOffset: number, stderrOffset: number): AsyncGenerator<TuistLogLine> {
    let failures = 0;
    // The node holds the logs. When it drops for a moment the read from the
    // same offsets succeeds once it is back, so node outages reconnect too,
    // counted apart and reset by output so a node that stays gone still fails.
    let outages = 0;
    const outage = async (error: TuistSandboxAPIError) => {
      if (!NODE_UNAVAILABLE_CODES.has(error.code ?? '') || outages >= NODE_OUTAGE_ATTEMPTS) throw error;
      await sleep(2000 * ++outages);
    };
    while (true) {
      let response: Response;
      try {
        response = await this.request(
          'GET',
          `/${sandboxId}/commands/${commandId}/logs?stdout_offset=${stdoutOffset}&stderr_offset=${stderrOffset}`,
          { retry: true },
        );
      } catch (error) {
        if (error instanceof TuistSandboxAPIError) {
          await outage(error);
          continue;
        }
        if (++failures > RETRY_ATTEMPTS) throw error;
        await sleep(1000 * failures);
        continue;
      }
      failures = 0;
      try {
        for await (const line of readLines(response.body!)) {
          const event = JSON.parse(line) as TuistLogLine;
          if (event.type === 'stdout') [stdoutOffset, outages] = [event.offset, 0];
          if (event.type === 'stderr') [stderrOffset, outages] = [event.offset, 0];
          if (event.type === 'error') throw new TuistSandboxAPIError(502, event.code, event.message);
          yield event;
          if (event.type === 'exit') return;
        }
      } catch (error) {
        if (error instanceof TuistSandboxAPIError) {
          await outage(error);
          continue;
        }
        if (++failures > RETRY_ATTEMPTS) throw error;
        await sleep(1000 * failures);
      }
    }
  }

  async #error(method: string, path: string, response: Response): Promise<TuistSandboxAPIError> {
    const text = await response.text();
    let payload: { code?: string; message?: string } = {};
    try {
      payload = JSON.parse(text);
    } catch {}
    const code = payload.code;
    return new TuistSandboxAPIError(
      response.status,
      code,
      `Tuist sandbox API ${method} ${path.split('?')[0]} failed with ${response.status}${code ? ` (${code})` : ''}: ${payload.message ?? text}`,
      response.headers.get('retry-after') ?? undefined,
    );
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
