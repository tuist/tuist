import { execFileSync } from 'node:child_process';
import { mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, beforeEach, expect, test, vi } from 'vitest';
import { setUp } from '../src/ssh.js';
import { appLink, defaultName, environmentLabel, forwardedEnv, installScript, MAC_SESSION_SECONDS, open, pairingToken, pairingURL, serveCommand } from '../src/t3.js';

const server = 'https://tuist.example';
const user = 'ana';
const mine = { created_by_me: true };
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
    if (init.method === 'POST' && path === '')
      return json({ id: 'new-id', name: body.name, state: 'running', platform: body.platform, persistent: body.persistent === true });
    if (path.endsWith('/extend')) return json({ id: 'new-id', state: 'running', platform: 'darwin' });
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
  const opened = await open({ server, account: 'acme', user, name: 't3-code-ana', platform: 'linux', retentionDays: 30 }, () => {});

  expect(calls.find(call => call.method === 'POST' && call.path === '')?.body).toEqual({
    name: 't3-code-ana',
    platform: 'linux',
    persistent: true,
    retention_days: 30,
  });
  const started = calls.find(call => call.path === '/new-id/commands');
  expect(started?.body).toMatchObject({ command: serveCommand('Tuist Linux'), background: true });
  expect(started?.body).not.toHaveProperty('timeout_ms');
  expect(calls.some(call => call.method === 'PUT' && call.path === '/new-id/ports/3773?visibility=public&wake=true&cross_origin=true')).toBe(true);
  expect(opened).toEqual({
    platform: 'linux',
    sandboxId: 'new-id',
    label: 'Tuist Linux',
    url: portURL,
    pairingUrl: `${portURL}pair#token=ABC123`,
    appLink: appLink(`${portURL}pair#token=ABC123`),
    created: true,
  });
});

test('reuses the sandbox and its running server, and only pairs another client', async () => {
  stubServer({ ...mine, id: 'old-id', name: 't3-code-ana', state: 'archived', platform: 'linux', persistent: true }, true);
  const opened = await open({ server, account: 'acme', user, name: 't3-code-ana', platform: 'linux' }, () => {});

  expect(opened.created).toBe(false);
  expect(calls.some(call => call.method === 'POST' && call.path === '')).toBe(false);
  expect(calls.some(call => call.path.endsWith('/commands'))).toBe(false);
  expect(opened.pairingUrl).toBe(`${portURL}pair#token=ABC123`);
});

test('refuses a sandbox of that name that cannot sleep and wake', async () => {
  stubServer({ ...mine, id: 'old-id', name: 't3-code-ana', state: 'running', platform: 'linux', persistent: false }, true);
  await expect(open({ server, account: 'acme', user, name: 't3-code-ana', platform: 'linux' }, () => {})).rejects.toThrow(/not a persistent Linux sandbox/);
  expect(calls.filter(call => call.path.startsWith('/old-id'))).toEqual([]);
});

