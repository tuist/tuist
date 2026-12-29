import { posix } from 'node:path';
import { applyChunks, parsePatch } from './patch.js';
import { quote, type Sandbox } from './sandboxes.js';

/** What a tool call gets from OpenCode, whichever plugin API it came through. */
export type Call = {
  sessionID: string;
  signal: AbortSignal;
  /** Updates the call's title and live metadata, such as a command's output so far. */
  progress(title: string, metadata?: Record<string, unknown>): void;
};

export type Result = {
  title: string;
  output: string;
  metadata?: Record<string, unknown>;
  images?: { mime: string; data: string }[];
};

const MAX_LINES = 2000;
const MAX_LINE_LENGTH = 2000;
// About what OpenCode keeps of a command's output before it truncates.
const MAX_OUTPUT = 50_000;
const DEFAULT_TIMEOUT_MS = 120_000;
const IMAGE_TYPES: Record<string, string> = { png: 'image/png', jpg: 'image/jpeg', jpeg: 'image/jpeg', gif: 'image/gif', webp: 'image/webp' };

export async function read(sandbox: Sandbox, { path, offset, limit }: { path: string; offset?: number; limit?: number }, call: Call): Promise<Result> {
  const file = sandbox.resolve(path);
  const { session } = sandbox;
  const info = await session.stat({ path: file, abortSignal: call.signal });
  if (!info) throw new Error(`File not found: ${file}`);
  const start = Math.max(offset ?? 1, 1);
  const count = Math.min(limit || MAX_LINES, MAX_LINES);
  if (info.type === 'directory') {
    const entries = (await session.listDirectory({ path: file, abortSignal: call.signal })) ?? [];
    const names = entries.map(({ name, type }) => type === 'directory' ? `${name}/` : name).sort();
    const shown = names.slice(start - 1, start - 1 + count);
    const more = start - 1 + shown.length < names.length ? `\n\n(${names.length} entries; use offset ${start + shown.length} to see more)` : '';
    return { title: file, output: `${file}/\n${shown.join('\n')}${more}`, metadata: { count: names.length } };
  }
  const mime = IMAGE_TYPES[posix.extname(file).slice(1).toLowerCase()];
  const bytes = await session.readBinaryFile({ path: file, abortSignal: call.signal });
  if (!bytes) throw new Error(`File not found: ${file}`);
  if (mime) {
    return { title: file, output: `Image ${posix.basename(file)} (${bytes.byteLength} bytes)`, images: [{ mime, data: Buffer.from(bytes).toString('base64') }] };
  }
  if (bytes.subarray(0, 8192).includes(0)) throw new Error(`Cannot read binary file: ${file}`);
  const lines = Buffer.from(bytes).toString('utf8').split('\n');
  if (lines.at(-1) === '') lines.pop();
  if (start > lines.length && lines.length > 0) throw new Error(`Offset ${start} is past the end of ${file}, which has ${lines.length} lines.`);
  const shown = lines.slice(start - 1, start - 1 + count).map((line, index) => {
    const text = line.length > MAX_LINE_LENGTH ? `${line.slice(0, MAX_LINE_LENGTH)}… (line truncated)` : line;
    return `${start + index}: ${text}`;
  });
  const last = start - 1 + shown.length;
  const more = last < lines.length ? `\n\n(Showing lines ${start}-${last} of ${lines.length}. Use offset ${last + 1} to read more.)` : '';
  return { title: file, output: `${shown.join('\n')}${more}`, metadata: { lines: lines.length } };
}

export async function write(sandbox: Sandbox, { path, content }: { path: string; content: string }, call: Call): Promise<Result> {
  const file = sandbox.resolve(path);
  const exists = (await sandbox.session.stat({ path: file, abortSignal: call.signal })) !== null;
  await sandbox.session.writeTextFile({ path: file, content, abortSignal: call.signal });
  return { title: file, output: `Wrote ${file}.`, metadata: { filepath: file, exists } };
}

export async function edit(
  sandbox: Sandbox,
  { path, oldString, newString, replaceAll }: { path: string; oldString: string; newString: string; replaceAll?: boolean },
  call: Call,
): Promise<Result> {
  const file = sandbox.resolve(path);
  if (oldString === newString) throw new Error('oldString and newString are the same. Nothing to change.');
  const current = await sandbox.session.readTextFile({ path: file, abortSignal: call.signal });
  let updated: string;
  if (oldString === '') {
    // As OpenCode's edit does, an empty oldString writes the whole file.
    updated = newString;
  } else {
    if (current === null) throw new Error(`File not found: ${file}`);
    updated = replace(current, oldString, newString, replaceAll ?? false);
  }
  await sandbox.session.writeTextFile({ path: file, content: updated, abortSignal: call.signal });
  return { title: file, output: `Edited ${file}.`, metadata: { filepath: file } };
}

