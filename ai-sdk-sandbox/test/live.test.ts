// Live contract tests against a real Tuist server. Needs TUIST_TOKEN (an
// account token with account:sandboxes:write) and TUIST_ACCOUNT_HANDLE.
import { randomBytes, createHash } from 'node:crypto';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import type { HarnessV1NetworkSandboxSession } from '@ai-sdk/harness';
import {
  createTuistNetworkSandboxSession,
  resumeTuistNetworkSandboxSession,
} from '../src/index.js';

const platforms = (process.env.TUIST_TEST_PLATFORMS ?? 'linux,darwin').split(',') as Array<'linux' | 'darwin'>;
const sha = (bytes: Uint8Array) => createHash('sha256').update(bytes).digest('hex');

describe.skipIf(!process.env.TUIST_TOKEN).each(platforms)('%s sandbox', platform => {
  let network: HarnessV1NetworkSandboxSession;

  beforeAll(async () => {
    network = await createTuistNetworkSandboxSession({
      platform,
      lifetimeSeconds: 1800,
      ports: platform === 'darwin' ? [8765] : [],
    });
  }, 120_000);
  afterAll(async () => {
    await network?.destroy();
  }, 60_000);

  it('describes itself and resolves relative paths against the working directory', async () => {
    const sandbox = network.restricted();
    expect(sandbox.description).toContain(platform === 'darwin' ? 'macOS' : 'Linux');
    expect(network.defaultWorkingDirectory).toBe(platform === 'darwin' ? '/Users/runner/work' : '/workspace');
    await sandbox.writeTextFile({ path: 'sub/dir/a.txt', content: 'one\ntwo\nthree\n' });
    const run = await sandbox.run({ command: 'pwd; cat a.txt', workingDirectory: 'sub/dir' });
    expect(run).toEqual({ exitCode: 0, stdout: `${network.defaultWorkingDirectory}/sub/dir\none\ntwo\nthree\n`, stderr: '' });
    expect(await sandbox.readTextFile({ path: `${network.defaultWorkingDirectory}/sub/dir/a.txt`, startLine: 2, endLine: 9 })).toBe('two\nthree\n');
  });

  it('runs commands with env, stderr, exit codes and truncation', async () => {
    const sandbox = network.restricted();
    const run = await sandbox.run({ command: 'echo \"$GREETING\"; echo oops >&2; exit 7', env: { GREETING: "it's \"quoted\"" } });
    expect(run).toEqual({ exitCode: 7, stdout: 'it\'s "quoted"\n', stderr: 'oops\n' });
    const long = await sandbox.run({ command: 'printf "%05000d" 0', maxOutputLength: 10 });
    expect(long).toMatchObject({ stdout: '0000000000', stdoutLength: 5000, stderrLength: 0 });
  });

  it('spawns with stdin and streams output', async () => {
    const sandbox = network.restricted();
    const process = await sandbox.spawn({ command: 'tr a-z A-Z', stdin: true });
    const writer = process.stdin.getWriter();
    await writer.write(new TextEncoder().encode('hello '));
    await writer.write(new TextEncoder().encode('world'));
    await writer.close();
    const [{ exitCode }, out] = await Promise.all([process.wait(), new Response(process.stdout).text()]);
    expect({ exitCode, out }).toEqual({ exitCode: 0, out: 'HELLO WORLD' });
  });

  it('kills a process on abort', async () => {
    const sandbox = network.restricted();
    const controller = new AbortController();
    const started = Date.now();
    const process = await sandbox.spawn({ command: 'sleep 120', abortSignal: controller.signal });
    setTimeout(() => controller.abort(new Error('stop')), 1000);
    await expect(process.wait()).rejects.toThrow('stop');
    expect(Date.now() - started).toBeLessThan(15_000);
    const killed = await sandbox.spawn({ command: 'sleep 120' });
    await killed.kill();
    expect((await killed.wait()).exitCode).toBe(143);
  });

  it('writes and reads binary files inline and through object storage', async () => {
    const sandbox = network.restricted();
    for (const size of [0, 1000, 70_000, 3_000_000]) {
      const bytes = new Uint8Array(randomBytes(size));
      await sandbox.writeBinaryFile({ path: `bin/${size}.bin`, content: bytes });
      const check = await sandbox.run({ command: `wc -c < bin/${size}.bin | tr -d ' '` });
      expect(check.stdout.trim()).toBe(String(size));
      const read = await sandbox.readBinaryFile({ path: `bin/${size}.bin` });
      expect(sha(read!)).toBe(sha(bytes));
    }
    const streamed = await sandbox.readFile({ path: 'bin/1000.bin' });
    expect((await new Response(streamed).arrayBuffer()).byteLength).toBe(1000);
  }, 120_000);

  it('stats, lists and deletes, including odd names and missing paths', async () => {
    const sandbox = network.restricted();
    const odd = "-we ird\nname 'x'";
    await sandbox.writeTextFile({ path: `list/${odd}`, content: 'abc' });
    await sandbox.run({ command: 'mkdir -p list/d && ln -sf missing list/link' });
    expect(await sandbox.stat({ path: `list/${odd}` })).toEqual({ type: 'file', size: 3 });
    expect((await sandbox.stat({ path: 'list' }))?.type).toBe('directory');
    expect(await sandbox.stat({ path: 'nope' })).toBeNull();
    const entries = await sandbox.listDirectory({ path: 'list' });
    expect(entries?.sort((a, b) => a.name.localeCompare(b.name))).toEqual(
      [
        { name: odd, type: 'file' },
        { name: 'd', type: 'directory' },
        { name: 'link', type: 'symlink' },
      ].sort((a, b) => a.name.localeCompare(b.name)),
    );
    expect(await sandbox.listDirectory({ path: 'nope' })).toBeNull();
    await expect(sandbox.listDirectory({ path: `list/${odd}` })).rejects.toThrow();
    expect(await sandbox.readTextFile({ path: 'nope' })).toBeNull();
    await expect(sandbox.readTextFile({ path: 'list' })).rejects.toThrow('directory');
    await expect(sandbox.writeTextFile({ path: 'list', content: 'x' })).rejects.toThrow('directory');
    expect(await sandbox.deleteFile({ path: 'list/link' })).toBe(true);
    expect(await sandbox.deleteFile({ path: `list/${odd}` })).toBe(true);
    expect(await sandbox.deleteFile({ path: `list/${odd}` })).toBe(false);
    await expect(sandbox.deleteFile({ path: 'list/d' })).rejects.toThrow('directory');
  });

  it.runIf(platform === 'darwin')('resolves a port endpoint that reaches a server in the sandbox', async () => {
    const sandbox = network.restricted();
    await sandbox.writeTextFile({ path: 'www/index.html', content: 'served from the Mac' });
    const server = await sandbox.spawn({ command: 'cd www && exec python3 -m http.server 8765 --bind 127.0.0.1' });
    try {
      const { url } = await network.getPortEndpoint({ port: 8765 });
      let body = '';
      for (let attempt = 0; attempt < 20 && body === ''; attempt++) {
        body = await fetch(url).then(r => (r.ok ? r.text() : ''), () => '');
        if (body === '') await new Promise(r => setTimeout(r, 500));
      }
      expect(body).toBe('served from the Mac');
    } finally {
      await server.kill();
    }
    await expect(network.getPortEndpoint({ port: 1 })).rejects.toThrow('not declared');
  }, 60_000);

  it.runIf(platform === 'linux')('reports ports as unsupported on Linux', async () => {
    expect(network.ports).toEqual([]);
    expect(network.setPorts).toBeUndefined();
    await expect(network.getPortEndpoint({ port: 3000 })).rejects.toThrow('do not forward ports');
  });

  it('stops idempotently and resumes with files kept', async () => {
    await network.restricted().writeTextFile({ path: 'persist.txt', content: 'kept' });
    await network.stop();
    await network.stop();
    const resumed = await resumeTuistNetworkSandboxSession({ sandboxId: network.id });
    expect(resumed.id).toBe(network.id);
    expect(await resumed.restricted().readTextFile({ path: 'persist.txt' })).toBe('kept');
  }, 180_000);
});
