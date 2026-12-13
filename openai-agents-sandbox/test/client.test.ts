import {
  Manifest,
  SandboxArchiveError,
  SandboxInvalidManifestPathError,
  SandboxUnsupportedFeatureError,
  SandboxWorkspaceReadNotFoundError,
} from '@openai/agents-core/sandbox';
import { describe, expect, test } from 'vitest';
import { TuistSandboxClient } from '../src/index.js';

type FakeSandbox = { id: string; state: string; platform: 'linux' | 'darwin' };
type CommandReply = {
  stdout?: string;
  stderr?: string;
  exitCode?: number;
  // Lines the logs endpoint streams instead of answering on start.
  logs?: Record<string, unknown>[];
};

// An in-memory Tuist Sandboxes API: files live in a map, and commands answer
// on their start request (`wait_seconds`), as short commands do on the server,
// unless a handler gives them a log stream.
class FakeTuist {
  sandboxes = new Map<string, FakeSandbox>();
  files = new Map<string, Uint8Array>();
  requests: { method: string; path: string; body?: any; auth: string }[] = [];
  commands: { command: string; cwd?: string; env?: Record<string, string> }[] =
    [];
  onCommand: (command: string) => CommandReply | undefined = () => undefined;
  private logs = new Map<string, Record<string, unknown>[]>();
  private nextId = 1;

  fetch = async (input: string | URL | Request, init: RequestInit = {}) => {
    const url = new URL(String(input));
    const method = init.method ?? 'GET';
    const path = url.pathname.replace('/api/accounts/acme/sandboxes', '');
    const headers = init.headers as Record<string, string>;
    const body =
      headers['content-type'] === 'application/json'
        ? JSON.parse(String(init.body))
        : init.body;
    this.requests.push({ method, path, body, auth: headers.authorization! });
    const json = (status: number, value: unknown) =>
      new Response(JSON.stringify(value), { status });

    if (method === 'POST' && path === '') {
      const sandbox: FakeSandbox = {
        id: `sb-${this.nextId++}`,
        state: 'running',
        platform: body.platform,
      };
      this.sandboxes.set(sandbox.id, sandbox);
      return json(201, sandbox);
    }
    const [, id, action, commandId, commandAction] = path.split('/');
    const sandbox = this.sandboxes.get(id!);
    if (!sandbox) {
      return json(404, { code: 'not_found', message: 'Sandbox not found.' });
    }
    const filePath = url.searchParams.get('path')!;

    if (!action && method === 'GET') return json(200, sandbox);
    if (!action && method === 'DELETE') {
      this.sandboxes.delete(sandbox.id);
      return new Response(null, { status: 204 });
    }
    if (action === 'resume' || action === 'pause') {
      sandbox.state = action === 'resume' ? 'running' : 'paused';
      return json(200, sandbox);
    }
    if (action === 'files' && method === 'PUT') {
      this.files.set(filePath, new Uint8Array(init.body as Uint8Array));
      return json(200, { path: filePath, size: 0 });
    }
    if (action === 'files' && method === 'GET') {
      const bytes = this.files.get(filePath);
      if (!bytes) {
        return json(404, { code: 'file_not_found', message: 'No file.' });
      }
      return new Response(bytes, {
        status: 200,
        headers: { 'x-tuist-file-size': String(bytes.byteLength) },
      });
    }
    if (action === 'commands' && commandAction === 'logs') {
      const lines = this.logs.get(commandId!) ?? [];
      return new Response(lines.map((l) => `${JSON.stringify(l)}\n`).join(''));
    }
    if (action === 'commands' && method === 'POST' && !commandId) {
      this.commands.push(body);
      if (body.cwd === '/workspace/missing') {
        return json(422, { code: 'invalid_cwd', message: 'No such directory.' });
      }
      const command: string = body.command;
      const reply = this.onCommand(command) ?? this.defaultReply(command);
      if (reply.logs) {
        this.logs.set(body.id, reply.logs);
        return json(202, {
          id: body.id,
          status: 'running',
          stdout: '',
          stderr: '',
          stdout_offset: 0,
          stderr_offset: 0,
          complete: false,
        });
      }
      const stdout = reply.stdout ?? '';
      const stderr = reply.stderr ?? '';
      return json(202, {
        id: body.id,
        status: 'exited',
        exit_code: reply.exitCode ?? 0,
        stdout,
        stderr,
        stdout_offset: stdout.length,
        stderr_offset: stderr.length,
        complete: true,
      });
    }
    return json(400, { code: 'invalid_request', message: `${method} ${path}` });
  };

  // Links that resolve somewhere else, for the real-path check.
  links = new Map<string, string>();

