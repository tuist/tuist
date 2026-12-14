import { expect, test } from 'vitest';
import { applyChunks, parsePatch } from '../src/patch.js';
import { globToRegExp, replace } from '../src/tools.js';

test('a patch adds, deletes, moves and updates files', () => {
  const hunks = parsePatch([
    '*** Begin Patch',
    '*** Add File: new.txt',
    '+one',
    '+two',
    '*** Delete File: old.txt',
    '*** Update File: src/app.py',
    '*** Move to: src/main.py',
    '@@ def greet():',
    '-    print("Hi")',
    '+    print("Hello")',
    '*** End Patch',
  ].join('\n'));
  expect(hunks).toEqual([
    { type: 'add', path: 'new.txt', contents: 'one\ntwo\n' },
    { type: 'delete', path: 'old.txt' },
    { type: 'update', path: 'src/app.py', movePath: 'src/main.py', chunks: [
      { context: 'def greet():', old: ['    print("Hi")'], new: ['    print("Hello")'], endOfFile: false },
    ] },
  ]);
});

test('chunks apply after their context line, in order, keeping CRLF', () => {
  // The first `x = 1` comes before the context line, so a search from the top would change the wrong one.
  const file = 'x = 1\ndef b():\n    x = 1\n    return x\n'.replaceAll('\n', '\r\n');
  const [hunk] = parsePatch('*** Begin Patch\n*** Update File: a.py\n@@ def b():\n-    x = 1\n+    x = 2\n     return x\n*** End Patch');
  if (hunk.type !== 'update') throw new Error('expected an update');
  expect(applyChunks(file, hunk.chunks, 'a.py')).toBe('x = 1\r\ndef b():\r\n    x = 2\r\n    return x\r\n');
});

test('a chunk that does not match fails instead of writing', () => {
  const [hunk] = parsePatch('*** Begin Patch\n*** Update File: a.txt\n-missing\n+new\n*** End Patch');
  if (hunk.type !== 'update') throw new Error('expected an update');
  expect(() => applyChunks('present\n', hunk.chunks, 'a.txt')).toThrow(/Could not find/);
});

test('globs match as ripgrep reads them', () => {
  const matches = (glob: string, path: string) => new RegExp(globToRegExp(glob)).test(path);
  // Without a slash, a pattern matches a file name at any depth.
  expect(matches('*.ts', 'src/deep/a.ts')).toBe(true);
  expect(matches('*.ts', 'a.tsx')).toBe(false);
  // With one, it is anchored at the root, and * stays within a directory.
  expect(matches('src/*.ts', 'src/a.ts')).toBe(true);
  expect(matches('src/*.ts', 'src/deep/a.ts')).toBe(false);
  expect(matches('src/**/*.ts', 'src/a.ts')).toBe(true);
  expect(matches('src/**/*.ts', 'src/x/y/a.ts')).toBe(true);
  expect(matches('*.{ts,tsx}', 'a.tsx')).toBe(true);
  expect(matches('*.{ts,tsx}', 'a.js')).toBe(false);
  expect(matches('file.[ch]', 'file.c')).toBe(true);
  expect(matches('a+b.txt', 'a+b.txt')).toBe(true);
  expect(matches('a+b.txt', 'aab.txt')).toBe(false);
});

test('edits refuse ambiguous text and follow CRLF files', () => {
  expect(() => replace('a a', 'a', 'b', false)).toThrow(/matches 2 places/);
  expect(replace('a a', 'a', 'b', true)).toBe('b b');
  expect(replace('one\r\ntwo\r\n', 'one\ntwo', 'uno\ndos', false)).toBe('uno\r\ndos\r\n');
  // `$&` in the new text is literal, not a replacement pattern.
  expect(replace('price', 'price', '$&5', false)).toBe('$&5');
});
