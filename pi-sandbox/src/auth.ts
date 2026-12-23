// Shares the Tuist CLI's session (`tuist auth login`, `mix tuist.login`): the same credential
// files, JSON fields, refresh lock and refresh endpoints, so signing in with any of them signs
// in the others and their refreshes never spend the same refresh token twice.
import { spawn } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { chmod, mkdir, open, readdir, readFile, rename, rm, stat, utimes } from 'node:fs/promises';
import { homedir } from 'node:os';
import { dirname, isAbsolute, join } from 'node:path';

/** The fields of `ServerCredentials` in the CLI, encoded the way Swift's `JSONEncoder` writes them. */
export interface TuistCredentials {
  accessToken: string;
  refreshToken?: string;
  oauthClientID?: string;
  rejected?: boolean;
  /** The origin the session was stored for; other origins of the host are refused it. */
  origin?: string;
}

const DEFAULT_OAUTH_CLIENT_ID = 'b3298a92-3deb-4f5e-a526-b7ad324979b5';
const EXPIRY_MARGIN_SECONDS = 30;
const LOCK_TIMEOUT_MS = 35_000;
const LOCK_STALE_MS = 10_000;
const LOCK_HEARTBEAT_MS = 2_000;

export class TuistAuthenticationError extends Error {}

export const tuistServerURL = () => (process.env.TUIST_URL || 'https://tuist.dev').replace(/\/+$/, '');

/** `TUIST_TOKEN` wins, as in every other Tuist client; otherwise the stored session, refreshed when needed. */
export async function tuistToken(serverURL = tuistServerURL()): Promise<string> {
  const token = process.env.TUIST_TOKEN?.trim();
  if (token) return token;
  const stored = await storedToken(serverURL);
  if (!stored) throw new TuistAuthenticationError('Not signed in to Tuist. Run /tuist-login, `tuist auth login`, or set TUIST_TOKEN.');
  return stored;
}

/** Whether a token is available without signing in, read without the network. */
export async function hasTuistCredentials(serverURL = tuistServerURL()) {
  if (process.env.TUIST_TOKEN?.trim()) return true;
  const credentials = await readCredentials(await credentialsPath(serverURL), serverURL);
  return !!credentials?.accessToken && !credentials.rejected;
}

async function storedToken(serverURL: string) {
  const path = await credentialsPath(serverURL);
  const credentials = await readCredentials(path, serverURL);
  if (!credentials?.accessToken) return undefined;
  if (credentials.rejected) {
    throw new TuistAuthenticationError('Your Tuist session expired. Run /tuist-login or `tuist auth login` to sign in again.');
  }
  if (!expiring(credentials.accessToken)) return credentials.accessToken;
  return withLock(lockPath(serverURL), async () => {
    // Another Tuist process may have refreshed while this one waited for the lock.
    const current = await readCredentials(path, serverURL);
    if (!current?.accessToken || current.rejected) {
      throw new TuistAuthenticationError('Your Tuist session expired. Run /tuist-login or `tuist auth login` to sign in again.');
    }
    return expiring(current.accessToken) ? refresh(serverURL, path, current) : current.accessToken;
  });
}

