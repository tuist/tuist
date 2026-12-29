import { execFile } from 'node:child_process';
import { promisify } from 'node:util';

export const origin = (process.env.TUIST_URL || 'https://tuist.dev').replace(/\/+$/, '');
export const account = process.env.TUIST_ACCOUNT_HANDLE?.trim();

export async function request<T>(method: string, path: string, body?: unknown): Promise<T> {
  if (!account) throw new Error('Set TUIST_ACCOUNT_HANDLE on the Paseo daemon.');
  const token =
    process.env.TUIST_TOKEN?.trim() ||
    (
      await promisify(execFile)('tuist', ['auth', 'token', '--url', origin], { timeout: 30000 }).catch(() => {
        throw new Error(`Run tuist auth login --url ${origin} on the Paseo host or set TUIST_TOKEN.`);
      })
    ).stdout.trim();
  const response = await fetch(`${origin}/api/accounts/${encodeURIComponent(account)}/sandboxes${path}`, {
    method,
    redirect: 'error',
    signal: AbortSignal.timeout(300000),
    headers: { authorization: `Bearer ${token}`, accept: 'application/json', 'content-type': 'application/json' },
    body: JSON.stringify(body),
  });
  if (!response.ok) {
    const error = (await response.json().catch(() => ({}))) as { message?: string; code?: string };
    throw Object.assign(new Error(`Tuist ${response.status}: ${error.message ?? error.code ?? response.statusText}`), {
      status: response.status,
    });
  }
  return (response.status === 204 ? undefined : await response.json()) as T;
}

export async function exec(id: string, command: string) {
  const result = await request<{ exit_code: number; stdout: string; stderr: string }>('POST', `/${id}/exec`, {
    command,
    timeout_ms: 240000,
  });
  if (result.exit_code !== 0) throw new Error(`Sandbox command failed: ${result.stderr.slice(-500)}`);
  return result.stdout.trim();
}

// Keep the controller's credentials out of the remote process. Only the relay is reachable.
export const environment = `set -e
export PATH="$HOME/.local/bin:/opt/homebrew/bin:$PATH" IS_SANDBOX=1`;

export const install = `${environment}
mkdir -p "$HOME/workspace"
if [ ! -x "$HOME/.local/bin/paseo" ]; then
  npm install --no-audit --no-fund -g --prefix "$HOME/.local" @getpaseo/cli@0.23.0 @openai/codex@0.180.0 >&2
fi
echo "$HOME/workspace"`;

// A restored Mac can already be listening before Paseo's local status file is ready.
// Keep the restored process and its sessions; start a daemon only if the port is free.
export const serve = `${environment}
export PASEO_RELAY_ENABLED=true
while node -e 'require("net").connect(6767,"127.0.0.1").on("connect",()=>process.exit(0)).on("error",()=>process.exit(1))'; do sleep 10; done
exec paseo daemon run`;

export const pair = `${environment}
for i in $(seq 1 45); do
  if offer=$(paseo daemon pair --host 127.0.0.1:6767 --json 2>/dev/null); then
    printf %s "$offer"; exit 0
  fi
  sleep 1
done
echo 'Paseo did not start within 45 attempts.' >&2; exit 1`;
