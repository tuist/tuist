import { tuistToken } from './tuist.js';

export type Sandbox = {
  id: string;
  name?: string | null;
  state: string;
  platform: string;
  persistent?: boolean;
  /** Whether the caller created it. Missing on servers that predate it. */
  created_by_me?: boolean;
};
export type ExposedPort = { url: string; port: number; visibility: string; wake?: boolean; cross_origin?: boolean };

export class SandboxAPIError extends Error {
  constructor(readonly status: number, readonly code: string | undefined, message: string) {
    super(message);
  }
}

/** The sandbox API calls `open` and `delete` make. */
export class SandboxAPI {
  constructor(readonly server: string, readonly account: string) {}

  url(path: string): string {
    return `${this.server}/api/accounts/${encodeURIComponent(this.account)}/sandboxes${path}`;
  }

  async request<T>(method: string, path: string, body?: unknown): Promise<T> {
    const response = await fetch(this.url(path), {
      method,
      headers: {
        authorization: `Bearer ${await tuistToken(this.server)}`,
        accept: 'application/json',
        ...(body === undefined ? {} : { 'content-type': 'application/json' }),
      },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    if (!response.ok) {
      const text = await response.text();
      let parsed: { message?: string; code?: string } = {};
      try {
        parsed = JSON.parse(text);
      } catch {}
      throw new SandboxAPIError(
        response.status,
        parsed.code,
        `Tuist answered ${response.status} to ${method} ${path || '/'}: ${parsed.message ?? text.slice(0, 200)}`,
      );
    }
    if (response.status === 204) return undefined as T;
    return (await response.json()) as T;
  }

  /** The account's sandbox with exactly this name, if any. */
  async find(name: string): Promise<Sandbox | undefined> {
    const { sandboxes } = await this.request<{ sandboxes: Sandbox[] }>('GET', `?name=${encodeURIComponent(name)}`);
    return sandboxes.find(sandbox => sandbox.name === name);
  }

  /** Runs a short script with the synchronous exec, which resumes the sandbox first. */
  async exec(id: string, command: string, timeoutMs = 60_000): Promise<{ exitCode: number; stdout: string; stderr: string }> {
    const result = await this.request<{ exit_code: number | null; stdout: string; stderr: string }>('POST', `/${id}/exec`, {
      command,
      timeout_ms: timeoutMs,
    });
    return { exitCode: result.exit_code ?? -1, stdout: result.stdout, stderr: result.stderr };
  }
}
