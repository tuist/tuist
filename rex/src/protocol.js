// Pure pieces of the viewer, kept apart so they can be tested without a terminal or a sandbox.

/** serve-sim writes each part as `--frame`, Content-Type and Content-Length headers, the JPEG, then CRLF. */
export async function* mjpegFrames(body) {
  let buffer = Buffer.alloc(0);
  for await (const chunk of body) {
    buffer = buffer.length ? Buffer.concat([buffer, chunk]) : Buffer.from(chunk);
    while (true) {
      const end = buffer.indexOf('\r\n\r\n');
      if (end < 0) break;
      const length = /content-length:\s*(\d+)/i.exec(buffer.subarray(0, end).toString('latin1'));
      if (!length) throw new Error('A stream part had no Content-Length.');
      const start = end + 4;
      const stop = start + Number(length[1]);
      if (buffer.length < stop) break;
      yield new Uint8Array(buffer.subarray(start, stop));
      buffer = buffer.subarray(stop);
    }
  }
}

/** One Kitty graphics transmission that replaces image `id` and places it at the cursor over `cols` × `rows` cells. */
export function kittyImage(id, png, cols, rows) {
  const chunks = [];
  for (let i = 0; i < png.length; i += 4096) chunks.push(png.slice(i, i + 4096));
  if (!chunks.length) chunks.push('');
  return chunks.map((chunk, index) => {
    const more = index < chunks.length - 1 ? 1 : 0;
    // q=2 keeps the terminal from answering; C=1 leaves the cursor where it was.
    const keys = index === 0 ? `a=T,f=100,i=${id},p=1,q=2,C=1,c=${cols},r=${rows},m=${more}` : `m=${more}`;
    return `\x1b_G${keys};${chunk}\x1b\\`;
  }).join('');
}

export const deleteKittyImage = id => `\x1b_Ga=d,d=I,i=${id},q=2\x1b\\`;

/**
 * Splits terminal input into SGR mouse reports (`ESC [ < b ; x ; y M|m`), a cell-size reply to
 * `CSI 16 t` (`ESC [ 6 ; h ; w t`), and keys. Returns what it parsed and the unfinished tail; a
 * trailing lone ESC stays in the tail, and the caller treats it as Escape if nothing follows.
 */
const ARROWS = { A: 'up', B: 'down', C: 'right', D: 'left' };

export function parseInput(text) {
  const events = [];
  let i = 0;
  while (i < text.length) {
    if (text[i] === '\x1b' && text[i + 1] === '[') {
      const rest = text.slice(i);
      const mouse = /^\x1b\[<(\d+);(\d+);(\d+)([Mm])/.exec(rest);
      if (mouse) {
        const code = Number(mouse[1]);
        events.push({
          type: 'mouse',
          button: code & 3,
          motion: (code & 32) !== 0,
          wheel: (code & 64) !== 0,
          release: mouse[4] === 'm',
          col: Number(mouse[2]) - 1,
          row: Number(mouse[3]) - 1,
        });
        i += mouse[0].length;
        continue;
      }
      const cell = /^\x1b\[6;(\d+);(\d+)t/.exec(rest);
      if (cell) {
        events.push({ type: 'cell', height: Number(cell[1]), width: Number(cell[2]) });
        i += cell[0].length;
        continue;
      }
      // Any other CSI: parameter bytes, intermediate bytes, then one final byte (ECMA-48).
      const head = /^\x1b\[[\x30-\x3f]*[\x20-\x2f]*/.exec(rest)[0];
      if (head.length === rest.length) break; // unfinished: wait for the rest
      const final = rest[head.length];
      if (final >= '\x40' && final <= '\x7e') {
        events.push({ type: 'key', name: ARROWS[final] ?? 'unknown' });
        i += head.length + 1;
      } else {
        i += 2; // malformed: drop the ESC [ rather than wait for an end that never comes
      }
      continue;
    }
    // SS3 arrows (application cursor mode), and an ESC whose sequence may still be arriving.
    if (text[i] === '\x1b' && text[i + 1] === 'O' && i + 2 < text.length) {
      events.push({ type: 'key', name: ARROWS[text[i + 2]] ?? 'unknown' });
      i += 3;
      continue;
    }
    if (text[i] === '\x1b' && (i + 1 === text.length || (text[i + 1] === 'O' && i + 2 === text.length))) break;
    const c = text[i];
    if (c === '\x1b') events.push({ type: 'key', name: 'escape' });
    else if (c === '\r' || c === '\n') events.push({ type: 'key', name: 'enter' });
    else if (c === '\x7f' || c === '\b') events.push({ type: 'key', name: 'backspace' });
    else if (c === '\t') events.push({ type: 'key', name: 'tab' });
    else if (c === '\x03' || c === '\x04') events.push({ type: 'key', name: 'interrupt' });
    else if (c >= ' ') events.push({ type: 'key', name: 'char', char: c });
    i++;
  }
  return { events, rest: text.slice(i) };
}

// HID keyboard usage codes (USB HID Usage Tables, page 7) for a US layout.
export const SHIFT = 225;
export const NAMED_KEYS = { enter: 40, backspace: 42, tab: 43, right: 79, left: 80, down: 81, up: 82 };
const UNSHIFTED = '1234567890-=[]\\;\'`,./';
const SHIFTED = '!@#$%^&*()_+{}|:"~<>?';
const PUNCTUATION_USAGES = [30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 45, 46, 47, 48, 49, 51, 52, 53, 54, 55, 56];

export function usKey(character) {
  if (/^[a-z]$/.test(character)) return { usage: 4 + character.charCodeAt(0) - 97, shift: false };
  if (/^[A-Z]$/.test(character)) return { usage: 4 + character.charCodeAt(0) - 65, shift: true };
  if (character === ' ') return { usage: 44, shift: false };
  const plain = UNSHIFTED.indexOf(character);
  if (plain >= 0) return { usage: PUNCTUATION_USAGES[plain], shift: false };
  const shifted = SHIFTED.indexOf(character);
  if (shifted >= 0) return { usage: PUNCTUATION_USAGES[shifted], shift: true };
  return undefined;
}

/** The serve-sim `Local: http://localhost:N` line in its output, or undefined. */
export function listeningPort(text) {
  const match = /Local:\s+http:\/\/localhost:(\d+)\s/.exec(text);
  return match ? Number(match[1]) : undefined;
}
