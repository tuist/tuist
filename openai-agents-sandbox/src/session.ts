import { applyDiff, UserError, type ToolOutputImage } from '@openai/agents-core';
import {
  isMount,
  recordExposedPortEndpoint,
  SandboxConfigurationError,
  SandboxInvalidManifestPathError,
  SandboxProviderError,
  SandboxUnsupportedFeatureError,
  SandboxWorkspaceReadNotFoundError,
  WorkspacePathPolicy,
  type Entry,
  type ExecCommandArgs,
  type ExposedPortEndpoint,
  type ListDirectoryArgs,
  type Manifest,
  type MaterializeEntryArgs,
  type ReadFileArgs,
  type ResolvedSandboxPath,
  type SandboxArchiveLimits,
  type SandboxDirectoryEntry,
  type SandboxSession,
  type SandboxSessionLifecycleOptions,
  type SandboxSessionState,
  type ViewImageArgs,
  type WorkspaceArchiveData,
  type WorkspaceArchiveOptions,
  type WriteStdinArgs,
} from '@openai/agents-core/sandbox';
import type { Editor } from '@openai/agents-core';
import { randomUUID } from 'node:crypto';
import { lstat, readdir, readFile } from 'node:fs/promises';
import { join } from 'node:path';
import {
  retryTransient,
  TuistApi,
  TuistApiError,
  TuistPortForwarder,
  type TuistCommandStatus,
  type TuistPlatform,
  type TuistSandboxRecord,
  type TuistStartedCommand,
} from './api.js';
import { archiveBytes, validateWorkspaceTar } from './archive.js';
import { CommandSession, CommandSessions } from './process.js';

export const PROVIDER_NAME = 'TuistSandboxClient';
export const PROVIDER_ID = 'tuist';

/** Where commands start on a macOS sandbox, and the default workspace root there. */
export const TUIST_DARWIN_WORKSPACE_ROOT = '/Users/runner/work';
// The macOS workspace is a volume root, which holds metadata folders only root
// can read. They are not workspace content, so archives skip and keep them.
const DARWIN_VOLUME_METADATA_NAMES = [
  '.Spotlight-V100',
  '.Trashes',
  '.fseventsd',
  '.metadata_never_index',
];

// `PUT .../files` takes bodies up to 50 MiB; larger files go through uploads.
const MAX_FILE_BODY_BYTES = 50 * 1024 * 1024;
// `POST .../commands` waits at most 10 s for a command to end.
const MAX_START_WAIT_SECONDS = 10;
const STDIN_CHUNK_BYTES = 256 * 1024;
const MAX_VIEW_IMAGE_BYTES = 10 * 1024 * 1024;
const DEFAULT_YIELD_MS = 10_000;
const DEFAULT_WRITE_CONCURRENCY = 8;
// Prints realpath(path) and realpath(root), NUL-separated. Missing trailing
// components are kept as written; a dangling link exits 3.
const REALPATH_SCRIPT =
  'my ($p, $root) = @ARGV; my $rest = ""; ' +
  'until (-e $p || -l $p || $p eq "/") { $p =~ s{/([^/]*)$}{}; $rest = "/$1$rest"; $p = "/" if $p eq "" } ' +
  'my $r = realpath($p); exit 3 unless defined $r; my $rr = realpath($root) // $root; ' +
  '$r = "" if $r eq "/" && $rest ne ""; print $r, $rest, "\\0", $rr';

/** What a new Tuist sandbox boots, as `POST .../sandboxes` takes it. */
export type TuistSandboxCreateOptions = {
  /** `linux` (Firecracker microVM) or `darwin` (macOS VM with Xcode). Defaults to `linux`, or `darwin` when `xcodeVersion` or `osVersion` is set. */
  platform?: TuistPlatform;
  /** macOS: the exact Xcode version, such as `26.1.1`. Implies `darwin`. */
  xcodeVersion?: string;
  /** macOS: the macOS release, such as `macos-27`. Implies `darwin`. */
  osVersion?: string;
  /** macOS: a github.com `owner/name` connected to the account, booted from its prebuild. */
  repository?: string;
  /** A Tuist sandbox template name. */
  template?: string;
  /** Linux: 2, 4 or 8. macOS: 8. */
  vcpus?: number;
  memoryMb?: number;
  workspaceGb?: number;
  /** Linux: the vCPUs the sandbox is guaranteed. */
  guaranteedVcpus?: number;
  /** Seconds the sandbox runs after each create or resume before it is paused and archived. Two hours by default, at most a day. */
  lifetimeSeconds?: number;
};

