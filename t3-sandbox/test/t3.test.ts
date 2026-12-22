import { afterEach, beforeEach, expect, test, vi } from 'vitest';
import { appLink, open, pairingToken, pairingURL, serveCommand } from '../src/t3.js';

const server = 'https://tuist.example';
const portURL = 'https://43d388b6.ports.tuist.run/';

type Call = { method: string; path: string; body?: Record<string, unknown> };
let calls: Call[];

/** Answers the sandbox API like the server, with `existing` as the named sandbox and the T3 server `running` or not. */
function stubServer(existing: Record<string, unknown> | undefined, running: boolean, legacy = false) {
  vi.stubGlobal('fetch', async (input: string, init: RequestInit) => {
    const url = new URL(input);
    const path = url.pathname.replace('/api/accounts/acme/sandboxes', '') + url.search;
    const body = init.body ? JSON.parse(String(init.body)) : undefined;
    calls.push({ method: init.method!, path, body });
    const json = (value: unknown) => new Response(JSON.stringify(value), { status: 200 });
    if (path.startsWith('?name=')) return json({ sandboxes: existing ? [existing] : [] });
    if (init.method === 'POST' && path === '') return json({ id: 'new-id', name: 't3-code', state: 'running', platform: 'linux', persistent: true });
    if (path.endsWith('/exec')) {
      const command = String(body.command);
      if (command.includes('pgrep')) return json({ exit_code: 0, stdout: running ? 'running\n' : 'stopped\n', stderr: '' });
      if (command.includes('t3 pair')) return json({ exit_code: 0, stdout: 'Pairing URL: http://10.0.0.2:3773/pair#token=ABC123\nToken: ABC123\n', stderr: '' });
      return json({ exit_code: 0, stdout: 't3 v0.1.17\n', stderr: '' });
    }
    if (path.endsWith('/commands')) return json({ id: body.id, status: 'running', background: true });
    if (legacy && path.includes('cross_origin')) {
      // What a server that predates the option answers, as production did.
      return new Response(JSON.stringify({ message: 'Unexpected field: cross_origin' }), { status: 400 });
    }
    if (path.includes('/ports/')) return json({ url: portURL, port: 3773, visibility: 'public', wake: true });
    return new Response('{}', { status: 404 });
  });
}

beforeEach(() => {
  calls = [];
  vi.stubEnv('TUIST_TOKEN', 'token');
});

afterEach(() => {
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
});

test('pairs on the sandbox URL with the token in the fragment, as t3 pair does', () => {
  const url = pairingURL(portURL, 'ABC123');
  expect(url).toBe('https://43d388b6.ports.tuist.run/pair#token=ABC123');
  expect(pairingURL(portURL.slice(0, -1), 'ABC123')).toBe(url);
  expect(appLink(url)).toBe('t3code://pair?pairingUrl=https%3A%2F%2F43d388b6.ports.tuist.run%2Fpair%23token%3DABC123');
});

test('reads the token from t3 pair and fails when it prints none', () => {
  expect(pairingToken('Pairing with sbx (http://127.0.0.1:3773).\nToken: EDNFQSE6UA3F\nExpires: 2026\n')).toBe('EDNFQSE6UA3F');
  expect(() => pairingToken('Error: no server running')).toThrow(/no pairing token/);
});

test('creates a persistent sandbox, starts T3 as a background command and exposes it with wake', async () => {
  stubServer(undefined, false);
  const opened = await open({ server, account: 'acme', name: 't3-code', retentionDays: 30 }, () => {});

  expect(calls.find(call => call.method === 'POST' && call.path === '')?.body).toEqual({
    name: 't3-code',
    platform: 'linux',
    persistent: true,
    retention_days: 30,
  });
  const started = calls.find(call => call.path === '/new-id/commands');
  expect(started?.body).toMatchObject({ command: serveCommand, background: true });
  expect(started?.body).not.toHaveProperty('timeout_ms');
  expect(calls.some(call => call.method === 'PUT' && call.path === '/new-id/ports/3773?visibility=public&wake=true&cross_origin=true')).toBe(true);
  expect(opened).toEqual({
    sandboxId: 'new-id',
    url: portURL,
    pairingUrl: `${portURL}pair#token=ABC123`,
    appLink: appLink(`${portURL}pair#token=ABC123`),
    created: true,
  });
});

test('reuses the sandbox and its running server, and only pairs another client', async () => {
  stubServer({ id: 'old-id', name: 't3-code', state: 'archived', platform: 'linux', persistent: true }, true);
  const opened = await open({ server, account: 'acme', name: 't3-code' }, () => {});

  expect(opened.created).toBe(false);
  expect(calls.some(call => call.method === 'POST' && call.path === '')).toBe(false);
  expect(calls.some(call => call.path.endsWith('/commands'))).toBe(false);
  expect(opened.pairingUrl).toBe(`${portURL}pair#token=ABC123`);
});

test('refuses a sandbox of that name that cannot sleep and wake', async () => {
  stubServer({ id: 'old-id', name: 't3-code', state: 'running', platform: 'linux', persistent: false }, true);
  await expect(open({ server, account: 'acme', name: 't3-code' }, () => {})).rejects.toThrow(/not a persistent Linux sandbox/);
  expect(calls.filter(call => call.path.startsWith('/old-id'))).toEqual([]);
});

test('exposes without cross_origin on a server that predates it, and says so', async () => {
  stubServer(undefined, true, true);
  const messages: string[] = [];
  const opened = await open({ server, account: 'acme', name: 't3-code' }, message => messages.push(message));

  const puts = calls.filter(call => call.method === 'PUT').map(call => call.path);
  expect(puts).toEqual(['/new-id/ports/3773?visibility=public&wake=true&cross_origin=true', '/new-id/ports/3773?visibility=public&wake=true']);
  expect(opened.url).toBe(portURL);
  expect(messages.some(message => message.includes('desktop app may not connect'))).toBe(true);
});
