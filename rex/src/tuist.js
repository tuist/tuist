// Everything reaches Tuist through the `tuist` CLI, so tuist-rex signs in with the CLI's own
// session (`tuist auth login`, or TUIST_TOKEN) and never handles a token itself.
import { execFile, spawn } from 'node:child_process';
import { mkdir, readFile, readdir, rm, stat, utimes, writeFile } from 'node:fs/promises';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';

const run = promisify(execFile);

/** `--account` when one was chosen, else the CLI's own default: the project in the current folder. */
export function accountArgs(account = process.env.TUIST_REX_ACCOUNT) {
  return account ? ['--account', account] : [];
}

/** ARGS with the options inserted before `--`, so they never become part of a sandbox command. */
export function withOptions(args, options) {
  const end = args.indexOf('--');
  return end < 0 ? [...args, ...options] : [...args.slice(0, end), ...options, ...args.slice(end)];
}

/** Runs `tuist ARGS --json` and parses what it prints. Errors carry the CLI's own message. */
export async function tuistJSON(args, { account, timeout = 120_000, detached = false } = {}) {
  try {
    const { stdout } = await run('tuist', withOptions(args, [...accountArgs(account), '--json']), { timeout, maxBuffer: 16 << 20, detached });
    return JSON.parse(stdout);
  } catch (error) {
    // `sandbox exec --json` exits with the command's status but still prints the result.
    if (args[1] === 'exec') {
      try { return JSON.parse(error.stdout); } catch {}
    }
    throw new Error(cliError(error));
  }
}

function cliError(error) {
  if (error.code === 'ENOENT') return 'The tuist CLI is missing. Install it: https://docs.tuist.dev/en/guides/install-tuist';
  // Keep the error itself: drop the CLI's retry notices, its "✖ Error" banner and its advice.
  const text = `${error.stderr ?? ''}\n${error.stdout ?? ''}`.split('\n').filter(line => !/^tuist: Retrying:/.test(line)).join('\n')
    .replace(/^\s*✖ Error\s*\n/m, '').replace(/\n\s*Sorry this didn’t work[\s\S]*/, '').trim();
  if (/The sandbox is (error|failed)/i.test(text)) {
    return `${text}\nThis sandbox failed and can't run anything. Delete it (tuist-rex delete ID, when tuist-rex created it) and open a new one.`;
  }
  if (/account handle|full.handle/i.test(text)) {
    return `${text}\nRun this from a Tuist project, or choose an account: setup{ account = "handle" } in init.lua, or TUIST_REX_ACCOUNT.`;
  }
  return text || error.message;
}

/** A long-running `tuist` command in its own process group, so closing the pane doesn't hang it up mid-cleanup. */
export function tuistSpawn(args, { account } = {}) {
  return spawn('tuist', withOptions(args, accountArgs(account)), { stdio: ['ignore', 'pipe', 'pipe'], detached: true });
}

/** Stops a spawned `tuist` command with SIGTERM, which cancels its sandbox command, and waits for it. */
export function stop(child) {
  if (!child || child.exitCode !== null || child.signalCode !== null) return Promise.resolve();
  return new Promise(resolve => {
    child.once('exit', resolve);
    child.kill('SIGTERM');
    setTimeout(() => { child.kill('SIGKILL'); resolve(); }, 5000).unref();
  });
}

// Every sandbox tuist-rex creates carries this label, so one query finds them however many others
// the account has. The label alone doesn't make one ours: a colleague's tuist-rex sets it too.
const LABEL = 'tuist-rex=1';

/**
 * Creates a sandbox and records it as ours. The CLI runs in its own process group, so closing
 * the pane mid-create doesn't kill it before the sandbox is recorded.
 */
export async function createSandbox(platform, { account, xcode } = {}) {
  const args = ['sandbox', 'create', '--platform', platform, '--label', LABEL, '--wait-timeout', '5m'];
  if (xcode) args.push('--xcode', xcode);
  const sandbox = await tuistJSON(args, { account, timeout: 10 * 60_000, detached: true });
  await remember(sandbox.id);
  return sandbox;
}

export const listSandboxes = account => tuistJSON(['sandbox', 'list'], { account });

/** The sandboxes tuist-rex created on this machine, newest first, as the server lists them. */
export async function listMine(account) {
  const mine = new Set(await created());
  if (!mine.size) return [];
  const { sandboxes = [] } = await tuistJSON(['sandbox', 'list', '--label', LABEL, '--page-size', '100'], { account });
  return sandboxes.filter(s => mine.has(s.id));
}

/** Fails unless tuist-rex created the sandbox, so it never pauses or deletes someone else's. */
export async function assertMine(id) {
  if (!(await created()).includes(id)) {
    throw new Error(`tuist-rex didn't create ${id}, so it leaves it alone. Use 'tuist sandbox' for sandboxes you started another way.`);
  }
}

