#!/usr/bin/env node
import { parseArgs } from 'node:util';
import { SandboxAPI } from './api.js';
import { proxy } from './proxy.js';
import { create, destroy, log, resume, suspend, type RecipeOptions } from './recipe.js';
import { tuistAccount, tuistServerURL } from './tuist.js';

const usage = `Usage: tuist-orca-sandbox <create|suspend|resume|destroy> [--account <handle>] [--server <url>] [--xcode <version>] [--os <macos-NN>]
       tuist-orca-sandbox proxy --account <handle> [--server <url>] <sandbox-id>

The lifecycle commands are an Orca environment recipe: Orca runs them, passes the workspace in
ORCA_* variables and lifecycle JSON on stdin, and reads one JSON result on stdout.
Authenticates with TUIST_TOKEN or the Tuist CLI's session (\`tuist auth login\`).`;

async function main(): Promise<void> {
  const { positionals, values } = parseArgs({
    allowPositionals: true,
    options: {
      account: { type: 'string' },
      server: { type: 'string' },
      xcode: { type: 'string' },
      os: { type: 'string' },
      help: { type: 'boolean', short: 'h' },
    },
  });
  const [command, sandboxId] = positionals;
  if (values.help || !command) {
    process.stdout.write(`${usage}\n`);
    return;
  }
  const server = tuistServerURL(values.server);

  if (command === 'proxy') {
    if (!sandboxId || !values.account) throw new Error(usage);
    process.exit(await proxy(new SandboxAPI(server, values.account), sandboxId));
  }

  // Lifecycle payloads name the account the sandbox was created in; only create picks one.
  const options = async (): Promise<RecipeOptions> => ({
    server,
    account: await tuistAccount(server, values.account),
    xcode: values.xcode,
    os: values.os,
  });
  const lazy: RecipeOptions = { server, account: values.account ?? process.env.TUIST_ACCOUNT_HANDLE ?? '' };
  switch (command) {
    case 'create':
      print(await create(await options()));
      return;
    case 'suspend':
      await suspend(lazy, await payload());
      return;
    case 'resume':
      print(await resume(lazy, await payload()));
      return;
    case 'destroy':
      await destroy(lazy, await payload());
      return;
    default:
      throw new Error(usage);
  }
}

async function payload(): Promise<object> {
  if (process.stdin.isTTY) return {};
  let text = '';
  for await (const chunk of process.stdin) text += chunk;
  return text.trim() ? JSON.parse(text) : {};
}

// Orca reads exactly one JSON object from stdout; everything else goes to stderr.
const print = (result: object) => process.stdout.write(`${JSON.stringify(result)}\n`);

main().catch(error => {
  log(`tuist-orca-sandbox: ${error instanceof Error ? error.message : String(error)}`);
  process.exit(1);
});
