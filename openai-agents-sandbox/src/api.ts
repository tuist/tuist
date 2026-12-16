import { UserError } from '@openai/agents-core';
import { createServer, type Server, type Socket } from 'node:net';
import { WebSocket } from 'ws';

export const DEFAULT_TUIST_URL = 'https://tuist.dev';

/**
 * How to reach the Tuist API. Every field falls back to an environment
 * variable, so a process with `TUIST_TOKEN` and `TUIST_ACCOUNT_HANDLE` set
 * needs no settings.
 */
export type TuistApiSettings = {
  /**
   * An account token with the `account:sandboxes:write` scope, or a function
   * that returns one before each request, for short-lived tokens. Defaults to
   * `TUIST_TOKEN`.
   */
  token?: string | (() => string | Promise<string>);
  /** The account that owns the sandboxes. Defaults to `TUIST_ACCOUNT_HANDLE`. */
  accountHandle?: string;
  /** The Tuist server. Defaults to `TUIST_URL`, then `https://tuist.dev`. */
  baseUrl?: string;
  /** Custom fetch implementation, for example for tests. */
  fetch?: typeof fetch;
};

export type TuistPlatform = 'linux' | 'darwin';

/** A sandbox as `GET .../sandboxes/:id` answers it. */
export type TuistSandboxRecord = {
  id: string;
  state: string;
  platform?: TuistPlatform;
  template?: string;
  error_message?: string | null;
};

export type TuistCommandStatus =
  'running' | 'exited' | 'timed_out' | 'cancelled' | 'lost';

export type TuistStartedCommand = {
  id: string;
  status: TuistCommandStatus;
  exit_code?: number | null;
  stdout?: string;
  stderr?: string;
  stdout_offset?: number;
  stderr_offset?: number;
  complete?: boolean;
};

export type TuistLogLine =
  | { type: 'stdout' | 'stderr'; data: string; offset: number }
  | { type: 'exit'; status: TuistCommandStatus; exit_code: number | null }
  | { type: 'error'; message: string; code?: string };

/**
 * An error response from the Tuist sandboxes API. `status` and `code` follow
 * the API's error body, so callers can tell a missing sandbox (404) or a
 * retryable refusal apart from other failures.
 */
export class TuistApiError extends Error {
  readonly status: number;
  readonly code?: string;
  readonly retryAfter?: string;

  constructor(args: {
    status: number;
    code?: string;
    message: string;
    retryAfter?: string;
  }) {
    super(args.message);
    this.name = 'TuistApiError';
    this.status = args.status;
    this.code = args.code;
    this.retryAfter = args.retryAfter;
  }
}

// Refusals the API says to retry: the node is finishing another request, or
// its connection to the server dropped and comes back within seconds (a
// server deploy or a node restart).
const TRANSIENT_CODES = new Set([
  'sandbox_busy',
  'node_disconnected',
  'node_not_connected',
  'node_timeout',
]);

export function isTransientTuistError(error: unknown): boolean {
  return (
    error instanceof TuistApiError &&
    ((error.code !== undefined && TRANSIENT_CODES.has(error.code)) ||
      error.status === 502 ||
      error.status === 504)
  );
}

/**
 * Thin client for `/api/accounts/:account_handle/sandboxes`. Its shape follows
 * the REST API and is not part of the package's public surface.
 */
export class TuistApi {
  readonly baseUrl: string;
  readonly accountHandle: string;
  private readonly token: NonNullable<TuistApiSettings['token']>;
  private readonly fetchImpl: typeof fetch;

  constructor(settings: TuistApiSettings = {}) {
    const token = settings.token ?? process.env.TUIST_TOKEN;
    const accountHandle =
      settings.accountHandle ?? process.env.TUIST_ACCOUNT_HANDLE;
    if (!token || !accountHandle) {
      throw new UserError(
        'TuistSandboxClient needs an account token with the account:sandboxes:write scope and its account handle. Set TUIST_TOKEN and TUIST_ACCOUNT_HANDLE, or pass token and accountHandle.',
      );
    }
    this.token = token;
    this.accountHandle = accountHandle;
    this.baseUrl = (
      settings.baseUrl ??
      process.env.TUIST_URL ??
      DEFAULT_TUIST_URL
    ).replace(/\/+$/u, '');
    this.fetchImpl = settings.fetch ?? globalThis.fetch;
  }

