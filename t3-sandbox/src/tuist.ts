import { execFile } from 'node:child_process';
import { userInfo } from 'node:os';
import { promisify } from 'node:util';

const execFileAsync = promisify(execFile);

export const tuistServerURL = (server = process.env.TUIST_URL) => (server || 'https://tuist.dev').replace(/\/+$/, '');

/**
 * `TUIST_TOKEN` wins, as in every Tuist client; otherwise the Tuist CLI's session through
 * `tuist auth token`, which reads, refreshes and locks it like the CLI itself does.
 */
export async function tuistToken(server: string): Promise<string> {
  const token = process.env.TUIST_TOKEN?.trim();
  if (token) return token;
  try {
    const { stdout } = await execFileAsync('tuist', ['auth', 'token', '--url', server], { timeout: 60_000 });
    const value = stdout.trim().split('\n').pop()?.trim();
    if (value) return value;
  } catch (error) {
    const detail = (error as { stderr?: string }).stderr?.trim();
    if ((error as NodeJS.ErrnoException).code === 'ENOENT') {
      throw new Error('The Tuist CLI is not on PATH. Install it and run `tuist auth login`, or set TUIST_TOKEN.');
    }
    throw new Error(`Not signed in to ${server}. Run \`tuist auth login\` or set TUIST_TOKEN.${detail ? `\n${detail}` : ''}`);
  }
  throw new Error(`Not signed in to ${server}. Run \`tuist auth login\` or set TUIST_TOKEN.`);
}

/**
 * The account whose sandboxes to use: `--account`, `TUIST_ACCOUNT_HANDLE`, or the signed-in
 * user's only account. With several, the error names them.
 */
export async function tuistAccount(server: string, explicit?: string): Promise<string> {
  const chosen = explicit || process.env.TUIST_ACCOUNT_HANDLE?.trim();
  if (chosen) return chosen;
  const token = await tuistToken(server);
  const accounts = new Set<string>();
  const own = claims(token)?.preferred_username;
  if (typeof own === 'string') accounts.add(own);
  const response = await fetch(`${server}/api/organizations`, {
    headers: { authorization: `Bearer ${token}`, accept: 'application/json' },
  });
  if (response.ok) {
    const { organizations } = (await response.json()) as { organizations: { name: string }[] };
    for (const { name } of organizations) accounts.add(name);
  }
  if (accounts.size === 1) return [...accounts][0]!;
  const names = [...accounts].join(', ');
  throw new Error(
    `Choose the Tuist account for sandboxes with --account <handle> or TUIST_ACCOUNT_HANDLE${names ? ` (yours: ${names})` : ''}.`,
  );
}

/** Who the default sandbox names belong to: the signed-in user or, for a token that names none, the local one. */
export async function tuistUser(server: string): Promise<string> {
  const own = claims(await tuistToken(server))?.preferred_username;
  return typeof own === 'string' && own ? own : userInfo().username;
}

function claims(token: string): Record<string, unknown> | undefined {
  const payload = token.split('.')[1];
  if (!payload) return undefined;
  try {
    return JSON.parse(Buffer.from(payload, 'base64url').toString('utf8'));
  } catch {
    return undefined;
  }
}
