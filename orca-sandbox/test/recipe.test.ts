import { execFileSync, spawn } from 'node:child_process';
import { mkdir, mkdtemp, readdir, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, beforeEach, expect, test, vi } from 'vitest';
import { closeProxies } from '../src/proxy.js';
import { cloneURL, create, githubRepository, gitToken, projectRoot, stateDirectory, suspend } from '../src/recipe.js';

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

// Creates a workspace against a fake Tuist, then runs every command it sent in a scratch guest
// home with a git that records its calls and the GitHub header it was configured with.
async function createWorkspace(creatorOnlyAccess: boolean) {
  vi.stubEnv('ORCA_VM_INSTANCE_ID', 'orca-1');
  vi.stubEnv('ORCA_REPO_URL', 'git@github.com:acme/app.git');
  vi.stubEnv('GH_TOKEN', 'gho_user_token');
  vi.stubEnv('HOME', state);
  const sent: { command: string; env: Record<string, string> }[] = [];
  vi.stubGlobal(
    'fetch',
    vi.fn(async (url: string, init?: RequestInit) => {
      const json = (value: unknown) => new Response(JSON.stringify(value), { status: 200 });
      if (url.endsWith('/sandboxes') && init?.method === 'POST') return json({ id: 'sandbox-a', state: 'running' });
      if (url.endsWith('/settings')) return json({ creator_only_access: creatorOnlyAccess });
      if (url.endsWith('/exec')) return json({ exit_code: 0, stdout: 'ssh-ed25519 AAAAkey\n', stderr: '' });
      if (url.endsWith('/commands')) {
        sent.push(JSON.parse(init!.body as string));
        return json({ id: `command-${sent.length}` });
      }
      if (url.includes('/logs')) return new Response(`${JSON.stringify({ type: 'exit', exit_code: 0 })}\n`);
      return json({});
    }),
  );

  await create({ server: 'https://tuist.example', account: 'acme' });

  const guest = join(state, 'guest');
  await mkdir(join(guest, 'bin'), { recursive: true });
  await writeFile(
    join(guest, 'bin', 'git'),
    '#!/bin/sh\nprintf "%s %s\\n" "$*" "$(env | grep ^GIT_CONFIG_VALUE_0= | cut -d" " -f3)" >> "$HOME/git.log"\n',
    { mode: 0o755 },
  );
  await writeFile(join(guest, 'bin', 'serve-sim'), '', { mode: 0o755 });
  for (const { command, env } of sent) {
    execFileSync('bash', ['-c', command], {
      env: { ...env, ROOT: join(guest, 'work', 'app'), HOME: guest, PATH: `${join(guest, 'bin')}:/usr/bin:/bin` },
    });
  }
  const files = await readdir(guest, { recursive: true });
  const stored = await Promise.all(
    files.filter(file => !file.startsWith('bin') && file !== 'git.log').map(file => readFile(join(guest, file), 'utf8').catch(() => '')),
  );
  return { gitCalls: await readFile(join(guest, 'git.log'), 'utf8'), stored: stored.join('\n') };
}

test('clones with the GitHub token without storing it where other members reach', async () => {
  const { gitCalls, stored } = await createWorkspace(false);

  const header = Buffer.from('x-access-token:gho_user_token').toString('base64');
  expect(gitCalls).toContain(`clone --quiet -- https://github.com/acme/app.git ${join(state, 'guest', 'work', 'app')} ${header}`);
  expect(stored).not.toContain('gho_user_token');
  expect(stored).not.toContain(header);
});

test('stores the GitHub token for pushes when only the creator reaches inside', async () => {
  const { stored } = await createWorkspace(true);

  expect(stored).toContain('https://x-access-token:gho_user_token@github.com');
});

test('offers a GitHub token only to github.com remotes', async () => {
  vi.stubEnv('GH_TOKEN', 'ghu_secret');
  expect(await gitToken('git@github.com:tuist/tuist.git')).toBe('ghu_secret');
  expect(await gitToken('https://gitlab.com/tuist/tuist.git')).toBeUndefined();
  expect(await gitToken('https://github.com.evil.example/tuist/tuist.git')).toBeUndefined();
});
