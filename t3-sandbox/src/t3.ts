import { execFile } from 'node:child_process';
import { hostname } from 'node:os';
import { promisify } from 'node:util';
import { SandboxAPI, SandboxAPIError, type ExposedPort, type Sandbox } from './api.js';

const execFileAsync = promisify(execFile);

export const T3_PORT = 3773;

export type Platform = 'linux' | 'macos';
export const PLATFORMS: readonly Platform[] = ['linux', 'macos'];

/** The sandbox a platform uses unless `--name` picks another. */
export const defaultName = (platform: Platform) => (platform === 'linux' ? 't3-code' : 't3-code-macos');

/** The environment name T3 Code shows for the sandbox: the platform, plus the name when it isn't the default. */
export function environmentLabel(platform: Platform, name: string): string {
  const label = platform === 'linux' ? 'Tuist Linux' : 'Tuist macOS';
  return name === defaultName(platform) ? label : `${label} (${name})`;
}

/**
 * How long a Mac runs T3 Code per `open`: the longest a command runs, and the lifetime the Mac gets
 * to match. Macs aren't persistent, so the server is an ordinary command that keeps the Mac awake;
 * once it ends the Mac pauses and archives with its files, and the next `open` resumes it.
 */
export const MAC_SESSION_SECONDS = 6 * 60 * 60;

/**
 * Agent credentials `open` hands the T3 server when they are set locally, so Claude needs no
 * sign-in: an Anthropic API key, or the token `claude setup-token` prints for a subscription.
 * Codex isn't among them: T3 runs its own Codex, which drops `OPENAI_API_KEY`, so it signs in
 * from T3 Code's provider settings.
 */
export const FORWARDED_ENV = ['ANTHROPIC_API_KEY', 'CLAUDE_CODE_OAUTH_TOKEN'] as const;

export function forwardedEnv(env: NodeJS.ProcessEnv = process.env): Record<string, string> {
  return Object.fromEntries(FORWARDED_ENV.flatMap(name => (env[name]?.trim() ? [[name, env[name]!.trim()]] : [])));
}

export type OpenOptions = {
  server: string;
  account: string;
  name: string;
  platform: Platform;
  retentionDays?: number;
  /** Variables for the T3 server; used only when `open` starts it. */
  env?: Record<string, string>;
  /** Stop a running T3 server and start it again, to take a new label or credentials. */
  restart?: boolean;
};
export type Opened = {
  platform: Platform;
  sandboxId: string;
  label: string;
  url: string;
  pairingUrl: string;
  appLink: string;
  created: boolean;
};

// Linux images run commands as root, where T3's own browser sandbox refuses to start, and Claude Code
// refuses T3's full access mode (--dangerously-skip-permissions) unless IS_SANDBOX is set.
export const ROOT_ENV = 'T3CODE_SERVER_BROWSER_SANDBOX=0 IS_SANDBOX=1';
const T3_ENV = `export PATH="$HOME/.local/bin:$PATH" ${ROOT_ENV}`;

// Installs T3 Code once. The installer is the one t3.codes publishes; there is no npm package.
export const installScript = `set -euo pipefail
${T3_ENV}
if ! command -v t3 >/dev/null; then
  installer=$(mktemp)
  curl -fsSL -o "$installer" https://t3.codes/install.sh
  sh "$installer" >&2
fi
t3 --version`;

// \`[t]3\` keeps pgrep from matching this script's own command line.
const SERVER_PATTERN = `'[t]3 serve --host 0.0.0.0 --port ${T3_PORT}'`;
export const serverRunningScript = `pgrep -f ${SERVER_PATTERN} >/dev/null && echo running || echo stopped`;

/** Stops the server and waits for its port to free up. */
export const stopServerScript = `pkill -f ${SERVER_PATTERN} || true
for attempt in $(seq 20); do pgrep -f ${SERVER_PATTERN} >/dev/null || exit 0; sleep 0.5; done
pkill -9 -f ${SERVER_PATTERN} || true`;