export interface TuistSandboxSessionState extends SandboxSessionState {
  sandboxId: string;
  platform: TuistPlatform;
  createOptions: TuistSandboxCreateOptions;
  baseUrl: string;
  accountHandle: string;
  configuredExposedPorts?: number[];
  commandTimeoutMs?: number;
  pauseOnExit: boolean;
  environment: Record<string, string>;
}

type CollectedCommand = {
  status: TuistCommandStatus;
  exitCode: number | null;
  stdout: string;
  stderr: string;
};

/**
 * A `SandboxAgent`'s view of one Tuist sandbox. Every command is a detached
 * Tuist command, so long ones keep running past the yield time and
 * `write_stdin` polls them; `tty: true` gives the command a real terminal.
 */
export class TuistSandboxSession implements SandboxSession<TuistSandboxSessionState> {
  state: TuistSandboxSessionState;
  readonly #api: TuistApi;
  readonly #commands = new CommandSessions();
  readonly #forwarders = new Map<number, TuistPortForwarder>();
  readonly #writeConcurrency: number;
  #archiveLimits?: SandboxArchiveLimits | null;
  #ended = false;

  constructor(args: {
    state: TuistSandboxSessionState;
    api: TuistApi;
    archiveLimits?: SandboxArchiveLimits | null;
    writeConcurrency?: number;
  }) {
    this.state = args.state;
    this.#api = args.api;
    this.#archiveLimits = args.archiveLimits;
    this.#writeConcurrency = Math.max(
      1,
      args.writeConcurrency ?? DEFAULT_WRITE_CONCURRENCY,
    );
  }

  supportsPty(): boolean {
    return true;
  }

  setArchiveLimits(limits?: SandboxArchiveLimits | null): void {
    this.#archiveLimits = limits;
  }

  async running(): Promise<boolean> {
    if (this.#ended) return false;
    try {
      const sandbox = await this.#api.json<TuistSandboxRecord>(
        'GET',
        `/${this.state.sandboxId}`,
      );
      return sandbox.state === 'running';
    } catch {
      return false;
    }
  }

  // Commands -----------------------------------------------------------------

  async execCommand(args: ExecCommandArgs): Promise<string> {
    assertNoRunAs(args.runAs);
    const startedAt = Date.now();
    const tty = args.tty === true;
    const yieldMs = args.yieldTimeMs ?? DEFAULT_YIELD_MS;
    const marker = `__tuist_openai_agents_exit_${randomUUID().replace(/-/gu, '')}:`;
    const command = tty
      ? ptyCommand(this.state.platform, args, marker)
      : args.shell
        ? `${args.shell} ${(args.login ?? true) ? '-lc' : '-c'} ${shellQuote(args.cmd)}`
        : args.cmd;
    const started = await this.#startCommandOrCwdFailure(command, {
      cwd: this.#resolve(args.workdir ?? '.'),
      env: this.state.environment,
      timeoutMs: this.state.commandTimeoutMs,
      stdin: tty,
      // A command with stdin is not complete until its stdin closes, so the
      // start would wait out its whole window; the log stream answers sooner.
      waitSeconds: tty
        ? 0
        : Math.min(MAX_START_WAIT_SECONDS, Math.max(0, Math.floor(yieldMs / 1000))),
    });

    const session = new CommandSession(tty);
    const sandboxId = this.state.sandboxId;
    const commandId = started.id;
    let stdinOffset = 0;
    let stdinClosed = false;
    let stdinQueue: Promise<void> = Promise.resolve();
    const sendStdin = (body: { data?: string; close?: boolean }) => {
      const next = stdinQueue.then(async () => {
        if (stdinClosed) return;
        await retryTransient(() =>
          this.#api.json('POST', `/${sandboxId}/commands/${commandId}/stdin`, {
            ...body,
            offset: stdinOffset,
          }),
        );
        if (body.data) stdinOffset += Buffer.from(body.data, 'base64').length;
        if (body.close) stdinClosed = true;
      });
      stdinQueue = next.catch(() => {});
      return next;
    };
    if (tty) {
      session.sendInput = async (chars) => {
        const bytes = Buffer.from(chars, 'utf8');
        for (let i = 0; i < bytes.length; i += STDIN_CHUNK_BYTES) {
          await sendStdin({
            data: bytes.subarray(i, i + STDIN_CHUNK_BYTES).toString('base64'),
          });
        }
      };
    }
    session.cancel = async () => {
      if (session.closed || !commandId) return;
      await this.#api
        .json('POST', `/${sandboxId}/commands/${commandId}/cancel`)
        .catch(() => {});
    };

    // A command started with stdin reports `running` until its stdin closes,
    // even after its process exited. The PTY wrapper prints a marker with the
    // exit code on the outer stderr, which the terminal does not carry, and
    // stdin is closed on it so the command can end.
    let stderrTail = '';
    const onStderr = (data: string) => {
      if (!tty) {
        session.append(data);
        return;
      }
      stderrTail += data;
      const index = stderrTail.indexOf(marker);
      if (index === -1) {
        const keep = Math.max(0, stderrTail.length - marker.length);
        if (keep > 0) session.append(stderrTail.slice(0, keep));
        stderrTail = stderrTail.slice(keep);
        return;
      }
      if (index > 0) session.append(stderrTail.slice(0, index));
      stderrTail = '';
      void sendStdin({ close: true }).catch(() => {});
    };

    if (started.stdout) session.append(started.stdout);
    if (started.stderr) onStderr(started.stderr);
    if (started.complete) {
      session.close(exitCodeOf(started.status, started.exit_code ?? null));
    } else {
      void this.#pump(session, started, onStderr);
    }

    const { id, evicted } = this.#commands.register(session);
    if (evicted && !evicted.closed) await evicted.cancel?.().catch(() => {});
    return await this.#commands.respond({
      id,
      session,
      startedAt,
      yieldMs: yieldMs - (Date.now() - startedAt),
      maxOutputTokens: args.maxOutputTokens,
    });
  }

  async writeStdin(args: WriteStdinArgs): Promise<string> {
    const session = this.#commands.get(args.sessionId);
    if (!session) {
      throw new UserError(
        `No running command has session ID ${args.sessionId}; it ended or was never started.`,
      );
    }
    const startedAt = Date.now();
    if (args.chars) {
      if (!session.sendInput) {
        throw new UserError(
          `The command with session ID ${args.sessionId} was started without tty: true, so it takes no input. Run it with tty: true to write to it.`,
        );
      }
      await session.sendInput(args.chars);
    }
    return await this.#commands.respond({
      id: args.sessionId,
      session,
      startedAt,
      yieldMs: args.yieldTimeMs ?? DEFAULT_YIELD_MS,
      poll: !args.chars,
      maxOutputTokens: args.maxOutputTokens,
    });
  }

  // Files --------------------------------------------------------------------

  async readFile(args: ReadFileArgs): Promise<Uint8Array> {
    assertNoRunAs(args.runAs);
    const bytes = await this.#readFile(await this.#resolveChecked(args.path));
    return typeof args.maxBytes === 'number' && bytes.byteLength > args.maxBytes
      ? bytes.subarray(0, args.maxBytes)
      : bytes;
  }

  async viewImage(args: ViewImageArgs): Promise<ToolOutputImage> {
    assertNoRunAs(args.runAs);
    const bytes = await this.#readFile(await this.#resolveChecked(args.path));
    if (bytes.byteLength > MAX_VIEW_IMAGE_BYTES) {
      throw new UserError(
        `${args.path} is ${bytes.byteLength} bytes; view_image takes images up to ${MAX_VIEW_IMAGE_BYTES} bytes.`,
      );
    }
    const mediaType = sniffImageMediaType(bytes);
    if (!mediaType) {
      throw new UserError(`Unsupported image format for view_image: ${args.path}`);
    }
    return { type: 'image', image: { data: Uint8Array.from(bytes), mediaType } };
  }

  async listDir(args: ListDirectoryArgs): Promise<SandboxDirectoryEntry[]> {
    assertNoRunAs(args.runAs);
    const resolved = new WorkspacePathPolicy(this.#policyOptions()).resolve(
      args.path,
    );
    await this.#assertRealPathInside(resolved);
    // Names are hex-encoded, so any byte in a name survives the trip.
    const script =
      'opendir(D, $ARGV[0]) or do { print STDERR "$!\\n"; exit($!{ENOENT} ? 2 : 1) }; ' +
      'for (sort readdir D) { next if $_ eq "." || $_ eq ".."; my $p = "$ARGV[0]/$_"; ' +
      'my $t = (-l $p) ? "other" : (-d $p) ? "dir" : (-f $p) ? "file" : "other"; ' +
      'print unpack("H*", $_), " $t\\n" }';
    const result = await this.#run(
      `perl -e ${shellQuote(script)} -- ${shellQuote(resolved.path)}`,
    );
    if (result.status === 2) {
      throw new SandboxWorkspaceReadNotFoundError(
        `Sandbox path not found: ${args.path}`,
        { provider: PROVIDER_ID, path: args.path },
      );
    }
    if (result.status !== 0) {
      throw new SandboxProviderError(
        `${PROVIDER_NAME} failed to list ${args.path}: ${result.stderr.trim()}`,
        { provider: PROVIDER_ID, sandboxId: this.state.sandboxId },
      );
    }
    const base = resolved.workspaceRelativePath ?? resolved.path;
    return result.stdout
      .split('\n')
      .filter(Boolean)
      .map((line) => {
        const [hex, type] = line.split(' ');
        const name = Buffer.from(hex!, 'hex').toString('utf8');
        return {
          name,
          path: base && base !== '.' ? `${base.replace(/\/$/u, '')}/${name}` : name,
          type: type as SandboxDirectoryEntry['type'],
        };
      });
  }

  async pathExists(path: string, runAs?: string): Promise<boolean> {
    assertNoRunAs(runAs);
    const target = shellQuote(this.#resolve(path));
    return (await this.#run(`test -e ${target} || test -L ${target}`)).status === 0;
  }

  async directoryExists(path: string, runAs?: string): Promise<boolean> {
    assertNoRunAs(runAs);
    return (
      (await this.#run(`test -d ${shellQuote(this.#resolve(path))}`)).status === 0
    );
  }

  createEditor(runAs?: string): Editor {
    assertNoRunAs(runAs);
    return {
      createFile: async (operation) => {
        const path = await this.#resolveChecked(operation.path, true);
        await this.#writeFile(path, applyDiff('', operation.diff, 'create'));
        return {};
      },
      updateFile: async (operation) => {
        const path = await this.#resolveChecked(operation.path, true);
        const destination = operation.moveTo
          ? await this.#resolveChecked(operation.moveTo, true)
          : path;
        const current = new TextDecoder().decode(await this.#readFile(path));
        await this.#writeFile(destination, applyDiff(current, operation.diff));
        if (destination !== path) await this.#removePath(path);
        return {};
      },
      deleteFile: async (operation) => {
        await this.#removePath(await this.#resolveChecked(operation.path, true));
        return {};
      },
    };
  }

  // Manifest -----------------------------------------------------------------

  async applyManifest(manifest: Manifest, runAs?: string): Promise<void> {
    assertNoRunAs(runAs);
    assertManifestSupported(manifest);
    const plan = new MaterializePlan();
    for (const [path, entry] of Object.entries(manifest.validatedEntries())) {
      await this.#plan(plan, this.#resolve(path, true), entry);
    }
    await this.#execute(plan);
  }

  async materializeEntry(args: MaterializeEntryArgs): Promise<void> {
    assertNoRunAs(args.runAs);
    const plan = new MaterializePlan();
    await this.#plan(plan, await this.#resolveChecked(args.path, true), args.entry);
    await this.#execute(plan);
  }

  // Workspace archives -------------------------------------------------------

  /** A tar of the workspace root, without ephemeral manifest entries. */
  async persistWorkspace(): Promise<Uint8Array> {
    const root = this.state.manifest.root;
    const excluded = [
      ...this.state.manifest.ephemeralPersistencePaths(),
      ...this.#preservedNames(),
    ];
    const archive = `/tmp/tuist-openai-agents-${randomUUID()}.tar`;
    const excludes = excluded
      .map((path) => `--exclude=${shellQuote(`./${path.replace(/^(?:\.\/|\/)+/u, '')}`)}`)
      .join(' ');
    await this.#checked(
      `tar -cf ${shellQuote(archive)} ${excludes} -C ${shellQuote(root)} .`,
      `archive ${root}`,
    );
    try {
      return await this.#readFile(archive);
    } finally {
      await this.#run(`rm -f -- ${shellQuote(archive)}`).catch(() => {});
    }
  }

  /** Replaces the workspace root's content with a tar from `persistWorkspace`. */
  async hydrateWorkspace(
    data: WorkspaceArchiveData,
    options?: WorkspaceArchiveOptions,
  ): Promise<void> {
    const bytes = archiveBytes(data);
    validateWorkspaceTar(
      bytes,
      options?.archiveLimits !== undefined
        ? options.archiveLimits
        : this.#archiveLimits,
    );
    const root = this.state.manifest.root;
    const archive = `/tmp/tuist-openai-agents-${randomUUID()}.tar`;
    await this.#writeFile(archive, bytes);
    const keep = this.#preservedNames()
      .map((name) => `! -name ${shellQuote(name)}`)
      .join(' ');
    try {
      await this.#checked(
        `mkdir -p -- ${shellQuote(root)} && find ${shellQuote(root)} -mindepth 1 -maxdepth 1 ${keep} -exec rm -rf -- {} + && tar -xf ${shellQuote(archive)} --no-same-owner -C ${shellQuote(root)}`,
        `restore ${root}`,
      );
    } finally {
      await this.#run(`rm -f -- ${shellQuote(archive)}`).catch(() => {});
    }
  }

  // Ports --------------------------------------------------------------------

  /**
   * macOS: a loopback listener on this host that tunnels to the port over
   * Tuist's `/ports/:port/connect`. Linux sandboxes have no port access yet.
   */
  async resolveExposedPort(port: number): Promise<ExposedPortEndpoint> {
    if (this.state.platform !== 'darwin') throw linuxPortsUnsupported();
    if (!this.state.configuredExposedPorts?.includes(port)) {
      throw new SandboxConfigurationError(
        `Port ${port} is not in the exposedPorts this Tuist sandbox was created with.`,
        { provider: PROVIDER_ID, port },
      );
    }
    let forwarder = this.#forwarders.get(port);
    if (!forwarder) {
      forwarder = new TuistPortForwarder(this.#api, this.state.sandboxId, port);
      this.#forwarders.set(port, forwarder);
    }
    const localPort = await forwarder.listening;
    // The loopback hop is plain; the tunnel to Tuist is TLS.
    return recordExposedPortEndpoint(
      this.state,
      { host: '127.0.0.1', port: localPort, tls: false },
      port,
    );
  }

  // Lifecycle ----------------------------------------------------------------

  /** Pauses the sandbox when `pauseOnExit` is set, otherwise deletes it. */
  async close(): Promise<void> {
    await this.#releaseLocalResources();
    if (this.state.pauseOnExit) await this.#pause();
    else await this.#delete();
  }

  /** Releases this process's resources and leaves the sandbox as it is. */
  async shutdown(_options?: SandboxSessionLifecycleOptions): Promise<void> {
    await this.#releaseLocalResources();
  }

  async delete(options?: SandboxSessionLifecycleOptions): Promise<void> {
    await this.#releaseLocalResources();
    if (
      options?.reason === 'cleanup' &&
      options.preserveOwnedSessions === true &&
      this.state.pauseOnExit
    ) {
      await this.#pause();
      return;
    }
    await this.#delete();
  }

  /** Creates the workspace root, so commands can start in it. */
  async prepareWorkspaceRoot(): Promise<void> {
    await this.#checked(
      `mkdir -p -- ${shellQuote(this.state.manifest.root)}`,
      `create the workspace root ${this.state.manifest.root}`,
    );
  }

  // Internals ----------------------------------------------------------------

  #policyOptions() {
    return {
      root: this.state.manifest.root,
      extraPathGrants: this.state.manifest.extraPathGrants,
    };
  }

  #resolve(path: string, forWrite = false): string {
    return new WorkspacePathPolicy(this.#policyOptions()).resolve(path, {
      forWrite,
    }).path;
  }

  /** Resolves a path, then checks in the sandbox that no symbolic link takes it outside the workspace. */
  async #resolveChecked(path: string, forWrite = false): Promise<string> {
    const resolved = new WorkspacePathPolicy(this.#policyOptions()).resolve(
      path,
      { forWrite },
    );
    await this.#assertRealPathInside(resolved);
    return resolved.path;
  }

  // The policy only checks the path's text; a link the agent created inside
  // the workspace could still point anywhere. Perl resolves the deepest
  // existing ancestor (a dangling link fails) and the workspace root.
  async #assertRealPathInside(resolved: ResolvedSandboxPath): Promise<void> {
    // A path an extra grant allows was trusted explicitly by the manifest.
    if (resolved.grant) return;
    const result = await this.#run(
      `perl -MCwd=realpath -e ${shellQuote(REALPATH_SCRIPT)} -- ${shellQuote(resolved.path)} ${shellQuote(this.state.manifest.root)}`,
    );
    const [real, root] = result.stdout.split('\0');
    const inside =
      result.status === 0 &&
      real !== undefined &&
      root !== undefined &&
      (real === root || real.startsWith(`${root.replace(/\/$/u, '')}/`));
    if (!inside) {
      throw new SandboxInvalidManifestPathError(
        `${resolved.path} resolves outside the workspace through a symbolic link.`,
        { provider: PROVIDER_ID, path: resolved.path, realPath: real },
      );
    }
  }

  #preservedNames(): string[] {
    return this.state.platform === 'darwin' &&
      this.state.manifest.root === TUIST_DARWIN_WORKSPACE_ROOT
      ? DARWIN_VOLUME_METADATA_NAMES
      : [];
  }

  async #plan(plan: MaterializePlan, path: string, entry: Entry): Promise<void> {
    assertEntrySupported(path, entry);
    switch (entry.type) {
      case 'file':
        plan.files.push({
          path,
          content:
            typeof entry.content === 'string'
              ? new TextEncoder().encode(entry.content)
              : entry.content,
        });
        return;
      case 'dir':
        plan.dirs.push(path);
        for (const [name, child] of Object.entries(entry.children ?? {})) {
          await this.#plan(plan, `${path.replace(/\/+$/u, '')}/${name}`, child);
        }
        return;
      case 'local_file':
        plan.files.push({ path, content: await readFile(entry.src) });
        return;
      case 'local_dir':
        plan.dirs.push(path);
        await planLocalDir(plan, entry.src, path);
        return;
      default:
        throw new SandboxUnsupportedFeatureError(
          `${PROVIDER_NAME} does not support "${entry.type}" manifest entries (at ${path}).`,
          { provider: PROVIDER_ID, entryType: entry.type, path },
        );
    }
  }

  async #execute(plan: MaterializePlan): Promise<void> {
    if (plan.dirs.length > 0) {
      await this.#checked(
        `mkdir -p -- ${plan.dirs.map(shellQuote).join(' ')}`,
        'create manifest directories',
      );
    }
    const queue = [...plan.files];
    await Promise.all(
      Array.from(
        { length: Math.min(this.#writeConcurrency, queue.length) },
        async () => {
          for (let file = queue.shift(); file; file = queue.shift()) {
            await this.#writeFile(file.path, file.content);
          }
        },
      ),
    );
  }

  async #readFile(path: string): Promise<Uint8Array> {
    try {
      return await retryTransient(() =>
        this.#api.readFile(this.state.sandboxId, path),
      );
    } catch (error) {
      if (error instanceof TuistApiError && error.code === 'file_not_found') {
        throw new SandboxWorkspaceReadNotFoundError(
          `Sandbox path not found: ${path}`,
          { provider: PROVIDER_ID, path },
        );
      }
      throw providerError('read file', error, { path });
    }
  }

  async #writeFile(path: string, content: string | Uint8Array): Promise<void> {
    const bytes =
      typeof content === 'string' ? new TextEncoder().encode(content) : content;
    let upload: { upload_url: string; download_url: string };
    try {
      if (bytes.byteLength <= MAX_FILE_BODY_BYTES) {
        await retryTransient(() =>
          this.#api.writeFile(this.state.sandboxId, path, bytes),
        );
        return;
      }
      upload = await retryTransient(() =>
        this.#api.createUpload(this.state.sandboxId),
      );
      await this.#api.putPresigned(upload.upload_url, bytes);
    } catch (error) {
      throw providerError('write file', error, { path });
    }
    await this.#checked(
      `mkdir -p -- "$(dirname -- ${shellQuote(path)})" && curl -fsSL --retry 3 -o ${shellQuote(path)} -- ${shellQuote(upload.download_url)}`,
      `write ${path}`,
    );
  }

  async #removePath(path: string): Promise<void> {
    await this.#checked(`rm -f -- ${shellQuote(path)}`, `delete ${path}`);
  }

  async #run(command: string): Promise<{
    status: number;
    stdout: string;
    stderr: string;
  }> {
    const started = await this.#startCommandOrCwdFailure(command, {
      cwd: '/',
      env: this.state.environment,
      waitSeconds: MAX_START_WAIT_SECONDS,
    });
    const result = await this.#collect(started);
    return {
      status: exitCodeOf(result.status, result.exitCode),
      stdout: result.stdout,
      stderr: result.stderr,
    };
  }

  async #checked(command: string, action: string): Promise<void> {
    const result = await this.#run(command);
    if (result.status !== 0) {
      throw new SandboxProviderError(
        `${PROVIDER_NAME} failed to ${action}: ${(result.stderr || result.stdout).trim()}`,
        { provider: PROVIDER_ID, sandboxId: this.state.sandboxId },
      );
    }
  }

  async #pump(
    session: CommandSession,
    started: TuistStartedCommand,
    onStderr: (data: string) => void,
  ): Promise<void> {
    try {
      for await (const line of this.#api.logs(this.state.sandboxId, started.id, {
        stdout: started.stdout_offset ?? 0,
        stderr: started.stderr_offset ?? 0,
      })) {
        if (line.type === 'stdout') session.append(line.data);
        if (line.type === 'stderr') onStderr(line.data);
        if (line.type === 'exit') {
          session.close(exitCodeOf(line.status, line.exit_code));
          return;
        }
      }
    } catch (error) {
      session.append(
        `\n${PROVIDER_NAME} lost the command's output: ${(error as Error).message}\n`,
      );
      session.close(1);
    }
  }

  async #collect(started: TuistStartedCommand): Promise<CollectedCommand> {
    let stdout = started.stdout ?? '';
    let stderr = started.stderr ?? '';
    if (started.complete) {
      return {
        status: started.status,
        exitCode: started.exit_code ?? null,
        stdout,
        stderr,
      };
    }
    for await (const line of this.#api.logs(this.state.sandboxId, started.id, {
      stdout: started.stdout_offset ?? 0,
      stderr: started.stderr_offset ?? 0,
    })) {
      if (line.type === 'stdout') stdout += line.data;
      if (line.type === 'stderr') stderr += line.data;
      if (line.type === 'exit') {
        return { status: line.status, exitCode: line.exit_code, stdout, stderr };
      }
    }
    throw new SandboxProviderError(
      `${PROVIDER_NAME} command log stream ended without an exit.`,
      { provider: PROVIDER_ID, sandboxId: this.state.sandboxId },
    );
  }

  // A missing working directory fails the command the way a shell's `cd`
  // would, so the model sees it instead of an opaque tool error.
  async #startCommandOrCwdFailure(
    command: string,
    options: {
      cwd?: string;
      env?: Record<string, string>;
      timeoutMs?: number;
      stdin?: boolean;
      waitSeconds: number;
    },
  ): Promise<TuistStartedCommand> {
    // A client-chosen id makes a retried start answer the first command.
    const body = {
      id: randomUUID(),
      command,
      wait_seconds: options.waitSeconds,
      ...(options.cwd ? { cwd: options.cwd } : {}),
      ...(options.env && Object.keys(options.env).length > 0
        ? { env: options.env }
        : {}),
      ...(options.timeoutMs ? { timeout_ms: options.timeoutMs } : {}),
      ...(options.stdin ? { stdin: true } : {}),
    };
    try {
      return await retryTransient(() =>
        this.#api.json<TuistStartedCommand>(
          'POST',
          `/${this.state.sandboxId}/commands`,
          body,
        ),
      );
    } catch (error) {
      if (!(error instanceof TuistApiError && error.code === 'invalid_cwd')) {
        throw providerError('run command', error, {});
      }
      const stderr = `cd: ${options.cwd}: No such file or directory\n`;
      return {
        id: '',
        status: 'exited',
        exit_code: 1,
        stdout: '',
        stderr,
        stdout_offset: 0,
        stderr_offset: stderr.length,
        complete: true,
      };
    }
  }

  async #pause(): Promise<void> {
    await retryTransient(async () => {
      try {
        await this.#api.json('POST', `/${this.state.sandboxId}/pause`);
      } catch (error) {
        // Already paused or archived.
        if (!(error instanceof TuistApiError && error.code === 'invalid_state')) {
          throw error;
        }
      }
    });
  }

  async #delete(): Promise<void> {
    await retryTransient(async () => {
      try {
        await this.#api.json('DELETE', `/${this.state.sandboxId}`);
      } catch (error) {
        if (!(error instanceof TuistApiError && error.status === 404)) throw error;
      }
    });
  }

  async #releaseLocalResources(): Promise<void> {
    this.#ended = true;
    for (const forwarder of this.#forwarders.values()) forwarder.close();
    this.#forwarders.clear();
    delete this.state.exposedPorts;
    await this.#commands.cancelAll();
  }
}

