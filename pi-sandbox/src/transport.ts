import type { Transport, TransportEvents } from '@earendil-works/pi-env';
import type { createTuistNetworkSandboxSession } from '@tuist/ai-sdk-sandbox';

export function quote(value: string): string {
  return `'${value.replaceAll("'", "'\\''")}'`;
}

export interface SandboxSystem {
  platform: 'linux' | 'darwin';
  arch: 'x64' | 'arm64';
}

/** The sandbox's system, once it is known to run pi-env and the relay below. */
export async function sandboxSystem(
  session: Pick<Awaited<ReturnType<typeof createTuistNetworkSandboxSession>>, 'run'>,
  abortSignal?: AbortSignal,
): Promise<SandboxSystem> {
  const probe = await session.run({ command: 'uname -sm; command -v python3', abortSignal });
  const [system, machine] = probe.stdout.trim().split(/\s+/);
  const platform = system === 'Darwin' ? 'darwin' : system === 'Linux' ? 'linux' : undefined;
  const arch = machine === 'arm64' || machine === 'aarch64' ? 'arm64' : machine === 'x86_64' ? 'x64' : undefined;
  if (probe.exitCode !== 0 || !platform || !arch) {
    throw new Error('Pi needs a Linux or macOS sandbox on x64 or arm64 with python3 installed.');
  }
  return { platform, arch };
}

// The command API accepts binary stdin, but logs are UTF-8. Encode each stdout chunk before it reaches the logs.
// Leave stderr alone so a failure to start still includes the daemon's diagnostics.
// A sandbox command has no SHELL, and without one pi-env opens terminals in sh rather than the user's shell.
const encodeStdout = `
import base64, os, pwd, subprocess, sys
os.environ.setdefault('SHELL', pwd.getpwuid(os.getuid()).pw_shell)
p = subprocess.Popen(sys.argv[1:], stdout=subprocess.PIPE)
while True:
    data = os.read(p.stdout.fileno(), 16384)
    if not data:
        break
    sys.stdout.buffer.write(base64.b64encode(data) + b'\\n')
    sys.stdout.buffer.flush()
sys.exit(p.wait())
`;

export async function daemonTransport(
  session: Pick<Awaited<ReturnType<typeof createTuistNetworkSandboxSession>>, 'spawn'>,
  daemon: string,
  token: string,
  events: TransportEvents,
  signal: AbortSignal,
): Promise<Transport> {
  const proc = await session.spawn({
    command: `exec python3 -c ${quote(encodeStdout)} ${quote(daemon)} serve --token ${quote(token)}`,
    stdin: true,
    abortSignal: signal,
  });
  const input = proc.stdin.getWriter();
  const stdout = proc.stdout.getReader();
  const stderr = proc.stderr.getReader();
  // Any request about a command resumes a paused sandbox, so none may follow the end of the daemon: it ends when the
  // sandbox's lifetime does, and closing it then would start, and bill, another lifetime.
  let ended = false;
  const exit = Promise.resolve(proc.wait()).then(result => {
    ended = true;
    return result;
  });
  exit.catch(() => {});
  let closing: Promise<void> | undefined;
  const close = () => (closing ??= (async () => {
    if (ended) return;
    try {
      // EOF lets pi-env close its handles and terminate the commands it owns.
      await input.close();
      await exit;
    } catch {
      if (!ended) await proc.kill();
    } finally {
      await Promise.allSettled([stdout.cancel(), stderr.cancel()]);
    }
  })());

  // Start delivering bytes only after Connection has attached the returned transport.
  setImmediate(() => {
    const readOutput = async () => {
      let pending = '';
      const decoder = new TextDecoder();
      while (true) {
        const { value, done } = await stdout.read();
        if (done) break;
        const lines = (pending + decoder.decode(value, { stream: true })).split('\n');
        pending = lines.pop()!;
        for (const line of lines) events.data(Buffer.from(line, 'base64'));
      }
      if (pending) throw new Error('Incomplete pi-env stdout frame');
    };
    const readErrors = async () => {
      const decoder = new TextDecoder();
      while (true) {
        const { value, done } = await stderr.read();
        if (done) break;
        events.log(decoder.decode(value, { stream: true }));
      }
      events.log(decoder.decode());
    };
    void Promise.all([readOutput(), readErrors(), exit]).then(
      ([, , { exitCode }]) => events.end(`Tuist pi-env exited with code ${exitCode}`),
      error => events.end(`Tuist pi-env stream failed: ${error}`),
    );
  });

  return {
    write(data) {
      if (ended) return;
      void input.write(data).catch(error => events.end(`Tuist pi-env stdin failed: ${error}`));
    },
    close,
  };
}
