// Live checks against a real Tuist server, on Linux and macOS sandboxes.
// Needs TUIST_TOKEN (account:sandboxes:write) and TUIST_ACCOUNT_HANDLE, and
// optionally TUIST_URL. TUIST_SANDBOX_IDS=<linux id>,<darwin id> reuses
// running sandboxes instead of creating and deleting new ones.
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { TuistSandbox } from '../src/index.js';

const reuse = (process.env.TUIST_SANDBOX_IDS ?? '').split(',').filter(Boolean);

describe.skipIf(!process.env.TUIST_TOKEN).each([
  ['linux', reuse[0]],
  ['darwin', reuse[1]],
] as const)('%s', (platform, existing) => {
  let sandbox: TuistSandbox;
  const root = `/tmp/deepagents-js-${process.pid}`;

  beforeAll(async () => {
    sandbox = existing
      ? await TuistSandbox.connect(existing)
      : await TuistSandbox.create({ platform, lifetimeSeconds: 1800 });
    await sandbox.execute(`rm -rf ${root}`);
  });
  afterAll(async () => {
    if (sandbox && !existing) await sandbox.kill();
  });

  it('runs commands with combined output, exit codes and timeouts', async () => {
    expect(await sandbox.execute('echo out; echo err >&2; exit 3')).toEqual({
      output: 'out\nerr\n',
      exitCode: 3,
      truncated: false,
    });
    expect((await sandbox.execute('sleep 30', { timeout: 2 })).exitCode).toBe(124);
    // Longer than the 10 s the start request waits, so the rest streams.
    const streamed = await sandbox.execute('for i in 1 2 3; do echo $i; sleep 6; done');
    expect(streamed.output.split(/\s+/).filter(Boolean)).toEqual(['1', '2', '3']);
    // Over the 128 KiB a single environment string holds.
    const big = Array.from({ length: 2000 }, () => `: ${'x'.repeat(100)}`).join('\n');
    expect(await sandbox.execute(`${big}\necho done; exit 7`)).toMatchObject({ output: 'done\n', exitCode: 7 });
  });

  it('round-trips binary files and reports missing ones', async () => {
    const payload = new Uint8Array(1024 * 1024).map((_, i) => i % 256);
    const up = await sandbox.uploadFiles([[`${root}/nested/blob.bin`, payload], ['relative', payload]]);
    expect(up.map(r => r.error)).toEqual([null, 'invalid_path']);
    const down = await sandbox.downloadFiles([`${root}/nested/blob.bin`, `${root}/missing`, root]);
    expect(down[0]!.content).toEqual(payload);
    expect(down.slice(1).map(r => r.error)).toEqual(['file_not_found', 'is_directory']);
  });

  it('serves the Deep Agents file tools', async () => {
    expect((await sandbox.write(`${root}/src/app.py`, "def main():\n    return 'hello'\n")).error).toBeUndefined();
    await sandbox.write(`${root}/src/b.txt`, 'hello\n');
    const read = await sandbox.read(`${root}/src/app.py`, 1, 1);
    expect(read.error).toBeUndefined();
    expect(JSON.stringify(read)).toContain("return 'hello'");
    expect((await sandbox.edit(`${root}/src/app.py`, "'hello'", "'bye'")).occurrences).toBe(1);
    const ls = await sandbox.ls(`${root}/src`);
    expect(ls.files?.map(f => f.path).sort()).toEqual([`${root}/src/app.py`, `${root}/src/b.txt`]);
    const grep = await sandbox.grep('bye', root);
    expect(grep.matches?.map(m => [m.path, m.line])).toEqual([[`${root}/src/app.py`, 2]]);
    const glob = await sandbox.glob('**/*.py', root);
    // JS Deep Agents reports glob matches relative to the search root.
    expect(glob.files?.map(f => f.path)).toEqual(['src/app.py']);
  });

  it("keeps Deep Agents' artifact paths writable", async () => {
    // Evicted tool results go here; macOS's `/` is read-only.
    const path = `/large_tool_results/js-${process.pid}.txt`;
    expect((await sandbox.write(path, 'line1\nline2\n')).error).toBeUndefined();
    expect(JSON.stringify(await sandbox.read(path))).toContain('line2');
    expect((await sandbox.grep('line2', '/large_tool_results')).matches?.length).toBeGreaterThan(0);
  });
});