class MaterializePlan {
  readonly dirs: string[] = [];
  readonly files: { path: string; content: Uint8Array }[] = [];
}

async function planLocalDir(
  plan: MaterializePlan,
  source: string,
  destination: string,
): Promise<void> {
  for (const child of await readdir(source, { withFileTypes: true })) {
    const from = join(source, child.name);
    const to = `${destination.replace(/\/+$/u, '')}/${child.name}`;
    if (child.isDirectory()) {
      plan.dirs.push(to);
      await planLocalDir(plan, from, to);
    } else if (child.isFile()) {
      plan.files.push({ path: to, content: await readFile(from) });
    } else {
      const kind = (await lstat(from)).isSymbolicLink() ? 'symbolic link' : 'special file';
      throw new SandboxUnsupportedFeatureError(
        `${PROVIDER_NAME} copies only regular files and directories from local_dir; ${from} is a ${kind}.`,
        { provider: PROVIDER_ID, path: from },
      );
    }
  }
}

// Tuist sandboxes run every command as one user, so the manifest's users,
// groups and per-entry ownership and modes have nothing to apply to.
export function assertManifestSupported(manifest: Manifest): void {
  if (manifest.users.length > 0 || manifest.groups.length > 0) {
    throw new SandboxUnsupportedFeatureError(
      `${PROVIDER_NAME} runs every command as the sandbox's user and does not support manifest users or groups.`,
      { provider: PROVIDER_ID },
    );
  }
  for (const { absolutePath, entry } of manifest.iterEntries()) {
    assertEntrySupported(absolutePath, entry);
  }
}

