import { execFile } from 'node:child_process';
import { rmSync } from 'node:fs';
import { mkdir, readdir, rm, writeFile } from 'node:fs/promises';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';
import WebSocket from 'ws';
import { SandboxAPI } from './api.js';

const execFileAsync = promisify(execFile);

/** This package's state on the user's machine. */
export const stateRoot = () => join(process.env.XDG_STATE_HOME || join(homedir(), '.local', 'state'), 'tuist-orca-sandbox');

// A running proxy records its PID here, so suspend can close the sandbox's tunnels: Tuist refuses
// to pause a macOS sandbox while a port connection is open, and Orca keeps SSH open while it suspends.
const proxyDirectory = (sandboxId: string) => join(stateRoot(), 'proxies', sandboxId);

/**
 * Stops this machine's proxies to the sandbox and reports whether there were any. A PID file can
 * outlive its proxy (SIGKILL, a crash), and its PID can then belong to another process, so a PID
 * is signalled only while its command line is still this sandbox's proxy.
 */
export async function closeProxies(sandboxId: string): Promise<boolean> {
  const directory = proxyDirectory(sandboxId);
  const pids = await readdir(directory).catch(() => [] as string[]);
  let closed = false;
  for (const pid of pids.filter(pid => /^[0-9]+$/.test(pid))) {
    const command = await execFileAsync('ps', ['-o', 'args=', '-p', pid]).then(
      ({ stdout }) => stdout,
      () => '',
    );
    if (!command.includes(' proxy ') || !command.includes(sandboxId)) continue;
    try {
      process.kill(Number(pid), 'SIGTERM');
      closed = true;
    } catch {
      // Already gone.
    }
  }
  await rm(directory, { recursive: true, force: true });
  return closed;
}

// The longest lifetime a sandbox takes. The proxy renews it while SSH is connected, so a
// workspace in use never hits the sandbox's expiry, and one left open ends a day later.
export const LIFETIME_SECONDS = 86_400;
const RENEW_MS = 30 * 60_000;
// Stop reading stdin while this much is queued for the tunnel.
const HIGH_WATER = 4 * 1024 * 1024;

/**
 * An OpenSSH ProxyCommand: carries stdin and stdout to the sandbox guest's sshd through
 * `GET .../ports/22/connect`, a WebSocket whose binary frames are the TCP bytes. The server
 * resumes a paused sandbox before it answers. Returns the exit code: 0 when either side ended
 * the connection normally.
 */
export async function proxy(api: SandboxAPI, sandboxId: string, port = 22): Promise<number> {
  // Recorded before connecting, so a suspend that starts meanwhile still closes this proxy.
  const directory = proxyDirectory(sandboxId);
  await mkdir(directory, { recursive: true, mode: 0o700 });
  const pidFile = join(directory, String(process.pid));
  await writeFile(pidFile, '');
  const forget = () => rmSync(pidFile, { force: true });
  // ssh stops its ProxyCommand with SIGHUP when the session ends, and suspend sends SIGTERM.
  for (const signal of ['SIGHUP', 'SIGTERM', 'SIGINT'] as const) {
    process.once(signal, () => {
      forget();
      process.exit(0);
    });
  }

  const extend = () =>
    api.request('POST', `/${sandboxId}/extend`, { lifetime_seconds: LIFETIME_SECONDS }).catch(error => {
      process.stderr.write(`tuist-orca-sandbox: could not extend sandbox ${sandboxId}: ${error.message}\n`);
    });
  const renew = setInterval(extend, RENEW_MS);
  renew.unref();

  try {
    const ws = new WebSocket(api.url(`/${sandboxId}/ports/${port}/connect`).replace(/^http/, 'ws'), {
      headers: { authorization: await api.authorization() },
    });
    ws.binaryType = 'nodebuffer';
    const code = await new Promise<number>((resolve, reject) => {
      ws.on('unexpected-response', (_request, response) => {
        let body = '';
        response.on('data', chunk => (body += chunk));
        response.on('end', () =>
          reject(new Error(`Tuist refused the SSH tunnel to sandbox ${sandboxId} (${response.statusCode}): ${body.slice(0, 300)}`)),
        );
      });
      ws.on('error', reject);
      ws.on('open', () => {
        void extend();
        process.stdin.on('data', chunk => {
          ws.send(chunk, () => {
            if (process.stdin.isPaused() && ws.bufferedAmount < HIGH_WATER) process.stdin.resume();
          });
          if (ws.bufferedAmount >= HIGH_WATER) process.stdin.pause();
        });
        process.stdin.on('end', () => ws.close(1000));
        process.stdin.resume();
      });
      ws.on('message', (data, isBinary) => {
        if (!isBinary) return;
        // Backpressure: stop reading the tunnel until stdout drains.
        if (!process.stdout.write(data as Buffer)) {
          ws.pause();
          process.stdout.once('drain', () => ws.resume());
        }
      });
      ws.on('close', code => resolve(code));
    });
    // Without this, ssh would wait for an EOF that never comes once Tuist ends the tunnel.
    process.stdin.destroy();
    await new Promise<void>(resolve => process.stdout.end(resolve));
    // 1000 is a normal close by either side; 1005 is a close without a code.
    return code === 1000 || code === 1005 ? 0 : 1;
  } finally {
    clearInterval(renew);
    forget();
  }
}