/** Replaces exact text, matching the file's CRLF line endings when the edit uses LF. */
export function replace(content: string, oldString: string, newString: string, all: boolean): string {
  let [from, to] = [oldString, newString];
  if (!content.includes(from) && content.includes('\r\n') && !from.includes('\r\n')) {
    [from, to] = [from.replaceAll('\n', '\r\n'), to.replaceAll('\n', '\r\n')];
  }
  const count = content.split(from).length - 1;
  if (count === 0) throw new Error('oldString was not found in the file. Read the file again and copy the text exactly, including whitespace.');
  if (count > 1 && !all) throw new Error(`oldString matches ${count} places. Add surrounding lines to make it unique, or set replaceAll to replace every one.`);
  return all ? content.replaceAll(from, () => to) : content.replace(from, () => to);
}

export async function patch(sandbox: Sandbox, { patchText }: { patchText: string }, call: Call): Promise<Result> {
  const hunks = parsePatch(patchText);
  const { session } = sandbox;
  const abortSignal = call.signal;
  // Compute every file first, so a hunk that does not apply leaves all files unchanged.
  const writes: { path: string; content: string }[] = [];
  const deletes: string[] = [];
  const summary: string[] = [];
  for (const hunk of hunks) {
    const file = sandbox.resolve(hunk.path);
    if (hunk.type === 'add') {
      writes.push({ path: file, content: hunk.contents });
      summary.push(`A ${file}`);
    } else if (hunk.type === 'delete') {
      if (!(await session.stat({ path: file, abortSignal }))) throw new Error(`Cannot delete ${file}: it does not exist.`);
      deletes.push(file);
      summary.push(`D ${file}`);
    } else {
      const current = await session.readTextFile({ path: file, abortSignal });
      if (current === null) throw new Error(`Cannot update ${file}: it does not exist.`);
      const content = applyChunks(current, hunk.chunks, file);
      const target = hunk.movePath ? sandbox.resolve(hunk.movePath) : file;
      writes.push({ path: target, content });
      if (target !== file) deletes.push(file);
      summary.push(target === file ? `M ${file}` : `M ${file} -> ${target}`);
    }
  }
  for (const { path, content } of writes) await session.writeTextFile({ path, content, abortSignal });
  for (const path of deletes) await session.deleteFile({ path, abortSignal });
  return { title: `${hunks.length} file${hunks.length === 1 ? '' : 's'}`, output: `Applied the patch:\n${summary.join('\n')}` };
}

// Lists files under $1 that git does not ignore (all files outside a repository), skipping .git and,
// unless $3 is 1, hidden paths. Prints the ones whose path relative to $1 matches the regex $2,
// newest first, at most $4.
const FIND_FILES = String.raw`
import os, re, subprocess, sys
root, pattern, hidden, limit = sys.argv[1], re.compile(sys.argv[2]), sys.argv[3] == '1', int(sys.argv[4])
def listed():
    try:
        out = subprocess.run(['git', '-C', root, 'ls-files', '-z', '-co', '--exclude-standard'], capture_output=True, check=True).stdout
        return [p for p in out.decode('utf-8', 'surrogateescape').split('\0') if p]
    except Exception:
        paths = []
        for directory, dirs, files in os.walk(root):
            dirs[:] = [d for d in dirs if d != '.git']
            rel = os.path.relpath(directory, root)
            paths.extend(f if rel == '.' else os.path.join(rel, f) for f in files)
        return paths
found = []
for path in listed():
    if not hidden and any(part.startswith('.') for part in path.split('/')):
        continue
    if pattern.search(path):
        try:
            found.append((os.path.getmtime(os.path.join(root, path)), path))
        except OSError:
            pass
found.sort(reverse=True)
print(len(found))
for _, path in found[:limit]:
    print(os.path.join(root, path))
`;