const SUPPORTED_ENTRY_TYPES = new Set(['file', 'dir', 'local_file', 'local_dir']);

function assertEntrySupported(path: string, entry: Entry): void {
  if (isMount(entry)) {
    throw new SandboxUnsupportedFeatureError(
      `${PROVIDER_NAME} does not support mounts (at ${path}); Tuist sandboxes have no storage mounts.`,
      { provider: PROVIDER_ID, path },
    );
  }
  if (!SUPPORTED_ENTRY_TYPES.has(entry.type)) {
    throw new SandboxUnsupportedFeatureError(
      `${PROVIDER_NAME} does not support "${entry.type}" manifest entries (at ${path}).`,
      { provider: PROVIDER_ID, entryType: entry.type, path },
    );
  }
  if (entry.group !== undefined || entry.permissions !== undefined) {
    throw new SandboxUnsupportedFeatureError(
      `${PROVIDER_NAME} does not apply manifest entry groups or permissions (at ${path}).`,
      { provider: PROVIDER_ID, path },
    );
  }
}

function assertNoRunAs(runAs?: string): void {
  if (runAs) {
    throw new SandboxUnsupportedFeatureError(
      `${PROVIDER_NAME} runs every command as the sandbox's user and does not support runAs.`,
      { provider: PROVIDER_ID, runAs },
    );
  }
}

