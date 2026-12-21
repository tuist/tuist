// Runs a Claude Agent SDK agent whose shell and file work happens in a Tuist
// sandbox: macOS by default, where it builds and tests a Swift package.
// Needs TUIST_TOKEN, TUIST_ACCOUNT_HANDLE and ANTHROPIC_API_KEY.
import { query } from '@anthropic-ai/claude-agent-sdk';
import { createTuistSandbox, resumeTuistSandbox } from '../src/index.js';

const platform = (process.env.TUIST_PLATFORM as 'linux' | 'darwin' | undefined) ?? 'darwin';
// TUIST_SANDBOX_ID reuses a sandbox you created earlier instead.
await using sandbox = process.env.TUIST_SANDBOX_ID
  ? await resumeTuistSandbox({ sandboxId: process.env.TUIST_SANDBOX_ID })
  : await createTuistSandbox({ platform, lifetimeSeconds: 1800 });
console.log(`sandbox ${sandbox.id} (${platform})`);

const prompt =
  platform === 'darwin'
    ? 'Create a Swift package named Greeter with a library function greet(_ name: String) -> String that returns "Hello, <name>!" and an XCTest that checks it. Run swift test, fix anything that fails, then write the Swift and Xcode versions and the test summary to report.txt in the working directory. Answer with the contents of report.txt.'
    : 'Write a Python module greeter.py with greet(name) returning "Hello, <name>!" and a unittest for it, run the tests with python3 -m unittest, then write the OS and Python versions and the test result to report.txt in the working directory. Answer with the contents of report.txt.';

for await (const message of query({
  prompt,
  options: {
    ...sandbox.options,
    model: process.env.CLAUDE_MODEL ?? 'claude-sonnet-5-5',
    maxTurns: 30,
  },
})) {
  if (message.type === 'system' && message.subtype === 'init') {
    console.log('tools:', message.tools.join(', '));
  } else if (message.type === 'assistant') {
    for (const block of message.message.content) {
      if (block.type === 'tool_use') console.log(`→ ${block.name} ${JSON.stringify(block.input).slice(0, 200)}`);
    }
  } else if (message.type === 'result') {
    console.log(`--- ${message.subtype} after ${message.num_turns} turns`);
    if (message.subtype === 'success') console.log(message.result);
  }
}

console.log('--- report.txt read from the host');
console.log(await sandbox.session.restricted().readTextFile({ path: 'report.txt' }));
