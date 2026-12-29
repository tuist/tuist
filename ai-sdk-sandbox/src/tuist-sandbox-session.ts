import {
  createTextOutputCapture,
  extractLines,
  type Experimental_SandboxDeleteFileOptions as DeleteFileOptions,
  type Experimental_SandboxDirectoryEntry as SandboxDirectoryEntry,
  type Experimental_SandboxFileStat as SandboxFileStat,
  type Experimental_SandboxListDirectoryOptions as ListDirectoryOptions,
  type Experimental_SandboxProcess as SandboxProcess,
  type Experimental_SandboxReadBinaryFileOptions as ReadBinaryFileOptions,
  type Experimental_SandboxReadFileOptions as ReadFileOptions,
  type Experimental_SandboxReadTextFileOptions as ReadTextFileOptions,
  type Experimental_SandboxRunOptions as RunOptions,
  type Experimental_SandboxSession as SandboxSession,
  type Experimental_SandboxSpawnOptions as SpawnOptions,
  type Experimental_SandboxSpawnOptionsWithStdin as SpawnOptionsWithStdin,
  type Experimental_SandboxSpawnOptionsWithoutStdin as SpawnOptionsWithoutStdin,
  type Experimental_SandboxStatOptions as StatOptions,
  type Experimental_SandboxWriteBinaryFileOptions as WriteBinaryFileOptions,
  type Experimental_SandboxWriteFileOptions as WriteFileOptions,
  type Experimental_SandboxWriteTextFileOptions as WriteTextFileOptions,
  type Experimental_WritableSandboxProcess as WritableSandboxProcess,
} from '@ai-sdk/provider-utils';
import { randomUUID } from 'node:crypto';
import type {
  TuistSandboxClient,
  TuistSandboxCommandRecord,
  TuistSandboxRecord,
} from './tuist-sandbox-client.js';

/** What a session knows about its live sandbox, read when it attached. */
export type TuistSandboxHandle = {
  readonly client: TuistSandboxClient;
  readonly sandbox: TuistSandboxRecord;
  /** The directory commands start in: `/workspace` on Linux, `~/work` on macOS. */
  readonly workingDirectory: string;
  /** `uname -sm`, and on macOS the macOS and Xcode versions. */
  readonly system: string;
};

// The API's longest command timeout. Commands otherwise stop after an hour,
// which the session contract does not ask for; callers cancel with signals.
const COMMAND_TIMEOUT_MS = 21_600_000;
// `exec` answers at most 1 MiB per stream and drops the rest without saying
// so, so reads larger than what fits as base64 go through object storage.
const INLINE_READ_LIMIT = 512 * 1024;
// Linux limits one argument, the `bash -lc` script, to 128 KiB.
const INLINE_WRITE_LIMIT = 64 * 1024;
// The API accepts at most 256 KiB of stdin per request.
const STDIN_CHUNK_BYTES = 256 * 1024;

// Distinct from the exit codes bash and coreutils use for their own errors.
const NOT_FOUND_EXIT_CODE = 3;
const WRONG_TYPE_EXIT_CODE = 4;
const TOO_LARGE_EXIT_CODE = 5;

// The path scripts follow `@ai-sdk/sandbox-vercel`'s (Apache-2.0) and run in
// bash 3.2, which macOS ships. Paths arrive as `$1` and are never interpolated.
// `[ -e ]` is false both for missing paths and for paths that cannot be
// resolved, so open the path to tell them apart.
const EXIT_MISSING_FUNCTION = `
exit_missing() {
  error=$(LC_ALL=C; : 2>&1 < "$1")
  case $error in
    *": No such file or directory" | *": Not a directory") exit ${NOT_FOUND_EXIT_CODE} ;;
  esac
  echo "\${error:-Cannot access $1}" >&2
  exit 1
}
file_size() { stat -L -c %s -- "$1" 2>/dev/null || stat -L -f %z -- "$1"; }
`;

const STAT_SCRIPT = `${EXIT_MISSING_FUNCTION}
[ -e "$1" ] || exit_missing "$1"
if [ -f "$1" ]; then type=file; elif [ -d "$1" ]; then type=directory; else type=other; fi
size=$(file_size "$1") || exit 1
printf '%s %s' "$type" "$size"
`;