  /** URL of a path under the account's sandboxes, such as `/<id>/files`. */
  url(path: string): string {
    return `${this.baseUrl}/api/accounts/${encodeURIComponent(this.accountHandle)}/sandboxes${path}`;
  }

  async authorization(): Promise<string> {
    const token =
      typeof this.token === 'string' ? this.token : await this.token();
    return `Bearer ${token}`;
  }

  async json<T>(
    method: string,
    path: string,
    body?: unknown,
    signal?: AbortSignal,
  ): Promise<T> {
    const response = await this.send(method, path, {
      ...(body !== undefined
        ? {
            body: JSON.stringify(body),
            headers: { 'content-type': 'application/json' },
          }
        : {}),
      signal,
    });
    if (response.status === 204) {
      return undefined as T;
    }
    return (await response.json()) as T;
  }

  /** Reads a regular file of any size through `GET .../files`. */
  async readFile(sandboxId: string, path: string): Promise<Uint8Array> {
    const response = await this.send(
      'GET',
      `/${sandboxId}/files?path=${encodeURIComponent(path)}`,
    );
    const bytes = new Uint8Array(await response.arrayBuffer());
    const expected = response.headers.get('x-tuist-file-size');
    if (expected !== null && Number(expected) !== bytes.byteLength) {
      throw new TuistApiError({
        status: 502,
        code: 'file_transfer_failed',
        message: `Reading ${path} from the Tuist sandbox stopped after ${bytes.byteLength} of ${expected} bytes.`,
      });
    }
    return bytes;
  }

  /** Writes a file of at most 50 MiB through `PUT .../files`. */
  async writeFile(
    sandboxId: string,
    path: string,
    content: Uint8Array,
  ): Promise<void> {
    await this.send(
      'PUT',
      `/${sandboxId}/files?path=${encodeURIComponent(path)}`,
      {
        body: content,
        headers: { 'content-type': 'application/octet-stream' },
      },
    );
  }

  /** Presigned URLs for files over the 50 MiB `PUT .../files` limit. */
  async createUpload(
    sandboxId: string,
  ): Promise<{ upload_url: string; download_url: string }> {
    return await this.json('POST', `/${sandboxId}/uploads`);
  }

  async putPresigned(url: string, content: Uint8Array): Promise<void> {
    const response = await this.fetchImpl(url, {
      method: 'PUT',
      body: content,
    });
    if (!response.ok) {
      throw new TuistApiError({
        status: response.status,
        code: 'file_transfer_failed',
        message: `Uploading to the account's storage failed with ${response.status}: ${await response.text()}`,
      });
    }
  }

  /**
   * Streams a command's output from the given offsets until its `exit` line.
   * The server ends a stream after about 50 minutes without one; this
   * reconnects from the last offsets so callers see one stream.
   */
  async *logs(
    sandboxId: string,
    commandId: string,
    offsets: { stdout: number; stderr: number },
    signal?: AbortSignal,
  ): AsyncGenerator<TuistLogLine> {
    let { stdout, stderr } = offsets;
    while (true) {
      const response = await this.send(
        'GET',
        `/${sandboxId}/commands/${commandId}/logs?stdout_offset=${stdout}&stderr_offset=${stderr}`,
        { signal },
      );
      for await (const line of readLines(response.body!)) {
        const parsed = JSON.parse(line) as TuistLogLine;
        if (parsed.type === 'stdout') stdout = parsed.offset;
        if (parsed.type === 'stderr') stderr = parsed.offset;
        if (parsed.type === 'error') {
          throw new TuistApiError({
            status: 502,
            code: parsed.code,
            message: `Streaming the Tuist sandbox command's output failed: ${parsed.message}`,
          });
        }
        yield parsed;
        if (parsed.type === 'exit') return;
      }
    }
  }

