import { randomUUID } from 'node:crypto';

// What the SDK's own clients answer `exec_command` and `write_stdin` with, so
// the model sees the same shape on every provider: a session ID while the
// command runs, its exit code once it ended.

const YIELD_MS_MIN = 250;
const YIELD_MS_MAX = 30_000;
// An empty `write_stdin` is a poll; waiting at least this long keeps a model
// from spinning on a quiet command.
const POLL_YIELD_MS_MIN = 5_000;
const MAX_SESSIONS = 64;
const APPROX_BYTES_PER_TOKEN = 4;

/** A command the model can poll or write to by its session ID. */
export class CommandSession {
  readonly tty: boolean;
  output = '';
  closed = false;
  exitCode: number | null = null;
  lastUsed = Date.now();
  sendInput?: (chars: string) => Promise<void>;
  cancel?: () => Promise<void>;
  readonly #waiters = new Set<() => void>();

  constructor(tty: boolean) {
    this.tty = tty;
  }

  append(chunk: string): void {
    if (!chunk) return;
    this.output += chunk;
    this.#notify();
  }

  close(exitCode: number): void {
    if (this.closed) return;
    this.closed = true;
    this.exitCode = exitCode;
    this.#notify();
  }

  /** Collects output until the command ends or the yield time passes. */
  async collect(
    yieldMs: number,
  ): Promise<{ output: string; closed: boolean }> {
    const deadline = Date.now() + yieldMs;
    let output = this.#take();
    while (!this.closed && Date.now() < deadline) {
      await new Promise<void>((resolve) => {
        const done = () => {
          clearTimeout(timer);
          this.#waiters.delete(done);
          resolve();
        };
        const timer = setTimeout(done, deadline - Date.now());
        this.#waiters.add(done);
      });
      output += this.#take();
    }
    const closed = this.closed;
    return { output: output + this.#take(), closed };
  }

  #take(): string {
    const output = this.output;
    this.output = '';
    return output;
  }

  #notify(): void {
    for (const waiter of [...this.#waiters]) waiter();
  }
}

export class CommandSessions {
  readonly #sessions = new Map<number, CommandSession>();

  /** Registers a session; returns its ID and an evicted session to cancel. */
  register(session: CommandSession): {
    id: number;
    evicted?: CommandSession;
  } {
    let evicted: CommandSession | undefined;
    if (this.#sessions.size >= MAX_SESSIONS) {
      // Ended sessions go first, then the least recently used.
      const [id, oldest] = [...this.#sessions.entries()].sort(
        ([, a], [, b]) =>
          Number(b.closed) - Number(a.closed) || a.lastUsed - b.lastUsed,
      )[0]!;
      this.#sessions.delete(id);
      evicted = oldest;
    }
    let id: number;
    do {
      id = 1_000 + Math.floor(Math.random() * 99_000);
    } while (this.#sessions.has(id));
    this.#sessions.set(id, session);
    return { id, evicted };
  }

  get(id: number): CommandSession | undefined {
    return this.#sessions.get(id);
  }

  /** Answers the model after a start or a `write_stdin`. */
  async respond(args: {
    id: number;
    session: CommandSession;
    startedAt: number;
    yieldMs: number;
    poll?: boolean;
    maxOutputTokens?: number;
  }): Promise<string> {
    const yieldMs = Math.max(
      args.poll ? POLL_YIELD_MS_MIN : YIELD_MS_MIN,
      Math.min(YIELD_MS_MAX, args.yieldMs),
    );
    const { output, closed } = await args.session.collect(yieldMs);
    args.session.lastUsed = Date.now();
    if (closed) this.#sessions.delete(args.id);
    return formatExecResponse({
      output,
      wallTimeSeconds: (Date.now() - args.startedAt) / 1000,
      ...(closed
        ? { exitCode: args.session.exitCode ?? 1 }
        : { sessionId: args.id }),
      maxOutputTokens: args.maxOutputTokens,
    });
  }

  async cancelAll(): Promise<void> {
    const sessions = [...this.#sessions.values()];
    this.#sessions.clear();
    await Promise.allSettled(
      sessions.filter((s) => !s.closed).map((s) => s.cancel?.()),
    );
  }
}

export function formatExecResponse(args: {
  output: string;
  wallTimeSeconds: number;
  sessionId?: number;
  exitCode?: number;
  maxOutputTokens?: number;
}): string {
  const { text, originalTokenCount } = truncateOutput(
    args.output,
    args.maxOutputTokens,
  );
  const lines = [
    `Chunk ID: ${randomUUID().replace(/-/gu, '').slice(0, 6)}`,
    `Wall time: ${args.wallTimeSeconds.toFixed(4)} seconds`,
  ];
  if (args.sessionId !== undefined) {
    lines.push(`Process running with session ID ${args.sessionId}`);
  } else if (args.exitCode !== undefined) {
    lines.push(`Process exited with code ${args.exitCode}`);
  }
  if (originalTokenCount !== undefined) {
    lines.push(`Original token count: ${originalTokenCount}`);
  }
  lines.push('Output:', text);
  return lines.join('\n');
}

/** Keeps the head and tail of output past the model's token budget. */
export function truncateOutput(
  output: string,
  maxOutputTokens?: number,
): { text: string; originalTokenCount?: number } {
  if (maxOutputTokens == null) return { text: output };
  const bytes = Buffer.from(output, 'utf8');
  const budget = Math.max(0, maxOutputTokens) * APPROX_BYTES_PER_TOKEN;
  if (bytes.byteLength <= budget) return { text: output };
  const originalTokenCount = Math.ceil(
    bytes.byteLength / APPROX_BYTES_PER_TOKEN,
  );
  const half = Math.floor(budget / 2);
  // Decoding a cut slice drops a split character's partial bytes.
  const head = bytes.subarray(0, half).toString('utf8').replace(/\uFFFD$/u, '');
  const tail = bytes
    .subarray(bytes.byteLength - half)
    .toString('utf8')
    .replace(/^\uFFFD/u, '');
  const lines = output.split('\n').length;
  return {
    text: `Total output lines: ${lines}\n\n${head}…${originalTokenCount - maxOutputTokens} tokens truncated…${tail}`,
    originalTokenCount,
  };
}
