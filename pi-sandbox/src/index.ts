import { readFile } from 'node:fs/promises';
import { randomUUID } from 'node:crypto';
import { posix } from 'node:path';
import { Connection, packagedDaemon, RemoteExecutionEnv } from '@earendil-works/pi-env';
import {
  createTuistNetworkSandboxSession,
  resumeTuistNetworkSandboxSession,
  type TuistNetworkSandboxSessionCreateOptions,
  type TuistNetworkSandboxSessionResumeOptions,
} from '@tuist/ai-sdk-sandbox';
import { tuistServerURL, tuistToken } from './auth.js';
import { daemonTransport, quote } from './transport.js';

type Session = Awaited<ReturnType<typeof createTuistNetworkSandboxSession>>;
export type TuistPiSandboxCreateOptions = Omit<TuistNetworkSandboxSessionCreateOptions, 'sandboxId' | 'template'> & {
  cwd?: string;
};
export type TuistPiSandboxResumeOptions = TuistNetworkSandboxSessionResumeOptions & { cwd?: string };
export interface TuistPiSandbox {
  id: string;
  session: Session;
  env: RemoteExecutionEnv;
  close(): Promise<void>;
  stop(): Promise<void>;
  destroy(): Promise<void>;
  [Symbol.asyncDispose](): Promise<void>;
}

export async function createTuistPiSandbox({ cwd, ...options }: TuistPiSandboxCreateOptions = {}): Promise<TuistPiSandbox> {
  const session = await createTuistNetworkSandboxSession(authenticated(options));
  try {
    return await connect(session, cwd ?? (options.repository && posix.basename(options.repository)), options);
  } catch (error) {
    await Promise.resolve(session.destroy()).catch(() => {});
    throw error;
  }
}

export async function resumeTuistPiSandbox({ cwd, ...options }: TuistPiSandboxResumeOptions): Promise<TuistPiSandbox> {
  return connect(await resumeTuistNetworkSandboxSession(authenticated(options)), cwd, options);
}

// Without an explicit token, use TUIST_TOKEN or the session `tuist auth login` and /tuist-login
// store, read before each request so a refreshed access token is picked up.
function authenticated<T extends { token?: string | (() => PromiseLike<string>); baseURL?: string }>(options: T): T {
  if (options.token) return options;
  const baseURL = (options.baseURL ?? tuistServerURL()).replace(/\/+$/, '');
  return { ...options, token: () => tuistToken(baseURL) };
}

async function connect(session: Session, cwd: string | undefined, options: {
  abortSignal?: AbortSignal;
  baseURL?: string;
  accountHandle?: string;
}): Promise<TuistPiSandbox> {
  const { abortSignal } = options;
  const probe = await session.run({ command: 'uname -sm; command -v python3', abortSignal });
  const [system, machine] = probe.stdout.trim().split(/\s+/);
  const platform = system === 'Darwin' ? 'darwin' : system === 'Linux' ? 'linux' : undefined;
  const arch = machine === 'arm64' || machine === 'aarch64' ? 'arm64' : machine === 'x86_64' ? 'x64' : undefined;
  if (probe.exitCode !== 0 || !platform || !arch) {
    throw new Error('Pi needs a Linux or macOS sandbox on x64 or arm64 with python3 installed.');
  }

  // Install each connection's own copy, so opening the same sandbox twice does not overwrite a running daemon.
  const daemon = posix.join(session.defaultWorkingDirectory, `.pi-env-${randomUUID()}`);
  try {
    const binary = await readFile(packagedDaemon({ platform, arch }), { signal: abortSignal });
    await session.writeFile({ path: daemon, content: new Blob([binary]).stream(), abortSignal });
    const installed = await session.run({ command: `chmod 700 ${quote(daemon)}`, abortSignal });
    if (installed.exitCode !== 0) throw new Error(`Cannot install pi-env: ${installed.stderr}`);
  } catch (error) {
    await Promise.resolve(session.run({ command: `rm -f ${quote(daemon)}` })).catch(() => {});
    throw error;
  }

  const connection = new Connection({
    transport: (token, events, signal) => daemonTransport(session, daemon, token, events, signal),
  });
  const baseURL = (options.baseURL ?? process.env.TUIST_URL ?? 'https://tuist.dev').replace(/\/+$/, '');
  const account = options.accountHandle ?? process.env.TUIST_ACCOUNT_HANDLE;
  const env = new RemoteExecutionEnv({
    connection,
    id: JSON.stringify([baseURL, account, session.id]),
    cwd: posix.resolve(session.defaultWorkingDirectory, cwd ?? '.'),
    shellPath: '/bin/bash',
  });

  let closed: Promise<void> | undefined;
  const close = () => (closed ??= (async () => {
    await connection.close();
    const removed = await session.run({ command: `rm -f ${quote(daemon)}` });
    if (removed.exitCode !== 0) throw new Error(`Cannot remove pi-env: ${removed.stderr}`);
  })());
  const destroy = async () => {
    await connection.close();
    await session.destroy();
  };
  return {
    id: session.id,
    session,
    env,
    close,
    stop: async () => {
      await close();
      await session.stop();
    },
    destroy,
    [Symbol.asyncDispose]: destroy,
  };
}

export { tuistLogin, tuistToken, TuistAuthenticationError } from './auth.js';