async function refresh(serverURL: string, path: string, credentials: TuistCredentials) {
  const spent = credentials.refreshToken;
  if (!spent) throw new TuistAuthenticationError('Your Tuist session expired. Run /tuist-login to sign in again.');
  // Sessions from the OAuth authorization server (the Tuist app, `oauthClientID`) refresh only
  // through `/oauth2/token`; the CLI tells them apart by the refresh token's `type` claim.
  const oauth = claims(spent)?.type === 'account';
  const response = oauth
    ? await fetch(`${serverURL}/oauth2/token`, {
      method: 'POST',
      headers: { 'content-type': 'application/x-www-form-urlencoded', accept: 'application/json' },
      body: new URLSearchParams({
        grant_type: 'refresh_token',
        refresh_token: spent,
        client_id: credentials.oauthClientID ?? process.env.TUIST_OAUTH_CLIENT_ID ?? DEFAULT_OAUTH_CLIENT_ID,
      }),
    })
    : await fetch(`${serverURL}/api/auth/refresh_token`, {
      method: 'POST',
      headers: { 'content-type': 'application/json', accept: 'application/json' },
      body: JSON.stringify({ refresh_token: spent }),
    });
  const body = await response.json().catch(() => ({})) as Record<string, unknown>;
  const rejected = response.status === 401 || (oauth && response.status === 400 && body.error === 'invalid_grant')
    || (response.ok && (typeof body.access_token !== 'string' || typeof body.refresh_token !== 'string'));
  if (rejected) {
    // Keep the tokens and mark them, as the CLI does, unless a peer rotated them meanwhile.
    const stored = await readCredentials(path, serverURL);
    if (stored?.refreshToken === spent) await saveCredentials(path, { ...stored, rejected: true });
    throw new TuistAuthenticationError('Your Tuist session expired. Run /tuist-login or `tuist auth login` to sign in again.');
  }
  // Timeouts and server errors leave the credentials untouched.
  if (!response.ok) throw new Error(`Refreshing the Tuist session failed (HTTP ${response.status}).`);
  // A refresh token presented again within a minute gets the pair it first minted, which a peer
  // may already have rotated; the stored pair wins once it no longer holds the spent token.
  const stored = await readFileCredentials(path);
  // Someone signed in to another origin of the host meanwhile: keep their session.
  if (stored && !belongs(stored, serverURL)) return body.access_token as string;
  if (stored?.refreshToken && stored.refreshToken !== spent && !stored.rejected) return stored.accessToken;
  await saveCredentials(path, {
    accessToken: body.access_token as string,
    refreshToken: body.refresh_token as string,
    ...(credentials.oauthClientID ? { oauthClientID: credentials.oauthClientID } : {}),
    // Recording a cleartext origin would make the CLI, which refuses it to files without one, accept it.
    origin: credentials.origin ?? (/^https:/i.test(serverURL) ? origin(serverURL) : undefined),
  });
  return body.access_token as string;
}

/** What the person signing in needs: the code to check, and where to check it. */
export interface TuistLoginPrompt {
  userCode: string;
  /** The page to open: with the code filled in when the server supports it. */
  url: string;
  /** What to do there, such as checking that the page shows the same code. */
  instruction: string;
}

/**
 * Signs in with the device authorization flow the CLI uses: the server issues a short code to
 * enter in the browser, and the session is stored where `tuist` and `mix tuist.login` read it.
 */
export async function tuistLogin(
  show: (message: string, prompt?: TuistLoginPrompt) => void,
  options: { serverURL?: string; signal?: AbortSignal; openBrowser?: boolean } = {},
) {
  const serverURL = options.serverURL ?? tuistServerURL();
  const open = options.openBrowser === false ? () => {} : openBrowser;
  const started = await fetch(`${serverURL}/api/auth/device_codes`, { method: 'POST', headers: { accept: 'application/json' } });
  let code: string;
  let interval = 1;
  let attempts = 300;
  if (started.status === 404 || started.status === 405) {
    // Servers before the device flow poll a code the client chooses.
    code = randomBytes(24).toString('base64url');
    const url = `${serverURL}/auth/device_codes/${code}?type=cli`;
    show(`Open ${url} to sign in to Tuist.`);
    open(url);
  } else if (started.ok) {
    const body = await started.json() as {
      device_code: string; user_code: string; verification_uri: string; verification_uri_complete?: string;
      interval?: number; expires_in?: number;
    };
    code = body.device_code;
    interval = Math.max(body.interval ?? 1, 1);
    attempts = Math.max(Math.floor((body.expires_in ?? 300) / interval), 1);
    // Servers before `verification_uri_complete` only take a typed code. Either address comes
    // from the server, so only a web page on its own origin is opened, never a file or handler.
    const complete = sameOrigin(body.verification_uri_complete, serverURL);
    const url = complete ?? sameOrigin(body.verification_uri, serverURL) ?? `${serverURL}/auth/device`;
    const next = complete
      ? `Sign in at ${url} if the page shows the same code.`
      : `Enter it at ${url} to approve this device.`;
    show(`Your Tuist sign-in code:\n\n    ${body.user_code}\n\n${next}`, { userCode: body.user_code, url, instruction: next });
    open(url);
  } else {
    throw new Error(`Could not start signing in to Tuist (HTTP ${started.status}).`);
  }
  for (let attempt = 0; attempt < attempts; attempt++) {
    options.signal?.throwIfAborted();
    const response = await fetch(`${serverURL}/api/auth/device_code/${encodeURIComponent(code)}`, {
      headers: { accept: 'application/json' }, signal: options.signal,
    }).catch(error => {
      if (options.signal?.aborted) throw error;
      return undefined;
    });
    if (response?.status === 200) {
      const tokens = await response.json() as { access_token: string; refresh_token: string };
      const path = await credentialsPath(serverURL);
      await withLock(lockPath(serverURL), () => saveCredentials(path, {
        accessToken: tokens.access_token, refreshToken: tokens.refresh_token, origin: origin(serverURL),
      }));
      return claims(tokens.access_token)?.preferred_username;
    }
    if (response && response.status !== 202 && response.status < 500) {
      throw new Error(`Signing in to Tuist failed (HTTP ${response.status}).`);
    }
    await new Promise(resolve => setTimeout(resolve, interval * 1000));
  }
  throw new Error('Signing in to Tuist timed out.');
}