  private defaultReply(command: string): CommandReply {
    const realpath = command.match(/^perl -MCwd=realpath -e '.*' -- '([^']*)' '([^']*)'$/su);
    if (realpath) {
      let path = realpath[1]!;
      for (const [link, target] of this.links) {
        if (path === link || path.startsWith(`${link}/`)) path = target + path.slice(link.length);
      }
      return { stdout: `${path}\0${realpath[2]}` };
    }
    const exists = command.match(/^test -e '([^']*)'/u)?.[1];
    if (exists) return { exitCode: this.files.has(exists) ? 0 : 1 };
    if (command.startsWith('rm -f -- ')) {
      this.files.delete(command.match(/^rm -f -- '([^']*)'/u)![1]!);
    }
    return {};
  }
}

function fake() {
  const tuist = new FakeTuist();
  const settings = () => ({
    token: 'secret-token',
    accountHandle: 'acme',
    baseUrl: 'https://tuist.test',
    fetch: tuist.fetch as typeof fetch,
  });
  return { tuist, settings };
}

const text = (bytes?: Uint8Array) => new TextDecoder().decode(bytes);

describe('TuistSandboxClient', () => {
  test('creates a Linux sandbox, writes manifest files and runs commands', async () => {
    const { tuist, settings } = fake();
    tuist.onCommand = (command) =>
      command === 'echo hi; exit 3' ? { stdout: 'hi\n', exitCode: 3 } : undefined;
    const client = new TuistSandboxClient({ ...settings(), vcpus: 4 });
    const session = await client.create({
      manifest: new Manifest({
        entries: {
          'notes.md': { type: 'file', content: 'hello' },
          src: {
            type: 'dir',
            children: { 'a.bin': { type: 'file', content: new Uint8Array([0, 255]) } },
          },
        },
        environment: { GREETING: 'hola' },
      }),
    });

    expect(tuist.requests[0]).toMatchObject({
      method: 'POST',
      path: '',
      body: { platform: 'linux', vcpus: 4 },
      auth: 'Bearer secret-token',
    });
    expect(text(tuist.files.get('/workspace/notes.md'))).toBe('hello');
    expect([...tuist.files.get('/workspace/src/a.bin')!]).toEqual([0, 255]);

    const output = await session.execCommand({ cmd: 'echo hi; exit 3' });
    expect(output).toContain('Process exited with code 3');
    expect(output).toContain('hi');
    const run = tuist.commands.at(-1)!;
    expect(run.cwd).toBe('/workspace');
    expect(run.env).toEqual({ GREETING: 'hola' });
    // Every start carries a client id, so a retried start is answered once.
    expect(tuist.commands.every((command: any) => command.id)).toBe(true);
    // A finished command is not cancelled afterwards.
    expect(tuist.requests.some((r) => r.path.endsWith('/cancel'))).toBe(false);
  });

  test('streams a long command and answers polls with its session ID until it exits', async () => {
    const { tuist, settings } = fake();
    let release!: () => void;
    const gate = new Promise<void>((resolve) => (release = resolve));
    tuist.onCommand = (command) =>
      command === 'build'
        ? {
            logs: [
              { type: 'stdout', data: 'compiling\n', offset: 10 },
              { type: 'exit', status: 'exited', exit_code: 0 },
            ],
          }
        : undefined;
    const originalFetch = tuist.fetch;
    tuist.fetch = async (input, init) => {
      if (String(input).includes('/logs')) await gate;
      return await originalFetch(input, init);
    };
    const session = await new TuistSandboxClient(settings()).create();

    const first = await session.execCommand({ cmd: 'build', yieldTimeMs: 300 });
    const sessionId = Number(first.match(/session ID (\d+)/u)?.[1]);
    expect(sessionId).toBeGreaterThanOrEqual(1000);

    release();
    const second = await session.writeStdin({ sessionId, yieldTimeMs: 300 });
    expect(second).toContain('Process exited with code 0');
    expect(second).toContain('compiling');
    await expect(session.writeStdin({ sessionId })).rejects.toThrow(
      /No running command/u,
    );
  });

  test('refuses input to a command started without tty', async () => {
    const { tuist, settings } = fake();
    tuist.onCommand = (command) =>
      command === 'cat'
        ? { logs: [{ type: 'exit', status: 'cancelled', exit_code: null }] }
        : undefined;
    const originalFetch = tuist.fetch;
    let hold = true;
    tuist.fetch = async (input, init) => {
      while (hold && String(input).includes('/logs')) {
        await new Promise((resolve) => setTimeout(resolve, 20));
      }
      return await originalFetch(input, init);
    };
    const session = await new TuistSandboxClient(settings()).create();
    const started = await session.execCommand({ cmd: 'cat', yieldTimeMs: 250 });
    const sessionId = Number(started.match(/session ID (\d+)/u)?.[1]);
    await expect(
      session.writeStdin({ sessionId, chars: 'x' }),
    ).rejects.toThrow(/without tty: true/u);
    hold = false;
    const ended = await session.writeStdin({ sessionId, yieldTimeMs: 300 });
    expect(ended).toContain('Process exited with code 143');
  });

  test('reports a missing working directory as a failed command', async () => {
    const { settings } = fake();
    const session = await new TuistSandboxClient(settings()).create();
    const output = await session.execCommand({ cmd: 'ls', workdir: 'missing' });
    expect(output).toContain('Process exited with code 1');
    expect(output).toContain('/workspace/missing: No such file or directory');
  });

  test('reports a missing file as a workspace read miss, not a missing sandbox', async () => {
    const { settings } = fake();
    const session = await new TuistSandboxClient(settings()).create();
    await expect(session.readFile({ path: 'missing.txt' })).rejects.toBeInstanceOf(
      SandboxWorkspaceReadNotFoundError,
    );
  });

  test('keeps file tools inside the workspace', async () => {
    const { tuist, settings } = fake();
    const session = await new TuistSandboxClient(settings()).create();
    const before = tuist.requests.length;
    await expect(session.readFile({ path: '../etc/passwd' })).rejects.toBeInstanceOf(
      SandboxInvalidManifestPathError,
    );
    await expect(
      session.createEditor().createFile({
        type: 'create_file',
        path: '/etc/evil',
        diff: '+x\n',
      }),
    ).rejects.toBeInstanceOf(SandboxInvalidManifestPathError);
    expect(tuist.requests).toHaveLength(before);
  });

  test('refuses a path that a symbolic link takes outside the workspace', async () => {
    const { tuist, settings } = fake();
    const session = await new TuistSandboxClient(settings()).create();
    tuist.links.set('/workspace/etc-link', '/etc');
    tuist.files.set('/etc/hosts', new TextEncoder().encode('127.0.0.1'));
    await expect(session.readFile({ path: 'etc-link/hosts' })).rejects.toBeInstanceOf(
      SandboxInvalidManifestPathError,
    );
    await expect(
      session.createEditor().createFile({ type: 'create_file', path: 'etc-link/x', diff: '+x' }),
    ).rejects.toBeInstanceOf(SandboxInvalidManifestPathError);
    expect(tuist.requests.some((r) => r.path.endsWith('/files') && r.method === 'GET')).toBe(false);
  });

  test('edits, moves and deletes files through the editor', async () => {
    const { tuist, settings } = fake();
    const session = await new TuistSandboxClient(settings()).create();
    const editor = session.createEditor();
    await editor.createFile({ type: 'create_file', path: 'a.txt', diff: '+one\n+two\n' });
    expect(text(tuist.files.get('/workspace/a.txt'))).toBe('one\ntwo');

    await editor.updateFile({
      type: 'update_file',
      path: 'a.txt',
      moveTo: 'b.txt',
      diff: '@@\n one\n-two\n+three\n',
    });
    expect(text(tuist.files.get('/workspace/b.txt'))).toBe('one\nthree');
    expect(tuist.files.has('/workspace/a.txt')).toBe(false);

    await editor.deleteFile({ type: 'delete_file', path: 'b.txt' });
    expect(tuist.files.has('/workspace/b.txt')).toBe(false);
  });

  test('lists a directory with names of any bytes', async () => {
    const { tuist, settings } = fake();
    const name = 'a b\nc';
    tuist.onCommand = (command) =>
      command.startsWith('perl -e ') && command.endsWith(" -- '/workspace/src'")
        ? {
            stdout: `${Buffer.from(name).toString('hex')} file\n${Buffer.from('lib').toString('hex')} dir\n`,
          }
        : command.endsWith(" -- '/workspace/gone'")
          ? { exitCode: 2, stderr: 'No such file or directory\n' }
          : undefined;
    const session = await new TuistSandboxClient(settings()).create();
    expect(await session.listDir({ path: 'src' })).toEqual([
      { name, path: `src/${name}`, type: 'file' },
      { name: 'lib', path: 'src/lib', type: 'dir' },
    ]);
    await expect(session.listDir({ path: 'gone' })).rejects.toBeInstanceOf(
      SandboxWorkspaceReadNotFoundError,
    );
  });

  test('refuses a workspace archive with a link before touching the sandbox', async () => {
    const { tuist, settings } = fake();
    const session = await new TuistSandboxClient(settings()).create();
    const before = tuist.requests.length;
    const archive = new Uint8Array([
      ...tarHeader('./ok.txt', '0'),
      ...tarHeader('./escape', '2'),
      ...new Uint8Array(1024),
    ]);
    await expect(session.hydrateWorkspace(archive)).rejects.toBeInstanceOf(
      SandboxArchiveError,
    );
    await expect(
      session.hydrateWorkspace(
        new Uint8Array([...tarHeader('../up.txt', '0'), ...new Uint8Array(1024)]),
      ),
    ).rejects.toBeInstanceOf(SandboxArchiveError);
    expect(tuist.requests).toHaveLength(before);
  });

  test('moves the default workspace root on macOS', async () => {
    const { tuist, settings } = fake();
    const session = await new TuistSandboxClient({
      ...settings(),
      xcodeVersion: '26.1.1',
    }).create({
      manifest: new Manifest({
        entries: { 'a.txt': { type: 'file', content: 'a' } },
      }),
    });
    expect(tuist.requests[0]!.body).toMatchObject({
      platform: 'darwin',
      xcode_version: '26.1.1',
    });
    expect(session.state.manifest.root).toBe('/Users/runner/work');
    expect(tuist.files.has('/Users/runner/work/a.txt')).toBe(true);

    // The root is a volume root whose metadata folders only root can read:
    // archives leave them out, and hydration leaves them in place.
    await session.persistWorkspace().catch(() => {});
    const tar = tuist.commands.find((c) => c.command.startsWith('tar -cf '))!;
    expect(tar.command).toContain("--exclude='./.fseventsd'");
    await session.hydrateWorkspace(new Uint8Array(1024));
    const reset = tuist.commands.find((c) => c.command.includes('find '))!;
    expect(reset.command).toContain("! -name '.fseventsd'");
    expect(reset.command).toContain("! -name '.Spotlight-V100'");
  });

  test('refuses what Tuist cannot do before creating a sandbox', async () => {
    const { tuist, settings } = fake();
    await expect(
      new TuistSandboxClient({ ...settings(), exposedPorts: [3000] }).create(),
    ).rejects.toBeInstanceOf(SandboxUnsupportedFeatureError);
    await expect(
      new TuistSandboxClient(settings()).create({
        manifest: new Manifest({ users: [{ name: 'dev' }] }),
      }),
    ).rejects.toBeInstanceOf(SandboxUnsupportedFeatureError);
    await expect(
      new TuistSandboxClient(settings()).create({
        manifest: new Manifest({
          entries: { repo: { type: 'git_repo', repo: 'tuist/tuist' } },
        }),
      }),
    ).rejects.toBeInstanceOf(SandboxUnsupportedFeatureError);
    expect(tuist.requests).toHaveLength(0);
  });

  test('pauses on close with pauseOnExit and resumes from serialized state', async () => {
    const { tuist, settings } = fake();
    const client = new TuistSandboxClient({ ...settings(), pauseOnExit: true });
    const session = await client.create({
      manifest: new Manifest({
        environment: { PLAIN: 'kept', SECRET: { value: 's3cr3t', ephemeral: true } },
      }),
    });
    const id = session.state.sandboxId;
    await session.close();
    expect(tuist.sandboxes.get(id)!.state).toBe('paused');

    const serialized = await client.serializeSessionState(session.state);
    expect(JSON.stringify(serialized)).not.toContain('secret-token');
    expect(JSON.stringify(serialized)).not.toContain('s3cr3t');
    expect(JSON.stringify(serialized)).toContain('kept');

    const resumed = await client.resume(
      await client.deserializeSessionState(JSON.parse(JSON.stringify(serialized))),
    );
    expect(resumed.state.sandboxId).toBe(id);
    expect(tuist.sandboxes.get(id)!.state).toBe('running');
  });

  test('recreates a sandbox that no longer exists on resume', async () => {
    const { tuist, settings } = fake();
    const client = new TuistSandboxClient(settings());
    const session = await client.create({
      manifest: new Manifest({
        entries: { 'a.bin': { type: 'file', content: new Uint8Array([7, 8]) } },
      }),
    });
    const serialized = JSON.parse(
      JSON.stringify(await client.serializeSessionState(session.state)),
    );
    await session.close();
    tuist.files.clear();

    const resumed = await client.resume(
      await client.deserializeSessionState(serialized),
    );
    expect(resumed.state.sandboxId).not.toBe(session.state.sandboxId);
    expect([...tuist.files.get('/workspace/a.bin')!]).toEqual([7, 8]);
  });
});

function tarHeader(name: string, type: string): Uint8Array {
  const header = new Uint8Array(512);
  header.set(new TextEncoder().encode(name), 0);
  header.set(new TextEncoder().encode('00000000000\0'), 124);
  header[156] = type.charCodeAt(0);
  return header;
}