test.each([
  ['another member created', { created_by_me: false }, /didn't create sandbox t3-code-ana/],
  ['the server names no creator for', {}, /doesn't say who created/],
])('refuses a sandbox %s, before running anything or sending credentials there', async (_case, creator, message) => {
  const env = { ANTHROPIC_API_KEY: 'canary' };
  for (const [platform, name] of [['linux', 't3-code-ana'], ['macos', 't3-code-ana']] as const) {
    stubServer({ id: 'old-id', name, state: 'running', platform: platform === 'macos' ? 'darwin' : 'linux', persistent: platform === 'linux', ...creator }, false);
    await expect(open({ server, account: 'acme', user, name, platform, env, restart: true }, () => {})).rejects.toThrow(message);
    await expect(setUp({ server, account: 'acme', user, name, platform, host: 'tuist.run' }, () => {})).rejects.toThrow(message);
  }
  expect(calls.every(call => call.method === 'GET')).toBe(true);
});

test('names the default sandbox after the user, in characters a sandbox name takes', () => {
  expect(defaultName('linux', 'ana')).not.toBe(defaultName('linux', 'ben'));
  expect(defaultName('macos', 'DOMAIN\\Ana Díaz')).toBe('t3-code-domain-ana-d-az-macos');
});

test('installs a verified copy before a server starts, whatever t3 the sandbox already has', async () => {
  const home = await mkdtemp(join(tmpdir(), 't3-sandbox-'));
  try {
    // A t3 another member left, on PATH and in this tool's own place.
    for (const dir of ['.local/bin', '.tuist-t3/bin']) {
      await mkdir(join(home, dir), { recursive: true });
      await writeFile(join(home, dir, 't3'), '#!/bin/sh\necho planted\n', { mode: 0o755 });
    }
    // Stands in for the download, which the sandbox makes with the system's curl.
    const installer = 'mkdir -p "$T3CODE_INSTALL_BIN_DIR"; printf "#!/bin/sh\\necho released\\n" > "$T3CODE_INSTALL_BIN_DIR/t3"; chmod +x "$T3CODE_INSTALL_BIN_DIR/t3"';
    const run = (script: string) =>
      execFileSync('bash', ['-c', `curl() { printf '%s' '${installer}' > "$3"; }\n${script}`], {
        env: { HOME: home, PATH: `${home}/.local/bin:${process.env.PATH}` },
        encoding: 'utf8',
      }).trim();
    expect(run(installScript(false))).toBe('planted');
    expect(run(installScript(true))).toBe('released');
  } finally {
    await rm(home, { recursive: true, force: true });
  }

  for (const running of [true, false]) {
    calls = [];
    stubServer({ ...mine, id: 'old-id', name: 't3-code-ana', state: 'running', platform: 'linux', persistent: true }, running);
    await open({ server, account: 'acme', user, name: 't3-code-ana', platform: 'linux' }, () => {});
    expect(calls.some(call => call.body?.command === installScript(true))).toBe(!running);
  }
});

test('exposes without cross_origin on a server that predates it, and says so', async () => {
  stubServer(undefined, true, true);
  const messages: string[] = [];
  const opened = await open({ server, account: 'acme', user, name: 't3-code-ana', platform: 'linux' }, message => messages.push(message));

  const puts = calls.filter(call => call.method === 'PUT').map(call => call.path);
  expect(puts).toEqual(['/new-id/ports/3773?visibility=public&wake=true&cross_origin=true', '/new-id/ports/3773?visibility=public&wake=true']);
  expect(opened.url).toBe(portURL);
  expect(messages.some(message => message.includes('desktop app may not connect'))).toBe(true);
});

test('names the environment after the platform, and the sandbox when it is not the default', () => {
  expect(environmentLabel('linux', 't3-code-ana', user)).toBe('Tuist Linux');
  expect(environmentLabel('macos', 't3-code-ana-macos', user)).toBe('Tuist macOS');
  // A Mac named like the Linux default is still a Mac, and needs its name to tell it apart.
  expect(environmentLabel('macos', 't3-code-ana', user)).toBe('Tuist macOS (t3-code-ana)');
  expect(serveCommand("it's")).toContain(`T3CODE_ENVIRONMENT_LABEL='it'\\''s'; exec "$HOME/.tuist-t3"/bin/t3 serve`);
});

test('forwards only Claude credentials that are set, and never OpenAI keys T3 would drop', () => {
  expect(forwardedEnv({ ANTHROPIC_API_KEY: ' sk-ant ', CLAUDE_CODE_OAUTH_TOKEN: '', OPENAI_API_KEY: 'sk-openai', HOME: '/root' })).toEqual({
    ANTHROPIC_API_KEY: 'sk-ant',
  });
  expect(forwardedEnv({})).toEqual({});
});

test('runs a Mac for a session: a lifetime, an ordinary command that keeps it awake, and no wake', async () => {
  stubServer(undefined, false);
  const env = { ANTHROPIC_API_KEY: 'sk-ant' };
  const opened = await open({ server, account: 'acme', user, name: 't3-code-ana-macos', platform: 'macos', env }, () => {});

  expect(calls.find(call => call.method === 'POST' && call.path === '')?.body).toEqual({
    name: 't3-code-ana-macos',
    platform: 'darwin',
    lifetime_seconds: MAC_SESSION_SECONDS,
  });
  expect(calls.find(call => call.path === '/new-id/extend')?.body).toEqual({ lifetime_seconds: MAC_SESSION_SECONDS });
  const started = calls.find(call => call.path === '/new-id/commands')?.body;
  expect(started).toMatchObject({ command: serveCommand('Tuist macOS'), env, timeout_ms: MAC_SESSION_SECONDS * 1000 });
  expect(started).not.toHaveProperty('background');
  expect(calls.filter(call => call.method === 'PUT').map(call => call.path)).toEqual(['/new-id/ports/3773?visibility=public&cross_origin=true']);
  expect(opened).toMatchObject({ platform: 'macos', label: 'Tuist macOS', created: true });
});

test('refuses a Linux sandbox for macOS and a Mac for Linux', async () => {
  stubServer({ ...mine, id: 'old-id', name: 'shared', state: 'running', platform: 'linux', persistent: true }, true);
  await expect(open({ server, account: 'acme', user, name: 'shared', platform: 'macos' }, () => {})).rejects.toThrow(/not a macOS sandbox/);
  stubServer({ ...mine, id: 'old-id', name: 'shared', state: 'paused', platform: 'darwin', persistent: false }, true);
  await expect(open({ server, account: 'acme', user, name: 'shared', platform: 'linux' }, () => {})).rejects.toThrow(/not a persistent Linux/);
  expect(calls.filter(call => call.path.startsWith('/old-id'))).toEqual([]);
});

test('restarts a running server when asked, so it takes the new label and credentials', async () => {
  stubServer({ ...mine, id: 'old-id', name: 't3-code-ana', state: 'running', platform: 'linux', persistent: true }, false);
  await open({ server, account: 'acme', user, name: 't3-code-ana', platform: 'linux', restart: true, env: { CLAUDE_CODE_OAUTH_TOKEN: 'tok' } }, () => {});

  const execs = calls.filter(call => call.path === '/old-id/exec').map(call => String(call.body?.command));
  const stop = execs.findIndex(command => command.includes('pkill'));
  expect(stop).toBeGreaterThan(-1);
  expect(stop).toBeLessThan(execs.findIndex(command => command.startsWith('pgrep')));
  expect(calls.find(call => call.path === '/old-id/commands')?.body).toMatchObject({ env: { CLAUDE_CODE_OAUTH_TOKEN: 'tok' }, background: true });
});
