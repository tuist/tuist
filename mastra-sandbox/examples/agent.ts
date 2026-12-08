/**
 * A Mastra agent whose workspace is a Tuist sandbox.
 *
 *   TUIST_TOKEN=... TUIST_ACCOUNT_HANDLE=... OPENAI_API_KEY=... \
 *     npx tsx examples/agent.ts [linux|darwin]
 *
 * The agent writes a small HTTP server, runs it as a background process,
 * checks it with curl, stops it, and reports what it saw.
 */
import { Agent } from '@mastra/core/agent';
import { Workspace } from '@mastra/core/workspace';

import { TuistSandbox } from '../src/index.js';

const platform = (process.argv[2] ?? 'linux') as 'linux' | 'darwin';
const sandbox = new TuistSandbox({ platform, capacityWaitMs: 5 * 60_000, lifetimeSeconds: 3600 });
const workspace = new Workspace({ sandbox, filesystem: sandbox.filesystem });

const agent = new Agent({
  id: 'tuist-sandbox-agent',
  name: 'Tuist sandbox agent',
  instructions: 'You are a careful engineer working in a remote sandbox. Use the workspace tools for every file and command.',
  model: process.env.MODEL ?? 'openai/gpt-5.1',
  workspace,
});

try {
  await workspace.init();
  console.log(`sandbox ${sandbox.sandboxId} (${platform}) running in ${sandbox.workingDirectory}`);
  const result = await agent.generate(
    [
      'In the workspace directory:',
      '1. Report `uname -sm` and the Python version.',
      '2. Write server.py: a Python HTTP server on 127.0.0.1:8099 that answers GET / with the text "hello from <uname -s output>".',
      '3. Start it as a background process, then use curl to fetch http://127.0.0.1:8099/ and report the body.',
      '4. Kill the background process and confirm it is no longer running.',
      'Finish with a short summary of each step and its result.',
    ].join('\n'),
    { maxSteps: 25 },
  );
  for (const step of result.steps) {
    for (const call of step.toolCalls ?? []) {
      const payload = (call as { payload?: { toolName?: string; args?: unknown } }).payload ?? call;
      console.log(`tool ${(payload as { toolName?: string }).toolName}: ${JSON.stringify((payload as { args?: unknown }).args).slice(0, 200)}`);
    }
  }
  console.log('\n--- agent answer ---\n' + result.text);
} finally {
  await workspace.destroy().catch(error => console.error('destroy failed', error));
}
