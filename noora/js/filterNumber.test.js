import { describe, expect, test } from "vitest";
import { formatNumber, suggestNumbers } from "./filterNumber.js";

const values = (text, options) =>
  suggestNumbers(text, options).map(({ value }) => value);
const labels = (text, options) =>
  suggestNumbers(text, options).map(({ label }) => label);

describe("suggestNumbers", () => {
  const ms = { unit: "milliseconds", integer: true };

  test("a bare number suggests each duration unit, in the filter's unit", () => {
    expect(values("5", ms)).toEqual(["5000", "300000", "18000000", "5"]);
    expect(labels("5", ms)).toEqual(["5 s", "5 min", "5 h", "5 ms"]);
  });

  test("units read in any common spelling, together or apart", () => {
    for (const text of [
      "90s",
      "90 sec",
      "90 seconds",
      "1m 30s",
      "1 min 30 s",
      "1.5 minutes",
      "1 minute and 30 seconds",
    ]) {
      expect(values(text, ms)).toEqual(["90000"]);
    }
    expect(values("1h30m", ms)).toEqual(["5400000"]);
    expect(values("250ms", ms)).toEqual(["250"]);
  });

  test("a filter in seconds leaves out milliseconds and rounds to whole seconds", () => {
    expect(labels("5", { unit: "seconds", integer: true })).toEqual([
      "5 s",
      "5 min",
      "5 h",
    ]);
    expect(values("2m", { unit: "seconds", integer: true })).toEqual(["120"]);
    expect(values("1.4s", { unit: "seconds", integer: true })).toEqual(["1"]);
  });

  test("sizes use 1024 and the filter's unit", () => {
    expect(values("2 MB", { unit: "kilobytes", integer: true })).toEqual([
      "2048",
    ]);
    expect(values("1.5gb", { unit: "megabytes", integer: true })).toEqual([
      "1536",
    ]);
    expect(labels("3", { unit: "megabytes", integer: true })).toEqual([
      "3 MB",
      "3 GB",
    ]);
  });

  test("percentages stop at 100 and keep one decimal unless whole", () => {
    expect(values("95.55%", { unit: "percent" })).toEqual(["95.6"]);
    expect(values("95 %", { unit: "percent", integer: true })).toEqual(["95"]);
    expect(values("101", { unit: "percent" })).toEqual([]);
  });

  test("a plain count takes a number only", () => {
    expect(values("1,200", { integer: true })).toEqual(["1200"]);
    expect(values("12 apples", { integer: true })).toEqual([]);
  });

  test("text that is not a value suggests nothing", () => {
    for (const text of ["", "abc", "5 parsecs", "1m 30", "-5s", "5m s"]) {
      expect(values(text, ms)).toEqual([]);
    }
  });

  test("equal readings show once", () => {
    expect(values("0", ms)).toEqual(["0"]);
  });
});

describe("formatNumber", () => {
  test("durations read in their largest units", () => {
    expect(formatNumber("250", "milliseconds")).toBe("250 ms");
    expect(formatNumber("1500", "milliseconds")).toBe("1.5 s");
    expect(formatNumber("90000", "milliseconds")).toBe("1 min 30 s");
    expect(formatNumber("3605000", "milliseconds")).toBe("1 h 5 s");
    expect(formatNumber("300", "seconds")).toBe("5 min");
  });

  test("sizes move up a unit only when they stay exact", () => {
    expect(formatNumber("1536", "kilobytes")).toBe("1.5 MB");
    expect(formatNumber("1500", "kilobytes")).toBe("1500 KB");
    expect(formatNumber("2048", "megabytes")).toBe("2 GB");
  });

  test("every shown value reads back as itself", () => {
    const cases = [
      ["90000", "milliseconds"],
      ["3605000", "milliseconds"],
      ["1500", "milliseconds"],
      ["7", "seconds"],
      ["1536", "kilobytes"],
      ["1500", "kilobytes"],
      ["3", "megabytes"],
      ["95.5", "percent"],
    ];
    for (const [value, unit] of cases) {
      const [first] = suggestNumbers(formatNumber(value, unit), { unit });
      expect(first?.value).toBe(value);
    }
  });
});