// Searches the files under $1 that git does not ignore (or the file $1) for the regex $2, in files
// whose relative path matches the regex $3. $4 is 'i' for a case-insensitive search. Prints
// `path\0line\0text` records for at most $5 matches, newest files first, after the match count.
const SEARCH_FILES = String.raw`
import os, re, subprocess, sys
root, pattern, include, flags, limit = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], int(sys.argv[5])
regex = re.compile(pattern, re.IGNORECASE if flags == 'i' else 0)
included = re.compile(include) if include else None
def listed():
    if os.path.isfile(root):
        return [(os.path.dirname(root), os.path.basename(root))]
    try:
        out = subprocess.run(['git', '-C', root, 'ls-files', '-z', '-co', '--exclude-standard'], capture_output=True, check=True).stdout
        paths = [p for p in out.decode('utf-8', 'surrogateescape').split('\0') if p]
    except Exception:
        paths = []
        for directory, dirs, files in os.walk(root):
            dirs[:] = [d for d in dirs if not d.startswith('.')]
            rel = os.path.relpath(directory, root)
            paths.extend(f if rel == '.' else os.path.join(rel, f) for f in files if not f.startswith('.'))
    return [(root, p) for p in paths]
files = []
for base, path in listed():
    if included and not included.search(path):
        continue
    full = os.path.join(base, path)
    try:
        files.append((os.path.getmtime(full), full))
    except OSError:
        pass
files.sort(reverse=True)
matches = []
total = 0
for _, full in files:
    try:
        with open(full, 'rb') as handle:
            data = handle.read()
    except OSError:
        continue
    if b'\0' in data[:8192]:
        continue
    for number, line in enumerate(data.decode('utf-8', 'replace').splitlines(), 1):
        if regex.search(line):
            total += 1
            if len(matches) < limit:
                matches.append('%s\0%d\0%s' % (full, number, line[:${MAX_LINE_LENGTH}]))
sys.stdout.write('%d\n' % total)
sys.stdout.write('\n'.join(matches))
`;

export async function glob(
  sandbox: Sandbox,
  { pattern, path, hidden, limit }: { pattern: string; path?: string; hidden?: boolean; limit?: number },
  call: Call,
): Promise<Result> {
  const root = sandbox.resolve(path ?? '.');
  const max = limit || 100;
  const lines = await python(sandbox, FIND_FILES, [root, globToRegExp(pattern), hidden ? '1' : '0', String(max)], call);
  const [total = '0', ...files] = lines.split('\n').filter(Boolean);
  if (!files.length) return { title: pattern, output: 'No files found', metadata: { count: 0 } };
  const more = Number(total) > files.length ? `\n\n(Showing ${files.length} of ${total} files, newest first. Use a more specific pattern or path.)` : '';
  return { title: pattern, output: `${files.join('\n')}${more}`, metadata: { count: Number(total) } };
}

export async function grep(
  sandbox: Sandbox,
  { pattern, path, include, literal, caseSensitive, limit }: {
    pattern: string; path?: string; include?: string; literal?: boolean; caseSensitive?: boolean; limit?: number;
  },
  call: Call,
): Promise<Result> {
  const root = sandbox.resolve(path ?? '.');
  const max = limit || 100;
  const regex = literal ? pattern.replace(/[.*+?^${}()|[\]\\]/g, '\\$&') : pattern;
  const output = await python(sandbox, SEARCH_FILES, [
    root, regex, include ? globToRegExp(include) : '', caseSensitive === false ? 'i' : '', String(max),
  ], call);
  const [total = '0', ...records] = output.split('\n');
  if (Number(total) === 0) return { title: pattern, output: 'No files found', metadata: { matches: 0 } };
  const lines = [`Found ${total} matches${Number(total) > records.length ? ` (showing the first ${records.length})` : ''}`];
  let previous: string | undefined;
  for (const record of records) {
    const [file, line, ...text] = record.split('\0');
    if (file !== previous) lines.push(`${previous === undefined ? '' : '\n'}${file}:`);
    previous = file;
    lines.push(`  Line ${line}: ${text.join('\0')}`);
  }
  return { title: pattern, output: lines.join('\n'), metadata: { matches: Number(total) } };
}

/**
 * A glob as a regular expression over paths relative to the search root, as ripgrep reads
 * `--glob`: a pattern without a slash matches a file name at any depth.
 */
