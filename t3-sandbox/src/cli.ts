#!/usr/bin/env node
import { parseArgs } from 'node:util';
import { defaultName, forwardedEnv, open, openAppLink, PLATFORMS, remove, type Opened, type Platform } from './t3.js';
import { forget, SSH_HOST, setUp, sshAlias } from './ssh.js';
import { tuistAccount, tuistServerURL, tuistUser } from './tuist.js';

const usage = `Usage: tuist-t3-sandbox ssh [--platform linux|macos|all] [--name <name>] [--retention-days <days>] [--ssh-host <host>] [--account <handle>] [--server <url>]
       tuist-t3-sandbox open [--platform linux|macos|all] [--name <name>] [--retention-days <days>] [--restart] [--no-open] [--json] [--account <handle>] [--server <url>]
       tuist-t3-sandbox delete [--platform linux|macos|all] [--name <name>] [--account <handle>] [--server <url>]

ssh prepares sandboxes for the T3 Code desktop app's own SSH environments: it creates them the first
time, adds the hosts tuist-linux and tuist-macos to ~/.ssh/config and checks that you can connect.
Then add them in T3 Code under Add environment, SSH. T3 Code starts and stops its own server there.

open runs T3 Code in a Tuist sandbox, creating it the first time, and opens the T3 Code app paired
with it, where it shows up as "Tuist Linux" or "Tuist macOS". --platform picks the sandbox: linux
(the default) is persistent, sleeps when no client is connected and wakes when T3 Code reconnects;
macos runs T3 Code for 6 hours, then sleeps with its files until the next open resumes it; all
opens both. The sandboxes are named t3-code-<user> and t3-code-<user>-macos unless --name says
otherwise (with all, the Mac gets the name plus -macos). open and ssh refuse a sandbox you didn't
create. Run open again to pair another device. ANTHROPIC_API_KEY or CLAUDE_CODE_OAUTH_TOKEN, when
set, signs Claude in on a server open starts, where by default other members of the account can read
it; --restart restarts a running one to take them. delete deletes the sandbox, everything in it
and its SSH host.
Authenticates with TUIST_TOKEN or the Tuist CLI's session (\`tuist auth login\`).`;

const PLATFORM_NAMES: Record<Platform, string> = { linux: 'Linux', macos: 'macOS' };

async function main(): Promise<void> {
  const { positionals, values } = parseArgs({
    allowPositionals: true,
    options: {
      account: { type: 'string' },
      server: { type: 'string' },
      platform: { type: 'string', default: 'linux' },
      name: { type: 'string' },
      'retention-days': { type: 'string' },
      'ssh-host': { type: 'string', default: SSH_HOST },
      restart: { type: 'boolean' },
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
  const platforms: Platform[] =
    values.platform === 'all' ? [...PLATFORMS] : PLATFORMS.includes(values.platform as Platform) ? [values.platform as Platform] : [];
  if (platforms.length === 0) throw new Error('--platform takes linux, macos or all.');
  const retentionDays = values['retention-days'] === undefined ? undefined : Number(values['retention-days']);
  if (retentionDays !== undefined && !(Number.isInteger(retentionDays) && retentionDays >= 1 && retentionDays <= 3650)) {
    throw new Error('--retention-days takes a whole number of days from 1 to 3650.');
  }
  const server = tuistServerURL(values.server);
  const account = await tuistAccount(server, values.account);
  const user = await tuistUser(server);
  const nameFor = (platform: Platform) =>
    !values.name ? defaultName(platform, user) : platform === 'macos' && platforms.length > 1 ? `${values.name}-macos` : values.name;
  // With both platforms, each line says which sandbox it is about.
  const logFor = (platform: Platform) => (message: string) =>
    process.stderr.write(`${platforms.length > 1 ? `[${PLATFORM_NAMES[platform]}] ` : ''}${message}\n`);

  switch (command) {
    case 'ssh': {
      // One at a time: each may ask to accept the host key or to add an SSH key to the profile.
      for (const platform of platforms) {
        const options = { server, account, user, platform, name: nameFor(platform), retentionDays, host: values['ssh-host'] };
        const { alias, label } = await setUp(options, logFor(platform));
        process.stdout.write(`${label}: ${alias}\n`);
      }
      process.stderr.write('In the T3 Code app, open Settings, Environments, Add environment, SSH, and pick each host above.\n');
      return;
    }
    case 'open': {
      const env = forwardedEnv();
      const opened = await Promise.all(
        platforms.map(platform =>
          open(
            {
              server,
              account,
              user,
              platform,
              name: nameFor(platform),
              retentionDays,
              env: Object.keys(env).length > 0 ? env : undefined,
              restart: values.restart,
            },
            logFor(platform),
          ),
        ),
      );
      if (values.json) {
        process.stdout.write(`${JSON.stringify(opened.length === 1 ? opened[0] : opened)}\n`);
        return;
      }
      for (const environment of opened) await report(environment, !values['no-open'], logFor(environment.platform));
      if (Object.keys(env).length === 0) {
        process.stderr.write(
          'Sign an agent in from T3 Code: Settings, Providers. Or set ANTHROPIC_API_KEY or CLAUDE_CODE_OAUTH_TOKEN (`claude setup-token`) and run open --restart.\n',
        );
      }
      return;
    }
    case 'delete': {
      for (const platform of platforms) {
        const name = nameFor(platform);
        const deleted = await remove({ server, account, name });
        await forget(sshAlias(platform, name, user));
        logFor(platform)(deleted ? `Deleted sandbox ${name} (${deleted}).` : `No sandbox named ${name} in ${account}.`);
      }
      return;
    }
    default:
      throw new Error(usage);
  }
}

async function report(opened: Opened, launch: boolean, log: (message: string) => void): Promise<void> {
  const launched = launch && (await openAppLink(opened.appLink));
  process.stdout.write(
    [
      `${opened.label}`,
      `  Sandbox: ${opened.sandboxId}`,
      `  T3 Code: ${opened.url}`,
      `  Pair a browser: ${opened.pairingUrl}`,
      `  Pair the app: ${opened.appLink}`,
      '',
    ].join('\n'),
  );
  log(
    (launched ? `Opened T3 Code to pair with ${opened.label}. ` : '') +
      'The pairing link works once. ' +
      (opened.platform === 'linux'
        ? 'The sandbox sleeps while no T3 Code window is connected and wakes when one reconnects, in under a second, or about 15 seconds after a few hours asleep.'
        : 'The Mac runs T3 Code for 6 hours, then sleeps with its files for up to 30 days; run open --platform macos again to resume it, in about 2 minutes.'),
  );
}

main().catch(error => {
  process.stderr.write(`tuist-t3-sandbox: ${error instanceof Error ? error.message : String(error)}\n`);
  process.exit(1);
});
