// A SandboxAgent that builds and runs a Swift program on a macOS sandbox.
// Run: TUIST_TOKEN=... TUIST_ACCOUNT_HANDLE=... OPENAI_API_KEY=... npx tsx examples/agent.ts
import { run } from '@openai/agents';
import { Manifest, SandboxAgent } from '@openai/agents/sandbox';
import { TuistSandboxClient } from '../src/index.js';

const agent = new SandboxAgent({
  name: 'iOS engineer',
  model: 'gpt-5.5',
  instructions: 'Work in the sandbox workspace with your tools.',
  defaultManifest: new Manifest({
    entries: {
      'TASK.md': {
        type: 'file',
        content:
          'Write hello.swift, which prints the Swift compiler version it was built with, and run it with `swift hello.swift`.\n',
      },
    },
  }),
});

const result = await run(agent, 'Do the task in TASK.md and reply with what the program printed.', {
  sandbox: { client: new TuistSandboxClient({ platform: 'darwin' }) },
});
console.log(result.finalOutput);
