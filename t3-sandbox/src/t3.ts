import { execFile } from 'node:child_process';
import { hostname } from 'node:os';
import { promisify } from 'node:util';
import { SandboxAPI, SandboxAPIError, type ExposedPort, type Sandbox } from './api.js';

const execFileAsync = promisify(execFile);

export const T3_PORT = 3773;
export const DEFAULT_NAME = 't3-code';

export type OpenOptions = { server: string; account: string; name: string; retentionDays?: number };
export type Opened = { sandboxId: string; url: string; pairingUrl: string; appLink: string; created: boolean };

// The image runs commands as root, where T3's own browser sandbox refuses to start.
const T3_ENV = 'export PATH="$HOME/.local/bin:$PATH" T3CODE_SERVER_BROWSER_SANDBOX=0';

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
export const serverRunningScript = `pgrep -f '[t]3 serve --host 0.0.0.0 --port ${T3_PORT}' >/dev/null && echo running || echo stopped`;

export const serveCommand = `${T3_ENV}; exec t3 serve --host 0.0.0.0 --port ${T3_PORT}`;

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

/**
 * Finds or creates the persistent sandbox, installs T3 Code, starts `t3 serve` as a background
 * command, exposes its port with `wake`, and mints a pairing link. Running it again reuses the
 * sandbox and the server and only pairs another client.
 */
export async function open(options: OpenOptions, log: (message: string) => void): Promise<Opened> {
  const api = new SandboxAPI(options.server, options.account);
  let sandbox = await api.find(options.name);
  const created = !sandbox;
  if (!sandbox) {
    log(`Creating persistent Linux sandbox ${options.name} in ${options.account}...`);
    sandbox = await api.request<Sandbox>('POST', '', {
      name: options.name,
      platform: 'linux',
      persistent: true,
      ...(options.retentionDays ? { retention_days: options.retentionDays } : {}),
    });
  } else if (!sandbox.persistent || sandbox.platform !== 'linux') {
    throw new Error(
      `Sandbox ${options.name} (${sandbox.id}) is not a persistent Linux sandbox, so it can't sleep and wake for T3 Code. Pick another --name.`,
    );
  }

  log('Installing T3 Code...');
  const installed = await api.exec(sandbox.id, installScript, 300_000);
  if (installed.exitCode !== 0) throw new Error(`Installing T3 Code failed:\n${installed.stderr.trim()}`);
  log(`T3 Code ${installed.stdout.trim().split('\n').pop()}`);

  const running = await api.exec(sandbox.id, serverRunningScript);
  if (running.stdout.trim() !== 'running') {
    log('Starting the T3 Code server...');
    // Background: no timeout, and it lets the sandbox sleep; the server carries on when it wakes.
    await api.request('POST', `/${sandbox.id}/commands`, { id: crypto.randomUUID(), command: serveCommand, background: true });
  }

  // Public, because the T3 Code app can't sign in to Tuist; T3's pairing guards the server.
  // `cross_origin`, because the app connects from its own window.
  const exposePath = `/${sandbox.id}/ports/${T3_PORT}?visibility=public&wake=true`;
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
  return { sandboxId: sandbox.id, url: port.url, pairingUrl, appLink: appLink(pairingUrl), created };
}

/** Deletes the named sandbox, with T3 Code's threads and the repositories in it. */
export async function remove(options: OpenOptions): Promise<string | undefined> {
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
