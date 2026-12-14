// Reads what people type into a Noora.Filter number field, such as "90s",
// "1h 30m", "2 MB", or "95%", as the filter's value in its own unit, and
// formats values the way Noora.Filter shows them on the chip (format_number
// in lib/noora/filter.ex), so a value shown in the field reads back as
// itself. English only, as the date picker's typed ranges are.

// Each kind of unit, by the base units a filter can declare. Factors are in
// the kind's smallest unit; `typed` lists the units a bare number suggests,
// in order.
const KINDS = {
  duration: {
    units: [
      {
        label: "ms",
        factor: 1,
        words: ["ms", "msec", "msecs", "millisecond", "milliseconds"],
      },
      {
        label: "s",
        factor: 1000,
        words: ["s", "sec", "secs", "second", "seconds"],
      },
      {
        label: "min",
        factor: 60_000,
        words: ["m", "min", "mins", "minute", "minutes"],
      },
      {
        label: "h",
        factor: 3_600_000,
        words: ["h", "hr", "hrs", "hour", "hours"],
      },
    ],
    typed: ["s", "min", "h", "ms"],
  },
  size: {
    units: [
      {
        label: "KB",
        factor: 1,
        words: ["k", "kb", "kib", "kilobyte", "kilobytes"],
      },
      {
        label: "MB",
        factor: 1024,
        words: ["m", "mb", "mib", "megabyte", "megabytes"],
      },
      {
        label: "GB",
        factor: 1024 * 1024,
        words: ["g", "gb", "gib", "gigabyte", "gigabytes"],
      },
    ],
    typed: ["KB", "MB", "GB"],
  },
};

const BASES = {
  milliseconds: { kind: "duration", factor: 1 },
  seconds: { kind: "duration", factor: 1000 },
  kilobytes: { kind: "size", factor: 1 },
  megabytes: { kind: "size", factor: 1024 },
};

const NUMBER = /^(?:\d+(?:\.\d+)?|\.\d+)$/;

// Rounds to at most `places` decimals, half up as people expect (95.55 to
// 95.6, where toFixed gives 95.5), without float noise such as 0.30000000000000004.
const round = (number, places) =>
  Math.round(number * 10 ** places) / 10 ** places;

const trim = (number) => String(round(number, 2));

/**
 * The value as Noora.Filter shows it, such as "1 min 30 s" or "1.5 MB".
 * @param {number|string} value - The value in the filter's unit
 * @param {string} [unit] - The filter's unit: milliseconds, seconds, kilobytes, megabytes, or percent
 * @returns {string}
 */
export function formatNumber(value, unit) {
  const number = Number(value);
  if (value === "" || value == null || Number.isNaN(number))
    return String(value ?? "");
  if (unit === "percent") return `${trim(number)}%`;
  const base = BASES[unit];
  if (!base) return trim(number);

  const smallest = number * base.factor;
  if (base.kind === "size") {
    // The largest unit that shows the value exactly, so it reads back the same.
    const unit = [...KINDS.size.units]
      .reverse()
      .find(
        ({ factor }) =>
          smallest >= factor &&
          round(smallest / factor, 2) * factor === smallest,
      );
    const { label, factor } = unit || KINDS.size.units[0];
    return `${trim(smallest / factor)} ${label}`;
  }

  // Durations under a minute in one unit, longer ones in hours, minutes, and seconds.
  if (smallest < 1000) return `${trim(smallest)} ms`;
  if (smallest < 60_000) return `${trim(smallest / 1000)} s`;
  const hours = Math.floor(smallest / 3_600_000);
  const minutes = Math.floor((smallest % 3_600_000) / 60_000);
  const seconds = (smallest % 60_000) / 1000;
  return [
    hours && `${hours} h`,
    minutes && `${minutes} min`,
    seconds && `${trim(seconds)} s`,
  ]
    .filter(Boolean)
    .join(" ");
}

// The parts of a duration or size such as "1h 30m", each a number and an
// optional unit word, or null when the text is something else.
function parts(text) {
  const tokens = text
    .replace(/\band\b|,/g, " ")
    .match(/(?:\d+(?:\.\d+)?|\.\d+)\s*[a-z]*|\S+/g);
  if (!tokens) return null;
  const result = [];
  for (const token of tokens) {
    const match = token.match(/^((?:\d+(?:\.\d+)?|\.\d+))\s*([a-z]*)$/);
    if (match) {
      result.push({ amount: Number(match[1]), word: match[2] });
    } else if (
      /^[a-z]+$/.test(token) &&
      result.length > 0 &&
      !result.at(-1).word
    ) {
      // A unit written apart from its number, such as "5 minutes".
      result.at(-1).word = token;
    } else {
      return null;
    }
  }
  return result;
}

/**
 * The values typed text could mean, in the filter's unit, best first. A bare
 * number suggests each unit it could be in, such as 5 s, 5 min, and 5 h; text
 * with units means one value. Whole-number filters round to whole units.
 * @param {string} text - What the person typed
 * @param {{unit?: string, integer?: boolean}} [options]
 * @returns {Array<{value: string, label: string}>}
 */
export function suggestNumbers(text, { unit, integer = false } = {}) {
  const input = text.trim().toLowerCase().replace(/\s+/g, " ");
  if (!input) return [];

  // Percentages keep one decimal, other values two, whole-number filters none.
  const places = integer ? 0 : unit === "percent" ? 1 : 2;
  const toValue = (number) => {
    const rounded = round(number, places);
    return { value: String(rounded), label: formatNumber(rounded, unit) };
  };

  if (unit === "percent") {
    const match = input.match(/^(\S+?)\s*(?:%|percent|pct)?$/);
    if (!match || !NUMBER.test(match[1])) return [];
    const number = Number(match[1]);
    if (number > 100) return [];
    return [toValue(number)];
  }

  const base = BASES[unit];
  if (!base) {
    const plain = input.replace(/,/g, "");
    return NUMBER.test(plain) ? [toValue(Number(plain))] : [];
  }

  const kind = KINDS[base.kind];
  const found = parts(input);
  if (!found || found.length === 0) return [];

  const candidates =
    found.length === 1 && !found[0].word
      ? kind.typed
          .map((label) => kind.units.find((unit) => unit.label === label))
          .filter(({ factor }) => factor >= base.factor)
          .map(({ factor }) => found[0].amount * factor)
      : [
          found.reduce((total, { amount, word }) => {
            const unit = kind.units.find(({ words }) => words.includes(word));
            return unit && total !== null ? total + amount * unit.factor : null;
          }, 0),
        ];

  const seen = new Set();
  return candidates
    .filter((smallest) => smallest !== null)
    .map((smallest) => toValue(smallest / base.factor))
    .filter(({ value }) => !seen.has(value) && seen.add(value));
}

/**
 * What a filter's empty suggestion list says, showing what it reads.
 * @param {string} [unit]
 * @returns {string}
 */
export function numberHint(unit) {
  if (unit === "percent") return "Enter a percentage from 0 to 100";
  const base = BASES[unit];
  if (base?.kind === "duration") return "Try 90s, 5m, or 1h 30m";
  if (base?.kind === "size") return "Try 500 KB, 2 MB, or 1 GB";
  return "Enter a number";
}
