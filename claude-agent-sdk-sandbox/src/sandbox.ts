import {
  createTuistNetworkSandboxSession,
  resumeTuistNetworkSandboxSession,
  type TuistNetworkSandboxSessionCreateOptions,
  type TuistNetworkSandboxSessionResumeOptions,
} from '@tuist/ai-sdk-sandbox';
import {
  createSandboxTools,
  type TuistSandboxSession,
  type TuistSandboxToolOptions,
  type TuistSandboxTools,
} from './tools.js';

export type TuistSandboxCreateOptions = Omit<TuistNetworkSandboxSessionCreateOptions, 'sandboxId' | 'template'> &
  TuistSandboxToolOptions;

export type TuistSandboxResumeOptions = TuistNetworkSandboxSessionResumeOptions & TuistSandboxToolOptions;

/** A Tuist sandbox with the Claude Agent SDK tools that run in it. */
export type TuistSandbox = TuistSandboxTools & {
  /** The sandbox ID; pass it to `resumeTuistSandbox` to reattach later. */
  id: string;
  /** The `@tuist/ai-sdk-sandbox` session, for host code that moves files or runs setup commands. */
  session: TuistSandboxSession;
  /** Pauses the sandbox, keeping its disk. */
  stop(): Promise<void>;
  /** Deletes the sandbox. */
  destroy(): Promise<void>;
  /** Deletes the sandbox at the end of an `await using` block. */
  [Symbol.asyncDispose](): Promise<void>;
};

/**
 * Creates a Tuist sandbox, Linux by default or macOS with Xcode
 * (`platform: 'darwin'`), and returns the MCP server, tool names and system
 * prompt that run a Claude Agent SDK agent's shell and file work in it.
 *
 * Reads `TUIST_TOKEN` (an account token with `account:sandboxes:write`),
 * `TUIST_ACCOUNT_HANDLE` and `TUIST_URL` unless `token`, `accountHandle` and
 * `baseURL` are given.
 */
export async function createTuistSandbox(options: TuistSandboxCreateOptions = {}): Promise<TuistSandbox> {
  const { serverName, env, bashTimeoutMs, maxOutputLength, instructions, ...create } = options;
  const session = await createTuistNetworkSandboxSession(create);
  const repository = create.repository?.split('/').pop();
  return wrap(session, {
    serverName,
    env,
    bashTimeoutMs,
    maxOutputLength,
    instructions: [
      repository
        ? `The repository ${create.repository} is checked out at ${session.defaultWorkingDirectory}/${repository}.`
        : undefined,
      instructions,
    ]
      .filter(Boolean)
      .join('\n\n') || undefined,
  });
}

/** Reattaches a sandbox by ID, resuming it when paused. Never creates one. */
export async function resumeTuistSandbox(options: TuistSandboxResumeOptions): Promise<TuistSandbox> {
  const { serverName, env, bashTimeoutMs, maxOutputLength, instructions, ...resume } = options;
  const session = await resumeTuistNetworkSandboxSession(resume);
  return wrap(session, { serverName, env, bashTimeoutMs, maxOutputLength, instructions });
}

function wrap(session: TuistSandboxSession, toolOptions: TuistSandboxToolOptions): TuistSandbox {
  return {
    ...createSandboxTools(session, toolOptions),
    id: session.id,
    session,
    stop: async () => session.stop(),
    destroy: async () => session.destroy(),
    [Symbol.asyncDispose]: async () => session.destroy(),
  };
}
