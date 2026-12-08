import type { ProviderStatus } from '@mastra/core/workspace';

import { TuistSandboxAPIError } from '../client.js';
import { FilesApiFilesystem } from '../vendor/files-api-filesystem.js';
import type {
  FilesApi,
  FilesApiEntry,
  FilesApiErrorKind,
  FilesCommandResult,
} from '../vendor/files-api-filesystem.js';
import type { TuistSandbox } from './index.js';

/** A file-level answer from the sandbox, which `errorKind` reports to the base class. */
class TuistFileError extends Error {
  constructor(
    readonly kind: FilesApiErrorKind,
    message: string,
  ) {
    super(message);
    this.name = 'TuistFileError';
  }
}

// Exit codes of the metadata script, distinct from Perl's own.
const NOT_FOUND = 3;
const WRONG_TYPE = 4;
// `exec` answers at most 1 MiB per stream; a larger listing is written to a
// file in the guest and read through the files endpoint.
const INLINE_LISTING_BYTES = 768 * 1024;

/**
 * Stat, list, mkdir, rename and remove in one Perl script: Perl ships on both
 * guest images (the server's command launcher needs it), and unlike shell it
 * stats on Linux and macOS alike. Paths arrive as arguments, never in the code.
 * Entries are what E2B's envd reports: `type` resolved through a symlink and
 * absent for a broken one, `size` and `mtime` the entry's own.
 */
const METADATA_SCRIPT = String.raw`
use strict; use warnings; use JSON::PP; use File::Path qw(make_path remove_tree); use File::Temp qw(tempfile); use File::Basename qw(dirname);
my ($op, $p, $arg) = @ARGV;
sub entry {
  my ($q) = @_;
  my @l = lstat($q) or return undef;
  my %e = (path => $q, name => ($q =~ m{([^/]*)/*$})[0], size => $l[7] + 0, mtime => $l[9] + 0);
  $e{target} = readlink($q) // '' if -l _;
  if (-d $q) { $e{type} = 'dir' } elsif (-e _) { $e{type} = 'file' }
  return \%e;
}
sub out {
  my $json = JSON::PP->new->utf8->canonical->encode($_[0]);
  if (length($json) <= ${INLINE_LISTING_BYTES}) { print $json; return }
  my ($fh, $file) = tempfile('tuist-listing-XXXXXX', TMPDIR => 1);
  print $fh $json; close $fh; print "FILE:$file";
}
if ($op eq 'info') { my $e = entry($p) or exit ${NOT_FOUND}; out($e) }
elsif ($op eq 'list') {
  lstat($p) or exit ${NOT_FOUND};
  -d $p or exit ${WRONG_TYPE};
  my @all; my $walk; $walk = sub {
    my ($dir, $depth) = @_;
    opendir(my $dh, $dir) or die "$dir: $!\n";
    for my $n (sort grep { $_ ne '.' && $_ ne '..' } readdir $dh) {
      my $q = $dir =~ m{/$} ? "$dir$n" : "$dir/$n";
      my $e = entry($q) or next;
      push @all, $e;
      $walk->($q, $depth - 1) if $depth > 1 && !-l $q && -d _;
    }
  };
  $walk->($p, $arg); out(\@all);
}
elsif ($op eq 'mkdir') {
  if (-d $p) { print 'exists'; exit 0 }
  exit ${WRONG_TYPE} if -e $p || -l $p;
  eval { make_path($p); 1 } or exit ${WRONG_TYPE};
}
elsif ($op eq 'rename') {
  lstat($p) or exit ${NOT_FOUND};
  make_path(dirname($arg));
  rename($p, $arg) or die "rename: $!\n";
}
elsif ($op eq 'remove') {
  if (-d $p && !-l $p) { remove_tree($p) } elsif (-e $p || -l $p) { unlink($p) or die "unlink: $!\n" }
}
`;

