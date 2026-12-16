import {
  cloneManifest,
  isEnvValueReference,
  Manifest,
  normalizeSandboxClientCreateArgs,
  SandboxUnsupportedFeatureError,
  type Entry,
  type SandboxArchiveLimits,
  type SandboxClient,
  type SandboxClientCreateArgs,
  type SandboxClientOptions,
  type SandboxConcurrencyLimits,
} from '@openai/agents-core/sandbox';
import {
  retryTransient,
  TuistApi,
  TuistApiError,
  type TuistApiSettings,
  type TuistPlatform,
  type TuistSandboxRecord,
} from './api.js';
import {
  assertManifestSupported,
  linuxPortsUnsupported,
  PROVIDER_ID,
  PROVIDER_NAME,
  providerError,
  TUIST_DARWIN_WORKSPACE_ROOT,
  TuistSandboxSession,
  type TuistSandboxCreateOptions,
  type TuistSandboxSessionState,
} from './session.js';

const DEFAULT_MANIFEST_ROOT = '/workspace';

export interface TuistSandboxClientOptions
  extends SandboxClientOptions, TuistApiSettings, TuistSandboxCreateOptions {
  /** macOS only: ports `resolveExposedPort()` forwards to a loopback URL on this host. */
  exposedPorts?: number[];
  /** Pause the sandbox on close instead of deleting it, so its session state can resume it later. */
  pauseOnExit?: boolean;
  /** Kill commands the agent runs after this many milliseconds (the API's default is one hour, at most six). */
  commandTimeoutMs?: number;
  /** Environment variables added to every command, under the manifest's. */
  env?: Record<string, string>;
  archiveLimits?: SandboxArchiveLimits | null;
}

/**
 * Runs `SandboxAgent`s in Tuist sandboxes: Linux microVMs, and macOS VMs on
 * Apple silicon with Xcode and the iOS Simulator (`platform: 'darwin'`).
 */
export class TuistSandboxClient implements SandboxClient<
  TuistSandboxClientOptions,
  TuistSandboxSessionState
