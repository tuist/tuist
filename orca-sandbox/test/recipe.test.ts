import { spawn } from 'node:child_process';
import { mkdir, mkdtemp, readdir, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, beforeEach, expect, test, vi } from 'vitest';
import { closeProxies } from '../src/proxy.js';
import { cloneURL, githubRepository, gitToken, projectRoot, stateDirectory, suspend } from '../src/recipe.js';

let state: string;

beforeEach(async () => {
  state = await mkdtemp(join(tmpdir(), 'tuist-orca-sandbox-'));
  vi.stubEnv('XDG_STATE_HOME', state);
  vi.stubEnv('TUIST_TOKEN', 'token');
});

afterEach(async () => {
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
  await rm(state, { recursive: true, force: true });
});

test('clones GitHub over HTTPS, since the guest has no SSH key for it', () => {
  expect(cloneURL('git@github.com:tuist/tuist.git')).toBe('https://github.com/tuist/tuist.git');
  expect(cloneURL('ssh://git@github.com/tuist/tuist')).toBe('https://github.com/tuist/tuist.git');
  expect(cloneURL('git@gitlab.com:tuist/tuist.git')).toBe('git@gitlab.com:tuist/tuist.git');
});

test('names only github.com repositories for prebuilds', () => {
  expect(githubRepository('git@github.com:tuist/tuist.git')).toBe('tuist/tuist');
  expect(githubRepository('https://github.com/tuist/tuist/')).toBe('tuist/tuist');
  expect(githubRepository('https://github.com/tuist/tuist/tree/main')).toBeUndefined();
  expect(githubRepository('https://gitlab.com/tuist/tuist.git')).toBeUndefined();
});

test('puts the clone under ~/work by repository name', () => {
  expect(projectRoot('https://github.com/tuist/tuist.git', '/home/me/checkout')).toBe('/Users/runner/work/tuist');
  expect(() => projectRoot('https://example.com/a b', '/x')).toThrow();
});

test('refuses instance IDs that leave the state directory', () => {
  expect(stateDirectory('orca-1')).toBe(join(state, 'tuist-orca-sandbox', 'orca-1'));
  expect(() => stateDirectory('../escape')).toThrow();
});

test('closes only the proxies of the given sandbox', async () => {
  const proxyFor = async (sandboxId: string) => {
    const child = spawn(process.execPath, ['-e', 'setInterval(() => {}, 1000)', 'proxy', sandboxId]);
    const directory = join(state, 'tuist-orca-sandbox', 'proxies', sandboxId);
    await mkdir(directory, { recursive: true });
    await writeFile(join(directory, String(child.pid)), '');
    return child;
  };
  const mine = await proxyFor('sandbox-a');
  const other = await proxyFor('sandbox-b');
  const exited = new Promise(resolve => mine.on('exit', (_code, signal) => resolve(signal)));

  expect(await closeProxies('sandbox-a')).toBe(true);
  expect(await exited).toBe('SIGTERM');
  expect(other.exitCode).toBeNull();
  expect(other.signalCode).toBeNull();
  expect(await readdir(join(state, 'tuist-orca-sandbox', 'proxies'))).toEqual(['sandbox-b']);
  other.kill();
});

test('suspend retries the pause while Tuist reports the tunnel still open', async () => {
  const responses = [
    new Response(JSON.stringify({ code: 'sandbox_busy', message: 'busy' }), { status: 409 }),
    new Response(JSON.stringify({ id: 'sandbox-a', state: 'paused' }), { status: 200 }),
  ];
  const fetch = vi.fn(async () => responses.shift()!);
  vi.stubGlobal('fetch', fetch);

  await suspend(
    { server: 'https://tuist.example', account: 'acme' },
    { recipeResult: { userData: { sandboxId: 'sandbox-a', server: 'https://tuist.example', account: 'acme' } } },
  );

  expect(fetch).toHaveBeenCalledTimes(2);
  expect(fetch.mock.calls[1]).toEqual([
    'https://tuist.example/api/accounts/acme/sandboxes/sandbox-a/pause',
    expect.objectContaining({ method: 'POST' }),
  ]);
});

test('leaves alone a process that reuses a stale proxy PID', async () => {
  const unrelated = spawn(process.execPath, ['-e', 'setInterval(() => {}, 1000)']);
  const directory = join(state, 'tuist-orca-sandbox', 'proxies', 'sandbox-a');
  await mkdir(directory, { recursive: true });
  await writeFile(join(directory, String(unrelated.pid)), '');

  expect(await closeProxies('sandbox-a')).toBe(false);
  expect(unrelated.exitCode).toBeNull();
  expect(unrelated.signalCode).toBeNull();
  unrelated.kill();
});

test('offers a GitHub token only to github.com remotes', async () => {
  vi.stubEnv('GH_TOKEN', 'ghu_secret');
  expect(await gitToken('git@github.com:tuist/tuist.git')).toBe('ghu_secret');
  expect(await gitToken('https://gitlab.com/tuist/tuist.git')).toBeUndefined();
  expect(await gitToken('https://github.com.evil.example/tuist/tuist.git')).toBeUndefined();
});