const LIST_DIRECTORY_SCRIPT = `${EXIT_MISSING_FUNCTION}
if [ ! -d "$1" ]; then
  [ -e "$1" ] || exit_missing "$1"
  echo "Not a directory" >&2
  exit ${WRONG_TYPE_EXIT_CODE}
fi
case $1 in /*) dir=$1 ;; *) dir=./$1 ;; esac
cd -P -- "$dir" || exit 1
[ -r . ] || { echo "Permission denied" >&2; exit 1; }
shopt -s dotglob nullglob
for name in *; do
  if [ -L "$name" ]; then type=symlink
  elif [ -f "$name" ]; then type=file
  elif [ -d "$name" ]; then type=directory
  else type=other
  fi
  printf '%s %s\\0' "$type" "$name"
done
`;

const DELETE_FILE_SCRIPT = `${EXIT_MISSING_FUNCTION}
if [ -d "$1" ] && [ ! -L "$1" ]; then
  echo "Is a directory" >&2
  exit ${WRONG_TYPE_EXIT_CODE}
fi
[ -e "$1" ] || [ -L "$1" ] || exit_missing "$1"
rm -f -- "$1"
`;

// Prints the base64 content when it fits in `exec`'s output.
const READ_SCRIPT = `${EXIT_MISSING_FUNCTION}
[ -e "$1" ] || exit_missing "$1"
[ -d "$1" ] && { echo "Is a directory" >&2; exit ${WRONG_TYPE_EXIT_CODE}; }
size=$(file_size "$1") || exit 1
[ "$size" -gt ${INLINE_READ_LIMIT} ] && exit ${TOO_LARGE_EXIT_CODE}
base64 < "$1"
`;

// `$2` is a presigned PUT URL.
const UPLOAD_SCRIPT = `curl -fsS --retry 3 --upload-file "$1" -- "$2"`;

const PREPARE_WRITE_SCRIPT = `
[ -d "$1" ] && { echo "Is a directory" >&2; exit ${WRONG_TYPE_EXIT_CODE}; }
dir=$(dirname -- "$1") && mkdir -p -- "$dir" || exit 1
`;

// `$2` is the base64 content.
const WRITE_INLINE_SCRIPT = `${PREPARE_WRITE_SCRIPT}
printf '%s' "$2" | base64 -d > "$1"
`;

// `$2` is a presigned GET URL.
const WRITE_DOWNLOAD_SCRIPT = `${PREPARE_WRITE_SCRIPT}
curl -fsSL --retry 3 -o "$1" -- "$2"
`;

/**
 * `Experimental_SandboxSession` backed by a Tuist sandbox: the tool-safe
 * surface (file I/O, exec, spawn) that
 * `TuistNetworkSandboxSession.restricted()` returns. The network sandbox
 * session owns the lifetime of the sandbox.
 *
 * Commands (`run`, `spawn`) are detached sandbox commands with streamed logs,
 * so they can run for hours, take environment variables and stdin, and be
 * cancelled. File methods run short scripts through the sandbox's `exec`
 * endpoint, since the API has no file endpoints, and move files over 64 KiB
 * (writes) or 512 KiB (reads) through presigned object-storage URLs.
 */
export class TuistSandboxSession implements SandboxSession {
  constructor(protected readonly handle: TuistSandboxHandle) {}

  get description(): string {
    const { sandbox, workingDirectory, system } = this.handle;
    const lines =
      sandbox.platform === 'darwin'
        ? [
            `Tuist macOS sandbox (id: ${sandbox.id}): a macOS virtual machine on Apple silicon (${system}) with Xcode, the iOS Simulator runtimes, xcodebuild, xcrun simctl, Homebrew, git and curl.`,
            `Commands run with bash as the user "runner"; the working directory is ${workingDirectory}.`,
          ]
        : [
            `Tuist Linux sandbox (id: ${sandbox.id}): an Ubuntu virtual machine (${system}) with git, curl, python3 and node.`,
            `Commands run with bash as root; the working directory is ${workingDirectory}.`,
          ];
    lines.push(
      'The sandbox has outbound network access. Filesystem changes persist for the lifetime of the sandbox, including across pauses.',
    );
    return lines.join('\n');
  }

  async run({
    maxOutputLength,
    abortSignal,
    ...options
  }: RunOptions): Promise<{
    exitCode: number;
    stdout: string;
    stderr: string;
    stdoutLength?: number;
    stderrLength?: number;
  }> {
    const process = await this.spawn({ ...options, abortSignal });
    const capture = () =>
      createTextOutputCapture({
        maxLength: maxOutputLength ?? Number.MAX_SAFE_INTEGER,
      });
    const stdout = capture();
    const stderr = capture();
    const [{ exitCode }] = await Promise.all([
      process.wait(),
      drainText(process.stdout, stdout),
      drainText(process.stderr, stderr),
    ]);
    return {
      exitCode,
      stdout: stdout.text,
      stderr: stderr.text,
      ...(maxOutputLength !== undefined
        ? { stdoutLength: stdout.length, stderrLength: stderr.length }
        : {}),
    };
  }

