// Live tests against a real Tuist server: they call the sandbox tools through
// an MCP client, the way the Claude Agent SDK does. Needs TUIST_TOKEN (an
// account token with account:sandboxes:write) and TUIST_ACCOUNT_HANDLE.
// TUIST_SANDBOX_ID runs them in an existing sandbox (one platform) and keeps it.
import { Client } from '@modelcontextprotocol/sdk/client/index.js';
import { InMemoryTransport } from '@modelcontextprotocol/sdk/inMemory.js';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { createTuistSandbox, resumeTuistSandbox, type TuistSandbox } from '../src/index.js';

const platforms = (process.env.TUIST_TEST_PLATFORMS ?? 'linux,darwin').split(',') as Array<'linux' | 'darwin'>;
// A 1x1 red PNG.
const PNG = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg==';

type Result = { content: Array<{ type: string; text?: string; data?: string; mimeType?: string }>; isError?: boolean };

describe.skipIf(!process.env.TUIST_TOKEN).each(platforms)('%s sandbox', platform => {
  let sandbox: TuistSandbox;
  let client: Client;
  const call = async (name: string, args: Record<string, unknown>) =>
    (await client.callTool({ name, arguments: args })) as Result;
  const output = (result: Result) => result.content.map(part => part.text ?? '').join('');

  beforeAll(async () => {
    const env = { GREETING: 'hi there' };
    sandbox = process.env.TUIST_SANDBOX_ID
      ? await resumeTuistSandbox({ sandboxId: process.env.TUIST_SANDBOX_ID, env })
      : await createTuistSandbox({ platform, lifetimeSeconds: 1800, env });
    client = new Client({ name: 'live-test', version: '1.0.0' });
    const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
    await sandbox.mcpServers.tuist!.instance.connect(serverTransport);
    await client.connect(clientTransport);
  }, 180_000);
  afterAll(async () => {
    await client?.close();
    if (!process.env.TUIST_SANDBOX_ID) await sandbox?.destroy();
  }, 60_000);

  it('serves the four tools and describes the sandbox', async () => {
    const { tools } = await client.listTools();
    expect(tools.map(tool => tool.name).sort()).toEqual(['Bash', 'Edit', 'Read', 'Write']);
    expect(sandbox.allowedTools).toEqual(['mcp__tuist__Bash', 'mcp__tuist__Read', 'mcp__tuist__Write', 'mcp__tuist__Edit']);
    expect(sandbox.options.tools).toEqual([]);
    expect(sandbox.instructions).toContain(platform === 'darwin' ? 'macOS' : 'Linux');
    expect(sandbox.instructions.includes('xcodebuild')).toBe(platform === 'darwin');
  });

  it('runs Bash with env, exit codes and a fresh shell per call', async () => {
    const ok = await call('Bash', { command: 'echo "$GREETING"; echo warn >&2; cd /tmp; pwd' });
    expect(ok.isError).toBeFalsy();
    expect(output(ok)).toBe('hi there\n/tmp\n\nwarn\n');
    const failed = await call('Bash', { command: 'pwd; exit 3' });
    expect(failed.isError).toBe(true);
    expect(output(failed)).toBe(`${sandbox.session.defaultWorkingDirectory}\n\nExit code 3`);
  });

  it('stops a command at its timeout and keeps the start and end of long output', async () => {
    const started = Date.now();
    const slow = await call('Bash', { command: 'echo started; sleep 60', timeout: 3000 });
    expect(Date.now() - started).toBeLessThan(20_000);
    expect(output(slow)).toMatch(/^started\n\nCommand timed out after 3000 ms/);
    const long = await call('Bash', { command: 'seq 1 100000' });
    const text = output(long);
    expect(text.length).toBeLessThan(31_000);
    expect(text.startsWith('1\n2\n3\n')).toBe(true);
    expect(text.trimEnd().endsWith('99999\n100000')).toBe(true);
    expect(text).toMatch(/characters cut/);
  });

  it('writes, reads with line numbers and edits files', async () => {
    const lines = Array.from({ length: 2500 }, (_, i) => `line ${i + 1}`).join('\n') + '\n';
    expect(output(await call('Write', { file_path: 'src/notes.txt', content: lines }))).toMatch(/^Wrote \d+ bytes/);
    const first = output(await call('Read', { file_path: 'src/notes.txt' }));
    expect(first.split('\n')[0]).toBe('     1\tline 1');
    expect(first).toContain('  2000\tline 2000');
    expect(first).not.toContain('line 2001');
    expect(first).toMatch(/500 more lines; read on with offset 2001/);
    expect(output(await call('Read', { file_path: `${sandbox.session.defaultWorkingDirectory}/src/notes.txt`, offset: 2499 }))).toBe(
      '  2499\tline 2499\n  2500\tline 2500',
    );

    await call('Write', { file_path: 'a.swift', content: 'let a = 1\nlet b = 1\n' });
    const twice = await call('Edit', { file_path: 'a.swift', old_string: '= 1', new_string: '= 2' });
    expect(twice.isError).toBe(true);
    expect(output(twice)).toMatch(/appears 2 times/);
    expect(output(await call('Edit', { file_path: 'a.swift', old_string: 'let b = 1', new_string: 'let b = "$&"' }))).toMatch(/replaced 1 occurrence/);
    expect(output(await call('Edit', { file_path: 'a.swift', old_string: 'let', new_string: 'var', replace_all: true }))).toMatch(/replaced 2 occurrences/);
    expect(output(await call('Read', { file_path: 'a.swift' }))).toBe('     1\tvar a = 1\n     2\tvar b = "$&"');
    expect((await call('Read', { file_path: 'missing.txt' })).isError).toBe(true);
    expect((await call('Edit', { file_path: 'a.swift', old_string: 'nope', new_string: 'x' })).isError).toBe(true);
  });

  it('returns images and refuses binary files as text', async () => {
    await call('Bash', { command: `printf '%s' '${PNG}' | base64 -d > shot.png; printf 'ab\\000cd' > blob.bin` });
    const image = await call('Read', { file_path: 'shot.png' });
    expect(image.content[0]).toEqual({ type: 'image', data: PNG, mimeType: 'image/png' });
    const blob = await call('Read', { file_path: 'blob.bin' });
    expect(blob.isError).toBe(true);
  });

  it('reattaches by id', async () => {
    const again = await resumeTuistSandbox({ sandboxId: sandbox.id });
    const result = await again.session.restricted().run({ command: 'cat a.swift' });
    expect(result.stdout).toBe('var a = 1\nvar b = "$&"\n');
  });

  it.runIf(platform === 'darwin')('builds and tests a Swift package', async () => {
    await call('Write', {
      file_path: 'Greeter/Package.swift',
      content: `// swift-tools-version:5.9
import PackageDescription
let package = Package(name: "Greeter", targets: [.target(name: "Greeter"), .testTarget(name: "GreeterTests", dependencies: ["Greeter"])])
`,
    });
    await call('Write', { file_path: 'Greeter/Sources/Greeter/Greeter.swift', content: 'public func greet(_ name: String) -> String { "Hello, \\(name)!" }\n' });
    await call('Write', {
      file_path: 'Greeter/Tests/GreeterTests/GreeterTests.swift',
      content: 'import XCTest\n@testable import Greeter\nfinal class GreeterTests: XCTestCase { func testGreet() { XCTAssertEqual(greet("Tuist"), "Hello, Tuist!") } }\n',
    });
    const test = await call('Bash', { command: 'cd Greeter && swift test 2>&1 | tail -n 5', timeout: 900_000 });
    expect(output(test)).toMatch(/Executed 1 test, with 0 failures/);
  });
});
