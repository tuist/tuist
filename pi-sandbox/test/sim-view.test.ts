import { expect, test } from 'vitest';
import { mjpegFrames, parseSimArgs, usKey } from '../src/sim-view.js';

test('maps typed characters to US keyboard HID usages', () => {
  // Shifted and unshifted symbols share a key, so a misaligned table sends the wrong one.
  expect(usKey('a')).toEqual({ usage: 4, shift: false });
  expect(usKey('Z')).toEqual({ usage: 29, shift: true });
  expect(usKey('0')).toEqual({ usage: 39, shift: false });
  expect(usKey(')')).toEqual({ usage: 39, shift: true });
  expect(usKey('/')).toEqual({ usage: 56, shift: false });
  expect(usKey('?')).toEqual({ usage: 56, shift: true });
  expect(usKey('`')).toEqual({ usage: 53, shift: false });
  expect(usKey('~')).toEqual({ usage: 53, shift: true });
  expect(usKey('"')).toEqual({ usage: 52, shift: true });
  expect(usKey('é')).toBeUndefined();
});

test('parses a device name and frame cap from /sim', () => {
  expect(parseSimArgs('')).toEqual([undefined, undefined]);
  expect(parseSimArgs('iPhone 17 Pro --fps 60')).toEqual(['iPhone 17 Pro', 60]);
  expect(parseSimArgs('--fps=5 iPad Air')).toEqual(['iPad Air', 5]);
  expect(() => parseSimArgs('--fps 0')).toThrow('above 0');
  expect(() => parseSimArgs('--fps fast')).toThrow('above 0');
});

test('splits serve-sim\'s MJPEG stream into frames across chunk boundaries', async () => {
  // The second JPEG contains CRLFCRLF, which must not be taken for the end of a part's headers.
  const jpegs = [Buffer.from([0xff, 0xd8, 1, 2, 3, 0xff, 0xd9]), Buffer.from([0xff, 0xd8, 13, 10, 13, 10, 0xff, 0xd9])];
  const stream = Buffer.concat(jpegs.map(jpeg => Buffer.concat([
    Buffer.from(`--frame\r\nContent-Type: image/jpeg\r\nContent-Length: ${jpeg.length}\r\n\r\n`),
    jpeg,
    Buffer.from('\r\n'),
  ])));
  // One byte at a time, so every header, body and separator is split.
  const chunks = (async function* () {
    for (const byte of stream) yield new Uint8Array([byte]);
  })();
  const frames: Buffer[] = [];
  for await (const frame of mjpegFrames(chunks)) frames.push(Buffer.from(frame));
  expect(frames).toEqual(jpegs);
});