/** The SSH gateway for the CLI's server: tuist.dev → tuist.run, staging.tuist.dev → staging.tuist.run. */
export function sshHost(serverURL = process.env.TUIST_URL || 'https://tuist.dev') {
  if (process.env.TUIST_REX_SSH_HOST) return process.env.TUIST_REX_SSH_HOST;
  const host = new URL(serverURL).hostname;
  if (host === 'tuist.dev') return 'tuist.run';
  if (host.endsWith('.tuist.dev')) return `${host.slice(0, -'.tuist.dev'.length)}.tuist.run`;
  throw new Error(`No SSH gateway is known for ${host}. Set TUIST_REX_SSH_HOST.`);
}

// State: the sandboxes tuist-rex created, so it only ever pauses its own, and which panes hold each.
const stateDir = () => join(process.env.XDG_STATE_HOME || join(homedir(), '.local', 'state'), 'tuist-rex');

export async function remember(id) {
  await mkdir(join(stateDir(), 'created'), { recursive: true });
  await writeFile(join(stateDir(), 'created', id), `${new Date().toISOString()}\n`);
}

export async function forget(id) {
  await rm(join(stateDir(), 'created', id), { force: true });
}

export async function created() {
  return readdir(join(stateDir(), 'created')).catch(() => []);
}

// A pane refreshes its hold file this often. A file older than HOLD_STALE_MS belongs to a pane
// that died without releasing it, even when the OS has since given its PID to another process.
const HOLD_REFRESH_MS = 30_000;
const HOLD_STALE_MS = 4 * HOLD_REFRESH_MS;

/**
 * Records that this process's pane uses the sandbox. The returned release drops the hold and,
 * when no other live pane holds a sandbox tuist-rex created, pauses it at once instead of
 * leaving it to the server's idle pause. Sandboxes someone else created are never paused.
 */
export async function hold(id, { account } = {}) {
  const dir = join(stateDir(), 'holds', id);
  await mkdir(dir, { recursive: true });
  const mine = join(dir, String(process.pid));
  await writeFile(mine, '');
  const refresh = setInterval(() => { const now = new Date(); utimes(mine, now, now).catch(() => {}); }, HOLD_REFRESH_MS);
  refresh.unref();
  const children = [];
  let released = false;
  const release = async ({ pause = process.env.TUIST_REX_PAUSE_ON_CLOSE !== '0' } = {}) => {
    if (released) return;
    released = true;
    clearInterval(refresh);
    await rm(mine, { force: true });
    if (!pause || !(await created()).includes(id)) return;
    if (await held(id)) return;
    // Detached, so it finishes after this pane's process is gone.
    const bin = new URL('../bin/tuist-rex.js', import.meta.url).pathname;
    spawn(process.execPath, [bin, 'pause-when-free', id, ...accountArgs(account)], { stdio: 'ignore', detached: true }).unref();
  };
  /** Records a detached child, so whoever finds this hold stale stops it if this pane died without doing so. */
  release.track = async pid => {
    children.push(pid);
    await writeFile(mine, `${children.join('\n')}\n`).catch(() => {});
  };
  return release;
}

/** Whether a live tuist-rex pane, other than this process's when `others` is set, holds the sandbox. Drops stale holds. */
export async function held(id, { others = false } = {}) {
  const dir = join(stateDir(), 'holds', id);
  let found = false;
  for (const pid of await readdir(dir).catch(() => [])) {
    if (others && Number(pid) === process.pid) continue;
    const file = join(dir, pid);
    const modified = (await stat(file).catch(() => undefined))?.mtimeMs ?? 0;
    if (alive(Number(pid)) && Date.now() - modified < HOLD_STALE_MS) {
      found = true;
      continue;
    }
    // A pane that died left its `tuist sandbox exec` and port-forward running: stop them.
    for (const child of ((await readText(file)) ?? '').split('\n').map(Number).filter(Boolean)) {
      try { process.kill(-child, 'SIGTERM'); } catch {}
    }
    await rm(file, { force: true });
  }
  return found;
}

/**
 * Pauses the sandbox once nothing holds it. The server answers `sandbox_busy` until it has seen
 * the closed pane's port tunnel and commands end (about a minute on staging), so this retries
 * for up to three minutes, and gives up when another pane takes the sandbox meanwhile.
 */
export async function pauseWhenFree(id, { account } = {}) {
  const deadline = Date.now() + 3 * 60_000;
  while (Date.now() < deadline) {
    if (await held(id)) return 'held';
    try {
      await tuistJSON(['sandbox', 'pause', id], { account });
      return 'paused';
    } catch (error) {
      if (!/sandbox_busy/.test(error.message)) throw error;
    }
    await new Promise(resolve => setTimeout(resolve, 15_000));
  }
  return 'busy';
}

function alive(pid) {
  try {
    process.kill(pid, 0);
    return true;
  } catch (error) {
    return error.code === 'EPERM';
  }
}

export async function readText(path) {
  return readFile(path, 'utf8').catch(() => undefined);
}
