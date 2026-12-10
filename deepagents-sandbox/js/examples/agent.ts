// Runs a Deep Agent in a Tuist sandbox:
//   TUIST_TOKEN=... TUIST_ACCOUNT_HANDLE=... OPENAI_API_KEY=... npx tsx examples/agent.ts [linux|darwin]
// Set TUIST_SANDBOX_ID to run in an existing sandbox instead of a new one.
import { createDeepAgent } from 'deepagents';
import { TuistSandbox } from '../src/index.js';

const platform = process.argv[2] === 'darwin' ? 'darwin' : 'linux';
const task =
  platform === 'darwin'
    ? "Create a Swift package named Greeter whose executable prints 'Hello from Tuist', build and run it with swift, and tell me the exact output and the Xcode version."
    : 'Write a Node.js script that prints the first 10 Fibonacci numbers, run it, and tell me the output.';

const existing = process.env.TUIST_SANDBOX_ID;
const sandbox = existing ? await TuistSandbox.connect(existing) : await TuistSandbox.create({ platform });
try {
  const agent = createDeepAgent({
    model: 'openai:gpt-5.4-mini',
    systemPrompt: 'You are a coding assistant working in a sandbox.',
    backend: sandbox,
  });
  const result = await agent.invoke({ messages: [{ role: 'user', content: task }] });
  for (const message of result.messages) {
    for (const call of (message as { tool_calls?: { name: string; args: unknown }[] }).tool_calls ?? []) {
      console.log(`tool ${call.name}: ${JSON.stringify(call.args).slice(0, 120)}`);
    }
  }
  console.log(result.messages.at(-1)?.content);
} finally {
  if (!existing) await sandbox.kill();
}
