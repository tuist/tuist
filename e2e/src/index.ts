import { execFile, spawn, type ChildProcess } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { once } from 'node:events';
import { setTimeout as delay } from 'node:timers/promises';
import { promisify } from 'node:util';
import type { DeviceProvider } from '@e2e-dev/mobile';

const exec = promisify(execFile);
const shellCommand = (argv: string[]) => argv.map(arg => `'${arg.replaceAll("'", "'\\''")}'`).join(' ');

export interface TuistSimulatorOptions {
  /** Tuist account to bill. Falls back to TUIST_ACCOUNT_HANDLE. */
  account?: string;
  /** CoreSimulator device type identifier. Defaults to iPhone 17 Pro. */
  device?: string;
  /** CoreSimulator runtime identifier. Defaults to iOS 26.5. */
  runtime?: string;
  /** Sandbox Xcode version. Defaults to 26.6, which includes iOS 26.5. */
  xcode?: string;
}

export function tuistSimulators({
  account,
  device = 'com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro',
  runtime = 'com.apple.CoreSimulator.SimRuntime.iOS-26-5',
  xcode = '26.6',
}: TuistSimulatorOptions = {}): DeviceProvider {
  const tunnels = new Map<string, ChildProcess>();
  function client(env: NodeJS.ProcessEnv) {
    const handle = account ?? env.TUIST_ACCOUNT_HANDLE;
    if (!handle) throw new Error('Set TUIST_ACCOUNT_HANDLE or pass account to tuistSimulators()');
    const args = (command: string, rest: string[]) => ['sandbox', command, '--account', handle, ...rest];
    const cli = async (command: string, rest: string[], signal?: AbortSignal) =>
      (await exec('tuist', args(command, rest), { env, signal, timeout: 360_000 })).stdout.trim();
    return { args, cli };
  }

  async function release(id: string, env: NodeJS.ProcessEnv) {
    tunnels.get(id)?.kill();
    tunnels.delete(id);
    // Cleanup must still run when e2e has already aborted the lease.
    await client(env).cli('delete', [id, '--yes'], AbortSignal.timeout(45_000));
  }

  return {
    name: 'tuist-simulators',
    async acquire(request) {
      if (request.platform !== 'ios') throw new Error('Tuist simulator leases only support iOS');
      request.signal.throwIfAborted();
      const env = { ...process.env, ...request.env };
      const { cli, args } = client(env);
      // Do not interrupt creation mid-request: we need the returned ID to clean up.
      const { id } = JSON.parse(await cli('create', ['--platform', 'macos', '--json',
        '--lifetime-minutes', '30', '--xcode', xcode]));
      try {
        request.log(`Tuist sandbox: ${id}`);
        request.signal.throwIfAborted();
        // `sandbox exec` joins the remaining arguments into a Bash command.
        const remote = (...command: string[]) => cli('exec', [id, '--timeout', '180', '--', shellCommand(command)], request.signal);
        const udid = await remote('xcrun', 'simctl', 'create', 'e2e', device, runtime);
        await remote('xcrun', 'simctl', 'boot', udid);
        await remote('xcrun', 'simctl', 'bootstatus', udid);
        let installedApp: string | undefined;
        if (request.appPath) {
          await cli('cp', [request.appPath, `${id}:UnderTest.app`], request.signal);
          await remote('xcrun', 'simctl', 'install', udid, 'UnderTest.app');
          installedApp = await remote('/usr/libexec/PlistBuddy', '-c', 'Print CFBundleIdentifier', 'UnderTest.app/Info.plist');
        }

        const authToken = randomBytes(32).toString('hex');
        // The CLI leaves commands running when --wait expires (status 75).
        // The proxy prints its bearer token on startup. Don't retain that output.
        try {
          await cli('exec', [id, '--wait', '10', '--timeout', '1800', '--env', `PROXY_TOKEN=${authToken}`,
            '--', `${shellCommand(['exec', 'npm', 'exec', '--yes', `--package=agent-device@${request.agentDeviceVersion}`,
              '--', 'agent-device', 'proxy', '--host', '127.0.0.1', '--port', '4310', '--daemon-auth-token'])} "$PROXY_TOKEN" >/dev/null 2>&1`], request.signal);
          throw new Error('agent-device proxy exited early');
        } catch (error) {
          request.signal.throwIfAborted();
          if ((error as { code?: number }).code !== 75) throw new Error('Could not start the agent-device proxy');
        }

        const tunnel = spawn('tuist', args('port-forward', [id, '0:4310', '--json']), {
          env,
          stdio: ['ignore', 'pipe', 'ignore'],
        });
        tunnels.set(id, tunnel);
        const signal = AbortSignal.any([request.signal, AbortSignal.timeout(90_000)]);
        const ready = new Promise<number>(resolve => {
          let output = '';
          tunnel.stdout.on('data', function readPort(chunk: Buffer) {
            output += chunk.toString();
            // The long-running CLI may not flush the final JSON line.
            const port = output.match(/"local_port"\s*:\s*(\d+)\s*[,}]/)?.[1];
            if (!port) return;
            tunnel.stdout.off('data', readPort);
            resolve(Number(port));
          });
        });
        const localPort = await Promise.race([
          ready,
          once(tunnel, 'exit', { signal }).then(() => { throw new Error('Tuist port forward exited'); }),
        ]);
        const baseUrl = `http://127.0.0.1:${localPort}`;
        for (;;) {
          const response = await fetch(`${baseUrl}/health`, {
            signal: AbortSignal.any([signal, AbortSignal.timeout(5_000)]),
          }).catch(() => undefined);
          if (response?.ok) break;
          await delay(500, undefined, { signal });
        }
        return { id, deviceId: udid, installedApp, daemon: { baseUrl, authToken } };
      } catch (error) {
        try {
          await release(id, env);
        } catch (cleanup) {
          throw new AggregateError([error, cleanup], `Could not acquire or delete Tuist sandbox ${id}`);
        }
        throw error;
      }
    },
    async release(lease, context) {
      await release(lease.id, { ...process.env, ...context.env });
    },
  };
}