export function globToRegExp(pattern: string): string {
  const source = pattern.replace(/^\.\//, '');
  const anchored = source.includes('/') ? source.replace(/^\//, '') : `**/${source}`;
  let regex = '';
  let braces = 0;
  for (let index = 0; index < anchored.length; index++) {
    const char = anchored[index];
    if (char === '*') {
      if (anchored[index + 1] === '*') {
        const slash = anchored[index + 2] === '/';
        regex += slash ? '(?:.*/)?' : '.*';
        index += slash ? 2 : 1;
      } else {
        regex += '[^/]*';
      }
    } else if (char === '?') {
      regex += '[^/]';
    } else if (char === '[') {
      const close = anchored.indexOf(']', index + 1);
      if (close === -1) {
        regex += '\\[';
      } else {
        const body = anchored.slice(index + 1, close).replace(/^!/, '^').replaceAll('\\', '\\\\');
        regex += `[${body}]`;
        index = close;
      }
    } else if (char === '{') {
      braces++;
      regex += '(?:';
    } else if (char === '}' && braces > 0) {
      braces--;
      regex += ')';
    } else if (char === ',' && braces > 0) {
      regex += '|';
    } else {
      regex += char.replace(/[.+^${}()|\\]/g, '\\$&');
    }
  }
  return `^${regex}$`;
}

async function python(sandbox: Sandbox, script: string, args: string[], call: Call): Promise<string> {
  const result = await sandbox.session.run({
    command: `python3 -c ${quote(script)} ${args.map(quote).join(' ')}`,
    abortSignal: call.signal,
  });
  if (result.exitCode !== 0) {
    const error = result.stderr.trim().split('\n').at(-1) ?? '';
    if (/re\.error|PatternError|error: /.test(error)) throw new Error(`Invalid pattern: ${error}`);
    throw new Error(`The search failed in the sandbox (exit ${result.exitCode}): ${result.stderr.trim()}`);
  }
  return result.stdout;
}

export async function shell(
  sandbox: Sandbox,
  { command, workdir, timeout, background }: { command: string; workdir?: string; timeout?: number; background?: boolean },
  call: Call,
): Promise<Result> {
  const cwd = sandbox.resolve(workdir ?? '.');
  const env = { OPENCODE_SESSION_ID: call.sessionID };
  if (background) {
    const log = `/tmp/opencode-${Date.now().toString(36)}.log`;
    const started = await sandbox.session.run({
      command: `nohup bash -c ${quote(command)} > ${quote(log)} 2>&1 < /dev/null & echo $!`,
      workingDirectory: cwd,
      env,
      abortSignal: call.signal,
    });
    if (started.exitCode !== 0) throw new Error(`Could not start the command: ${started.stderr.trim()}`);
    return {
      title: command,
      output: `Started in the background in the sandbox as process ${started.stdout.trim()}. Its output goes to ${log}; read that file to check on it.`,
    };
  }
  const limit = timeout && timeout > 0 ? timeout : DEFAULT_TIMEOUT_MS;
  const stop = new AbortController();
  const signal = AbortSignal.any([call.signal, stop.signal]);
  let timedOut = false;
  const timer = setTimeout(() => {
    timedOut = true;
    stop.abort(new Error('timeout'));
  }, limit);
  let output = '';
  let shown = 0;
  const update = () => {
    if (output.length === shown) return;
    shown = output.length;
    call.progress(command, { output: tail(output), description: command });
  };
  const ticker = setInterval(update, 500);
  let exitCode: number | undefined;
  try {
    const child = await sandbox.session.spawn({ command, workingDirectory: cwd, env, abortSignal: signal });
    const decoder = () => new TextDecoder();
    const drain = async (stream: ReadableStream<Uint8Array>) => {
      const text = decoder();
      for await (const chunk of stream) output += text.decode(chunk, { stream: true });
      output += text.decode();
    };
    const [{ exitCode: code }] = await Promise.all([child.wait(), drain(child.stdout), drain(child.stderr)]);
    exitCode = code;
  } catch (error) {
    if (call.signal.aborted) throw new Error('The command was aborted.');
    if (!timedOut) throw error;
  } finally {
    clearTimeout(timer);
    clearInterval(ticker);
  }
  let text = tail(output);
  if (timedOut) text += `\n\nThe command was stopped after ${limit} ms. Pass a longer timeout, or background: true for servers and long builds.`;
  else if (exitCode !== 0) text += `\n\nExit code: ${exitCode}`;
  return { title: command, output: text || '(no output)', metadata: { output: tail(output), exit: exitCode ?? null, description: command } };
}

function tail(output: string) {
  return output.length > MAX_OUTPUT
    ? `(The first ${output.length - MAX_OUTPUT} characters were cut.)\n${output.slice(-MAX_OUTPUT)}`
    : output;
}
