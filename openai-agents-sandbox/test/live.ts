// End-to-end check of TuistSandboxClient against a real Tuist server, over
// every session method the SDK calls. It creates real sandboxes and deletes
// them at the end.
// Usage: TUIST_TOKEN=... TUIST_ACCOUNT_HANDLE=... aube run test:live -- <linux|darwin> [out-dir]
// Every assertion checks the sandbox through `raw`, a separate HTTP client
// that shares no code with the provider, or through the provider's error types.
import {
  Manifest,
  SandboxConfigurationError,
  SandboxInvalidManifestPathError,
  SandboxUnsupportedFeatureError,
  SandboxWorkspaceReadNotFoundError,
} from '@openai/agents-core/sandbox';
import { createHash, randomBytes } from 'node:crypto';
import { appendFileSync, mkdirSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { TuistSandboxClient } from '../src/index.js';

const platform = process.argv[2] as 'linux' | 'darwin';
if ((platform !== 'linux' && platform !== 'darwin') || !process.env.TUIST_TOKEN || !process.env.TUIST_ACCOUNT_HANDLE) {
  console.error('Usage: TUIST_TOKEN=... TUIST_ACCOUNT_HANDLE=... aube run test:live -- <linux|darwin> [out-dir]');
  process.exit(64);
}
const outDir = process.argv[3] ?? `${tmpdir()}/tuist-openai-agents-live`;
mkdirSync(outDir, { recursive: true });
const BASE = process.env.TUIST_URL ?? 'https://tuist.dev';
const ACCOUNT = process.env.TUIST_ACCOUNT_HANDLE!;
const TOKEN = process.env.TUIST_TOKEN!;
const API = `${BASE}/api/accounts/${ACCOUNT}/sandboxes`;
const t0 = Date.now();
const elapsed = () => ((Date.now() - t0) / 1000).toFixed(1);
const logFile = `${outDir}/${platform}-log.txt`;
const reqFile = `${outDir}/${platform}-requests.jsonl`;
writeFileSync(logFile, '');
writeFileSync(reqFile, '');
const log = (line: string) => {
  appendFileSync(logFile, `[${elapsed()}s] ${line}\n`);
  console.log(`[${elapsed()}s] ${line}`);
};

// Every request the provider sends, for the request log and the DELETE audit.
const recordingFetch: typeof fetch = async (input, init) => {
  const url = new URL(String(input));
  const response = await fetch(input, init);
  appendFileSync(
    reqFile,
    JSON.stringify({
      t: elapsed(),
      method: init?.method ?? 'GET',
      path: url.pathname.replace(`/api/accounts/${ACCOUNT}/sandboxes`, '') || '/',
      status: response.status,
    }) + '\n',
  );
  return response;
};

// The independent verifier.
const raw = {
  async get(id: string) {
    const r = await fetch(`${API}/${id}`, { headers: { authorization: `Bearer ${TOKEN}` } });
    return { status: r.status, body: (await r.json()) as any };
  },
  async exec(id: string, command: string) {
    const r = await fetch(`${API}/${id}/exec`, {
      method: 'POST',
      headers: { authorization: `Bearer ${TOKEN}`, 'content-type': 'application/json' },
      body: JSON.stringify({ command }),
    });
    const body = (await r.json()) as any;
    if (r.status !== 200) throw new Error(`raw exec ${r.status}: ${JSON.stringify(body)}`);
    return body as { exit_code: number; stdout: string; stderr: string };
  },
  async sha(id: string, path: string) {
    const q = `'${path.replace(/'/g, `'\\''`)}'`;
    const r = await raw.exec(id, `(sha256sum ${q} 2>/dev/null || shasum -a 256 ${q}) | cut -d' ' -f1`);
    return r.stdout.trim();
  },
  async commands(id: string) {
    const r = await fetch(`${API}/${id}/commands`, { headers: { authorization: `Bearer ${TOKEN}` } });
    return ((await r.json()) as any).commands as any[];
  },
};
const sha = (b: Uint8Array) => createHash('sha256').update(b).digest('hex');
const q = (s: string) => `'${s.replace(/'/g, `'\\''`)}'`;

type Result = { case: string; pass: boolean; detail: string; seconds: string };
const results: Result[] = [];
async function check(name: string, fn: () => Promise<string>) {
  const start = Date.now();
  try {
    const detail = await fn();
    results.push({ case: name, pass: true, detail, seconds: ((Date.now() - start) / 1000).toFixed(1) });
    log(`PASS ${name} :: ${detail}`);
  } catch (error) {
    const detail = String((error as Error)?.stack ?? error).split('\n').slice(0, 3).join(' | ');
    results.push({ case: name, pass: false, detail, seconds: ((Date.now() - start) / 1000).toFixed(1) });
    log(`FAIL ${name} :: ${detail}`);
  }
}
function assert(condition: unknown, message: string): asserts condition {
  if (!condition) throw new Error(`assertion failed: ${message}`);
}
async function rejects(fn: () => Promise<unknown>, type?: Function): Promise<Error> {
  try {
    await fn();
  } catch (error) {
    if (type && !(error instanceof type)) {
      throw new Error(`expected ${type.name}, got ${(error as Error).constructor.name}: ${(error as Error).message}`);
    }
    return error as Error;
  }
  throw new Error('expected a rejection, got success');
}
const sessionOf = (out: string) => Number(out.match(/session ID (\d+)/)?.[1]);
const exitOf = (out: string) => {
  const m = out.match(/Process exited with code (-?\d+)/);
  return m ? Number(m[1]) : undefined;
};
const outputOf = (out: string) => out.slice(out.indexOf('Output:\n') + 8);

const settings = { baseUrl: BASE, accountHandle: ACCOUNT, fetch: recordingFetch, lifetimeSeconds: 3600 };

// Hosts are shared with CI; wait for room instead of failing the proof.
async function createWithRoom(client: TuistSandboxClient, args: any) {
  for (let attempt = 1; ; attempt++) {
    try {
      return await client.create(args);
    } catch (error: any) {
      const code = error?.details?.errorCode;
      if (code !== 'fleet_busy' && code !== 'account_limit') throw error;
      if (attempt >= 30) throw error;
      log(`create refused (${code}), attempt ${attempt}; waiting 60 s`);
      await new Promise((r) => setTimeout(r, 60_000));
    }
  }
}

async function main() {
  const root = platform === 'darwin' ? '/Users/runner/work' : '/workspace';
  const binary = Uint8Array.from({ length: 256 }, (_, i) => i);
  const text = 'line one\nlíne twö ✓\n';
  const tricky = `a b'"$x\\n`;
  const client = new TuistSandboxClient({ ...settings, platform, pauseOnExit: true });

  // Refusals that must happen before any sandbox exists.
  if (platform === 'linux') {
    await check('linux: exposedPorts refused before any request', async () => {
      const before = (await import('node:fs')).readFileSync(reqFile, 'utf8').length;
      await rejects(() => new TuistSandboxClient({ ...settings, exposedPorts: [3000] }).create(), SandboxUnsupportedFeatureError);
      const after = (await import('node:fs')).readFileSync(reqFile, 'utf8').length;
      assert(before === after, 'no request was sent');
      return 'SandboxUnsupportedFeatureError, 0 requests sent';
    });
  }
  await check('manifest users, permissions and git_repo refused before any request', async () => {
    const { readFileSync } = await import('node:fs');
    const before = readFileSync(reqFile, 'utf8').length;
    for (const manifest of [
      new Manifest({ users: [{ name: 'bob' }] } as any),
      new Manifest({ entries: { 's.txt': { type: 'file', content: 's', permissions: { owner: 6, group: 0, other: 0 } } } } as any),
      new Manifest({ entries: { repo: { type: 'git_repo', repo: 'tuist/tuist' } } }),
    ]) {
      await rejects(() => new TuistSandboxClient({ ...settings, platform }).create({ manifest }), SandboxUnsupportedFeatureError);
    }
    assert(readFileSync(reqFile, 'utf8').length === before, 'no request was sent');
    return 'SandboxUnsupportedFeatureError x3, 0 requests sent';
  });
  await check('snapshot option refused', async () => {
    const e = await rejects(() => client.create({ snapshot: { type: 'local', baseDir: '/tmp/x' } as any }));
    return e.message.slice(0, 80);
  });
  await check('bad token rejected with a credentials error', async () => {
    const e = await rejects(() => new TuistSandboxClient({ ...settings, token: 'tuist_bogus', platform }).create());
    assert(/credentials/.test(e.message), e.message);
    return e.message.slice(0, 90);
  });

  const manifest = new Manifest({
    entries: {
      'notes.md': { type: 'file', content: text },
      'bin/all-bytes.bin': { type: 'file', content: binary },
      'empty-dir': { type: 'dir' },
      "dir with space/naïve 'q'.txt": { type: 'file', content: 'quoted' },
    },
    environment: { GREETING: tricky },
  } as any);
  log(`creating ${platform} sandbox`);
  const session: any = await createWithRoom(client, { manifest });
  const id = session.state.sandboxId as string;
  writeFileSync(`${outDir}/${platform}-sandbox-ids.txt`, `${id}\n`);
  log(`sandbox ${id}`);

  await check('create: server reports a running sandbox of the platform', async () => {
    const { status, body } = await raw.get(id);
    assert(status === 200 && body.state === 'running' && body.platform === platform, JSON.stringify(body));
    assert(session.state.manifest.root === root, session.state.manifest.root);
    const u = await raw.exec(id, 'uname -s');
    return `state=${body.state} platform=${body.platform} root=${root} uname=${u.stdout.trim()}`;
  });
  await check('manifest: files land byte-exact (raw sha256)', async () => {
    assert((await raw.sha(id, `${root}/notes.md`)) === sha(new TextEncoder().encode(text)), 'notes.md');
    assert((await raw.sha(id, `${root}/bin/all-bytes.bin`)) === sha(binary), 'all-bytes.bin');
    assert((await raw.sha(id, `${root}/dir with space/naïve 'q'.txt`)) === sha(new TextEncoder().encode('quoted')), 'quoted name');
    const d = await raw.exec(id, `test -d ${root}/empty-dir && echo dir`);
    assert(d.stdout.trim() === 'dir', 'empty-dir');
    return 'notes.md, 256-byte binary, unicode+quote path, empty dir';
  });
  await check('env: manifest environment reaches commands verbatim', async () => {
    const out = await session.execCommand({ cmd: 'printf "%s" "$GREETING"' });
    assert(outputOf(out) === tricky, JSON.stringify(outputOf(out)));
    return JSON.stringify(outputOf(out));
  });
  await check('exec: exit code, stdout and stderr', async () => {
    const out = await session.execCommand({ cmd: 'echo to-out; echo to-err >&2; exit 7' });
    assert(exitOf(out) === 7 && out.includes('to-out') && out.includes('to-err'), out);
    return 'exit 7, both streams';
  });
  await check('exec: relative workdir resolves under the root', async () => {
    await raw.exec(id, `mkdir -p ${root}/sub/deeper`);
    const out = await session.execCommand({ cmd: 'pwd', workdir: 'sub/deeper' });
    assert(outputOf(out).trim() === `${root}/sub/deeper`, out);
    return outputOf(out).trim();
  });
  await check('exec: missing workdir is a failed command, not a tool error', async () => {
    const out = await session.execCommand({ cmd: 'ls', workdir: 'nope' });
    assert(exitOf(out) === 1 && out.includes('No such file or directory'), out);
    return outputOf(out).trim();
  });
  await check('exec: workdir escaping the workspace is refused', async () => {
    const e = await rejects(() => session.execCommand({ cmd: 'pwd', workdir: '../../..' }));
    return e.constructor.name;
  });
  await check('exec: shell and login options honored', async () => {
    const out = await session.execCommand({ cmd: 'echo $0', shell: '/bin/sh', login: false });
    assert(/sh$/.test(outputOf(out).trim()), out);
    return `$0=${outputOf(out).trim()}`;
  });
  await check('exec: maxOutputTokens truncates and reports the original size', async () => {
    const out = await session.execCommand({ cmd: 'seq 1 200000', maxOutputTokens: 50 });
    const tokens = Number(out.match(/Original token count: (\d+)/)?.[1]);
    assert(tokens > 1000 && out.length < 2000, `${tokens} ${out.length}`);
    return `original tokens=${tokens}, returned ${out.length} chars`;
  });
  await check('exec: 2 MB of output arrives whole (past exec’s 1 MiB cap)', async () => {
    const out = await session.execCommand({ cmd: 'head -c 2000000 /dev/zero | tr "\\0" a; echo; echo END', yieldTimeMs: 30000 });
    const body = outputOf(out);
    assert(exitOf(out) === 0 && body.includes('END') && (body.match(/a/g)?.length ?? 0) === 2_000_000, `${body.length}`);
    return `${body.length} chars, ends with END`;
  });
  await check('long command: yields a session, write_stdin polls to exit in order', async () => {
    const first = await session.execCommand({ cmd: 'for i in 1 2 3 4; do echo tick $i; sleep 1.5; done', yieldTimeMs: 1000 });
    const sid = sessionOf(first);
    assert(sid > 0, first);
    let all = outputOf(first);
    let code: number | undefined;
    for (let i = 0; i < 10 && code === undefined; i++) {
      const next = await session.writeStdin({ sessionId: sid, chars: '', yieldTimeMs: 3000 });
      all += outputOf(next);
      code = exitOf(next);
    }
    assert(code === 0 && /tick 1\s+tick 2\s+tick 3\s+tick 4/.test(all), all);
    return `session ${sid}, exit 0, ticks 1-4 in order`;
  });
  await check('tty: command gets a real terminal', async () => {
    const out = await session.execCommand({ cmd: 'tty; [ -t 0 ] && [ -t 1 ] && echo BOTH-TTY', tty: true, yieldTimeMs: 4000 });
    assert(/\/dev\/(pts\/\d+|ttys\d+)/.test(out) && out.includes('BOTH-TTY') && exitOf(out) === 0, out);
    return outputOf(out).trim().replace(/\r?\n/g, ' ');
  });
  await check('tty: interactive stdin round trip', async () => {
    const start = await session.execCommand({ cmd: 'read -r x; echo got:$x', tty: true, yieldTimeMs: 1500 });
    const sid = sessionOf(start);
    assert(sid > 0, start);
    const out = await session.writeStdin({ sessionId: sid, chars: 'hello sandbox\n', yieldTimeMs: 5000 });
    assert(out.includes('got:hello sandbox') && exitOf(out) === 0, out);
    return 'got:hello sandbox, exit 0';
  });
  await check('tty: python REPL over several writes', async () => {
    const start = await session.execCommand({
      cmd: `python3 -c 'import sys
for _ in range(3): print(sys.stdin.readline().strip()[::-1], flush=True)'`,
      tty: true,
      yieldTimeMs: 1500,
    });
    const sid = sessionOf(start);
    const outs: string[] = [];
    for (const word of ['alpha', 'bravo', 'charlie']) {
      outs.push(await session.writeStdin({ sessionId: sid, chars: `${word}\n`, yieldTimeMs: 3000 }));
    }
    const all = outs.join('\n');
    assert(all.includes('ahpla') && all.includes('ovarb') && all.includes('eilrahc') && exitOf(outs[2]!) === 0, all);
    return 'ahpla, ovarb, eilrahc; exit 0';
  });
  await check('tty: exit status propagates', async () => {
    const out = await session.execCommand({ cmd: 'echo bye; exit 5', tty: true, yieldTimeMs: 6000 });
    assert(exitOf(out) === 5, out);
    return 'exit 5';
  });
  await check('tty: Ctrl-C interrupts and the process is gone', async () => {
    const start = await session.execCommand({ cmd: 'sleep 321', tty: true, yieldTimeMs: 1500 });
    const sid = sessionOf(start);
    const stopped = Date.now();
    const out = await session.writeStdin({ sessionId: sid, chars: '\u0003', yieldTimeMs: 8000 });
    const code = exitOf(out);
    const ps = await raw.exec(id, 'ps -axo command | grep -c "[s]leep 321" || true');
    assert(code !== undefined && code !== 0 && ps.stdout.trim() === '0', `${out} ps=${ps.stdout}`);
    return `exit ${code} after ${((Date.now() - stopped) / 1000).toFixed(1)} s; no "sleep 321" left`;
  });

  await check('readFile: text and binary byte-exact, maxBytes', async () => {
    const t = await session.readFile({ path: 'notes.md' });
    const b = await session.readFile({ path: 'bin/all-bytes.bin' });
    const m = await session.readFile({ path: 'bin/all-bytes.bin', maxBytes: 10 });
    assert(new TextDecoder().decode(t) === text && sha(b) === sha(binary) && m.byteLength === 10 && m[9] === 9, 'bytes');
    return 'utf-8 text, 256 bytes, 10-byte slice';
  });
  await check('readFile: missing file is SandboxWorkspaceReadNotFoundError', async () => {
    await rejects(() => session.readFile({ path: 'missing.txt' }), SandboxWorkspaceReadNotFoundError);
    return 'SandboxWorkspaceReadNotFoundError';
  });
  await check('readFile: absolute path outside the workspace refused', async () => {
    const e = await rejects(() => session.readFile({ path: '/etc/hosts' }));
    return `${e.constructor.name}`;
  });
  await check('readFile: symlink escaping the workspace refused', async () => {
    await raw.exec(id, `ln -sfn /etc ${root}/etc-link`);
    const e = await rejects(() => session.readFile({ path: 'etc-link/hosts' }), SandboxInvalidManifestPathError);
    const w = await rejects(() => session.createEditor().createFile({ type: 'create_file', path: 'etc-link/pwned', diff: '+x' }), SandboxInvalidManifestPathError);
    const gone = (await raw.exec(id, 'test -e /etc/pwned && echo THERE || echo ABSENT')).stdout.trim();
    assert(gone === 'ABSENT', gone);
    return `read and write through the link refused (${e.constructor.name}, ${w.constructor.name}); /etc/pwned ${gone}`;
  });
  await check('listDir: names, types and missing dir', async () => {
    const entries = await session.listDir({ path: '.' });
    const byName = Object.fromEntries(entries.map((e: any) => [e.name, e.type]));
    const expected = (await raw.exec(id, `ls -A ${root}`)).stdout.trim().split('\n').filter(Boolean).sort();
    assert(JSON.stringify(Object.keys(byName).sort()) === JSON.stringify(expected), `${Object.keys(byName)} vs ${expected}`);
    assert(byName['notes.md'] === 'file' && byName['bin'] === 'dir' && byName["dir with space"] === 'dir' && byName['etc-link'] === 'other', JSON.stringify(byName));
    const sub = await session.listDir({ path: "dir with space" });
    assert(sub.length === 1 && sub[0].name === "naïve 'q'.txt" && sub[0].path === "dir with space/naïve 'q'.txt", JSON.stringify(sub));
    await rejects(() => session.listDir({ path: 'no-such-dir' }), SandboxWorkspaceReadNotFoundError);
    return `${entries.length} entries match raw ls -A; link typed other; missing dir -> SandboxWorkspaceReadNotFoundError`;
  });
  await check('pathExists / directoryExists', async () => {
    const r = [
      await session.pathExists('notes.md'),
      await session.pathExists('nope'),
      await session.directoryExists('empty-dir'),
      await session.directoryExists('notes.md'),
    ];
    assert(JSON.stringify(r) === '[true,false,true,false]', JSON.stringify(r));
    return JSON.stringify(r);
  });
  await check('editor (apply_patch): create, update, move, delete', async () => {
    const editor = session.createEditor();
    await editor.createFile({ type: 'create_file', path: 'src/app.txt', diff: '+hello' });
    assert((await raw.exec(id, `cat ${root}/src/app.txt`)).stdout === 'hello', 'create');
    await editor.updateFile({ type: 'update_file', path: 'src/app.txt', diff: '-hello\n+hello world' });
    assert((await raw.exec(id, `cat ${root}/src/app.txt`)).stdout === 'hello world', 'update');
    await editor.updateFile({ type: 'update_file', path: 'src/app.txt', moveTo: 'src/moved.txt', diff: '-hello world\n+moved' });
    const moved = await raw.exec(id, `cat ${root}/src/moved.txt; test -e ${root}/src/app.txt && echo STILL`);
    assert(moved.stdout === 'moved', moved.stdout);
    await editor.deleteFile({ type: 'delete_file', path: 'src/moved.txt' });
    assert((await raw.exec(id, `test -e ${root}/src/moved.txt && echo X || echo GONE`)).stdout.trim() === 'GONE', 'delete');
    const e = await rejects(() => editor.createFile({ type: 'create_file', path: '../escape.txt', diff: '+x' }));
    return `all four verified by raw cat/test; ../ escape refused (${e.constructor.name})`;
  });
  await check('viewImage returns the PNG', async () => {
    const png = Buffer.from(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACXBIWXMAAAPoAAAD6AG1e1JrAAAADUlEQVR4nGP4////fwAJ+wP9KobjigAAAABJRU5ErkJggg==',
      'base64',
    );
    await session.materializeEntry({ path: 'img/dot.png', entry: { type: 'file', content: new Uint8Array(png) } });
    const image = await session.viewImage({ path: 'img/dot.png' });
    const img = (image as any).image ?? image;
    const bytes = typeof img.data === 'string' ? Buffer.from(img.data, 'base64') : Buffer.from(img.data);
    const media = img.mediaType ?? img.mimeType ?? img.media_type;
    assert(bytes.equals(png) && (media === undefined || media === 'image/png'), JSON.stringify({ keys: Object.keys(img), media, len: bytes.length }));
    return `${media ?? '(no media type)'}, ${bytes.length} bytes identical to the PNG written`;
  });
  await check('materializeEntry: 5 MiB file (files endpoint) byte-exact', async () => {
    const data = new Uint8Array(randomBytes(5 * 1024 * 1024));
    await session.materializeEntry({ path: 'data/5m.bin', entry: { type: 'file', content: data } });
    assert((await raw.sha(id, `${root}/data/5m.bin`)) === sha(data), 'sha');
    const back = await session.readFile({ path: 'data/5m.bin' });
    assert(sha(back) === sha(data), 'read back');
    return `sha ${sha(data).slice(0, 12)} on both sides`;
  });
  await check('materializeEntry: 60 MiB file (presigned upload path) byte-exact', async () => {
    const data = new Uint8Array(randomBytes(60 * 1024 * 1024));
    await session.materializeEntry({ path: 'data/60m.bin', entry: { type: 'file', content: data } });
    assert((await raw.sha(id, `${root}/data/60m.bin`)) === sha(data), 'sha');
    const back = await session.readFile({ path: 'data/60m.bin' });
    assert(sha(back) === sha(data), 'read back');
    return `sha ${sha(data).slice(0, 12)} written and read back`;
  });
  await check('persistWorkspace / hydrateWorkspace (tar) restore deleted files', async () => {
    // The SDK refuses symlinks in hydrated archives (all providers); drop the one planted by the escape case.
    await raw.exec(id, `rm -f ${root}/data/60m.bin ${root}/etc-link`);
    const tar = await session.persistWorkspace();
    await raw.exec(id, `rm -rf ${root}/notes.md ${root}/bin`);
    assert((await raw.exec(id, `test -e ${root}/notes.md && echo Y || echo N`)).stdout.trim() === 'N', 'deleted');
    await session.hydrateWorkspace(tar);
    assert((await raw.sha(id, `${root}/notes.md`)) === sha(new TextEncoder().encode(text)), 'notes restored');
    assert((await raw.sha(id, `${root}/bin/all-bytes.bin`)) === sha(binary), 'binary restored');
    return `tar of ${tar.byteLength} bytes restored notes.md and bin/`;
  });
  if (platform === 'darwin') {
    await check('ports (macOS): loopback endpoint reaches a server in the sandbox', async () => {
      // Observation for the report: does a server backgrounded inside a raw /exec survive the call?
      await raw.exec(id, `cd ${root} && (nohup python3 -m http.server 8766 >/tmp/http8766.log 2>&1 &) ; sleep 2`);
      const survived = (await raw.exec(id, 'curl -s -o /dev/null -w %{http_code} localhost:8766/ || true')).stdout.trim();
      log(`observation: server backgrounded in raw /exec answers after the call with ${JSON.stringify(survived)}`);
      // The provider's way: a detached command owns the server.
      const server = await session.execCommand({ cmd: `cd ${root} && exec python3 -m http.server 8765`, yieldTimeMs: 0 });
      assert(sessionOf(server) > 0, server);
      assert((await raw.exec(id, 'for i in 1 2 3 4 5 6 7 8 9 10; do curl -sf localhost:8765/ >/dev/null && echo up && break; sleep 1; done')).stdout.includes('up'), 'server up inside sandbox');
      const ported = await new TuistSandboxClient({ ...settings, platform, exposedPorts: [8765] }).resume({ ...session.state, configuredExposedPorts: [8765] });
      const ep = await (ported as any).resolveExposedPort(8765);
      const bodies = await Promise.all([1, 2, 3].map(() => fetch(`http://${ep.host}:${ep.port}/notes.md`).then((r) => r.text())));
      assert(ep.host === '127.0.0.1' && bodies.every((b) => b === text), JSON.stringify(bodies));
      const e = await rejects(() => (ported as any).resolveExposedPort(9999), SandboxConfigurationError);
      await (ported as any).shutdown();
      return `${ep.host}:${ep.port}, 3 concurrent GETs returned notes.md; undeclared port refused (${e.constructor.name})`;
    });
  } else {
    await check('ports (Linux): resolving a port is refused', async () => {
      const e = await rejects(() => session.resolveExposedPort(8765));
      return `${e.constructor.name}`;
    });
  }
  await check('running() is true', async () => {
    assert((await session.running()) === true, 'running');
    return 'true';
  });

  // Lifecycle: pause on close, resume from serialized state, cleanup of commands.
  let serialized: Record<string, unknown> = {};
  await check('close with pauseOnExit pauses, cancels live commands, keeps the token out of state', async () => {
    const bg = await session.execCommand({ cmd: 'sleep 600', yieldTimeMs: 0 });
    assert(sessionOf(bg) > 0, bg);
    serialized = await client.serializeSessionState(session.state);
    assert(!JSON.stringify(serialized).includes(TOKEN.slice(6)), 'token leaked into state');
    await session.close();
    const { body } = await raw.get(id);
    assert(body.state === 'paused', JSON.stringify(body));
    const sleeper = (await raw.commands(id)).find((c) => c.command.includes('sleep 600'));
    assert(sleeper && sleeper.status !== 'running', JSON.stringify(sleeper));
    return `state=paused; "sleep 600" command status=${sleeper.status}; no token in ${JSON.stringify(serialized).length}-char state`;
  });
  let resumed: any;
  await check('resume from serialized state: same sandbox, files intact, commands work', async () => {
    resumed = await client.resume(await client.deserializeSessionState(JSON.parse(JSON.stringify(serialized))));
    const { body } = await raw.get(id);
    assert(resumed.state.sandboxId === id && body.state === 'running', JSON.stringify(body));
    const out = await resumed.execCommand({ cmd: 'cat notes.md; printf %s "$GREETING"' });
    assert(outputOf(out) === text + tricky, out);
    return `id unchanged, state=running, notes.md and env intact`;
  });
  await check('close without pauseOnExit deletes the sandbox', async () => {
    resumed.state.pauseOnExit = false;
    await resumed.close();
    const { status } = await raw.get(id);
    assert(status === 404, String(status));
    return 'GET answers 404';
  });
  await check('resume of a deleted sandbox recreates it from the manifest', async () => {
    const again: any = await client.resume(await client.deserializeSessionState(JSON.parse(JSON.stringify(serialized))));
    const newId = again.state.sandboxId;
    appendFileSync(`${outDir}/${platform}-sandbox-ids.txt`, `${newId}\n`);
    assert(newId !== id, 'new id');
    assert((await raw.sha(newId, `${root}/notes.md`)) === sha(new TextEncoder().encode(text)), 'manifest');
    again.state.pauseOnExit = false;
    await again.close();
    assert((await raw.get(newId)).status === 404, 'deleted');
    return `new sandbox ${newId.slice(0, 8)} had notes.md, then deleted`;
  });

  // Sweep: every sandbox this run created must be gone; delete and report any that is not.
  const { readFileSync } = await import('node:fs');
  for (const leftover of new Set(readFileSync(`${outDir}/${platform}-sandbox-ids.txt`, 'utf8').split('\n').filter(Boolean))) {
    const status = (await raw.get(leftover)).status;
    if (status !== 404) {
      await fetch(`${API}/${leftover}`, { method: 'DELETE', headers: { authorization: `Bearer ${TOKEN}` } });
      log(`sweep: ${leftover} still answered ${status}; deleted it`);
    } else log(`sweep: ${leftover} answers 404`);
  }

  const passed = results.filter((r) => r.pass).length;
  writeFileSync(`${outDir}/${platform}-results.json`, JSON.stringify(results, null, 2));
  log(`SUMMARY ${platform}: ${passed}/${results.length} passed`);
  process.exitCode = passed === results.length ? 0 : 1;
}

main().catch((e) => {
  log(`FATAL ${e?.stack ?? e}`);
  process.exit(2);
});
