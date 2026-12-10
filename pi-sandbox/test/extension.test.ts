import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createAgentSession, DefaultResourceLoader, SessionManager } from '@earendil-works/pi-coding-agent';
import { expect, test, vi } from 'vitest';
import extension from '../src/extension.js';
import { createTuistPiSandbox, resumeTuistPiSandbox } from '../src/index.js';

vi.mock('../src/index.js', () => ({ createTuistPiSandbox: vi.fn(), resumeTuistPiSandbox: vi.fn() }));

test('switches in the picker and reconnects to the selected workspace after reopening Pi', async () => {
  const cwd = await mkdtemp(join(tmpdir(), 'tuist-pi-picker-'));
  const mac = sandbox('mac-id', '/Users/admin/work');
  const linux = sandbox('linux-id', '/workspace/project');
  vi.mocked(createTuistPiSandbox).mockResolvedValue(mac);
  vi.mocked(resumeTuistPiSandbox).mockResolvedValue(linux);
  vi.stubEnv('TUIST_SANDBOX_ID', undefined);
  vi.stubEnv('TUIST_SANDBOX_CWD', undefined);
  vi.stubEnv('TUIST_SANDBOX_PLATFORM', undefined);
  vi.stubEnv('TUIST_TOKEN', 'test-token');
  vi.stubEnv('TUIST_ACCOUNT_HANDLE', 'test-account');
  vi.stubEnv('TUIST_URL', 'https://tuist.example');
  const list = vi.fn(async () => Response.json({ sandboxes: [
    { id: linux.id, platform: 'linux', state: 'paused' },
    { id: 'failed-id', platform: 'darwin', state: 'error' },
  ] }));
  vi.stubGlobal('fetch', list);
  try {
    const stored = SessionManager.create(cwd, cwd);
    stored.appendMessage({ role: 'user', content: 'Build the project.', timestamp: Date.now() });
    const file = stored.getSessionFile()!;
    const select = vi.fn()
      .mockResolvedValueOnce('Create a macOS sandbox')
      .mockResolvedValueOnce('Attach to an existing sandbox')
      .mockImplementationOnce(async (_title: string, options: string[]) => {
        expect(options).toEqual(['Linux · sandbox · paused · linux-id', 'Enter a sandbox ID']);
        return options[0];
      });
    const first = await start(stored);
    try {
      const runner = first.extensionRunner!;
      const notify = vi.fn();
      runner.setUIContext({ ...runner.getUIContext(), select, notify });
      expect(await bash(first)).toBeUndefined();
      await first.prompt('/tuist-sandbox');
      expect(createTuistPiSandbox).toHaveBeenCalledWith(expect.objectContaining({ platform: 'darwin' }));
      expect(await (await bash(first))!.exec('pwd', cwd, { onData: () => {} })).toEqual({ exitCode: 0 });
      expect(mac.env.exec).toHaveBeenCalledOnce();

      await first.prompt('/tuist-sandbox');
      expect(list).toHaveBeenCalledWith('https://tuist.example/api/accounts/test-account/sandboxes', expect.anything());
      expect(notify.mock.calls.filter(([, level]) => level === 'error')).toEqual([]);
      expect(resumeTuistPiSandbox).toHaveBeenLastCalledWith({ sandboxId: linux.id });
      expect(mac.stop).toHaveBeenCalledOnce();
      expect(linux.close).not.toHaveBeenCalled();
    } finally {
      await shutdown(first);
    }
    expect(linux.close).toHaveBeenCalledOnce();
    expect(linux.stop).not.toHaveBeenCalled();

    const resumed = await start(SessionManager.open(file, cwd));
    try {
      expect(resumeTuistPiSandbox).toHaveBeenCalledTimes(1);
      const ops = (await bash(resumed))!;
      vi.mocked(resumeTuistPiSandbox).mockRejectedValueOnce(new Error('Sandbox not found'));
      await expect(ops.exec('pwd', cwd, { onData: () => {} })).rejects.toThrow('Use /tuist-sandbox to pick another');
      await ops.exec('pwd', cwd, { onData: () => {} });
      expect(resumeTuistPiSandbox).toHaveBeenLastCalledWith({ sandboxId: linux.id, cwd: linux.env.cwd });
      expect(createTuistPiSandbox).toHaveBeenCalledOnce();
    } finally {
      await shutdown(resumed);
    }
  } finally {
    vi.unstubAllEnvs();
    vi.unstubAllGlobals();
    await rm(cwd, { force: true, recursive: true });
  }

  async function start(sessionManager: SessionManager) {
    const resourceLoader = new DefaultResourceLoader({ cwd, agentDir: cwd, noExtensions: true, extensionFactories: [extension] });
    await resourceLoader.reload();
    const { session } = await createAgentSession({ cwd, agentDir: cwd, resourceLoader, sessionManager });
    await session.bindExtensions({});
    return session;
  }

  async function bash(session: Awaited<ReturnType<typeof start>>) {
    return (await session.extensionRunner!.emitUserBash({ type: 'user_bash', command: 'pwd', excludeFromContext: false, cwd }))?.operations;
  }

  async function shutdown(session: Awaited<ReturnType<typeof start>>) {
    await session.extensionRunner!.emit({ type: 'session_shutdown', reason: 'quit' });
    session.dispose();
  }
});

function sandbox(id: string, cwd: string) {
  return {
    id, env: { cwd, exec: vi.fn(async () => ({ ok: true, value: { exitCode: 0 } })) },
    stop: vi.fn(async () => {}), close: vi.fn(async () => {}),
  } as unknown as Awaited<ReturnType<typeof createTuistPiSandbox>>;
}
