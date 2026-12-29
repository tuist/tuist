import {
  HarnessCapabilityUnsupportedError,
  type HarnessV1NetworkSandboxSession,
  type HarnessV1SandboxSessionCreateOptions,
  type HarnessV1SandboxSessionResumeOptions,
} from '@ai-sdk/harness';
import {
  TUIST_PROVIDER_ID,
  TuistSandboxClient,
  type TuistSandboxRecord,
  type TuistSandboxSettings,
} from './tuist-sandbox-client.js';
import { TuistNetworkSandboxSession } from './tuist-network-sandbox-session.js';
import type { TuistSandboxHandle } from './tuist-sandbox-session.js';

type Prettify<T> = { [K in keyof T]: T[K] } & {};

/** What a new Tuist sandbox boots, as `POST .../sandboxes` takes it. */
export type TuistSandboxCreateSettings = TuistSandboxSettings & {
  /** `linux` (Firecracker microVM) or `darwin` (macOS VM with Xcode). Defaults to `linux`, or `darwin` when `xcodeVersion` or `osVersion` is set. */
  platform?: 'linux' | 'darwin';
  /** macOS: the exact Xcode version, such as `26.1.1`. Implies `darwin`. */
  xcodeVersion?: string;
  /** macOS: the macOS release, such as `macos-27`. Implies `darwin`. */
  osVersion?: string;
  /** macOS: a github.com `owner/name` connected to the account, booted from its prebuild with the default branch at `~/work/<name>`. */
  repository?: string;
  /** Tuist sandbox template name (not the harness `template`). */
  tuistTemplate?: string;
  /** Linux: 2, 4 or 8 (with 4096, 8192 or 16384 MiB). macOS: 8 (with 8192, 16384 or 24576 MiB). */
  vcpus?: number;
  memoryMb?: number;
  workspaceGb?: number;
  /** Linux: the vCPUs the sandbox is guaranteed. */
  guaranteedVcpus?: number;
  /** Seconds the sandbox runs after each create or resume before it is paused and archived. Defaults to two hours, at most a day. */
  lifetimeSeconds?: number;
  /** macOS: ports `getPortEndpoint()` resolves. */
  ports?: ReadonlyArray<number>;
};

export type TuistNetworkSandboxSessionCreateOptions = Prettify<
  HarnessV1SandboxSessionCreateOptions<TuistSandboxCreateSettings>
>;

export type TuistNetworkSandboxSessionResumeOptions = Prettify<
  HarnessV1SandboxSessionResumeOptions<
    TuistSandboxSettings & { ports?: ReadonlyArray<number> }
  >
>;

/**
 * Creates a Tuist sandbox and answers once it runs. A Linux sandbox boots in
 * about a second; a macOS one in seconds to a minute.
 *
 * Tuist names sandboxes itself, so `sandboxId` is refused. Tuist has no
 * snapshots of arbitrary sandboxes, so a harness `template` is prepared on
 * every new sandbox.
 */
export async function createTuistNetworkSandboxSession(
  options: TuistNetworkSandboxSessionCreateOptions = {},
): Promise<HarnessV1NetworkSandboxSession> {
  const {
    sandboxId,
    template,
    abortSignal,
    ports,
    token,
    accountHandle,
    baseURL,
    fetch,
    platform,
    xcodeVersion,
    osVersion,
    repository,
    tuistTemplate,
    vcpus,
    memoryMb,
    workspaceGb,
    guaranteedVcpus,
    lifetimeSeconds,
  } = options;
  abortSignal?.throwIfAborted();
  if (sandboxId != null) {
    throw new HarnessCapabilityUnsupportedError({
      harnessId: TUIST_PROVIDER_ID,
      message:
        'Tuist assigns sandbox IDs; create without sandboxId and persist session.id to resume.',
    });
  }
  const client = new TuistSandboxClient({ token, accountHandle, baseURL, fetch });
  const body = Object.fromEntries(
    Object.entries({
      platform,
      xcode_version: xcodeVersion,
      os_version: osVersion,
      repository,
      template: tuistTemplate,
      vcpus,
      memory_mb: memoryMb,
      workspace_gb: workspaceGb,
      guaranteed_vcpus: guaranteedVcpus,
      lifetime_seconds: lifetimeSeconds,
    }).filter(([, value]) => value !== undefined),
  );
  const sandbox = await client.request<TuistSandboxRecord>('POST', '', {
    body,
    abortSignal,
  });
  const session = await attach(client, sandbox, ports, abortSignal);
  if (template != null) {
    try {
      await template.prepare({ session: session.restricted(), abortSignal });
    } catch (error) {
      await session.destroy().catch(() => {});
      throw error;
    }
  }
  return session;
}

/**
 * Reattaches an existing Tuist sandbox, resuming it when paused or restoring
 * it when archived. Never creates one.
 */
export async function resumeTuistNetworkSandboxSession(
  options: TuistNetworkSandboxSessionResumeOptions,
): Promise<HarnessV1NetworkSandboxSession> {
  const { sandboxId, abortSignal, ports, ...settings } = options;
  abortSignal?.throwIfAborted();
  const client = new TuistSandboxClient(settings);
  let sandbox = await client.request<TuistSandboxRecord>('GET', `/${sandboxId}`, {
    abortSignal,
  });
  if (sandbox.state !== 'running') {
    sandbox = await client.request<TuistSandboxRecord>('POST', `/${sandboxId}/resume`, {
      abortSignal,
    });
  }
  return attach(client, sandbox, ports, abortSignal);
}

async function attach(
  client: TuistSandboxClient,
  sandbox: TuistSandboxRecord,
  ports: ReadonlyArray<number> | undefined,
  abortSignal: AbortSignal | undefined,
): Promise<TuistNetworkSandboxSession> {
  // `exec` starts in the sandbox's working directory, so this reads it from
  // the live sandbox rather than assuming one per platform.
  const probe = await client.request<{ exit_code: number | null; stdout: string }>(
    'POST',
    `/${sandbox.id}/exec`,
    {
      body: {
        command:
          'pwd; uname -sm; if command -v sw_vers >/dev/null; then echo \"macOS $(sw_vers -productVersion), $(xcodebuild -version 2>/dev/null | head -1)\"; fi',
      },
      abortSignal,
    },
  );
  const [workingDirectory = '/', ...system] = probe.stdout.trim().split('\n');
  const handle: TuistSandboxHandle = {
    client,
    sandbox,
    workingDirectory,
    system: system.join(', '),
  };
  return new TuistNetworkSandboxSession(handle, { ports });
}