export function linuxPortsUnsupported(): SandboxUnsupportedFeatureError {
  return new SandboxUnsupportedFeatureError(
    `${PROVIDER_NAME} exposes ports only on macOS sandboxes; Tuist has no port access for Linux sandboxes yet.`,
    { provider: PROVIDER_ID },
  );
}

export function shellQuote(value: string): string {
  return `'${value.replace(/'/gu, `'"'"'`)}'`;
}

// `script` gives the command a terminal on both platforms; their flags differ.
function ptyCommand(
  platform: TuistPlatform,
  args: ExecCommandArgs,
  marker: string,
): string {
  const shell = args.shell ?? '/bin/bash';
  // Tuist starts commands as background jobs of a non-interactive shell, so
  // SIGINT and SIGQUIT arrive ignored, and a shell cannot trap a signal it
  // inherited ignored. Perl restores them, so Ctrl-C reaches the command.
  const inner = `perl -e '$SIG{INT}=$SIG{QUIT}="DEFAULT"; exec @ARGV or die' ${shell} ${(args.login ?? true) ? '-lc' : '-c'} ${shellQuote(args.cmd)}`;
  const wrapped =
    platform === 'darwin'
      ? `script -q /dev/null ${inner}`
      : `script -qefc ${shellQuote(inner)} /dev/null`;
  return `${wrapped}\n__status=$?\nprintf '%s%s\\n' ${shellQuote(marker)} "$__status" >&2\nexit $__status`;
}