export const serveCommand = (label: string) =>
  `${T3_ENV} T3CODE_ENVIRONMENT_LABEL=${shellQuote(label)}; exec t3 serve --host 0.0.0.0 --port ${T3_PORT}`;

/** Mints a pairing token, waiting for a server that just started to answer. */
export const pairScript = (label: string) => `${T3_ENV}
for attempt in $(seq 30); do
  if output=$(t3 pair --label ${shellQuote(label)} 2>&1); then printf '%s\\n' "$output"; exit 0; fi
  sleep 1
done
printf '%s\\n' "$output" >&2
exit 1`;

export function shellQuote(value: string): string {
  return `'${value.replaceAll("'", "'\\''")}'`;
}

/** The one-time token from `t3 pair`'s output. */
export function pairingToken(output: string): string {
  const token = /^Token:\s*(\S+)\s*$/m.exec(output)?.[1];
  if (!token) throw new Error(`T3 Code printed no pairing token:\n${output.trim()}`);
  return token;
}

/**
 * The pairing URL on the sandbox's HTTPS URL, as `t3 pair` builds it on the server's own address:
 * the token goes in the fragment, so it never reaches a server, Tuist's gateway included.
 */
export function pairingURL(baseURL: string, token: string): string {
  const url = new URL('pair', baseURL.endsWith('/') ? baseURL : `${baseURL}/`);
  url.hash = new URLSearchParams([['token', token]]).toString();
  return url.toString();
}

/** The link that opens the T3 Code app and pairs it, as `t3 pair` prints it. */
export const appLink = (pairingUrl: string) => `t3code://pair?${new URLSearchParams([['pairingUrl', pairingUrl]])}`;

/** The sandbox with the platform's shape and this name, created the first time. */
export async function findOrCreate(
  api: SandboxAPI,
  options: Pick<OpenOptions, 'name' | 'platform' | 'retentionDays'>,
  log: (message: string) => void,
): Promise<{ sandbox: Sandbox; created: boolean }> {
  const macos = options.platform === 'macos';
  let sandbox = await api.find(options.name);
  const created = !sandbox;
  if (!sandbox) {
    log(`Creating ${macos ? 'macOS' : 'persistent Linux'} sandbox ${options.name} in ${api.account}...`);
    sandbox = await api.request<Sandbox>(
      'POST',
      '',
      macos
        ? { name: options.name, platform: 'darwin', lifetime_seconds: MAC_SESSION_SECONDS }
        : {
            name: options.name,
            platform: 'linux',
            persistent: true,
            ...(options.retentionDays ? { retention_days: options.retentionDays } : {}),
          },
    );
  } else if (macos ? sandbox.platform !== 'darwin' : !sandbox.persistent || sandbox.platform !== 'linux') {
    throw new Error(
      macos
        ? `Sandbox ${options.name} (${sandbox.id}) is not a macOS sandbox. Pick another --name.`
        : `Sandbox ${options.name} (${sandbox.id}) is not a persistent Linux sandbox, so it can't sleep and wake for T3 Code. Pick another --name.`,
    );
  }
  return { sandbox, created };
}

/**
 * Finds or creates the sandbox, installs T3 Code, starts `t3 serve` and exposes its port, then
 * mints a pairing link. On Linux the sandbox is persistent, the server a background command and
 * the port wakes it, so it sleeps and wakes around T3 Code. A Mac can't be persistent, so its
 * server runs for `MAC_SESSION_SECONDS` and the next `open` resumes the Mac and starts it again.
 * Running it again reuses the sandbox and a running server and only pairs another client.
 */
