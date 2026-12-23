import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { afterEach, beforeEach, expect, test, vi } from 'vitest';
import { credentialsPath, tuistToken } from '../src/auth.js';

// `src/auth.ts` is a copy of `pi-sandbox/src/auth.ts`, whose tests cover the rest of its behavior.
const server = 'https://tuist.example';
let home: string;

beforeEach(async () => {
  home = await mkdtemp(join(tmpdir(), 'tuist-opencode-auth-'));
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

test('a refresh records the origin, and other origins of the host never get the session', async () => {
  const file = await credentialsPath(server);
  await mkdir(dirname(file), { recursive: true });
  await writeFile(file, JSON.stringify({ accessToken: jwt(-60), refreshToken: jwt(3600) }));
  const accessToken = jwt(600);
  const fetch = vi.fn(async () => Response.json({ access_token: accessToken, refresh_token: 'next-refresh' }));
  vi.stubGlobal('fetch', fetch);

  await expect(tuistToken(server)).resolves.toBe(accessToken);
  expect(JSON.parse(await readFile(file, 'utf8')))
    .toEqual({ accessToken, refreshToken: 'next-refresh', origin: 'https://tuist.example:443' });
  await expect(tuistToken('http://tuist.example')).rejects.toThrow('Not signed in');
  await expect(tuistToken('https://tuist.example:8443')).rejects.toThrow('Not signed in');
  await expect(tuistToken(server)).resolves.toBe(accessToken);
});

function jwt(expiresIn: number) {
  const payload = { exp: Math.floor(Date.now() / 1000) + expiresIn };
  return `e30.${Buffer.from(JSON.stringify(payload)).toString('base64url')}.sig`;
}