  spawn(options: SpawnOptionsWithStdin): Promise<WritableSandboxProcess>;
  spawn(options: SpawnOptionsWithoutStdin): Promise<SandboxProcess>;
  spawn(options: SpawnOptions): Promise<SandboxProcess | WritableSandboxProcess>;
  async spawn({
    command,
    workingDirectory,
    env,
    abortSignal,
    stdin,
  }: SpawnOptions): Promise<SandboxProcess | WritableSandboxProcess> {
    abortSignal?.throwIfAborted();
    const { client, sandbox } = this.handle;
    // A client-chosen id makes a retried start answer the first command.
    const started = await client.request<TuistSandboxCommandRecord>(
      'POST',
      `/${sandbox.id}/commands`,
      {
        body: {
          id: randomUUID(),
          command,
          timeout_ms: COMMAND_TIMEOUT_MS,
          ...(workingDirectory !== undefined
            ? { cwd: this.resolvePath(workingDirectory) }
            : {}),
          ...(env !== undefined ? { env } : {}),
          ...(stdin === true ? { stdin: true } : {}),
        },
        abortSignal,
      },
    );
    const process = createSandboxProcess({
      client,
      sandboxId: sandbox.id,
      commandId: started.id,
      abortSignal,
    });
    return stdin === true
      ? {
          ...process,
          stdin: createStdinStream({
            client,
            sandboxId: sandbox.id,
            commandId: started.id,
          }),
        }
      : process;
  }

  async readFile({
    path,
    abortSignal,
  }: ReadFileOptions): Promise<ReadableStream<Uint8Array> | null> {
    const bytes = await this.readBinaryFile({ path, abortSignal });
    if (bytes == null) return null;
    return new ReadableStream<Uint8Array>({
      start(controller) {
        controller.enqueue(bytes);
        controller.close();
      },
    });
  }