/**
 * The accounts the credential can create sandboxes for: the signed-in user's own account and
 * their organizations, or an account token's own account.
 */
export async function tuistAccounts(serverURL = tuistServerURL()) {
  const token = await tuistToken(serverURL);
  const accounts = new Set<string>();
  const own = claims(token)?.preferred_username;
  if (own) accounts.add(own);
  const response = await fetch(`${serverURL}/api/organizations`, {
    headers: { authorization: `Bearer ${token}`, accept: 'application/json' },
  });
  if (response.ok) {
    const { organizations } = await response.json() as { organizations: { name: string }[] };
    for (const { name } of organizations) accounts.add(name);
  }
  return [...accounts];
}

export async function credentialsPath(serverURL: string) {
  const directory = join(xdgDirectory('XDG_CONFIG_HOME', '.config'), 'tuist', 'credentials');
  const host = normalizedHost(new URL(serverURL).hostname);
  if (!host || host.includes('/')) throw new Error(`Invalid Tuist server URL: ${serverURL}`);
  const canonical = join(directory, `${host}.json`);
  if (await exists(canonical)) return canonical;
  // Older clients wrote the host as typed; the CLI reads those files too.
  const files = await readdir(directory).catch((error: NodeJS.ErrnoException) => {
    if (error.code === 'ENOENT') return [] as string[];
    throw error;
  });
  const alias = files.sort().find(name => name.endsWith('.json') && normalizedHost(name.slice(0, -5)) === host);
  return alias ? join(directory, alias) : canonical;
}

export function lockPath(serverURL: string) {
  return join(xdgDirectory('XDG_STATE_HOME', '.local/state'), 'tuist', 'auth-locks',
    `${`token_${serverURL}`.replace(/[/: ]/g, '_')}.lock`);
}

/**
 * The CLI's refresh lock: a file created exclusively, held for one refresh, and taken over
 * once it is ten seconds old. A heartbeat keeps a slow holder from looking abandoned.
 */
export async function withLock<T>(path: string, action: () => Promise<T>): Promise<T> {
  await mkdir(dirname(path), { recursive: true });
  const deadline = Date.now() + LOCK_TIMEOUT_MS;
  const owner = randomBytes(18).toString('base64url');
  for (;;) {
    try {
      const file = await open(path, 'wx');
      await file.writeFile(owner);
      await file.close();
      break;
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== 'EEXIST') throw error;
      await reapStale(path);
      if (Date.now() >= deadline) throw new Error('Timed out waiting for the Tuist authentication lock.');
      await new Promise(resolve => setTimeout(resolve, 50));
    }
  }
  const heartbeat = setInterval(() => {
    void owned(path, owner).then(async mine => { if (mine) await utimes(path, new Date(), new Date()); }).catch(() => {});
  }, LOCK_HEARTBEAT_MS);
  try {
    return await action();
  } finally {
    clearInterval(heartbeat);
    if (await owned(path, owner)) await rm(path, { force: true });
  }
}

