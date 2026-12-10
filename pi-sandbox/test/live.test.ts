import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { BACKGROUND_CONTEXT as ctx } from '@earendil-works/chord/context';
import { createModels } from '@earendil-works/pi-ai/models';
import { fauxAssistantMessage, fauxProvider, fauxToolCall } from '@earendil-works/pi-ai/providers/faux';
import { registerFauxProvider } from '@earendil-works/pi-ai/compat';
import { createAgentSession, DefaultResourceLoader, ModelRuntime, SessionManager } from '@earendil-works/pi-coding-agent';
import { createRegistry, Harness, MemoryStorage } from '@earendil-works/pi-durable';
import { getOrThrow } from '@earendil-works/pi-durable/env';
import { CodingTools } from '@earendil-works/pi-durable/tools';
import { expect, test, vi } from 'vitest';
import { createTuistPiSandbox, resumeTuistPiSandbox } from '../dist/index.js';
import extension from '../dist/extension.js';

const platforms = (process.env.TUIST_TEST_PLATFORMS ?? 'linux,darwin').split(',').map(platform => {
  if (platform !== 'linux' && platform !== 'darwin') throw new Error(`Unknown platform: ${platform}`);
  return platform;
});

test.each(platforms)('Pi and Pi Durable use a real %s sandbox', async platform => {
  await using sandbox = await createTuistPiSandbox({ platform, lifetimeSeconds: 1200 });
  const osCommand = platform === 'darwin' ? 'xcodebuild -version' : 'uname -s';
  const osOutput = platform === 'darwin' ? /^Xcode \d/ : /^Linux$/m;
  const cwd = await mkdtemp(join(tmpdir(), 'tuist-pi-host-'));
  const path = 'pi-test/note.txt';
  const talk = (name: string, parameters: Parameters<typeof fauxToolCall>[1]) =>
    fauxAssistantMessage(fauxToolCall(name, parameters), { stopReason: 'toolUse' });
  const fake = registerFauxProvider();
  vi.stubEnv('TUIST_SANDBOX_ID', sandbox.id);
  vi.stubEnv('TUIST_SANDBOX_CWD', undefined);
  try {
    fake.setResponses([
      talk('write', { path, content: 'before π\n' }),
      talk('edit', { path, edits: [{ oldText: 'before', newText: 'after' }] }),
      talk('read', { path }),
      talk('bash', { command: `${osCommand} && test -z "\${TUIST_TOKEN+x}"` }),
      fauxAssistantMessage('Done.'),
    ]);
    const model = fake.getModel();
    const models = await ModelRuntime.create({ authPath: join(cwd, 'auth.json'), modelsPath: join(cwd, 'models.json') });
    models.registerProvider(model.provider, { baseUrl: model.baseUrl, api: model.api, apiKey: 'faux-key', models: [model] });
    const resourceLoader = new DefaultResourceLoader({
      cwd, agentDir: cwd, noExtensions: true, extensionFactories: [extension],
    });
    await resourceLoader.reload();
    const { session } = await createAgentSession({
      cwd, agentDir: cwd, model, modelRuntime: models, resourceLoader, sessionManager: SessionManager.inMemory(cwd),
    });
    try {
      await session.bindExtensions({});
      await session.prompt('Exercise the remote coding tools.');
      const results = session.messages.filter(message => message.role === 'toolResult');
      expect(results.map(result => [result.toolName, result.isError])).toEqual([
        ['write', false], ['edit', false], ['read', false], ['bash', false],
      ]);
      expect(results[2].content[0]).toMatchObject({ type: 'text', text: 'after π\n' });
      expect(results[3].content[0]).toMatchObject({ type: 'text', text: expect.stringMatching(osOutput) });
      console.log(`Pi [${platform}]:`, results[3].content[0]);
      await expect(readFile(join(cwd, path))).rejects.toMatchObject({ code: 'ENOENT' });
    } finally {
      await session.extensionRunner?.emit({ type: 'session_shutdown', reason: 'quit' });
      session.dispose();
    }

    // Reopen against the same disk in a fresh connection, as a new Durable worker would.
    const resumed = await resumeTuistPiSandbox({ sandboxId: sandbox.id });
    try {
      const faux = fauxProvider();
      const models = createModels();
      models.setProvider(faux.provider);
      faux.setResponses([
        talk('edit', { path, edits: [{ oldText: 'after', newText: 'durable' }] }),
        talk('bash', { command: `cat ${path} > durable.txt && ${osCommand} >> durable.txt` }),
        fauxAssistantMessage('Done.'),
      ]);
      const registry = createRegistry();
      registry.install(CodingTools);
      const harness = await Harness.open(new MemoryStorage(), { models, registry, env: () => resumed.env }, ctx);
      try {
        const conversation = await harness.createConversation({
          ownership: { kind: 'ownerless' }, agent: { model: { provider: 'faux', modelId: 'faux-1' } },
        }, ctx);
        await (await conversation.submit({ type: 'input', content: 'Edit the remote note and record the platform.' }, ctx)).wait(ctx);
        const contents = getOrThrow(await resumed.env.readTextFile('durable.txt', ctx));
        expect(contents).toContain('durable π\n');
        expect(contents.split('\n').slice(1).join('\n')).toMatch(osOutput);
        console.log(`Pi Durable [${platform}]:`, contents.trimEnd());
      } finally {
        await harness.close(ctx);
      }

      // Exercise binary frames, including data that cannot survive a UTF-8 round trip.
      const bytes = Uint8Array.from({ length: 300_000 }, (_, i) => (i * 17) % 256);
      getOrThrow(await resumed.env.writeFile('binary', bytes, ctx));
      expect(Buffer.from(getOrThrow(await resumed.env.readBinaryFile('binary', ctx))).equals(bytes)).toBe(true);
      const timedOut = await resumed.env.exec('sleep 30', { timeout: 1 }, ctx);
      expect(timedOut).toMatchObject({ ok: false, error: { code: 'timeout' } });
      expect(getOrThrow(await resumed.env.exec('exit 7', undefined, ctx)).exitCode).toBe(7);
    } finally {
      await resumed.close();
    }
  } finally {
    vi.unstubAllEnvs();
    fake.unregister();
    await rm(cwd, { recursive: true, force: true });
  }
});
