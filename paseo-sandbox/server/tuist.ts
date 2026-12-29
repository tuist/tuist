import { execFile } from 'node:child_process';
import { promisify } from 'node:util';

export const origin = (process.env.TUIST_URL || 'https://tuist.dev').replace(/\/+$/, '');
const pinned = process.env.TUIST_ACCOUNT_HANDLE?.trim();

async function token() {
  if (process.env.TUIST_TOKEN?.trim()) return process.env.TUIST_TOKEN.trim();
  const result = await promisify(execFile)('tuist', ['auth', 'token', '--url', origin], { timeout: 30000 }).catch(
    () => {
      throw new Error(`Run tuist auth login --url ${origin} on the Paseo host or set TUIST_TOKEN.`);
    },
  );
  return result.stdout.trim();
}

export async function accounts() {
  if (pinned) return [pinned];
  const credential = await token();
  const { organizations } = await api<{ organizations: { name: string }[] }>(credential, 'GET', '/organizations');
  const handles = new Set(organizations.map((org) => org.name));
  // Like `tuist auth whoami`, use the session's handle for the personal account.
  const payload = credential.match(/^[\w-]+\.([\w-]+)\.[\w-]+$/)?.[1];
  if (payload) {
    try {
      const { preferred_username } = JSON.parse(Buffer.from(payload, 'base64url').toString());
      if (typeof preferred_username === 'string' && preferred_username) handles.add(preferred_username);
    } catch {
      // Opaque credentials have no personal handle. Never expose token fragments in parse errors.
    }
  }
  if (!handles.size) throw new Error('No accounts found. For a scoped token, set TUIST_ACCOUNT_HANDLE on the daemon.');
  return [...handles].sort();
}

async function api<T>(token: string, method: string, path: string, body?: unknown): Promise<T> {
  const response = await fetch(`${origin}/api${path}`, {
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

export function sandboxes(account: string) {
  async function request<T>(method: string, path: string, body?: unknown): Promise<T> {
    return api<T>(await token(), method, `/accounts/${encodeURIComponent(account)}/sandboxes${path}`, body);
  }
  async function exec(id: string, command: string) {
    const result = await request<{ exit_code: number; stdout: string; stderr: string }>('POST', `/${id}/exec`, {
      command,
      timeout_ms: 240000,
    });
    if (result.exit_code !== 0) throw new Error(`Sandbox command failed: ${result.stderr.slice(-500)}`);
    return result.stdout.trim();
  }
  return { request, exec };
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
