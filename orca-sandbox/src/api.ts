import { tuistToken } from './tuist.js';

export type Sandbox = { id: string; state: string; platform: string; status?: string };

export class SandboxAPIError extends Error {
  constructor(readonly status: number, readonly code: string | undefined, message: string) {
    super(message);
  }
}

/** The few sandbox API calls the recipe and the proxy make. */
export class SandboxAPI {
  constructor(readonly server: string, readonly account: string) {}

  url(path: string): string {
    return `${this.server}/api/accounts/${encodeURIComponent(this.account)}/sandboxes${path}`;
  }

  async authorization(): Promise<string> {
    return `Bearer ${await tuistToken(this.server)}`;
  }

  async request<T>(method: string, path: string, body?: unknown): Promise<T> {
    const response = await fetch(this.url(path), {
      method,
      headers: {
        authorization: await this.authorization(),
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

  /** Runs a short script with the synchronous exec (output capped at 1 MiB per stream). */
  async exec(id: string, command: string): Promise<{ exitCode: number; stdout: string; stderr: string }> {
    const result = await this.request<{ exit_code: number | null; stdout: string; stderr: string }>(
      'POST',
      `/${id}/exec`,
      { command },
    );
    return { exitCode: result.exit_code ?? -1, stdout: result.stdout, stderr: result.stderr };
  }

  /**
   * Runs a detached command with environment variables the server never stores, streaming its
   * output to stderr, and returns its exit code.
   */
  async run(id: string, command: string, env: Record<string, string> = {}): Promise<number> {
    const started = await this.request<{ id: string }>('POST', `/${id}/commands`, {
      id: crypto.randomUUID(),
      command,
      env,
    });
    let stdout = 0;
    let stderr = 0;
    for (let attempt = 0; attempt < 20; attempt++) {
      const response = await fetch(
        this.url(`/${id}/commands/${started.id}/logs?stdout_offset=${stdout}&stderr_offset=${stderr}`),
        { headers: { authorization: await this.authorization() } },
      );
      if (!response.ok || !response.body) {
        await new Promise(resolve => setTimeout(resolve, 1000));
        continue;
      }
      let pending = '';
      const decoder = new TextDecoder();
      try {
        for await (const chunk of response.body) {
          const lines = (pending + decoder.decode(chunk, { stream: true })).split('\n');
          pending = lines.pop()!;
          for (const line of lines) {
            if (!line) continue;
            const event = JSON.parse(line) as { type: string; data?: string; offset?: number; exit_code?: number | null };
            if (event.type === 'stdout' || event.type === 'stderr') {
              process.stderr.write(event.data ?? '');
              if (event.type === 'stdout') stdout = event.offset ?? stdout;
              else stderr = event.offset ?? stderr;
            } else if (event.type === 'exit') {
              return event.exit_code ?? -1;
            }
          }
        }
      } catch {
        // A proxy cut the stream; continue from the offsets.
      }
    }
    throw new Error(`Lost the output of command ${started.id} in sandbox ${id}.`);
  }
}
