# @tuist/deepagents-sandbox

[Tuist sandboxes](https://docs.tuist.dev) as a [Deep Agents](https://docs.langchain.com/oss/javascript/deepagents/sandboxes) backend: Linux microVMs, and macOS VMs on Apple silicon with Xcode and the iOS Simulator.

```bash
npm install @tuist/deepagents-sandbox deepagents
```

Set `TUIST_TOKEN` to an account token with the `account:sandboxes:write` scope and `TUIST_ACCOUNT_HANDLE` to its account.

```ts
import { createDeepAgent } from 'deepagents';
import { TuistSandbox } from '@tuist/deepagents-sandbox';

const sandbox = await TuistSandbox.create({ platform: 'darwin' }); // or 'linux' (default)
try {
  const agent = createDeepAgent({ model: 'openai:gpt-5.4-mini', backend: sandbox });
  await agent.invoke({ messages: [{ role: 'user', content: 'Build a Swift package that prints hello and run it' }] });
} finally {
  await sandbox.kill();
}
```

`TuistSandbox.connect(id)` reattaches a sandbox, resuming it when paused or restoring it when archived, so a LangGraph graph factory can keep one sandbox per thread. `uploadFiles()` and `downloadFiles()` move raw bytes of any size.

## Development

Node 24 (`mise.toml`): `aube run typecheck`. `aube run test:live` creates real Linux and macOS sandboxes and needs `TUIST_TOKEN` and `TUIST_ACCOUNT_HANDLE` (`TUIST_SANDBOX_IDS=<linux>,<darwin>` reuses running ones).
