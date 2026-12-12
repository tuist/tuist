#!/usr/bin/env node
// tuist-rex: Tuist Mac and Linux sandboxes, and a live iOS simulator, in a Rex pane beside your agent.
import { execFile, spawn } from 'node:child_process';
import { readFile } from 'node:fs/promises';
import { promisify } from 'node:util';
import { showSimulator } from '../src/sim.js';
import { assertMine, createSandbox, forget, hold, listMine, listSandboxes, pauseWhenFree, sshHost, tuistJSON } from '../src/tuist.js';

const run = promisify(execFile);
const pkg = JSON.parse(await readFile(new URL('../package.json', import.meta.url), 'utf8'));

const usage = `tuist-rex: Tuist sandboxes and a live iOS simulator in a Rex pane, beside your agent.

  tuist-rex open mac|linux [-- FLAGS]   open a pane beside this one with a shell in a new sandbox (what agents run)
  tuist-rex open sim [ID]               open a pane beside this one with the live simulator of a Mac sandbox
  tuist-rex open shell ID               open a pane beside this one with a shell in an existing sandbox
  tuist-rex mac|linux [--xcode X]       create a sandbox and open a shell in it, in this pane
  tuist-rex shell ID                    a shell in an existing sandbox, in this pane (over ssh tuist.run)
  tuist-rex sim [ID] [--device NAME] [--fps N]
                                        the simulator, live, in this pane (default: the newest Mac tuist-rex created)
  tuist-rex list                        the sandboxes tuist-rex created, and their state
  tuist-rex pause [ID|--all]            pause one, or all of them; files and installed apps stay
  tuist-rex delete ID                   delete one
  tuist-rex skill show                  print the agent skill
  tuist-rex doctor | update | version

Sign-in is the Tuist CLI's: tuist auth login, or TUIST_TOKEN. Commands act on the account of the
Tuist project in the current folder; --account HANDLE or TUIST_REX_ACCOUNT picks another.
In the simulator pane: click to tap, drag to swipe, i to type (Esc stops), h home, q quit.
Closing a pane pauses the sandbox once no other tuist-rex pane uses it (TUIST_REX_PAUSE_ON_CLOSE=0 keeps it running).`;

const args = process.argv.slice(2);
const option = name => {
  const i = args.indexOf(name);
  if (i < 0) return undefined;
  const value = args[i + 1];
  args.splice(i, 2);
  return value;
};
const account = option('--account') ?? process.env.TUIST_REX_ACCOUNT;
if (account) process.env.TUIST_REX_ACCOUNT = account;
const command = args.shift() ?? 'help';

const say = text => process.stderr.write(`${text}\n`);
function die(text) {
  say(`tuist-rex: ${text}`);
  process.exit(1);
}
const inRex = () => !!process.env.REX_BLOCK;

/** Opens a pane to the right of this one running `tuist-rex ARGS`. Focus stays here. */
async function openPane(paneArgs, label) {
  if (!inRex()) die(`not in a Rex pane. Run 'tuist-rex ${paneArgs.join(' ')}' in a pane yourself.`);
  const rex = process.env.REX_BIN_DIR ? `${process.env.REX_BIN_DIR}/rex` : 'rex';
  const self = new URL(import.meta.url).pathname;
  const env = account ? ['--env', `TUIST_REX_ACCOUNT=${account}`] : [];
  try {
    await run(rex, ['split', '--block', process.env.REX_BLOCK, '--split=right', '--ratio', process.env.TUIST_REX_RATIO ?? '42',
      '--focus=false', '--label', label, '--cwd', process.cwd(), ...env, '--', process.execPath, self, ...paneArgs]);
  } catch (error) {
    die(`could not open the pane: ${(error.stderr || error.message).trim()}`);
  }
  say(`Opened a ${label} pane beside this one: tuist-rex ${paneArgs.join(' ')}`);
}

/** A login shell in the sandbox through the `ssh tuist.run` gateway, holding the sandbox while it runs. */
async function shell(sandbox) {
  const release = await hold(sandbox.id, { account });
  const target = `${sandbox.name || sandbox.id}@${sshHost()}`;
  say(`Connecting to ${['macos', 'darwin'].includes(sandbox.platform) ? 'Mac' : 'Linux'} sandbox ${sandbox.name || sandbox.id}: ssh ${target}`);
  const ssh = spawn('ssh', ['-t', '-o', 'StrictHostKeyChecking=accept-new', '-o', 'ConnectTimeout=20', target], { stdio: 'inherit' });
  for (const signal of ['SIGTERM', 'SIGHUP']) process.on(signal, () => ssh.kill(signal));
  const code = await new Promise(resolve => ssh.once('exit', (c, s) => resolve(c ?? (s ? 1 : 0))));
  await release();
  if (code === 255) {
    say('\nssh could not connect. The gateway signs you in with a key on your Tuist profile: run `ssh ' + sshHost() + '` once to add yours.');
    await waitForEnter();
  }
  process.exit(code);
}

function waitForEnter() {
  if (!process.stdin.isTTY) return Promise.resolve();
  say('Press Enter to close this pane.');
  return new Promise(resolve => process.stdin.once('data', resolve));
}

async function getSandbox(id) {
  return tuistJSON(['sandbox', 'show', id], { account });
}

