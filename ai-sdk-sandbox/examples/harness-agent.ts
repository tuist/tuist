// Runs the Pi coding agent through HarnessAgent in a Tuist sandbox. Pi runs in
// this process and uses the sandbox as its filesystem and shell.
// Needs TUIST_TOKEN, TUIST_ACCOUNT_HANDLE and OPENAI_API_KEY.
import { HarnessAgent } from '@ai-sdk/harness/agent';
import { createPi } from '@ai-sdk/harness-pi';
import { createTuistNetworkSandboxSession } from '../src/index.js';

const agent = new HarnessAgent({ harness: createPi({ auth: 'openai' }), id: 'tuist-demo' });
const sandboxSession = await createTuistNetworkSandboxSession({
  platform: (process.env.TUIST_PLATFORM as 'linux' | 'darwin') ?? 'linux',
  lifetimeSeconds: 900,
});
const session = await agent.createSession({ sandboxSession });
try {
  const result = await agent.generate({
    session,
    prompt:
      'Create fizzbuzz.py that prints FizzBuzz for 1 to 15, run it, and reply with its last three output lines.',
  });
  console.log('--- agent answer\n' + result.text);
  const listing = await sandboxSession.run({ command: 'find . -name fizzbuzz.py' });
  console.log('--- found through the adapter\n' + listing.stdout);
} finally {
  await session.destroy();
  await sandboxSession.destroy();
}
