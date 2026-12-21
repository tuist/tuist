/*
 * Odometer figures: renders a formatted number into `el` as one column per
 * character, where each digit column holds a reel of glyphs (0-9 twice) slid
 * by the CSS custom property --i. Changing the figure rolls each digit up
 * (rising values) or down (falling values) the shortest way to its new
 * glyph, rippling from the rightmost digit. While a reel moves it carries
 * data-rolling, so the stylesheet can blur it slightly in motion.
 *
 * Updates that arrive in quick succession, as when a slider is dragged, are
 * a scrub: every reel takes the shortest way to its glyph at once and
 * quickly, so the figure keeps up with the pointer instead of trailing it.
 * A reel that has to wrap around is re-seated from where it is mid-roll, so
 * it never jumps.
 *
 * The first render shows its value at once. When the shape changes later
 * (digit count or separator positions), digits are matched from the right:
 * a digit keeps its reel and rolls on from the glyph it shows, and a digit
 * the figure gains rolls in from 0. The columns this moves, such as a
 * leading "$", slide to their new place.
 *
 * Modelled on the cache globe page's region counters.
 */

const ROLL_MS = 600;
const STAGGER_MS = 30;
// Updates closer together than this are a scrub, and its reels roll this long.
const SCRUB_MS = 150;
// How a column slides to its new place when the figure gains or loses one.
const SLIDE_MS = 300;
const SLIDE_EASING = "cubic-bezier(0.2, 0.8, 0.2, 1)";

function snapReel(reel, index) {
  reel.dataset.snap = "";
  reel.style.setProperty("--i", String(index));
  reel.getBoundingClientRect();
  delete reel.dataset.snap;
}

// Where a reel is right now, in glyphs. While it rolls, this trails --i, the
// glyph it is heading for.
function position(reel) {
  const glyph = reel.offsetHeight / 20;
  if (!glyph) return Number(reel.style.getPropertyValue("--i")) || 0;
  return -new DOMMatrixReadOnly(getComputedStyle(reel).transform).m42 / glyph;
}

const isDigit = (char) => /\d/.test(char);
const literal = (char) => (char === " " ? "\u00a0" : char);

function column(char) {
  const el = document.createElement("span");
  el.dataset.part = "char";
  if (isDigit(char)) {
    el.dataset.digit = "";
    const reel = document.createElement("span");
    reel.dataset.part = "reel";
    reel.style.setProperty("--i", "0");
    for (let i = 0; i < 20; i++) {
      const glyph = document.createElement("span");
      glyph.textContent = String(i % 10);
      reel.appendChild(glyph);
    }
    el.appendChild(reel);
  } else {
    el.textContent = literal(char);
  }
  return el;
}

// Rebuilds the columns for a new shape. Digits are matched from the right, so
// a kept reel rolls on from the glyph it shows, and separators by their
// character, so the same "$" or "." carries over. Kept reels never move in the
// DOM, which would cut a roll short; the separators are placed around them.
// Columns that end up somewhere else slide there from where they were, and
// new ones fade in behind them.
function reshape(el, chars) {
  const old = Array.from(el.children);
  const lefts = new Map(old.map((col) => [col, col.getBoundingClientRect().left]));
  const oldDigits = old.filter((col) => "digit" in col.dataset);
  const oldLiterals = old.filter((col) => !("digit" in col.dataset));
  const next = [...chars]
    .reverse()
    .map((char) => {
      if (isDigit(char)) return oldDigits.pop() ?? column(char);
      const at = oldLiterals.map((col) => col.textContent).lastIndexOf(literal(char));
      return at < 0 ? column(char) : oldLiterals.splice(at, 1)[0];
    })
    .reverse();
  for (const col of old) if (!("digit" in col.dataset) || !next.includes(col)) col.remove();
  next.forEach((col, index) => {
    if (el.children[index] === col) return;
    el.insertBefore(col, el.children[index] ?? null);
    const reel = lefts.has(col) ? null : col.firstElementChild;
    if (reel) snapReel(reel, 0);
  });

  if (window.matchMedia("(prefers-reduced-motion: reduce)").matches) return;
  // A slide still running is part of where the column was measured above,
  // so it ends here and the new one starts from that spot.
  for (const col of next) col.slide?.cancel();
  const settled = next.map((col) => col.getBoundingClientRect().left);
  next.forEach((col, index) => {
    const timing = { duration: SLIDE_MS, easing: SLIDE_EASING };
    if (!lefts.has(col)) {
      col.slide = col.animate({ opacity: [0, 1] }, timing);
      return;
    }
    const from = lefts.get(col) - settled[index];
    if (Math.abs(from) < 0.5) return;
    col.slide = col.animate({ transform: [`translateX(${from}px)`, "translateX(0)"] }, timing);
  });
}

export function setReel(el, text) {
  if (!el) return;
  const chars = Array.from(text);
  const shape = chars.map((char) => (isDigit(char) ? "#" : char)).join("");
  const digits = chars.filter(isDigit);
  const figure = digits.join("");
  if (el.dataset.shape === undefined) {
    // The first render shows its value at once, so it never counts up from 0.
    el.dataset.shape = shape;
    el.dataset.figure = figure;
    el.replaceChildren(...chars.map(column));
    el.querySelectorAll('[data-part="reel"]').forEach((reel, index) => snapReel(reel, Number(digits[index])));
    return;
  }
  if (el.dataset.shape !== shape) {
    el.dataset.shape = shape;
    reshape(el, chars);
  }

  const reels = el.querySelectorAll('[data-part="reel"]');
  const previous = el.dataset.figure || "";
  el.dataset.figure = figure;
  const rising = figure.length !== previous.length ? figure.length > previous.length : figure >= previous;

  const now = performance.now();
  const scrubbing = now - (el.reelSetAt ?? -Infinity) < SCRUB_MS;
  el.reelSetAt = now;
  // Read every position before any reel is written, in one layout pass.
  const positions = Array.from(reels, position);

  reels.forEach((reel, index) => {
    const target = Number(digits[index]);
    const current = Number(reel.style.getPropertyValue("--i")) || 0;
    const shown = current % 10;
    if (target === shown) return;
    let at = positions[index];
    let next;
    if (scrubbing) {
      // Held to the middle of the reel, either copy of a glyph is at most
      // five away.
      if (at >= 15) snapReel(reel, (at -= 10));
      else if (at < 5) snapReel(reel, (at += 10));
      next = Math.abs(target - at) <= Math.abs(target + 10 - at) ? target : target + 10;
    } else if (rising) {
      next = current + ((target - shown + 10) % 10);
      if (next >= 20) {
        next -= 10;
        if (at > next) snapReel(reel, at - 10);
      }
    } else {
      next = current - ((shown - target + 10) % 10);
      if (next < 0) {
        next += 10;
        if (at < next) snapReel(reel, at + 10);
      }
    }
    const delay = scrubbing ? 0 : (reels.length - 1 - index) * STAGGER_MS;
    reel.style.transitionDelay = `${delay}ms`;
    reel.style.transitionDuration = scrubbing ? `${SCRUB_MS}ms` : "";
    reel.style.setProperty("--i", String(next));
    reel.dataset.rolling = "";
    clearTimeout(reel.rollTimer);
    reel.rollTimer = setTimeout(() => delete reel.dataset.rolling, delay + (scrubbing ? SCRUB_MS : ROLL_MS) * 0.6);
  });
}