async function newest(platform) {
  return (await listMine(account)).find(s => (!platform || s.platform === platform || (platform === 'macos' && s.platform === 'darwin')) && !['deleted', 'error', 'failed'].includes(s.state ?? s.status));
}

async function create(platform) {
  const xcode = option('--xcode');
  say(`Creating a ${platform === 'macos' ? 'Mac' : 'Linux'} sandbox…`);
  process.stderr.write('\x1b]7501;state=working:app=tuist\x1b\\');
  // Closing the pane now mustn't lose the sandbox: finish creating it, record it, then pause it.
  let closed = false;
  const onClose = () => { closed = true; };
  process.on('SIGHUP', onClose);
  try {
    const sandbox = await createSandbox(platform, { account, xcode });
    process.off('SIGHUP', onClose);
    if (closed) {
      await (await hold(sandbox.id, { account }))();
      process.exit(0);
    }
    say(`Created ${sandbox.name || ''} ${sandbox.id}`.trim());
    return sandbox;
  } catch (error) {
    if (closed) process.exit(1);
    process.stderr.write('\x1b]7501;state=error:app=tuist\x1b\\');
    say(error.message);
    await waitForEnter();
    process.exit(1);
  }
}

try {
  switch (command) {
    case 'open': {
      const what = args.shift();
      if (what === 'mac' || what === 'macos') await openPane(['mac', ...args], 'tuist mac');
      else if (what === 'linux') await openPane(['linux', ...args], 'tuist linux');
      else if (what === 'sim' || what === 'simulator') await openPane(['sim', ...args], 'simulator');
      else if (what === 'shell' && args[0]) await openPane(['shell', ...args], 'tuist');
      else die('usage: tuist-rex open mac|linux|sim [ID]|shell ID');
      break;
    }
    case 'mac':
    case 'macos':
      await shell(await create('macos'));
      break;
    case 'linux':
      await shell(await create('linux'));
      break;
    case 'shell':
      if (!args[0]) die('usage: tuist-rex shell ID');
      await shell(await getSandbox(args[0]));
      break;
    case 'sim':
    case 'simulator': {
      const device = option('--device');
      const fps = option('--fps');
      const id = args[0] ?? (await newest('macos'))?.id;
      if (!id) die('no Mac sandbox yet. Start one: tuist-rex open mac');
      await showSimulator(id, { device, maxFps: fps ? Number(fps) : undefined, account });
      break;
    }
    case 'list':
    case 'ls': {
      const list = await listMine(account);
      if (!list.length) say('tuist-rex has created no sandbox in this account yet.');
      for (const s of list) console.log([s.id, s.platform, s.status ?? s.state, s.name ?? ''].join('\t'));
      break;
    }
    case 'pause': {
      const target = args[0] ?? '--all';
      if (target !== '--all') await assertMine(target);
      const ids = target === '--all'
        ? (await listMine(account)).filter(s => ['running', 'active', 'idle'].includes(s.status ?? s.state)).map(s => s.id)
        : [target];
      for (const id of ids) {
        say(`Pausing ${id}`);
        await tuistJSON(['sandbox', 'pause', id], { account }).catch(error => say(`  ${error.message}`));
      }
      break;
    }
    case 'pause-when-free': // internal: what closing the last pane runs
      await assertMine(args[0]);
      await pauseWhenFree(args[0], { account });
      break;
    case 'delete': {
      if (!args[0]) die('usage: tuist-rex delete ID');
      await assertMine(args[0]);
      await tuistJSON(['sandbox', 'delete', args[0], '--yes'], { account });
      await forget(args[0]);
      say(`Deleted ${args[0]}`);
      break;
    }
    case 'doctor': {
      let failed = false;
      const check = async (label, fn) => {
        try { console.log(`ok    ${label}${await fn() ?? ''}`); } catch (error) { failed = true; console.log(`FAIL  ${label}: ${error.message.split('\n')[0]}`); }
      };
      await check('tuist ', async () => (await run('tuist', ['version'])).stdout.trim());
      await check('signed in to Tuist', async () => { await listSandboxes(account); return account ? ` (account ${account})` : ''; });
      await check('ssh ', async () => (await run('ssh', ['-V'])).stderr.trim());
      await check('rex ', async () => (await run(process.env.REX_BIN_DIR ? `${process.env.REX_BIN_DIR}/rex` : 'rex', ['version'])).stdout.split('\n')[0]);
      console.log(`info  ssh gateway ${sshHost()}; the simulator pane needs Kitty graphics, which Rex panes draw`);
      process.exitCode = failed ? 1 : 0;
      break;
    }
    case 'update': {
      // Reinstalls the newest release with the installer that shipped with this one.
      const installer = new URL('../install.sh', import.meta.url).pathname;
      const child = spawn('sh', [installer], { stdio: 'inherit' });
      process.exitCode = await new Promise(resolve => child.once('exit', code => resolve(code ?? 1)));
      break;
    }
    case 'skill':
      if ((args[0] ?? 'show') !== 'show') die('usage: tuist-rex skill show');
      process.stdout.write(await readFile(new URL('../skills/tuist-rex/SKILL.md', import.meta.url), 'utf8'));
      break;
    case 'version':
    case '--version':
      console.log(`tuist-rex ${pkg.version}`);
      break;
    case 'help':
    case '-h':
    case '--help':
      console.log(usage);
      break;
    default:
      console.log(usage);
      process.exitCode = 2;
  }
} catch (error) {
  die(error.message);
}