export async function open(options: OpenOptions, log: (message: string) => void): Promise<Opened> {
  const api = new SandboxAPI(options.server, options.account);
  const macos = options.platform === 'macos';
  const label = environmentLabel(options.platform, options.name);
  const { sandbox, created } = await findOrCreate(api, options, log);

  // The exec resumes a sleeping sandbox, which on a Mac restores its files but not its processes.
  log(`Installing T3 Code${macos && !created ? ' (resuming the Mac first)' : ''}...`);
  const installed = await api.exec(sandbox.id, installScript, 300_000);
  if (installed.exitCode !== 0) throw new Error(`Installing T3 Code failed:\n${installed.stderr.trim()}`);
  log(`T3 Code ${installed.stdout.trim().split('\n').pop()}`);

  if (options.restart) await api.exec(sandbox.id, stopServerScript);
  const running = await api.exec(sandbox.id, serverRunningScript);
  if (running.stdout.trim() !== 'running') {
    log('Starting the T3 Code server...');
    const command = { id: crypto.randomUUID(), command: serveCommand(label), ...(options.env ? { env: options.env } : {}) };
    if (macos) {
      // An ordinary command keeps the Mac awake; the lifetime ends with it.
      await api.request('POST', `/${sandbox.id}/extend`, { lifetime_seconds: MAC_SESSION_SECONDS });
      await api.request('POST', `/${sandbox.id}/commands`, { ...command, timeout_ms: MAC_SESSION_SECONDS * 1000 });
    } else {
      // Background: no timeout, and it lets the sandbox sleep; the server carries on when it wakes.
      await api.request('POST', `/${sandbox.id}/commands`, { ...command, background: true });
    }
  } else if (options.env && Object.keys(options.env).length > 0) {
    log('The T3 Code server was already running, so it keeps the credentials it started with. --restart hands it yours.');
  }

  // Public, because the T3 Code app can't sign in to Tuist; T3's pairing guards the server.
  // `cross_origin`, because the app connects from its own window. Only a persistent sandbox wakes.
  const exposePath = `/${sandbox.id}/ports/${T3_PORT}?visibility=public${macos ? '' : '&wake=true'}`;
  let port: ExposedPort;
  try {
    port = await api.request<ExposedPort>('PUT', `${exposePath}&cross_origin=true`);
  } catch (error) {
    // A server that predates `cross_origin` rejects the parameter. Expose without it: pairing
    // works from a browser there, and the app connects once the server takes the option.
    if (!(error instanceof SandboxAPIError && error.status === 400 && error.message.includes('cross_origin'))) throw error;
    log("This Tuist server doesn't accept cross-origin requests on sandbox ports yet, so the T3 Code desktop app may not connect.");
    port = await api.request<ExposedPort>('PUT', exposePath);
  }

  const paired = await api.exec(sandbox.id, pairScript(`Tuist (${hostname()})`), 120_000);
  if (paired.exitCode !== 0) throw new Error(`T3 Code didn't pair:\n${(paired.stderr || paired.stdout).trim()}`);
  const pairingUrl = pairingURL(port.url, pairingToken(paired.stdout));
  return { platform: options.platform, sandboxId: sandbox.id, label, url: port.url, pairingUrl, appLink: appLink(pairingUrl), created };
}

/** Deletes the named sandbox, with T3 Code's threads and the repositories in it. */
export async function remove(options: Pick<OpenOptions, 'server' | 'account' | 'name'>): Promise<string | undefined> {
  const api = new SandboxAPI(options.server, options.account);
  const sandbox = await api.find(options.name);
  if (!sandbox) return undefined;
  try {
    await api.request('DELETE', `/${sandbox.id}`);
  } catch (error) {
    if (!(error instanceof SandboxAPIError && error.status === 404)) throw error;
  }
  return sandbox.id;
}

/** Opens the app link with the system's handler, so the installed T3 Code app pairs. */
export async function openAppLink(link: string): Promise<boolean> {
  const opener = process.platform === 'darwin' ? 'open' : process.platform === 'linux' ? 'xdg-open' : undefined;
  if (!opener) return false;
  return execFileAsync(opener, [link]).then(
    () => true,
    () => false,
  );
}
