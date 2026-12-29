// What the Pi Roam plugin in `roam/` needs of a sandbox. Roam bundles this module and brings its own
// pi-env, whose daemon must match its client, so only types of pi-env are imported here.
import { createHash, randomUUID } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import type { Transport, TransportEvents } from '@earendil-works/pi-env';
import { createTuistNetworkSandboxSession, resumeTuistNetworkSandboxSession, TuistSandboxAPIError } from '@tuist/ai-sdk-sandbox';
import { tuistServerURL, tuistToken } from './auth.js';
import { daemonTransport, quote, sandboxSystem, type SandboxSystem } from './transport.js';

/** A sandbox and where it lives. No credential: each process reads its own with `tuistToken`. */
export interface TuistMachine {
  serverURL: string;
  account: string;
  sandboxId: string;
}

// Longer than any keepalive frame of pi-env (4 bytes of length, a 9-byte header, and `{}`).
const PING_BYTES = 15;
const PING_FRAME = 6;
const EXTEND_EVERY_MS = 10 * 60_000;

export async function createTuistMachine(options: {
  account: string;
  platform: 'linux' | 'darwin';
  xcodeVersion?: string;
}): Promise<TuistMachine> {
  const serverURL = tuistServerURL();
  const session = await createTuistNetworkSandboxSession({
    baseURL: serverURL,
    token: () => tuistToken(serverURL),
    accountHandle: options.account,
    platform: options.platform,
    xcodeVersion: options.xcodeVersion,
  });
  return { serverURL, account: options.account, sandboxId: session.id };
}

/** Deletes the sandbox without resuming it. Safe to repeat. */
export async function deleteTuistMachine(machine: TuistMachine): Promise<void> {
  const response = await request(machine, 'DELETE', '');
  if (!response.ok && response.status !== 404) {
    throw new Error(`Could not delete Tuist sandbox ${machine.sandboxId} (HTTP ${response.status}).`);
  }
}

/**
 * Whether the sandbox runs, asked without resuming it. One whose lifetime ended counts as paused: Tuist ends its
 * commands first and pauses it moments later.
 */
export async function tuistMachineRuns(machine: TuistMachine): Promise<boolean> {
  const response = await request(machine, 'GET', '');
  if (response.status === 404) throw gone(machine);
  if (!response.ok) throw new Error(`Could not look up Tuist sandbox ${machine.sandboxId} (HTTP ${response.status}).`);
  const { state, expires_at: ends } = (await response.json()) as { state?: string; expires_at?: string | null };
  return state === 'running' && !(ends && Date.parse(ends) <= Date.now());
}

function gone(machine: TuistMachine): Error {
  return new Error(`Tuist sandbox ${machine.sandboxId} no longer exists. Delete this machine and add a new one.`);
}

/**
 * Starts pi-env in the sandbox, resuming the sandbox when it is paused.
 *
 * The daemon is a running command, so Tuist never sees the sandbox as idle: its lifetime (two hours) is what pauses
 * it. Using the connection starts the lifetime again, and keepalives don't, so an unused sandbox pauses.
 */
export async function machineTransport(
  machine: TuistMachine,
  daemonFor: (system: SandboxSystem) => string | undefined,
  token: string,
  events: TransportEvents,
  signal: AbortSignal,
): Promise<Transport> {
  const session = await resumeTuistNetworkSandboxSession({
    baseURL: machine.serverURL,
    token: () => tuistToken(machine.serverURL),
    accountHandle: machine.account,
    sandboxId: machine.sandboxId,
    abortSignal: signal,
  }).catch((error: unknown) => {
    if (error instanceof TuistSandboxAPIError && error.status === 404) throw gone(machine);
    throw error;
  });
  const system = await sandboxSystem(session, signal);
  const binary = daemonFor(system);
  if (!binary) throw new Error(`Pi Roam has no pi-env daemon for ${system.platform}-${system.arch}.`);
  const daemon = await installDaemon(session, await readFile(binary, { signal }), signal);

  let extendedAt = 0;
  const used = () => {
    if (Date.now() - extendedAt < EXTEND_EVERY_MS) return;
    extendedAt = Date.now();
    // The next use after ten minutes tries again, well before the lifetime ends.
    void request(machine, 'POST', '/extend', {}).catch(() => {});
  };
  // Aborting cancels the daemon's command, which is a request too: `signal` does that only until the daemon started.
  const starting = new AbortController();
  const abort = () => starting.abort(signal.reason);
  if (signal.aborted) abort();
  signal.addEventListener('abort', abort, { once: true });
  const transport = await daemonTransport(session, daemon, token, {
    ...events,
    data(chunk) {
      if (chunk.length > PING_BYTES) used();
      events.data(chunk);
    },
  }, starting.signal).finally(() => signal.removeEventListener('abort', abort));
  // Tuist pauses the sandbox up to a minute after its lifetime ends. A request about the daemon sent meanwhile waits for
  // the pause and then wakes the sandbox, so once the lifetime ended neither a keepalive nor the closing sends one.
  const runs = () => tuistMachineRuns(machine).catch(() => false);
  return {
    async close() {
      // Left alone, the daemon ends with the pause, or after 30 seconds without a keepalive.
      if (await runs()) await transport.close();
    },
    write(data) {
      if (data[4] !== PING_FRAME) {
        used();
        transport.write(data);
        return;
      }
      void runs().then(running => running && transport.write(data));
    },
  };
}

/** Installs the daemon once per version, so the server's and each session's connection share the upload. */
async function installDaemon(
  session: Awaited<ReturnType<typeof resumeTuistNetworkSandboxSession>>,
  binary: Buffer,
  abortSignal: AbortSignal,
): Promise<string> {
  const name = `pi-env-${createHash('sha256').update(binary).digest('hex').slice(0, 16)}`;
  const found = await session.run({
    command: `d="$HOME/.cache/tuist/pi-roam"; mkdir -p "$d" && printf '%s\\n' "$d" && if [ -x "$d/${name}" ]; then echo found; fi`,
    abortSignal,
  });
  const [directory, state] = found.stdout.trim().split('\n');
  if (found.exitCode !== 0 || !directory) throw new Error(`Cannot install pi-env: ${found.stderr}`);
  const daemon = `${directory}/${name}`;
  if (state === 'found') return daemon;
  const upload = `${daemon}.${randomUUID()}`;
  await session.writeFile({ path: upload, content: new Blob([new Uint8Array(binary)]).stream(), abortSignal });
  const installed = await session.run({
    command: `chmod 700 ${quote(upload)} && mv -f ${quote(upload)} ${quote(daemon)}`,
    abortSignal,
  });
  if (installed.exitCode !== 0) throw new Error(`Cannot install pi-env: ${installed.stderr}`);
  return daemon;
}

async function request(machine: TuistMachine, method: string, path: string, body?: unknown): Promise<Response> {
  const { serverURL, account, sandboxId } = machine;
  return fetch(`${serverURL}/api/accounts/${encodeURIComponent(account)}/sandboxes/${sandboxId}${path}`, {
    method,
    headers: {
      authorization: `Bearer ${await tuistToken(serverURL)}`,
      accept: 'application/json',
      ...(body === undefined ? {} : { 'content-type': 'application/json' }),
    },
    ...(body === undefined ? {} : { body: JSON.stringify(body) }),
  });
}

export { hasTuistCredentials, tuistAccounts, TuistAuthenticationError, tuistLogin } from './auth.js';