  async readBinaryFile({
    path,
    abortSignal,
  }: ReadBinaryFileOptions): Promise<Uint8Array | null> {
    const { exitCode, stdout, stderr } = await this.exec({
      script: READ_SCRIPT,
      args: [path],
      abortSignal,
    });
    if (exitCode === NOT_FOUND_EXIT_CODE) return null;
    if (exitCode === WRONG_TYPE_EXIT_CODE) {
      throw new Error(`Cannot read ${path}: it is a directory.`);
    }
    if (exitCode === TOO_LARGE_EXIT_CODE) {
      return this.readThroughStorage(path, abortSignal);
    }
    if (exitCode !== 0) {
      throw new Error(`Failed to read ${path}: ${stderr.trim()}`);
    }
    const bytes = Buffer.from(stdout, 'base64');
    return new Uint8Array(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  }

  async readTextFile({
    path,
    encoding = 'utf-8',
    startLine,
    endLine,
    abortSignal,
  }: ReadTextFileOptions): Promise<string | null> {
    const bytes = await this.readBinaryFile({ path, abortSignal });
    if (bytes == null) return null;
    const text = Buffer.from(bytes).toString(encoding as BufferEncoding);
    return extractLines({ text, startLine, endLine });
  }

  async writeFile({ path, content, abortSignal }: WriteFileOptions): Promise<void> {
    const bytes = new Uint8Array(await new Response(content).arrayBuffer());
    await this.writeBinaryFile({ path, content: bytes, abortSignal });
  }

  async writeBinaryFile({
    path,
    content,
    abortSignal,
  }: WriteBinaryFileOptions): Promise<void> {
    let result;
    if (content.byteLength <= INLINE_WRITE_LIMIT) {
      result = await this.exec({
        script: WRITE_INLINE_SCRIPT,
        args: [path, Buffer.from(content).toString('base64')],
        abortSignal,
      });
    } else {
      const upload = await this.createUpload(abortSignal);
      const response = await fetch(upload.upload_url, {
        method: 'PUT',
        body: content,
        ...(abortSignal ? { signal: abortSignal } : {}),
      });
      if (!response.ok) {
        throw new Error(
          `Failed to upload ${path} for the sandbox: ${response.status} ${await response.text()}`,
        );
      }
      result = await this.exec({
        script: WRITE_DOWNLOAD_SCRIPT,
        args: [path, upload.download_url],
        abortSignal,
      });
    }
    if (result.exitCode === WRONG_TYPE_EXIT_CODE) {
      throw new Error(`Cannot write ${path}: it is a directory.`);
    }
    if (result.exitCode !== 0) {
      throw new Error(`Failed to write ${path}: ${result.stderr.trim()}`);
    }
  }

  async writeTextFile({
    path,
    content,
    encoding = 'utf-8',
    abortSignal,
  }: WriteTextFileOptions): Promise<void> {
    const buffer = Buffer.from(content, encoding as BufferEncoding);
    await this.writeBinaryFile({
      path,
      content: new Uint8Array(buffer.buffer, buffer.byteOffset, buffer.byteLength),
      abortSignal,
    });
  }

  async stat({ path, abortSignal }: StatOptions): Promise<SandboxFileStat | null> {
    const { exitCode, stdout, stderr } = await this.exec({
      script: STAT_SCRIPT,
      args: [path],
      abortSignal,
    });
    if (exitCode === NOT_FOUND_EXIT_CODE) return null;
    if (exitCode !== 0) {
      throw new Error(`Failed to stat ${path}: ${stderr.trim()}`);
    }
    const [type, size] = stdout.split(' ');
    return { type: type as SandboxFileStat['type'], size: Number(size) };
  }

  async listDirectory({
    path,
    abortSignal,
  }: ListDirectoryOptions): Promise<Array<SandboxDirectoryEntry> | null> {
    const { exitCode, stdout, stderr } = await this.exec({
      script: LIST_DIRECTORY_SCRIPT,
      args: [path],
      abortSignal,
    });
    if (exitCode === NOT_FOUND_EXIT_CODE) return null;
    if (exitCode !== 0) {
      throw new Error(`Failed to list ${path}: ${stderr.trim()}`);
    }
    return stdout
      .split('\0')
      .filter(record => record !== '')
      .map(record => {
        const separator = record.indexOf(' ');
        return {
          name: record.slice(separator + 1),
          type: record.slice(0, separator) as SandboxDirectoryEntry['type'],
        };
      });
  }

  async deleteFile({ path, abortSignal }: DeleteFileOptions): Promise<boolean> {
    const { exitCode, stderr } = await this.exec({
      script: DELETE_FILE_SCRIPT,
      args: [path],
      abortSignal,
    });
    if (exitCode === NOT_FOUND_EXIT_CODE) return false;
    if (exitCode === WRONG_TYPE_EXIT_CODE) {
      throw new Error(`Cannot delete ${path}: it is a directory.`);
    }
    if (exitCode !== 0) {
      throw new Error(`Failed to delete ${path}: ${stderr.trim()}`);
    }
    return true;
  }

  /** Absolute paths as is; relative ones against the working directory. */
  protected resolvePath(path: string): string {
    if (path.startsWith('/')) return path;
    const base = this.handle.workingDirectory;
    return base === '/' ? `/${path}` : `${base}/${path}`;
  }

  /**
   * Runs a short script with `exec`, which starts in the working directory, so
   * relative paths resolve the same way as in commands.
   */
  private async exec({
    script,
    args,
    abortSignal,
  }: {
    script: string;
    args: string[];
    abortSignal?: AbortSignal;
  }): Promise<{ exitCode: number; stdout: string; stderr: string }> {
    abortSignal?.throwIfAborted();
    const { client, sandbox } = this.handle;
    const result = await client.request<{
      exit_code: number | null;
      stdout: string;
      stderr: string;
    }>('POST', `/${sandbox.id}/exec`, {
      body: { command: `set -- ${args.map(shellQuote).join(' ')}\n${script}` },
      abortSignal,
    });
    return {
      exitCode: result.exit_code ?? -1,
      stdout: result.stdout,
      stderr: result.stderr,
    };
  }

  private createUpload(abortSignal: AbortSignal | undefined) {
    const { client, sandbox } = this.handle;
    return client.request<{ upload_url: string; download_url: string }>(
      'POST',
      `/${sandbox.id}/uploads`,
      { abortSignal },
    );
  }

  private async readThroughStorage(
    path: string,
    abortSignal: AbortSignal | undefined,
  ): Promise<Uint8Array> {
    const upload = await this.createUpload(abortSignal);
    const { exitCode, stderr } = await this.exec({
      script: UPLOAD_SCRIPT,
      args: [path, upload.upload_url],
      abortSignal,
    });
    if (exitCode !== 0) {
      throw new Error(`Failed to read ${path}: ${stderr.trim()}`);
    }
    const response = await fetch(upload.download_url, {
      ...(abortSignal ? { signal: abortSignal } : {}),
    });
    if (!response.ok) {
      throw new Error(`Failed to download ${path}: ${response.status}`);
    }
    return new Uint8Array(await response.arrayBuffer());
  }
}

function shellQuote(value: string): string {
  return `'${value.replace(/'/g, `'\\''`)}'`;
}

async function drainText(
  stream: ReadableStream<Uint8Array>,
  capture: { append(chunk: string): void },
): Promise<void> {
  const decoder = new TextDecoder();
  for await (const chunk of stream) {
    capture.append(decoder.decode(chunk, { stream: true }));
  }
  capture.append(decoder.decode());
}

/**
 * Exit codes for commands that end without one, as a shell would report them.
 */
function exitCodeOf(line: {
  status: TuistSandboxCommandRecord['status'];
  exit_code: number | null;
}): number {
  if (line.exit_code != null) return line.exit_code;
  switch (line.status) {
    case 'timed_out':
      return 124;
    case 'cancelled':
      return 143;
    default:
      throw new Error(
        `The sandbox command ended without an exit code (${line.status}), for example because the sandbox restarted.`,
      );
  }
}

function createSandboxProcess({
  client,
  sandboxId,
  commandId,
  abortSignal,
}: {
  client: TuistSandboxClient;
  sandboxId: string;
  commandId: string;
  abortSignal?: AbortSignal;
}): SandboxProcess {
  const encoder = new TextEncoder();
  const controllers: {
    stdout?: ReadableStreamDefaultController<Uint8Array>;
    stderr?: ReadableStreamDefaultController<Uint8Array>;
  } = {};
  const stdout = new ReadableStream<Uint8Array>({
    start(controller) {
      controllers.stdout = controller;
    },
  });
  const stderr = new ReadableStream<Uint8Array>({
    start(controller) {
      controllers.stderr = controller;
    },
  });

  let killed: Promise<void> | undefined;
  const kill = () =>
    (killed ??= client
      .request<void>('POST', `/${sandboxId}/commands/${commandId}/cancel`)
      .then(() => {}));

  // The log stream stops when the command is aborted; the command itself is
  // cancelled with a fresh request, since the caller's signal already fired.
  const reads = new AbortController();
  const onAbort = () => {
    reads.abort(abortSignal?.reason);
    void kill().catch(() => {});
  };
  if (abortSignal?.aborted) onAbort();
  else abortSignal?.addEventListener('abort', onAbort, { once: true });

  const exited = (async () => {
    try {
      for await (const line of client.logs(sandboxId, commandId, {
        abortSignal: reads.signal,
      })) {
        if (line.type === 'exit') {
          controllers.stdout?.close();
          controllers.stderr?.close();
          return exitCodeOf(line);
        }
        if (line.type === 'stdout' || line.type === 'stderr') {
          controllers[line.type]?.enqueue(encoder.encode(line.data));
        }
      }
      throw new Error('The sandbox command log stream ended without an exit.');
    } catch (error) {
      const reason = abortSignal?.aborted ? abortSignal.reason : error;
      controllers.stdout?.error(reason);
      controllers.stderr?.error(reason);
      throw reason;
    } finally {
      abortSignal?.removeEventListener('abort', onAbort);
    }
  })();
  // `wait()` reports failures; keep an unawaited process from crashing Node.
  exited.catch(() => {});

  return {
    stdout,
    stderr,
    async wait() {
      return { exitCode: await exited };
    },
    async kill() {
      await kill();
    },
  };
}

function createStdinStream({
  client,
  sandboxId,
  commandId,
}: {
  client: TuistSandboxClient;
  sandboxId: string;
  commandId: string;
}): WritableStream<Uint8Array> {
  // The offset makes a retried write append once.
  let offset = 0;
  const send = async (body: { data?: string; close?: boolean }) => {
    await client.request('POST', `/${sandboxId}/commands/${commandId}/stdin`, {
      body: { ...body, offset },
    });
  };
  return new WritableStream<Uint8Array>({
    async write(chunk) {
      for (let start = 0; start < chunk.byteLength; start += STDIN_CHUNK_BYTES) {
        const part = chunk.subarray(start, start + STDIN_CHUNK_BYTES);
        await send({ data: Buffer.from(part).toString('base64') });
        offset += part.byteLength;
      }
    },
    async close() {
      await send({ close: true });
    },
    async abort() {
      await send({ close: true }).catch(() => {});
    },
  });
}