function shellQuote(value: string): string {
  return `'${value.replace(/'/g, `'\\''`)}'`;
}

interface RawEntry {
  path: string;
  name: string;
  size: number;
  mtime: number;
  type?: 'file' | 'dir';
  target?: string;
}

const toEntry = (raw: RawEntry): FilesApiEntry => ({
  name: raw.name,
  path: raw.path,
  size: raw.size,
  modifiedTime: new Date(raw.mtime * 1000),
  ...(raw.type ? { type: raw.type } : {}),
  ...(raw.target !== undefined ? { symlinkTarget: raw.target } : {}),
});

/**
 * The disk of a {@link TuistSandbox}. Reads and writes stream raw bytes through
 * the sandboxes API's file endpoints (`GET`/`PUT .../files`, up to 50 MiB a
 * write, any size a read), so no file content passes through a command.
 * Metadata calls run one short script each through `exec`. Each operation
 * starts the sandbox if needed and is retried once on a sandbox that was
 * deleted underneath it. Paths are absolute inside the sandbox; nothing is
 * confined to a root.
 */
export class TuistSandboxFilesystem extends FilesApiFilesystem {
  readonly id: string;
  readonly name = 'TuistSandboxFilesystem';
  readonly provider = 'tuist';
  status: ProviderStatus = 'ready';

  readonly #sandbox: TuistSandbox;

  constructor(sandbox: TuistSandbox) {
    super({ name: 'TuistSandboxFilesystem' });
    this.id = `${sandbox.id}-filesystem`;
    this.#sandbox = sandbox;
  }

  protected async runFiles<T>(_operation: string, fn: (files: FilesApi) => Promise<T>): Promise<T> {
    await this.#sandbox.ensureRunning();
    // Each call is retried on its own, so the calls before it are never replayed.
    const call = <R>(invoke: () => Promise<R>) => this.#sandbox.retryOnDead(invoke);
    return fn({
      read: path => call(() => this.#read(path)),
      write: (path, data) => call(() => this.#write(path, data)),
      list: (path, opts) =>
        call(async () => ((await this.#metadata('list', path, String(opts?.depth ?? 1))) as RawEntry[]).map(toEntry)),
      makeDir: path => call(async () => (await this.#metadata('mkdir', path)) !== 'exists'),
      rename: (oldPath, newPath) => call(async () => void (await this.#metadata('rename', oldPath, newPath))),
      remove: path => call(async () => void (await this.#metadata('remove', path))),
      getInfo: path => call(async () => toEntry((await this.#metadata('info', path)) as RawEntry)),
    });
  }

  protected runCommand(operation: string, script: string): Promise<FilesCommandResult> {
    if (!this.#sandbox.executeCommand) throw new Error(`${operation} needs TuistSandbox.executeCommand`);
    return this.#sandbox.executeCommand('sh', ['-c', script]);
  }

  protected errorKind(error: unknown): FilesApiErrorKind | undefined {
    return error instanceof TuistFileError ? error.kind : undefined;
  }

  async #read(path: string): Promise<Uint8Array> {
    const { client, sandboxId } = this.#sandbox;
    let response: Response;
    try {
      response = await client.send('GET', `/${sandboxId}/files?path=${encodeURIComponent(path)}`);
    } catch (error) {
      throw fileError(error, path);
    }
    const bytes = new Uint8Array(await response.arrayBuffer());
    const expected = Number(response.headers.get('x-tuist-file-size'));
    if (Number.isFinite(expected) && bytes.byteLength !== expected) {
      throw new Error(`Reading ${path} from the sandbox was cut off at ${bytes.byteLength} of ${expected} bytes.`);
    }
    return bytes;
  }

  async #write(path: string, data: string | ArrayBuffer): Promise<void> {
    const { client, sandboxId } = this.#sandbox;
    try {
      await client.send('PUT', `/${sandboxId}/files?path=${encodeURIComponent(path)}`, {
        body: typeof data === 'string' ? Buffer.from(data, 'utf-8') : new Uint8Array(data),
        contentType: 'application/octet-stream',
      });
    } catch (error) {
      throw fileError(error, path);
    }
  }

  async #metadata(op: string, path: string, arg?: string): Promise<unknown> {
    const { client, sandboxId } = this.#sandbox;
    const args = [op, path, ...(arg !== undefined ? [arg] : [])].map(shellQuote).join(' ');
    const result = await client.exec(sandboxId!, `perl -e ${shellQuote(METADATA_SCRIPT)} -- ${args}`);
    if (result.exit_code === NOT_FOUND) throw new TuistFileError('not-found', `No such file or directory: ${path}`);
    if (result.exit_code === WRONG_TYPE) throw new TuistFileError('invalid-argument', `Wrong file type: ${path}`);
    if (result.exit_code !== 0) throw new Error(`${op} ${path} failed in the sandbox: ${result.stderr.trim()}`);
    if (op !== 'info' && op !== 'list') return result.stdout;
    if (!result.stdout.startsWith('FILE:')) return JSON.parse(result.stdout);
    const file = result.stdout.slice('FILE:'.length);
    try {
      return JSON.parse(Buffer.from(await this.#read(file)).toString('utf-8'));
    } finally {
      await client.exec(sandboxId!, `rm -f -- ${shellQuote(file)}`).catch(() => {});
    }
  }
}

/** File endpoint answers as file-level errors; anything else, such as a deleted sandbox, as is. */
function fileError(error: unknown, path: string): unknown {
  if (!(error instanceof TuistSandboxAPIError)) return error;
  if (error.code === 'file_not_found') return new TuistFileError('not-found', `No such file: ${path}`);
  if (error.code === 'not_a_file') return new TuistFileError('invalid-argument', `Not a regular file: ${path}`);
  return error;
}
