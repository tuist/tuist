import { mkdir, mkdtemp, readFile, rm, stat, utimes, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { afterEach, beforeEach, expect, test, vi } from 'vitest';
import { credentialsPath, hasTuistCredentials, lockPath, tuistLogin, tuistToken, withLock } from '../src/auth.js';
import { imageMimeType } from '../src/extension.js';

const spawn = vi.hoisted(() => vi.fn((_command: string, _args: string[], _options: object) => ({ on: () => ({ unref: () => {} }) })));
vi.mock('node:child_process', () => ({ spawn }));

const server = 'https://tuist.example';
let home: string;

beforeEach(async () => {
  home = await mkdtemp(join(tmpdir(), 'tuist-pi-auth-'));
  vi.stubEnv('TUIST_TOKEN', undefined);
  vi.stubEnv('TUIST_XDG_CONFIG_HOME', undefined);
  vi.stubEnv('TUIST_XDG_STATE_HOME', undefined);
  vi.stubEnv('XDG_CONFIG_HOME', join(home, 'config'));
  vi.stubEnv('XDG_STATE_HOME', join(home, 'state'));
});

afterEach(async () => {
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
  await rm(home, { force: true, recursive: true });
});

test('reads and refreshes the session where the CLI stores it, under its lock', async () => {
  const file = join(home, 'config', 'tuist', 'credentials', 'tuist.example.json');
  await store(file, { accessToken: jwt(-60), refreshToken: jwt(3600), oauthClientID: 'client', origin: 'https://tuist.example:443' });
  const fresh = jwt(600);
  let lockHeld = false;
  const fetch = vi.fn(async (url: string, init: RequestInit) => {
    lockHeld = await stat(lockPath(server)).then(() => true, () => false);
    expect(url).toBe(`${server}/api/auth/refresh_token`);
    expect(JSON.parse(String(init.body))).toHaveProperty('refresh_token');
    return Response.json({ access_token: fresh, refresh_token: 'next-refresh' });
  });
  vi.stubGlobal('fetch', fetch);

  await expect(Promise.all([tuistToken(server), tuistToken(server)])).resolves.toEqual([fresh, fresh]);
  expect(fetch).toHaveBeenCalledOnce();
  expect(lockHeld).toBe(true);
  expect(lockPath(server)).toBe(join(home, 'state', 'tuist', 'auth-locks', 'token_https___tuist.example.lock'));
  expect(JSON.parse(await readFile(file, 'utf8')))
    .toEqual({ accessToken: fresh, refreshToken: 'next-refresh', oauthClientID: 'client', origin: 'https://tuist.example:443' });
  expect((await stat(file)).mode & 0o777).toBe(0o600);
  await expect(stat(lockPath(server))).rejects.toThrow();
});

test('refreshes OAuth sessions through /oauth2/token and marks a rejected session', async () => {
  const file = await credentialsPath(server);
  await store(file, { accessToken: jwt(-60), refreshToken: jwt(3600, 'account'), oauthClientID: 'app-client' });
  const fetch = vi.fn(async (url: string, init: RequestInit) => {
    expect(url).toBe(`${server}/oauth2/token`);
    expect(Object.fromEntries(new URLSearchParams(String(init.body))))
      .toMatchObject({ grant_type: 'refresh_token', client_id: 'app-client' });
    return Response.json({ error: 'invalid_grant' }, { status: 400 });
  });
  vi.stubGlobal('fetch', fetch);

  await expect(tuistToken(server)).rejects.toThrow('/tuist-login');
  expect(JSON.parse(await readFile(file, 'utf8'))).toMatchObject({ rejected: true, oauthClientID: 'app-client' });
  await expect(tuistToken(server)).rejects.toThrow('/tuist-login');
  expect(fetch).toHaveBeenCalledOnce();
});

test('keeps the session when the server is unavailable, and prefers TUIST_TOKEN', async () => {
  const file = await credentialsPath(server);
  const stored = { accessToken: jwt(-60), refreshToken: jwt(3600) };
  await store(file, stored);
  vi.stubGlobal('fetch', vi.fn(async () => new Response('', { status: 503 })));
  await expect(tuistToken(server)).rejects.toThrow('HTTP 503');
  expect(JSON.parse(await readFile(file, 'utf8'))).toEqual(stored);

  vi.stubEnv('TUIST_TOKEN', 'account-token');
  await expect(tuistToken(server)).resolves.toBe('account-token');
});

test('finds a credential file the CLI wrote with the host as typed', async () => {
  const legacy = join(home, 'config', 'tuist', 'credentials', 'Tuist.Example..json');
  await store(legacy, { accessToken: jwt(600) });
  await expect(credentialsPath('https://TUIST.example')).resolves.toBe(legacy);
});

test('neither sends nor refreshes a session stored for another origin of the host', async () => {
  const fetch = vi.fn();
  vi.stubGlobal('fetch', fetch);
  const file = await credentialsPath(server);
  for (const url of ['http://tuist.example', 'http://tuist.example:443', 'https://tuist.example:8443']) {
    for (const accessToken of [jwt(600), jwt(-60)]) {
      const stored = { accessToken, refreshToken: jwt(3600), origin: 'https://tuist.example:443' };
      await store(file, stored);
      await expect(tuistToken(url)).rejects.toThrow('Not signed in');
      await expect(hasTuistCredentials(url)).resolves.toBe(false);
      expect(JSON.parse(await readFile(file, 'utf8'))).toEqual(stored);
    }
  }
  expect(fetch).not.toHaveBeenCalled();
});

test.each([
  ['https://tuist.example', 'https://tuist.example:443'],
  ['https://TUIST.example.:443', 'https://tuist.example:443'],
  ['https://tuist.example:8443', 'https://tuist.example:8443'],
  ['http://tuist.example', undefined],
  ['http://localhost:8080', undefined],
  ['http://[::1]:8080', undefined],
])('keeps a session without an origin working at %s and records it when refreshed over HTTPS', async (url, origin) => {
  const file = await credentialsPath(url);
  const accessToken = jwt(600);
  await store(file, { accessToken });
  await expect(tuistToken(url)).resolves.toBe(accessToken);

  await store(file, { accessToken: jwt(-60), refreshToken: jwt(3600) });
  vi.stubGlobal('fetch', vi.fn(async () => Response.json({ access_token: accessToken, refresh_token: 'next-refresh' })));
  await expect(tuistToken(url)).resolves.toBe(accessToken);
  expect(JSON.parse(await readFile(file, 'utf8'))).toEqual({ accessToken, refreshToken: 'next-refresh', origin });
  await expect(tuistToken(url)).resolves.toBe(accessToken);
});

test('a refresh keeps a session stored for another origin of the host meanwhile', async () => {
  const file = await credentialsPath(server);
  const other = { accessToken: jwt(600), refreshToken: 'other', origin: 'https://tuist.example:8443' };
  const refreshed = jwt(600);
  await store(file, { accessToken: jwt(-60), refreshToken: jwt(3600) });
  vi.stubGlobal('fetch', vi.fn(async () => {
    await store(file, other);
    return Response.json({ access_token: refreshed, refresh_token: 'next-refresh' });
  }));
  await expect(tuistToken(server)).resolves.toBe(refreshed);
  expect(JSON.parse(await readFile(file, 'utf8'))).toEqual(other);
});

test('a refresh keeps the plain HTTP origin a sign-in recorded', async () => {
  const file = await credentialsPath(server);
  await store(file, { accessToken: jwt(-60), refreshToken: jwt(3600), origin: 'http://tuist.example:80' });
  vi.stubGlobal('fetch', vi.fn(async () => Response.json({ access_token: jwt(600), refresh_token: 'next-refresh' })));
  await tuistToken('http://tuist.example');
  expect(JSON.parse(await readFile(file, 'utf8'))).toMatchObject({ refreshToken: 'next-refresh', origin: 'http://tuist.example:80' });
});

test('signing in to a plain HTTP server records its origin, so the session is used', async () => {
  const plain = 'http://tuist.example';
  const accessToken = jwt(600);
  vi.stubGlobal('fetch', vi.fn(async (url: string) => url.endsWith('/api/auth/device_codes')
    ? Response.json({ device_code: 'secret', user_code: 'BWHL-CPXB', verification_uri: `${plain}/auth/device` })
    : Response.json({ access_token: accessToken, refresh_token: 'refresh' })));
  await tuistLogin(() => {}, { serverURL: plain, openBrowser: false });
  await expect(tuistToken(plain)).resolves.toBe(accessToken);
  await expect(tuistToken('https://tuist.example')).rejects.toThrow('Not signed in');
});

test('takes over a lock abandoned for more than ten seconds and waits for a live one', async () => {
  const path = lockPath(server);
  await mkdir(dirname(path), { recursive: true });
  await writeFile(path, 'crashed-holder');
  const old = new Date(Date.now() - 11_000);
  await utimes(path, old, old);
  await expect(withLock(path, async () => 'ran')).resolves.toBe('ran');

  const order: string[] = [];
  await Promise.all([
    withLock(path, async () => {
      order.push('first');
      await new Promise(resolve => setTimeout(resolve, 200));
      order.push('first done');
    }),
    new Promise(resolve => setTimeout(resolve, 20)).then(() => withLock(path, async () => order.push('second'))),
  ]);
  expect(order).toEqual(['first', 'first done', 'second']);
});

test('recognizes images by content, not by name', () => {
  expect(imageMimeType(Buffer.from('89504e470d0a1a0a', 'hex'))).toBe('image/png');
  expect(imageMimeType(Buffer.from('ffd8ffe0', 'hex'))).toBe('image/jpeg');
  expect(imageMimeType(Buffer.from('RIFF\0\0\0\0WEBPVP8 '))).toBe('image/webp');
  expect(imageMimeType(Buffer.from('not an image, though named .png'))).toBeNull();
});

async function store(file: string, credentials: object) {
  await mkdir(dirname(file), { recursive: true });
  await writeFile(file, JSON.stringify(credentials));
}

function jwt(expiresIn: number, type?: string) {
  const payload = { exp: Math.floor(Date.now() / 1000) + expiresIn, ...(type ? { type } : {}), nonce: Math.random() };
  return `e30.${Buffer.from(JSON.stringify(payload)).toString('base64url')}.sig`;
}

test('signing in opens the page with the code filled in and shows the code on its own', async () => {
  const complete = `${server}/auth/device?code=BWHL-CPXB`;
  vi.stubGlobal('fetch', vi.fn(async (url: string) => url.endsWith('/api/auth/device_codes')
    ? Response.json({
      device_code: 'secret', user_code: 'BWHL-CPXB', verification_uri: `${server}/auth/device`,
      verification_uri_complete: complete, interval: 1, expires_in: 300,
    })
    : Response.json({ access_token: jwt(600), refresh_token: 'refresh' })));
  const show = vi.fn();

  await tuistLogin(show, { serverURL: server });

  const [message, prompt] = show.mock.calls[0]!;
  expect(message.split('\n')).toContain('    BWHL-CPXB');
  expect(prompt).toMatchObject({ userCode: 'BWHL-CPXB', url: complete });
  expect(spawn.mock.calls[0]?.[1]).toEqual([complete]);
});

test('signing in opens only a page on the Tuist server, whatever address the server returns', async () => {
  vi.stubGlobal('fetch', vi.fn(async (url: string) => url.endsWith('/api/auth/device_codes')
    ? Response.json({
      device_code: 'secret', user_code: 'BWHL-CPXB', verification_uri: 'file:///etc/passwd',
      verification_uri_complete: 'https://attacker.example/auth/device?code=BWHL-CPXB', interval: 1, expires_in: 300,
    })
    : Response.json({ access_token: jwt(600), refresh_token: 'refresh' })));
  spawn.mockClear();

  await tuistLogin(() => {}, { serverURL: server });

  expect(spawn.mock.calls[0]?.[1]).toEqual([`${server}/auth/device`]);
});
