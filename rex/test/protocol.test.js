import assert from 'node:assert/strict';
import { test } from 'node:test';
import { kittyImage, listeningPort, mjpegFrames, parseInput, usKey } from '../src/protocol.js';

const part = bytes => Buffer.concat([
  Buffer.from(`--frame\r\nContent-Type: image/jpeg\r\nContent-Length: ${bytes.length}\r\n\r\n`),
  bytes,
  Buffer.from('\r\n'),
]);

test('mjpegFrames splits frames across arbitrary chunk boundaries', async () => {
  // A frame containing CRLFCRLF must not be cut at it: only Content-Length decides.
  const a = Buffer.from('ab\r\n\r\ncd');
  const b = Buffer.from('xyz');
  const stream = Buffer.concat([part(a), part(b)]);
  async function* chunks() { for (let i = 0; i < stream.length; i += 5) yield stream.subarray(i, i + 5); }
  const frames = [];
  for await (const frame of mjpegFrames(chunks())) frames.push(Buffer.from(frame).toString());
  assert.deepEqual(frames, ['ab\r\n\r\ncd', 'xyz']);
});

test('kittyImage chunks at 4096 and only the first chunk carries the keys', () => {
  const png = 'A'.repeat(4096 + 10);
  const out = kittyImage(9, png, 30, 40);
  const parts = out.split('\x1b\\').filter(Boolean);
  assert.equal(parts.length, 2);
  assert.match(parts[0], /^\x1b_Ga=T,f=100,i=9,p=1,q=2,C=1,c=30,r=40,m=1;A{4096}$/);
  assert.equal(parts[1], `\x1b_Gm=0;${'A'.repeat(10)}`);
});

test('parseInput reads SGR mouse press, drag, release, the cell size and keys, and keeps a partial tail', () => {
  const { events, rest } = parseInput('\x1b[<0;10;5M\x1b[<32;11;6M\x1b[<0;11;6m\x1b[6;18;9tqI\x1b[A\x1b[<0;1');
  assert.deepEqual(events, [
    { type: 'mouse', button: 0, motion: false, wheel: false, release: false, col: 9, row: 4 },
    { type: 'mouse', button: 0, motion: true, wheel: false, release: false, col: 10, row: 5 },
    { type: 'mouse', button: 0, motion: false, wheel: false, release: true, col: 10, row: 5 },
    { type: 'cell', height: 18, width: 9 },
    { type: 'key', name: 'char', char: 'q' },
    { type: 'key', name: 'char', char: 'I' },
    { type: 'key', name: 'up' },
  ]);
  assert.equal(rest, '\x1b[<0;1');
});

test('usKey maps shifted and unshifted characters to HID usages', () => {
  assert.deepEqual(usKey('a'), { usage: 4, shift: false });
  assert.deepEqual(usKey('Z'), { usage: 29, shift: true });
  assert.deepEqual(usKey('1'), { usage: 30, shift: false });
  assert.deepEqual(usKey('!'), { usage: 30, shift: true });
  assert.deepEqual(usKey('?'), { usage: 56, shift: true });
  assert.equal(usKey('é'), undefined);
});

test('listeningPort waits for the whole port number', () => {
  assert.equal(listeningPort('Local: http://localhost:32'), undefined);
  assert.equal(listeningPort('Local:   http://localhost:3201\n'), 3201);
});

test('parseInput never waits forever: replies with intermediate bytes and malformed CSIs still let q through', () => {
  const names = text => parseInput(text).events.map(e => e.char ?? e.name);
  assert.deepEqual(names('\x1b[1$yq'), ['unknown', 'q']);
  assert.deepEqual(names('\x1b[\x01q'), ['q']);
  assert.deepEqual(names('\x1bOAq'), ['up', 'q']);
  assert.deepEqual(names('\x1bx'), ['escape', 'x']);
  // An ESC at the end may be the start of a sequence split across reads.
  assert.deepEqual(parseInput('q\x1b'), { events: [{ type: 'key', name: 'char', char: 'q' }], rest: '\x1b' });
  assert.deepEqual(parseInput('\x1b[1;2').rest, '\x1b[1;2');
});