  private async send(
    method: string,
    path: string,
    init: {
      body?: string | Uint8Array;
      headers?: Record<string, string>;
      signal?: AbortSignal;
    } = {},
  ): Promise<Response> {
    const response = await this.fetchImpl(this.url(path), {
      method,
      headers: {
        authorization: await this.authorization(),
        accept: 'application/json',
        ...init.headers,
      },
      ...(init.body !== undefined ? { body: init.body } : {}),
      ...(init.signal ? { signal: init.signal } : {}),
    });
    if (response.ok) {
      return response;
    }
    const text = await response.text();
    let payload: { code?: string; message?: string } = {};
    try {
      payload = JSON.parse(text);
    } catch {
      // Gateways answer HTML or plain text.
    }
    const operation = `${method} ${path.split('?')[0] || '/'}`;
    if (response.status === 401 || response.status === 403) {
      throw new UserError(
        `Tuist rejected the sandbox credentials for account "${this.accountHandle}" on ${operation}. Use an account token with the account:sandboxes:write scope. ${payload.message ?? ''}`.trim(),
      );
    }
    throw new TuistApiError({
      status: response.status,
      code: payload.code,
      message: `Tuist sandbox API ${operation} failed with ${response.status}${payload.code ? ` (${payload.code})` : ''}: ${payload.message ?? text}`,
      retryAfter: response.headers.get('retry-after') ?? undefined,
    });
  }
}

/**
 * Retries a request the API refused with a transient code for up to 30
 * seconds. Only for requests that are safe to send twice: reads, lifecycle
 * calls, and command starts that carry a client `id`.
 */
export async function retryTransient<T>(
  operation: () => Promise<T>,
): Promise<T> {
  const deadline = Date.now() + 30_000;
  while (true) {
    try {
      return await operation();
    } catch (error) {
      if (!isTransientTuistError(error) || Date.now() >= deadline) {
        throw error;
      }
      await new Promise((resolve) => setTimeout(resolve, 1_000));
    }
  }
}

async function* readLines(
  body: ReadableStream<Uint8Array>,
): AsyncGenerator<string> {
  const decoder = new TextDecoder();
  let buffer = '';
  for await (const chunk of body as unknown as AsyncIterable<Uint8Array>) {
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

/**
 * A loopback TCP listener that carries each connection to a port in a macOS
 * sandbox over `GET .../ports/:port/connect`, a WebSocket whose binary frames
 * are the TCP bytes, like `kubectl port-forward`. The tunnel authenticates with
 * the account token; exposed HTTPS port URLs need a signed-in member's browser.
 */
export class TuistPortForwarder {
  private readonly server: Server;
  private readonly sockets = new Set<Socket>();
  readonly listening: Promise<number>;

  constructor(api: TuistApi, sandboxId: string, port: number) {
    const url = api
      .url(`/${sandboxId}/ports/${port}/connect`)
      .replace(/^http/u, 'ws');
    this.server = createServer((socket) => {
      this.sockets.add(socket);
      socket.on('close', () => this.sockets.delete(socket));
      socket.pause();
      void api.authorization().then(
        (authorization) =>
          tunnel(socket, new WebSocket(url, { headers: { authorization } })),
        (error) => socket.destroy(error),
      );
    });
    // An idle listener must not keep the host process alive.
    this.server.unref();
    this.listening = new Promise((resolve, reject) => {
      this.server.once('error', reject);
      this.server.listen(0, '127.0.0.1', () => {
        resolve((this.server.address() as { port: number }).port);
      });
    });
  }

  close(): void {
    this.server.close();
    for (const socket of this.sockets) socket.destroy();
  }
}

function tunnel(socket: Socket, ws: WebSocket): void {
  ws.binaryType = 'nodebuffer';
  ws.on('open', () => {
    socket.on('data', (chunk: Buffer) => ws.send(chunk));
    socket.on('end', () => ws.close(1000));
    socket.resume();
  });
  ws.on('message', (data: Buffer, isBinary: boolean) => {
    if (isBinary) socket.write(data);
  });
  ws.on('close', () => socket.end());
  ws.on('unexpected-response', (_request: unknown, response: any) => {
    response.resume();
    socket.destroy(
      new Error(
        `The Tuist sandbox port tunnel was refused with ${response.statusCode}.`,
      ),
    );
  });
  ws.on('error', (error: Error) => socket.destroy(error));
  socket.on('close', () => ws.terminate());
  socket.on('error', () => ws.terminate());
}