> {
  readonly backendId = PROVIDER_ID;
  readonly #options: TuistSandboxClientOptions;

  constructor(options: TuistSandboxClientOptions = {}) {
    this.#options = options;
  }

  async create(
    args?: SandboxClientCreateArgs<TuistSandboxClientOptions> | Manifest,
    manifestOptions?: TuistSandboxClientOptions,
  ): Promise<TuistSandboxSession> {
    const createArgs = normalizeSandboxClientCreateArgs(args, manifestOptions);
    if (createArgs.snapshot && createArgs.snapshot.type !== 'noop') {
      throw new SandboxUnsupportedFeatureError(
        `${PROVIDER_NAME} does not support SDK snapshots; pass pauseOnExit to keep the sandbox and resume it from its session state.`,
        { provider: PROVIDER_ID },
      );
    }
    const options = { ...this.#options, ...createArgs.options };
    const platform = platformOf(options);
    if (platform !== 'darwin' && options.exposedPorts?.length) {
      throw linuxPortsUnsupported();
    }
    const manifest = manifestForPlatform(createArgs.manifest, platform);
    assertManifestSupported(manifest);

    const api = new TuistApi(options);
    const environment = {
      ...options.env,
      ...(await manifest.resolveEnvironment()),
    };
    const createOptions = pickCreateOptions(options);
    let sandbox: TuistSandboxRecord;
    try {
      sandbox = await api.json<TuistSandboxRecord>(
        'POST',
        '',
        createBody(createOptions),
      );
    } catch (error) {
      throw providerError('create sandbox', error, {});
    }
    const session = new TuistSandboxSession({
      api,
      archiveLimits:
        createArgs.archiveLimits !== undefined
          ? createArgs.archiveLimits
          : options.archiveLimits,
      writeConcurrency: concurrencyOf(createArgs.concurrencyLimits),
      state: {
        manifest,
        sandboxId: sandbox.id,
        platform: sandbox.platform ?? platform,
        createOptions,
        baseUrl: api.baseUrl,
        accountHandle: api.accountHandle,
        configuredExposedPorts: options.exposedPorts,
        commandTimeoutMs: options.commandTimeoutMs,
        pauseOnExit: options.pauseOnExit ?? false,
        environment,
        workspaceReady: true,
      },
    });
    try {
      await session.prepareWorkspaceRoot();
      await session.applyManifest(manifest);
    } catch (error) {
      // A sandbox the caller never received would run until its lifetime ends.
      session.state.pauseOnExit = false;
      await session.close().catch(() => {});
      throw error;
    }
    return session;
  }

  /**
   * Reattaches the sandbox, resuming it when paused or restoring it when
   * archived. A sandbox that no longer exists is created afresh from the
   * saved manifest.
   */
  async resume(state: TuistSandboxSessionState): Promise<TuistSandboxSession> {
    // The credentials come from this client, never from the saved state.
    const api = new TuistApi({
      ...this.#options,
      baseUrl: this.#options.baseUrl ?? state.baseUrl,
      accountHandle: this.#options.accountHandle ?? state.accountHandle,
    });
    let gone = false;
    try {
      let sandbox = await retryTransient(() =>
        api.json<TuistSandboxRecord>('GET', `/${state.sandboxId}`),
      );
      gone = sandbox.state === 'deleted' || sandbox.state === 'error';
      if (!gone) {
        if (sandbox.state !== 'running') {
          sandbox = await retryTransient(() =>
            api.json<TuistSandboxRecord>('POST', `/${state.sandboxId}/resume`),
          );
        }
        return new TuistSandboxSession({
          api,
          state,
          archiveLimits: this.#options.archiveLimits,
        });
      }
    } catch (error) {
      if (!(error instanceof TuistApiError && error.status === 404)) {
        throw providerError('resume sandbox', error, {
          sandboxId: state.sandboxId,
        });
      }
    }
    const session = await this.create(state.manifest, {
      ...state.createOptions,
      exposedPorts: state.configuredExposedPorts,
      commandTimeoutMs: state.commandTimeoutMs,
      pauseOnExit: state.pauseOnExit,
      env: state.environment,
    });
    return session;
  }

  async delete(state: TuistSandboxSessionState): Promise<void> {
    const session = new TuistSandboxSession({
      api: new TuistApi({
        ...this.#options,
        baseUrl: this.#options.baseUrl ?? state.baseUrl,
        accountHandle: this.#options.accountHandle ?? state.accountHandle,
      }),
      state,
    });
    await session.delete();
  }

  canPersistOwnedSessionState(state: TuistSandboxSessionState): boolean {
    return state.pauseOnExit;
  }

  async serializeSessionState(
    state: TuistSandboxSessionState,
  ): Promise<Record<string, unknown>> {
    return {
      manifest: serializeManifest(state.manifest),
      sandboxId: state.sandboxId,
      platform: state.platform,
      createOptions: state.createOptions,
      baseUrl: state.baseUrl,
      accountHandle: state.accountHandle,
      configuredExposedPorts: state.configuredExposedPorts ?? [],
      commandTimeoutMs: state.commandTimeoutMs ?? null,
      pauseOnExit: state.pauseOnExit,
      // Values of ephemeral or referenced variables are secrets the trusted
      // manifest resolves again on resume; they stay out of saved state.
      environment: persistentEnvironment(state),
    };
  }

  async deserializeSessionState(
    state: Record<string, unknown>,
  ): Promise<TuistSandboxSessionState> {
    if (typeof state.sandboxId !== 'string' || !state.sandboxId) {
      throw new SandboxUnsupportedFeatureError(
        `${PROVIDER_NAME} session state has no sandboxId.`,
        { provider: PROVIDER_ID },
      );
    }
    const environment =
      state.environment && typeof state.environment === 'object'
        ? (state.environment as Record<string, string>)
        : {};
    return {
      manifest: deserializeManifest(
        (state.manifest as Record<string, unknown> | undefined) ?? {},
      ),
      sandboxId: state.sandboxId,
      platform: state.platform === 'darwin' ? 'darwin' : 'linux',
      createOptions: (state.createOptions ?? {}) as TuistSandboxCreateOptions,
      baseUrl: String(state.baseUrl ?? ''),
      accountHandle: String(state.accountHandle ?? ''),
      configuredExposedPorts: Array.isArray(state.configuredExposedPorts)
        ? state.configuredExposedPorts.filter(
            (port): port is number => typeof port === 'number',
          )
        : undefined,
      commandTimeoutMs:
        typeof state.commandTimeoutMs === 'number'
          ? state.commandTimeoutMs
          : undefined,
      pauseOnExit: state.pauseOnExit === true,
      environment: { ...this.#options.env, ...environment },
      workspaceReady: state.workspaceReady !== false,
      // Ports are loopback listeners of the process that resolved them.
      exposedPorts: undefined,
    };
  }

  resolveTrustedEnvironmentForResume(
    environment: Readonly<Record<string, string>>,
    options?: TuistSandboxClientOptions,
  ): Record<string, string> {
    return { ...{ ...this.#options, ...options }.env, ...environment };
  }

  resolveTrustedManifestForResume(
    manifest: Manifest,
    options?: TuistSandboxClientOptions,
  ): Manifest {
    return manifestForPlatform(
      manifest,
      platformOf({ ...this.#options, ...options }),
    );
  }
}

function platformOf(options: TuistSandboxCreateOptions): TuistPlatform {
  if (options.platform) return options.platform;
  return options.xcodeVersion || options.osVersion ? 'darwin' : 'linux';
}

function concurrencyOf(limits?: SandboxConcurrencyLimits): number | undefined {
  return limits?.manifestEntries;
}

// macOS keeps `/` read-only, so the SDK's default `/workspace` root moves to
// the directory macOS sandboxes start commands in.
function manifestForPlatform(
  manifest: Manifest,
  platform: TuistPlatform,
): Manifest {
  if (platform !== 'darwin' || manifest.root !== DEFAULT_MANIFEST_ROOT) {
    return manifest;
  }
  const prefix = `${DEFAULT_MANIFEST_ROOT}/`;
  return cloneManifest({
    version: manifest.version,
    root: TUIST_DARWIN_WORKSPACE_ROOT,
    entries: Object.fromEntries(
      Object.entries(manifest.entries).map(([path, entry]) => [
        path.startsWith(prefix)
          ? `${TUIST_DARWIN_WORKSPACE_ROOT}/${path.slice(prefix.length)}`
          : path,
        entry,
      ]),
    ),
    environment: manifest.environment,
    users: manifest.users,
    groups: manifest.groups,
    extraPathGrants: manifest.extraPathGrants,
    remoteMountCommandAllowlist: manifest.remoteMountCommandAllowlist,
  });
}

function pickCreateOptions(
  options: TuistSandboxClientOptions,
): TuistSandboxCreateOptions {
  const keys = [
    'platform',
    'xcodeVersion',
    'osVersion',
    'repository',
    'template',
    'vcpus',
    'memoryMb',
    'workspaceGb',
    'guaranteedVcpus',
    'lifetimeSeconds',
  ] as const;
  return Object.fromEntries(
    keys.filter((key) => options[key] !== undefined).map((key) => [key, options[key]]),
  ) as TuistSandboxCreateOptions;
}

function createBody(options: TuistSandboxCreateOptions): Record<string, unknown> {
  return Object.fromEntries(
    Object.entries({
      platform: platformOf(options),
      xcode_version: options.xcodeVersion,
      os_version: options.osVersion,
      repository: options.repository,
      template: options.template,
      vcpus: options.vcpus,
      memory_mb: options.memoryMb,
      workspace_gb: options.workspaceGb,
      guaranteed_vcpus: options.guaranteedVcpus,
      lifetime_seconds: options.lifetimeSeconds,
    }).filter(([, value]) => value !== undefined),
  );
}

function persistentEnvironment(
  state: TuistSandboxSessionState,
): Record<string, string> {
  return Object.fromEntries(
    Object.entries(state.environment).filter(([key]) => {
      const entry = state.manifest.environment[key];
      return !entry || (!entry.ephemeral && !isEnvValueReference(entry));
    }),
  );
}

// The manifest as JSON: file bytes as base64, environment without resolvers
// or ephemeral variables.
function serializeManifest(manifest: Manifest): Record<string, unknown> {
  const environment: Record<string, unknown> = {};
  for (const [key, entry] of Object.entries(manifest.environment)) {
    if (isEnvValueReference(entry)) {
      environment[key] = entry.toJSON();
    } else if (!entry.ephemeral) {
      const { resolve: _resolve, ...value } = entry.init();
      environment[key] = value;
    }
  }
  return {
    version: manifest.version,
    root: manifest.root,
    entries: Object.fromEntries(
      Object.entries(manifest.entries).map(([path, entry]) => [
        path,
        serializeEntry(entry),
      ]),
    ),
    environment,
    users: structuredClone(manifest.users),
    groups: structuredClone(manifest.groups),
    extraPathGrants: structuredClone(manifest.extraPathGrants),
    remoteMountCommandAllowlist: [...manifest.remoteMountCommandAllowlist],
  };
}

function serializeEntry(entry: Entry): unknown {
  if (entry.type === 'file' && entry.content instanceof Uint8Array) {
    return {
      ...entry,
      content: { type: 'base64', data: Buffer.from(entry.content).toString('base64') },
    };
  }
  if (entry.type === 'dir' && entry.children) {
    return {
      ...entry,
      children: Object.fromEntries(
        Object.entries(entry.children).map(([name, child]) => [
          name,
          serializeEntry(child),
        ]),
      ),
    };
  }
  return structuredClone(entry);
}

function deserializeManifest(record: Record<string, unknown>): Manifest {
  const entries = (record.entries ?? {}) as Record<string, unknown>;
  return new Manifest({
    ...(record as object),
    entries: Object.fromEntries(
      Object.entries(entries).map(([path, entry]) => [
        path,
        deserializeEntry(entry),
      ]),
    ),
  } as ConstructorParameters<typeof Manifest>[0]);
}

function deserializeEntry(entry: unknown): Entry {
  const value = entry as Record<string, any>;
  if (
    value.type === 'file' &&
    value.content &&
    typeof value.content === 'object' &&
    value.content.type === 'base64'
  ) {
    return {
      ...value,
      content: new Uint8Array(Buffer.from(value.content.data, 'base64')),
    } as Entry;
  }
  if (value.type === 'dir' && value.children) {
    return {
      ...value,
      children: Object.fromEntries(
        Object.entries(value.children).map(([name, child]) => [
          name,
          deserializeEntry(child),
        ]),
      ),
    } as Entry;
  }
  return value as Entry;
}