export function exitCodeOf(
  status: TuistCommandStatus,
  exitCode: number | null,
): number {
  if (exitCode != null) return exitCode;
  switch (status) {
    case 'timed_out':
      return 124;
    case 'cancelled':
      return 143;
    default:
      // `lost`: the process is gone without an exit code, such as after the
      // guest restarted.
      return 1;
  }
}

function sniffImageMediaType(bytes: Uint8Array): string | null {
  const ascii = (offset: number, text: string) =>
    Buffer.from(bytes.subarray(offset, offset + text.length)).toString('latin1') ===
    text;
  if (ascii(0, '\x89PNG\r\n\x1a\n')) return 'image/png';
  if (bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) {
    return 'image/jpeg';
  }
  if (ascii(0, 'GIF87a') || ascii(0, 'GIF89a')) return 'image/gif';
  if (ascii(0, 'RIFF') && ascii(8, 'WEBP')) return 'image/webp';
  return null;
}

export function providerError(
  operation: string,
  error: unknown,
  details: Record<string, unknown>,
): Error {
  if (error instanceof UserError) return error;
  return new SandboxProviderError(
    `${PROVIDER_NAME} failed to ${operation}: ${(error as Error).message}`,
    {
      provider: PROVIDER_ID,
      operation,
      ...details,
      ...(error instanceof TuistApiError
        ? { status: error.status, errorCode: error.code }
        : {}),
    },
  );
}
