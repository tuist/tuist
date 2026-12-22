#!/usr/bin/env node
import { parseArgs } from 'node:util';
import { DEFAULT_NAME, open, openAppLink, remove } from './t3.js';
import { tuistAccount, tuistServerURL } from './tuist.js';

const usage = `Usage: tuist-t3-sandbox open [--name <name>] [--retention-days <days>] [--no-open] [--json] [--account <handle>] [--server <url>]
       tuist-t3-sandbox delete [--name <name>] [--account <handle>] [--server <url>]

open runs T3 Code in a persistent Tuist Linux sandbox (named ${DEFAULT_NAME} unless --name says
otherwise), creating it the first time, and opens the T3 Code app paired with it. The sandbox
sleeps when no client is connected and wakes when T3 Code reconnects. Run it again to pair
another device. delete deletes the sandbox and everything in it.
Authenticates with TUIST_TOKEN or the Tuist CLI's session (\`tuist auth login\`).`;

const log = (message: string) => process.stderr.write(`${message}\n`);

async function main(): Promise<void> {
  const { positionals, values } = parseArgs({
    allowPositionals: true,
    options: {
      account: { type: 'string' },
      server: { type: 'string' },
      name: { type: 'string', default: DEFAULT_NAME },
      'retention-days': { type: 'string' },
      'no-open': { type: 'boolean' },
      json: { type: 'boolean' },
      help: { type: 'boolean', short: 'h' },
    },
  });
  const [command] = positionals;
  if (values.help || !command) {
    process.stdout.write(`${usage}\n`);
    return;
  }
  const retentionDays = values['retention-days'] === undefined ? undefined : Number(values['retention-days']);
  if (retentionDays !== undefined && !(Number.isInteger(retentionDays) && retentionDays >= 1 && retentionDays <= 3650)) {
    throw new Error('--retention-days takes a whole number of days from 1 to 3650.');
  }
  const server = tuistServerURL(values.server);
  const options = { server, account: await tuistAccount(server, values.account), name: values.name!, retentionDays };

  switch (command) {
    case 'open': {
      const opened = await open(options, log);
      if (values.json) {
        process.stdout.write(`${JSON.stringify(opened)}\n`);
        return;
      }
      const launched = !values['no-open'] && (await openAppLink(opened.appLink));
      process.stdout.write(
        [
          `Sandbox: ${opened.sandboxId}`,
          `T3 Code: ${opened.url}`,
          `Pair a browser: ${opened.pairingUrl}`,
          `Pair the app: ${opened.appLink}`,
          '',
        ].join('\n'),
      );
      log(
        (launched ? 'Opened T3 Code to pair with the sandbox. ' : '') +
          'The pairing link works once. The sandbox sleeps while no T3 Code window is connected and wakes when one reconnects, ' +
          'in under a second, or about 15 seconds after a few hours asleep.',
      );
      return;
    }
    case 'delete': {
      const deleted = await remove(options);
      log(deleted ? `Deleted sandbox ${options.name} (${deleted}).` : `No sandbox named ${options.name} in ${options.account}.`);
      return;
    }
    default:
      throw new Error(usage);
  }
}

main().catch(error => {
  log(`tuist-t3-sandbox: ${error instanceof Error ? error.message : String(error)}`);
  process.exit(1);
});
