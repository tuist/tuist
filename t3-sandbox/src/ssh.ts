import { spawn } from 'node:child_process';
import { mkdir, readFile, writeFile } from 'node:fs/promises';
import { homedir } from 'node:os';
import { dirname, join } from 'node:path';
import { SandboxAPI } from './api.js';
import { defaultName, environmentLabel, findOrCreate, ROOT_ENV, shellQuote, type OpenOptions, type Platform } from './t3.js';

export const SSH_HOST = 'tuist.run';

/** The host T3 Code lists for the sandbox, from ~/.ssh/config. */
export const sshAlias = (platform: Platform, name: string, user: string) =>
  name === defaultName(platform, user) ? `tuist-${platform}` : `tuist-${platform}-${name}`;

const configPath = () => join(homedir(), '.ssh', 'config');

/** This tool's own entry for `alias`, up to the next unindented line. */
const entryPattern = (alias: string) => new RegExp(`^# Added by tuist-t3-sandbox\\nHost ${alias}\\n(?:[ \\t]+.*\\n)*\\n?`, 'm');

/**
 * Adds the host that reaches the sandbox `id`, not its name, which another member can take once the
 * sandbox is gone. It goes first, since ssh takes the first value it
 * finds and a `Host *` above it could set another user. An entry that already points there stays as
 * it is, with whatever the member added to it, such as an IdentityFile.
 */
export function addHost(config: string, alias: string, host: string, id: string): string {
  const lines = `  HostName ${host}\n  User ${id}\n`;
  if (entryPattern(alias).exec(config)?.[0].includes(lines)) return config;
  return `# Added by tuist-t3-sandbox\nHost ${alias}\n${lines}\n${removeHost(config, alias)}`;
}

export const removeHost = (config: string, alias: string) => config.replace(entryPattern(alias), '');

async function editConfig(edit: (config: string) => string): Promise<void> {
  const path = configPath();
  const config = await readFile(path, 'utf8').catch(error => {
    if (error.code === 'ENOENT') return '';
    throw error;
  });
  const edited = edit(config);
  if (edited === config) return;
  await mkdir(dirname(path), { recursive: true, mode: 0o700 });
  await writeFile(path, edited, { mode: 0o600 });
}

export const forget = (alias: string) => editConfig(config => removeHost(config, alias));

/**
 * Names the machine, which T3 Code shows as the environment's name when it starts its own server.
 * On Linux it also sets that server's variables, which T3 Code reads through a login shell.
 */
export const prepareScript = (platform: Platform, label: string) =>
  platform === 'macos'
    ? `sudo scutil --set ComputerName ${shellQuote(label)}`
    : `printf 'PRETTY_HOSTNAME="%s"\\n' ${shellQuote(label)} > /etc/machine-info && echo 'export ${ROOT_ENV}' > /etc/profile.d/t3-code.sh`;

export type SetUpOptions = Pick<OpenOptions, 'server' | 'account' | 'user' | 'name' | 'platform' | 'retentionDays'> & { host: string };

/**
 * Prepares a sandbox for T3 Code's SSH environments: T3 Code installs and starts its server over
 * SSH and reaches it through `ssh -L`, so nothing is exposed and there is no pairing link. The first
 * connection runs here, in the member's terminal, because it may ask to accept the host key and, for
 * an SSH key no Tuist profile holds yet, to add it, which T3 Code can't show.
 */
export async function setUp(options: SetUpOptions, log: (message: string) => void): Promise<{ alias: string; label: string }> {
  const api = new SandboxAPI(options.server, options.account);
  const label = environmentLabel(options.platform, options.name, options.user);
  const alias = sshAlias(options.platform, options.name, options.user);
  const { sandbox, created } = await findOrCreate(api, options, log);
  if (!created && sandbox.state !== 'running') log(`Waking ${options.name}...`);
  const prepared = await api.exec(sandbox.id, prepareScript(options.platform, label));
  if (prepared.exitCode !== 0) throw new Error(`Preparing the sandbox failed:\n${prepared.stderr.trim()}`);
  await editConfig(config => addHost(config, alias, options.host, sandbox.id));

  log(`Connecting to ${alias}...`);
  if ((await ssh(process.stdin.isTTY ? '-t' : '-T', alias, 'true')) !== 0) {
    throw new Error(`ssh ${alias} failed. Fix what it printed above, then run this again.`);
  }
  // A Linux sandbox keeps the guest agent it was created with, and older ones run every SSH
  // command on a terminal, which mangles the output T3 Code reads.
  if ((await ssh('-T', alias, 'test ! -t 0')) !== 0) {
    throw new Error(
      `Sandbox ${options.name} was created before Tuist supported T3 Code over SSH. Use a new one with --name, or run delete, which removes its files, and then this again.`,
    );
  }
  return { alias, label };
}

/** Runs a command over SSH. Its output goes to stderr, so stdout holds only the hosts. */
const ssh = (...args: string[]) =>
  new Promise<number | null>((resolve, reject) => {
    const child = spawn('ssh', args, { stdio: ['inherit', 2, 'inherit'] });
    child.on('error', reject);
    child.on('close', resolve);
  });
