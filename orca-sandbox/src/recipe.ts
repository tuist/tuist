import { execFile } from 'node:child_process';
import { access, appendFile, mkdir, readFile, rm, writeFile } from 'node:fs/promises';
import { homedir } from 'node:os';
import { basename, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';
import { SandboxAPI, SandboxAPIError, type Sandbox } from './api.js';
import { closeProxies, LIFETIME_SECONDS, stateRoot } from './proxy.js';

const execFileAsync = promisify(execFile);

export type RecipeOptions = { server: string; account: string; xcode?: string; os?: string };
type State = { sandboxId: string; server: string; account: string; root?: string };
type UserData = State & { provider: 'tuist' };
type LifecyclePayload = { instanceId?: string; recipeResult?: { userData?: Partial<UserData> } };

const GUEST_USER = 'runner';

export function shellQuote(value: string): string {
  return `'${value.replaceAll("'", "'\\''")}'`;
}

/** Where a workspace's key and sandbox ID live on this machine, by Orca's VM instance ID. */
export function stateDirectory(instanceId: string): string {
  if (!/^[A-Za-z0-9._-]+$/.test(instanceId)) throw new Error(`Unexpected Orca VM instance ID: ${instanceId}`);
  return join(stateRoot(), instanceId);
}

/** The name Orca dials and `known_hosts` records; the proxy, not DNS, reaches it. */
export const hostAlias = (sandboxId: string) => `tuist-sandbox-${sandboxId}`;

/** The clone's path in the guest: `~/work/<name>`, where Tuist prebuilds and `tuist sandbox sync` put it. */
export function projectRoot(repoUrl: string, repoPath: string): string {
  const name = basename(repoUrl.replace(/\/+$/, '').replace(/\.git$/, '')) || basename(repoPath);
  if (!/^[A-Za-z0-9._-]+$/.test(name)) throw new Error(`Cannot derive a directory name from ${repoUrl || repoPath}.`);
  return `/Users/${GUEST_USER}/work/${name}`;
}

/** A GitHub SSH URL as HTTPS: the guest has no SSH key for GitHub. */
export function cloneURL(repoUrl: string): string {
  const ssh = /^(?:ssh:\/\/)?git@github\.com[:/](.+?)(?:\.git)?\/?$/.exec(repoUrl);
  return ssh ? `https://github.com/${ssh[1]}.git` : repoUrl;
}

/** `owner/name` of a github.com repository, which Tuist can boot from a prebuild. */
export function githubRepository(repoUrl: string): string | undefined {
  return /^https:\/\/github\.com\/([^/]+\/[^/]+?)(?:\.git)?\/?$/.exec(cloneURL(repoUrl))?.[1];
}

export async function create(options: RecipeOptions): Promise<object> {
  const instanceId = requireEnv('ORCA_VM_INSTANCE_ID');
  const repoPath = process.env.ORCA_REPO_PATH || process.cwd();
  const repoUrl = await repositoryURL(repoPath);
  if (!repoUrl) {
    throw new Error('This repository has no remote. A Tuist sandbox clones the repository, so push it to a Git host first.');
  }
  if (!/^https:\/\//.test(cloneURL(repoUrl))) {
    throw new Error(`The sandbox has no SSH key for ${repoUrl}; use an HTTPS remote or a GitHub one.`);
  }
  const directory = stateDirectory(instanceId);
  await mkdir(directory, { recursive: true, mode: 0o700 });
  const api = new SandboxAPI(options.server, options.account);

  // A create Orca retried for the same instance reuses its sandbox.
  let state = await readState(directory);
  if (!state) {
    const sandbox = await createSandbox(api, options, githubRepository(repoUrl));
    state = { sandboxId: sandbox.id, server: options.server, account: options.account };
    // Recorded before the slow steps, so destroy finds the sandbox if they fail.
    await writeFile(join(directory, 'state.json'), JSON.stringify(state), { mode: 0o600 });
    log(`Created macOS sandbox ${sandbox.id} in ${options.account}.`);
  }

  const key = join(directory, 'id_ed25519');
  // A retried create keeps the key it made.
  if (!(await exists(key))) {
    await execFileAsync('ssh-keygen', ['-q', '-t', 'ed25519', '-N', '', '-C', `orca-${instanceId}`, '-f', key]);
  }
  const publicKey = (await readFile(`${key}.pub`, 'utf8')).trim();
  const root = projectRoot(repoUrl, repoPath);
  if (state.root !== root) {
    state = { ...state, root };
    await writeFile(join(directory, 'state.json'), JSON.stringify(state), { mode: 0o600 });
  }

  log('Authorizing the workspace key and reading the host keys...');
  const authorized = await api.exec(
    state.sandboxId,
    `set -e
mkdir -p ~/.ssh && chmod 700 ~/.ssh
touch ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys
grep -qxF ${shellQuote(publicKey)} ~/.ssh/authorized_keys || printf '%s\\n' ${shellQuote(publicKey)} >> ~/.ssh/authorized_keys
cat /etc/ssh/ssh_host_*_key.pub`,
  );
  if (authorized.exitCode !== 0) throw new Error(`Could not authorize the SSH key: ${authorized.stderr.trim()}`);
  await trustHostKeys(hostAlias(state.sandboxId), authorized.stdout);

  log(`Cloning ${repoUrl} to ${root}...`);
  const token = await gitToken(repoUrl);
  const cloned = await api.run(state.sandboxId, cloneScript, {
    ROOT: root,
    URL: cloneURL(repoUrl),
    REF_HEAD: process.env.ORCA_REPO_REF_HEAD ?? '',
    ...(token ? gitAuthEnv(token) : {}),
  });
  if (cloned !== 0) throw new Error(`Cloning ${repoUrl} in the sandbox failed with exit code ${cloned}.`);

  if (token) {
    if (await creatorOnly(api)) {
      const stored = await api.run(state.sandboxId, storeTokenScript, { GIT_TOKEN: token });
      if (stored !== 0) log(`Storing the GitHub token failed with exit code ${stored}; agents cannot push from this sandbox.`);
    } else {
      log(
        `Not storing your GitHub token in the sandbox, so agents cannot push from it: ${options.account} lets every member ` +
          'with the same cache access run commands in and snapshot other members’ sandboxes. An administrator can turn on ' +
          'creator-only access in the account’s sandbox settings to let agents push.',
      );
    }
  }

  // Orca's emulator pane and `orca emulator` run serve-sim on the host of the Orca runtime. Orca
  // bundles it only with the desktop app, so a remote runtime looks for it on PATH.
  log('Installing serve-sim for the iOS simulator...');
  const simulator = await api.run(state.sandboxId, 'command -v serve-sim >/dev/null || npm install --global --silent serve-sim');
  if (simulator !== 0) log(`Installing serve-sim failed with exit code ${simulator}; the emulator pane will not reach this sandbox.`);

  return result(state, root, key);
}

/**
 * Pauses the sandbox. Tuist refuses while a port connection is open, and Orca suspends with its
 * SSH connection still up, so this first closes the workspace's tunnels, then retries while the
 * node notices they ended.
 */
export async function suspend(options: RecipeOptions, payload: LifecyclePayload): Promise<void> {
  const state = await lifecycleState(options, payload);
  const api = new SandboxAPI(state.server, state.account);
  await closeProxies(state.sandboxId);
  for (let attempt = 1; ; attempt++) {
    try {
      await api.request('POST', `/${state.sandboxId}/pause`);
      return;
    } catch (error) {
      // A retried suspend finds the sandbox already paused, or archived once its lifetime ended.
      if (await inState(api, state.sandboxId, error, ['paused', 'archived'])) return;
      if (!(error instanceof SandboxAPIError && error.code === 'sandbox_busy') || attempt === 15) throw error;
      await new Promise(resolve => setTimeout(resolve, 2000));
    }
  }
}

/** Resumes the sandbox and prints the same connection, whose address does not change. */
export async function resume(options: RecipeOptions, payload: LifecyclePayload): Promise<object> {
  const state = await lifecycleState(options, payload);
  const api = new SandboxAPI(state.server, state.account);
  await api.request<Sandbox>('POST', `/${state.sandboxId}/resume`).catch(async error => {
    if (!(await inState(api, state.sandboxId, error, ['running']))) throw error;
  });
  await api.request('POST', `/${state.sandboxId}/extend`, { lifetime_seconds: LIFETIME_SECONDS }).catch(() => {});
  const directory = stateDirectory(requireInstanceId(payload));
  // The root create cloned to, not one derived again from a remote that may have changed.
  const recorded = (await readState(directory))?.root ?? state.root;
  const repoPath = process.env.ORCA_REPO_PATH || process.cwd();
  const root = recorded ?? projectRoot(await repositoryURL(repoPath), repoPath);
  return result({ ...state, root }, root, join(directory, 'id_ed25519'));
}

export async function destroy(options: RecipeOptions, payload: LifecyclePayload): Promise<void> {
  const instanceId = requireInstanceId(payload);
  const directory = stateDirectory(instanceId);
  const state = await lifecycleState(options, payload).catch(() => undefined);
  if (state) {
    try {
      await new SandboxAPI(state.server, state.account).request('DELETE', `/${state.sandboxId}`);
    } catch (error) {
      if (!(error instanceof SandboxAPIError && error.status === 404)) throw error;
    }
    await closeProxies(state.sandboxId);
    await execFileAsync('ssh-keygen', ['-R', hostAlias(state.sandboxId), '-f', knownHostsPath()]).catch(() => {});
  } else if (!(await exists(directory))) {
    // Orca keeps a VM whose create never returned; without a record nothing was created here.
    log(`No Tuist sandbox was recorded for ${instanceId}.`);
  }
  await rm(directory, { recursive: true, force: true });
}

/** Whether a refused state change left the sandbox where the caller wanted it anyway. */
async function inState(api: SandboxAPI, id: string, error: unknown, states: string[]): Promise<boolean> {
  if (!(error instanceof SandboxAPIError && error.code === 'invalid_state')) return false;
  const sandbox = await api.request<Sandbox>('GET', `/${id}`).catch(() => undefined);
  return !!sandbox && states.includes(sandbox.state);
}

async function createSandbox(api: SandboxAPI, options: RecipeOptions, repository: string | undefined): Promise<Sandbox> {
  const body = {
    platform: 'darwin',
    lifetime_seconds: LIFETIME_SECONDS,
    ...(options.xcode ? { xcode_version: options.xcode } : {}),
    ...(options.os ? { os_version: options.os } : {}),
  };
  if (repository) {
    // A repository connected to the account boots from its prebuild, already cloned.
    try {
      return await api.request<Sandbox>('POST', '', { ...body, repository });
    } catch (error) {
      if (!(error instanceof SandboxAPIError && error.code === 'invalid_parameters')) throw error;
    }
  }
  return api.request<Sandbox>('POST', '', body);
}

function result(state: State, root: string, identityFile: string): object {
  const cli = fileURLToPath(new URL('./cli.js', import.meta.url));
  const proxyCommand = [process.execPath, cli, 'proxy', '--server', state.server, '--account', state.account, state.sandboxId]
    .map(shellQuote)
    .join(' ');
  const userData: UserData = { provider: 'tuist', ...state };
  return {
    schemaVersion: 1,
    connection: {
      type: 'ssh',
      projectRoot: root,
      target: {
        label: `Tuist sandbox ${state.sandboxId.slice(0, 8)}`,
        host: hostAlias(state.sandboxId),
        port: 22,
        username: GUEST_USER,
        identityFile,
        identitiesOnly: true,
        proxyCommand,
      },
    },
    userData,
  };
}

/**
 * Git configuration, as environment variables for one command, that sends a GitHub token to
 * github.com: the clone authenticates without the token reaching the guest's disk or the remote
 * URL. The server does not store command environments.
 */
function gitAuthEnv(token: string): Record<string, string> {
  return {
    GIT_CONFIG_COUNT: '1',
    GIT_CONFIG_KEY_0: 'http.https://github.com/.extraheader',
    GIT_CONFIG_VALUE_0: `AUTHORIZATION: basic ${Buffer.from(`x-access-token:${token}`).toString('base64')}`,
  };
}

/**
 * Whether the account keeps each member sandbox's guest to its creator. Every command shares the
 * guest's user and home, so off, the account's default, any member whose cache access covers
 * this sandbox could run a command in it, or snapshot it and boot the copy, and read a token
 * stored there. Administrators are kept out too when it is on.
 */
async function creatorOnly(api: SandboxAPI): Promise<boolean> {
  const settings = await api.request<{ creator_only_access?: boolean }>('GET', '/settings').catch(() => undefined);
  return settings?.creator_only_access === true;
}

// Clones or updates the repository, then makes sure the commit Orca pinned the workspace's base
// to is there, since Orca creates the workspace's worktree from it. A GitHub token reaches git
// only through this command's environment (`gitAuthEnv`).
const cloneScript = `set -euo pipefail
export GIT_TERMINAL_PROMPT=0
if [ -d "$ROOT/.git" ]; then
  git -C "$ROOT" fetch --quiet origin
else
  mkdir -p "$(dirname "$ROOT")"
  git clone --quiet -- "$URL" "$ROOT"
fi
if [ -n "$REF_HEAD" ] && ! git -C "$ROOT" cat-file -e "$REF_HEAD^{commit}" 2>/dev/null; then
  git -C "$ROOT" fetch --quiet origin -- "$REF_HEAD"
fi
`;

// Orca's agents push from the sandbox, so where only its creator reaches inside (`creatorOnly`),
// the GitHub token goes in git's credential store for github.com only (~/.git-credentials,
// mode 600), never in the remote URL.
const storeTokenScript = `set -euo pipefail
umask 077
touch ~/.git-credentials
grep -vF "@github.com" ~/.git-credentials > ~/.git-credentials.new || true
printf 'https://x-access-token:%s@github.com\\n' "$GIT_TOKEN" >> ~/.git-credentials.new
mv ~/.git-credentials.new ~/.git-credentials
git config --global credential.https://github.com.helper store
`;

async function trustHostKeys(alias: string, hostKeys: string): Promise<void> {
  const lines = hostKeys
    .split('\n')
    .map(line => line.trim().split(/\s+/))
    .filter(([type, key]) => type && key && /^(ssh-|ecdsa-)/.test(type))
    .map(([type, key]) => `${alias} ${type} ${key}\n`);
  if (lines.length === 0) throw new Error('The sandbox reported no SSH host keys.');
  // Read through the authenticated API, so these keys are the guest's own.
  const path = knownHostsPath();
  await mkdir(join(homedir(), '.ssh'), { recursive: true, mode: 0o700 });
  await execFileAsync('ssh-keygen', ['-R', alias, '-f', path]).catch(() => {});
  await appendFile(path, lines.join(''), { mode: 0o600 });
}

const knownHostsPath = () => join(homedir(), '.ssh', 'known_hosts');

/** The remote Orca resolved the workspace's base against, else the checkout's `origin`. */
async function repositoryURL(repoPath: string): Promise<string> {
  if (process.env.ORCA_REPO_URL) return process.env.ORCA_REPO_URL;
  try {
    return (await execFileAsync('git', ['-C', repoPath, 'remote', 'get-url', 'origin'])).stdout.trim();
  } catch {
    return '';
  }
}

/** A GitHub token, and only for a github.com remote: it never goes to another host. */
export async function gitToken(repoUrl: string): Promise<string | undefined> {
  if (!githubRepository(repoUrl)) return undefined;
  const token = process.env.GH_TOKEN || process.env.GITHUB_TOKEN;
  if (token) return token;
  try {
    return (await execFileAsync('gh', ['auth', 'token'])).stdout.trim() || undefined;
  } catch {
    return undefined;
  }
}

async function lifecycleState(options: RecipeOptions, payload: LifecyclePayload): Promise<State> {
  const data = payload.recipeResult?.userData;
  if (data?.sandboxId) {
    return { sandboxId: data.sandboxId, server: data.server ?? options.server, account: data.account ?? options.account };
  }
  const state = await readState(stateDirectory(requireInstanceId(payload)));
  if (!state) throw new Error('No Tuist sandbox is recorded for this workspace.');
  return state;
}

async function readState(directory: string): Promise<State | undefined> {
  try {
    return JSON.parse(await readFile(join(directory, 'state.json'), 'utf8')) as State;
  } catch {
    return undefined;
  }
}

function requireInstanceId(payload: LifecyclePayload): string {
  const id = payload.instanceId || process.env.ORCA_VM_INSTANCE_ID;
  if (!id) throw new Error('Orca passed no VM instance ID.');
  return id;
}

function requireEnv(name: string): string {
  const value = process.env[name];
  if (!value) throw new Error(`${name} is not set; run this through an Orca recipe.`);
  return value;
}

async function exists(path: string): Promise<boolean> {
  return access(path).then(
    () => true,
    () => false,
  );
}

export const log = (message: string) => process.stderr.write(`${message}\n`);
