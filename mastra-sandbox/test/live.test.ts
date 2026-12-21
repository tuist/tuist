/**
 * Tuist-specific behavior against a real Tuist sandbox, beyond Mastra's shared
 * conformance suites: large and binary files, background processes with stdin,
 * cwd and env, kill, macOS port forwarding, and stop/resume persistence.
 *
 * Needs TUIST_TOKEN (account:sandboxes:write) and TUIST_ACCOUNT_HANDLE.
 * TUIST_PLATFORM picks `linux` (default) or `darwin`.
 */
import { randomBytes } from 'node:crypto';

import { afterAll, beforeAll, describe, expect, it } from 'vitest';

import { TuistSandbox } from '../src/index.js';

const hasCredentials = !!(process.env.TUIST_TOKEN && process.env.TUIST_ACCOUNT_HANDLE);
const platform = (process.env.TUIST_PLATFORM ?? 'linux') as 'linux' | 'darwin';

describe.skipIf(!hasCredentials)(`TuistSandbox live (${platform})`, () => {
  let sandbox: TuistSandbox;
  let dir: string;

  beforeAll(async () => {
    sandbox = new TuistSandbox({ platform, capacityWaitMs: 5 * 60_000, lifetimeSeconds: 3600 });
    await sandbox._start();
    dir = `${sandbox.workingDirectory}/mastra-live-${Date.now()}`;
    await sandbox.filesystem.mkdir(dir, { recursive: true });
  }, 15 * 60_000);

  afterAll(async () => {
    await sandbox?._destroy().catch(() => {});
  }, 120_000);

  it('round-trips a 3 MiB binary file and a UTF-8 text file', async () => {
    const binary = randomBytes(3 * 1024 * 1024);
    await sandbox.filesystem.writeFile(`${dir}/blob.bin`, binary);
    const read = await sandbox.filesystem.readFile(`${dir}/blob.bin`);
    expect(Buffer.compare(Buffer.from(read as Buffer), binary)).toBe(0);

    const text = 'héllo wörld ✓\n'.repeat(10_000);
    await sandbox.filesystem.writeFile(`${dir}/nested/deep/text.txt`, text, { recursive: true });
    expect(await sandbox.filesystem.readFile(`${dir}/nested/deep/text.txt`, { encoding: 'utf-8' })).toBe(text);

    const sum = await sandbox.executeCommand!(`(sha256sum ${dir}/blob.bin 2>/dev/null || shasum -a 256 ${dir}/blob.bin) | cut -d' ' -f1`);
    expect(sum.stdout.trim()).toBe((await import('node:crypto')).createHash('sha256').update(binary).digest('hex'));
  }, 120_000);

  it('runs a background process with cwd, env and stdin', async () => {
    const handle = await sandbox.processes.spawn('while read line; do echo "$GREETING:$line:$(pwd)"; done; echo done', {
      cwd: dir,
      env: { GREETING: 'hi' },
    });
    await handle.sendStdin('one\n');
    await handle.sendStdin('two\n');
    await handle.closeStdin();
    const result = await handle.wait();
    expect(result.exitCode).toBe(0);
    expect(handle.stdout).toBe(`hi:one:${dir}\nhi:two:${dir}\ndone\n`);
  }, 120_000);

  it('exits a process that stops reading stdin without closing it', async () => {
    const handle = await sandbox.processes.spawn('head -1');
    await handle.sendStdin('first\nsecond\n');
    const result = await handle.wait();
    expect(result.exitCode).toBe(0);
    expect(handle.stdout).toBe('first\n');
  }, 120_000);

  it('lists, finds and kills a long-running process', async () => {
    // Models pass `timeout: 0` for servers; it must mean no timeout.
    const handle = await sandbox.processes.spawn('echo started; sleep 600', { timeout: 0 });
    await expect.poll(() => handle.stdout, { timeout: 30_000 }).toContain('started');
    await new Promise(resolve => setTimeout(resolve, 2_000));
    const listed = await sandbox.processes.list();
    expect(listed.find(p => p.pid === handle.pid)?.running).toBe(true);
    expect(await sandbox.processes.get(handle.pid)).toBeDefined();
    expect(await handle.kill()).toBe(true);
    const result = await handle.wait();
    expect(result.exitCode).not.toBe(0);
  }, 120_000);

  it.skipIf(platform !== 'darwin')(
    'forwards a sandbox port to loopback',
    async () => {
      const server = await sandbox.processes.spawn(
        `python3 -c "import http.server as h; h.HTTPServer(('127.0.0.1', 8765), type('H', (h.BaseHTTPRequestHandler,), {'do_GET': lambda s: (s.send_response(200), s.end_headers(), s.wfile.write(b'pong'))})).serve_forever()"`,
      );
      try {
        const url = await sandbox.forwardPort(8765);
        await expect
          .poll(async () => (await fetch(`${url}/`).then(r => r.text()).catch(() => '')), { timeout: 30_000 })
          .toBe('pong');
        const portUrl = await sandbox.networking!.getPortUrl!(8765);
        expect(portUrl).toMatch(/^https:\/\//);
      } finally {
        await server.kill();
      }
    },
    120_000,
  );

  it(
    'keeps files across stop and resume',
    async () => {
      await sandbox.filesystem.writeFile(`${dir}/persist.txt`, 'kept');
      await sandbox._stop();
      expect(sandbox.status).toBe('stopped');
      await sandbox._start();
      expect(sandbox.status).toBe('running');
      expect(await sandbox.filesystem.readFile(`${dir}/persist.txt`, { encoding: 'utf-8' })).toBe('kept');
    },
    10 * 60_000,
  );
});
