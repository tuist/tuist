// Runs a model with the AI SDK bash tool in a Tuist macOS sandbox.
// Needs TUIST_TOKEN, TUIST_ACCOUNT_HANDLE and OPENAI_API_KEY.
import { createOpenAI } from '@ai-sdk/openai';
import { createBashTool } from '@ai-sdk/tool-bash';
import { generateText, isStepCount } from 'ai';
import { createTuistNetworkSandboxSession } from '../src/index.js';

const openai = createOpenAI({ apiKey: process.env.OPENAI_API_KEY });
const session = await createTuistNetworkSandboxSession({
  platform: (process.env.TUIST_PLATFORM as 'linux' | 'darwin') ?? 'darwin',
  lifetimeSeconds: 900,
});

try {
  const sandbox = session.restricted();
  const result = await generateText({
    model: openai(process.env.MODEL ?? 'gpt-5.6-terra'),
    tools: { bash: createBashTool({ timeout: 120_000 }) },
    experimental_sandbox: sandbox,
    stopWhen: isStepCount(8),
    prompt:
      'Find out which OS version and toolchain (Xcode or compilers) this machine has, then write a Swift file hello.swift that prints "Hello from Tuist", compile and run it with swiftc if available, and write a two-line report to report.txt. Answer with the report.',
  });
  for (const step of result.steps) {
    for (const call of step.toolCalls) console.log('$', (call.input as { command: string }).command);
  }
  console.log('--- model answer\n' + result.text);
  console.log('--- report.txt read through the adapter\n' + (await sandbox.readTextFile({ path: 'report.txt' })));
} finally {
  await session.destroy();
}