async function reapStale(path: string) {
  const guard = `${path}.reap`;
  try {
    await (await open(guard, 'wx')).close();
  } catch {
    if (await stale(guard)) await rm(guard, { force: true });
    return;
  }
  try {
    if (await stale(path)) await rm(path, { force: true });
  } finally {
    await rm(guard, { force: true });
  }
}

async function stale(path: string) {
  const info = await stat(path).catch(() => undefined);
  return !!info && Date.now() - info.mtimeMs > LOCK_STALE_MS;
}

async function owned(path: string, owner: string) {
  return (await readFile(path, 'utf8').catch(() => undefined)) === owner;
}

/** The stored session, or `undefined` when there is none or it belongs to another origin of the host. */
async function readCredentials(path: string, serverURL: string) {
  const credentials = await readFileCredentials(path);
  return credentials && belongs(credentials, serverURL) ? credentials : undefined;
}

async function readFileCredentials(path: string): Promise<TuistCredentials | undefined> {
  const content = await readFile(path, 'utf8').catch((error: NodeJS.ErrnoException) => {
    if (error.code === 'ENOENT') return undefined;
    throw error;
  });
  return content === undefined ? undefined : JSON.parse(content) as TuistCredentials;
}

/**
 * Files are named by host, so an `http://` URL or another port of the host finds the same file
 * and must not receive its tokens. Files without an origin are still served: Tuist CLI 4.220 and
 * earlier record none, so signing in again with them would not help.
 */
function belongs(credentials: TuistCredentials, serverURL: string) {
  return typeof credentials.origin !== 'string' || credentials.origin === origin(serverURL);
}

/** Scheme, host and port, in the form the CLI records in the file. */
function origin(serverURL: string) {
  const url = new URL(serverURL);
  return `${url.protocol}//${normalizedHost(url.hostname)}:${url.port || (url.protocol === 'https:' ? 443 : 80)}`;
}

/** Bearer tokens: the directory is private and the file replaced whole, never half-written. */
async function saveCredentials(path: string, credentials: TuistCredentials) {
  await mkdir(dirname(path), { recursive: true });
  await chmod(dirname(path), 0o700).catch(() => {});
  const temporary = `${path}.${randomBytes(6).toString('hex')}.tmp`;
  try {
    const file = await open(temporary, 'wx', 0o600);
    try {
      await file.writeFile(JSON.stringify(credentials));
    } finally {
      await file.close();
    }
    await rename(temporary, path);
  } finally {
    await rm(temporary, { force: true });
  }
}

function expiring(token: string) {
  const exp = claims(token)?.exp;
  return typeof exp !== 'number' || exp - Date.now() / 1000 < EXPIRY_MARGIN_SECONDS;
}

function claims(token: string): { exp?: number; type?: string; preferred_username?: string } | undefined {
  try {
    return JSON.parse(Buffer.from(token.split('.')[1] ?? '', 'base64url').toString('utf8'));
  } catch {
    return undefined;
  }
}

function xdgDirectory(name: string, fallback: string) {
  const value = process.env[`TUIST_${name}`] ?? process.env[name];
  return value && isAbsolute(value) ? value : join(homedir(), fallback);
}

function normalizedHost(host: string) {
  return host.toLowerCase().replace(/\.+$/, '');
}

async function exists(path: string) {
  return stat(path).then(() => true, () => false);
}

function sameOrigin(url: string | undefined, serverURL: string) {
  if (!url) return undefined;
  try {
    const parsed = new URL(url);
    const server = new URL(serverURL);
    return (parsed.protocol === 'https:' || parsed.protocol === 'http:') && parsed.origin === server.origin ? parsed.href : undefined;
  } catch {
    return undefined;
  }
}

function openBrowser(url: string) {
  const command = process.platform === 'darwin' ? 'open' : process.platform === 'win32' ? 'explorer' : 'xdg-open';
  try {
    spawn(command, [url], { detached: true, stdio: 'ignore' }).on('error', () => {}).unref();
  } catch {
    // The message already shows the address.
  }
}
