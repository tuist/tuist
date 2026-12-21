// The patch format of OpenCode's `patch` and `apply_patch` tools (Codex's): `*** Begin Patch`,
// then Add, Delete and Update file sections, then `*** End Patch`. Parsing and applying are pure,
// so the tools read and write the files in the sandbox.

export type Hunk =
  | { type: 'add'; path: string; contents: string }
  | { type: 'delete'; path: string }
  | { type: 'update'; path: string; movePath?: string; chunks: Chunk[] };

/** One `@@` section: the lines it removes and adds, after an optional context line. */
export type Chunk = { context?: string; old: string[]; new: string[]; endOfFile: boolean };

export function parsePatch(text: string): Hunk[] {
  const lines = text.trim().split('\n').map(line => line.replace(/\r$/, ''));
  const begin = lines.findIndex(line => line.trim() === '*** Begin Patch');
  const end = lines.findLastIndex(line => line.trim() === '*** End Patch');
  if (begin === -1) throw new Error("The first line of the patch must be '*** Begin Patch'.");
  if (end <= begin) throw new Error("The last line of the patch must be '*** End Patch'.");
  const hunks: Hunk[] = [];
  let index = begin + 1;
  const header = (line: string, prefix: string) => line.startsWith(prefix) ? line.slice(prefix.length).trim() : undefined;
  while (index < end) {
    const line = lines[index].trim();
    let path: string | undefined;
    if ((path = header(line, '*** Add File: ')) !== undefined) {
      const contents: string[] = [];
      index++;
      while (index < end && !lines[index].startsWith('*** ')) {
        if (!lines[index].startsWith('+')) throw new Error(`Invalid line ${index + 1} in Add File ${path}: every line must start with +.`);
        contents.push(lines[index].slice(1));
        index++;
      }
      hunks.push({ type: 'add', path, contents: contents.length ? `${contents.join('\n')}\n` : '' });
    } else if ((path = header(line, '*** Delete File: ')) !== undefined) {
      hunks.push({ type: 'delete', path });
      index++;
    } else if ((path = header(line, '*** Update File: ')) !== undefined) {
      index++;
      const movePath = index < end ? header(lines[index].trim(), '*** Move to: ') : undefined;
      if (movePath !== undefined) index++;
      const chunks: Chunk[] = [];
      let chunk: Chunk | undefined;
      while (index < end && !/^\*\*\* (Add|Delete|Update) File: /.test(lines[index].trim())) {
        const current = lines[index];
        if (current.trim() === '*** End of File') {
          if (chunk) chunk.endOfFile = true;
        } else if (current.startsWith('@@')) {
          const context = current.slice(2).trim();
          chunk = { ...(context ? { context } : {}), old: [], new: [], endOfFile: false };
          chunks.push(chunk);
        } else {
          if (!chunk) {
            chunk = { old: [], new: [], endOfFile: false };
            chunks.push(chunk);
          }
          const marker = current[0];
          const body = current.slice(1);
          if (marker === '+') chunk.new.push(body);
          else if (marker === '-') chunk.old.push(body);
          else if (marker === ' ' || current === '') {
            chunk.old.push(body);
            chunk.new.push(body);
          } else {
            throw new Error(`Invalid line ${index + 1} in Update File ${path}: '${current}'. Lines start with a space, - or +.`);
          }
        }
        index++;
      }
      if (!chunks.some(({ old, new: added }) => old.length || added.length) && movePath === undefined) {
        throw new Error(`Update File ${path} has no changes.`);
      }
      hunks.push({ type: 'update', path, ...(movePath ? { movePath } : {}), chunks });
    } else {
      throw new Error(`Invalid patch line ${index + 1}: '${line}'. Sections start with '*** Add File: ', '*** Delete File: ' or '*** Update File: '.`);
    }
  }
  if (!hunks.length) throw new Error('The patch has no file sections.');
  return hunks;
}

/** Applies an update section's chunks to a file's text, in order. */
export function applyChunks(text: string, chunks: Chunk[], path: string): string {
  const crlf = text.includes('\r\n');
  const lines = (crlf ? text.replaceAll('\r\n', '\n') : text).split('\n');
  // A trailing newline leaves an empty last element; keep it out of matching.
  const trailing = lines.at(-1) === '';
  if (trailing) lines.pop();
  let cursor = 0;
  for (const chunk of chunks) {
    if (chunk.context !== undefined) {
      const at = find(lines, [chunk.context], cursor, false);
      if (at === -1) throw new Error(`Could not find '${chunk.context}' in ${path}.`);
      cursor = at + 1;
    }
    if (!chunk.old.length) {
      // A pure insertion goes after the context line, or at the end of the file.
      const at = chunk.context === undefined ? lines.length : cursor;
      lines.splice(at, 0, ...chunk.new);
      cursor = at + chunk.new.length;
      continue;
    }
    let old = chunk.old;
    let added = chunk.new;
    let at = find(lines, old, cursor, chunk.endOfFile);
    // A chunk that ends with an empty context line often stands for the end of the file.
    if (at === -1 && old.at(-1) === '') {
      old = old.slice(0, -1);
      added = added.at(-1) === '' ? added.slice(0, -1) : added;
      at = find(lines, old, cursor, chunk.endOfFile);
    }
    if (at === -1) throw new Error(`Could not find the lines to change in ${path}:\n${chunk.old.join('\n')}`);
    lines.splice(at, old.length, ...added);
    cursor = at + added.length;
  }
  if (trailing) lines.push('');
  const result = lines.join('\n');
  return crlf ? result.replaceAll('\n', '\r\n') : result;
}

// Exact lines first, then ignoring trailing whitespace, then surrounding whitespace, as Codex does.
function find(lines: string[], target: string[], from: number, endOfFile: boolean): number {
  const normalizers = [(value: string) => value, (value: string) => value.trimEnd(), (value: string) => value.trim()];
  for (const normalize of normalizers) {
    const wanted = target.map(normalize);
    const start = endOfFile ? Math.max(lines.length - target.length, from) : from;
    for (let index = start; index + wanted.length <= lines.length; index++) {
      if (wanted.every((line, offset) => normalize(lines[index + offset]) === line)) return index;
    }
  }
  return -1;
}
