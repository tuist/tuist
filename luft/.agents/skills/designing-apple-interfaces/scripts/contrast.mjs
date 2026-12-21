#!/usr/bin/env node
/**
 * contrast.mjs — WCAG 2.x contrast checks. No dependencies.
 *
 * Usage:
 *   node scripts/contrast.mjs <stylesheet.css> [--min 4.5] [--tokens references/tokens.md]
 *   node scripts/contrast.mjs --fg "#ffffff" --bg "#0071ec" [--min 4.5]
 *
 * With a stylesheet, checks the text/background pairs this skill relies on, in light and
 * dark mode, reading the custom properties from the file. With --tokens, also checks that
 * the values written in the token table match the stylesheet.
 *
 * Exit code 1 if any check fails, so the script can run in CI.
 * Requires Node 18 or newer.
 */

import { readFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

// ---------- colors ----------

/** Parse #rgb, #rrggbb, rgb(), or rgba() into { r, g, b, a } (channels 0–255, alpha 0–1). */
export function parseColor(input) {
  const s = String(input).trim().toLowerCase();
  let m = s.match(/^#([0-9a-f]{3})$/);
  if (m) {
    const [r, g, b] = [...m[1]].map((c) => parseInt(c + c, 16));
    return { r, g, b, a: 1 };
  }
  m = s.match(/^#([0-9a-f]{6})$/);
  if (m) {
    const v = parseInt(m[1], 16);
    return { r: (v >> 16) & 255, g: (v >> 8) & 255, b: v & 255, a: 1 };
  }
  m = s.match(/^rgba?\(\s*([\d.]+)\s*,\s*([\d.]+)\s*,\s*([\d.]+)\s*(?:,\s*([\d.]+)\s*)?\)$/);
  if (m) {
    return { r: +m[1], g: +m[2], b: +m[3], a: m[4] === undefined ? 1 : +m[4] };
  }
  throw new Error(`Unrecognized color: ${input}`);
}

/** Composite a color with alpha over an opaque background (default: white). */
export function composite(fg, bg = { r: 255, g: 255, b: 255, a: 1 }) {
  const a = fg.a;
  return {
    r: a * fg.r + (1 - a) * bg.r,
    g: a * fg.g + (1 - a) * bg.g,
    b: a * fg.b + (1 - a) * bg.b,
    a: 1,
  };
}

function channel(c) {
  const v = c / 255;
  return v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4;
}

/** WCAG relative luminance of an opaque color. */
export function luminance(c) {
  return 0.2126 * channel(c.r) + 0.7152 * channel(c.g) + 0.0722 * channel(c.b);
}

/** WCAG contrast ratio between two opaque colors, from 1 to 21. */
export function contrastRatio(a, b) {
  const la = luminance(a);
  const lb = luminance(b);
  const [hi, lo] = la >= lb ? [la, lb] : [lb, la];
  return (hi + 0.05) / (lo + 0.05);
}

// ---------- CSS reading ----------

/**
 * Minimal reader for flat custom-property blocks, including nested @media blocks.
 * Returns [{ context: [ancestor preludes], selector, decls: { prop: value } }].
 * It is not a full CSS parser; it covers the structure this skill's stylesheet uses.
 */
export function readBlocks(css) {
  const text = css.replace(/\/\*[\s\S]*?\*\//g, '');
  const stack = [];
  const out = [];
  let buf = '';
  for (const ch of text) {
    if (ch === '{') {
      stack.push({ prelude: buf.trim(), decls: [] });
      buf = '';
    } else if (ch === ';') {
      if (stack.length) stack[stack.length - 1].decls.push(buf);
      buf = '';
    } else if (ch === '}') {
      if (stack.length) {
        const frame = stack.pop();
        if (buf.trim()) frame.decls.push(buf);
        out.push({
          context: stack.map((f) => f.prelude.replace(/\s+/g, ' ')),
          selector: frame.prelude.replace(/\s+/g, ' '),
          decls: parseDecls(frame.decls),
        });
      }
      buf = '';
    } else {
      buf += ch;
    }
  }
  return out;
}

function parseDecls(list) {
  const map = {};
  for (const d of list) {
    const i = d.indexOf(':');
    if (i > 0) map[d.slice(0, i).trim()] = d.slice(i + 1).trim();
  }
  return map;
}

/**
 * Returns the custom properties for light and dark mode.
 * Light: the plain :root block. Dark: the prefers-color-scheme dark block, then the manual
 * [data-theme="dark"] block, merged over the light values. Contrast-specific overrides
 * (inside prefers-contrast) are not included, so the default checks stay comparable.
 */
export function themeVars(css) {
  const light = {};
  const dark = {};
  for (const b of readBlocks(css)) {
    if (b.context.length === 0 && b.selector === ':root') Object.assign(light, b.decls);
    const mediaDark =
      b.context.length === 1 &&
      b.context[0] === '@media (prefers-color-scheme: dark)' &&
      b.selector.includes(':root:not([data-theme="light"])');
    const manualDark = b.context.length === 0 && b.selector === ':root[data-theme="dark"]';
    if (mediaDark || manualDark) Object.assign(dark, b.decls);
  }
  return { light, dark: { ...light, ...dark } };
}

// ---------- checks ----------

function need(vars, name) {
  if (!vars[name]) throw new Error(`Missing custom property ${name}`);
  return parseColor(vars[name]);
}

/**
 * The text/background pairs this skill relies on. Each entry is already composited, so
 * the ratio is the one a reader sees on screen.
 */
export function textPairs(vars) {
  const bgGrouped = need(vars, '--bg-grouped');
  const bgCell = need(vars, '--bg-cell');
  const fill2 = need(vars, '--fill-2');
  const label = need(vars, '--label');
  const label2 = need(vars, '--label-2');
  const placeholder = need(vars, '--placeholder');
  const accentFill = need(vars, '--accent-fill');
  const accentText = need(vars, '--accent-text');
  const white = { r: 255, g: 255, b: 255, a: 1 };
  const fillOnCell = composite(fill2, bgCell);
  const fillOnGrouped = composite(fill2, bgGrouped);
  return [
    { name: 'texto primário / fundo agrupado', fg: composite(label, bgGrouped), bg: bgGrouped },
    { name: 'texto secundário / célula', fg: composite(label2, bgCell), bg: bgCell },
    { name: 'texto secundário / fundo agrupado', fg: composite(label2, bgGrouped), bg: bgGrouped },
    { name: 'placeholder / campo', fg: composite(placeholder, fillOnGrouped), bg: fillOnGrouped },
    { name: 'branco / botão prominente', fg: white, bg: composite(accentFill, white) },
    { name: 'texto azul / botão tinted', fg: composite(accentText, fillOnCell), bg: fillOnCell },
    { name: 'texto azul / célula', fg: composite(accentText, bgCell), bg: bgCell },
  ];
}

/** Compares the token table in a Markdown file with the stylesheet. Returns mismatch strings. */
export function checkTokenTable(md, css) {
  const { light, dark } = themeVars(css);
  const problems = [];
  let rows = 0;
  for (const line of md.split('\n')) {
    const m = line.match(/^\|\s*`(--[\w-]+)`\s*\|\s*`([^`]+)`\s*\|\s*`([^`]+)`/);
    if (!m) continue;
    rows += 1;
    const [, token, claro, escuro] = m;
    for (const [mode, vars, value] of [
      ['claro', light, claro],
      ['escuro', dark, escuro],
    ]) {
      if (!vars[token]) {
        problems.push(`${token}: não existe no CSS (${mode})`);
        continue;
      }
      if (!sameColor(parseColor(value), parseColor(vars[token]))) {
        problems.push(`${token} (${mode}): tabela diz ${value}, CSS diz ${vars[token]}`);
      }
    }
  }
  if (rows === 0) problems.push('nenhuma linha de token encontrada na tabela');
  return { rows, problems };
}

function sameColor(a, b) {
  return (
    Math.abs(a.r - b.r) < 0.5 &&
    Math.abs(a.g - b.g) < 0.5 &&
    Math.abs(a.b - b.b) < 0.5 &&
    Math.abs(a.a - b.a) < 0.005
  );
}

// ---------- CLI ----------

function parseArgs(argv) {
  const opts = { positional: [] };
  for (let i = 0; i < argv.length; i += 1) {
    const a = argv[i];
    if (['--min', '--tokens', '--fg', '--bg'].includes(a)) {
      opts[a.slice(2)] = argv[i + 1];
      i += 1;
    } else {
      opts.positional.push(a);
    }
  }
  return opts;
}

const mark = (ok) => (ok ? 'OK   ' : 'FALHA');

async function main() {
  const opts = parseArgs(process.argv.slice(2));
  const min = Number(opts.min ?? 4.5);
  let failures = 0;

  if (opts.fg || opts.bg) {
    if (!opts.fg || !opts.bg) throw new Error('Use --fg e --bg juntos.');
    const bg = composite(parseColor(opts.bg));
    const fg = composite(parseColor(opts.fg), bg);
    const ratio = contrastRatio(fg, bg);
    const ok = ratio >= min;
    console.log(`${mark(ok)} ${ratio.toFixed(2)}:1  ${opts.fg} sobre ${opts.bg}  (mínimo ${min}:1)`);
    if (!ok) failures += 1;
  }

  const file = opts.positional[0];
  if (file) {
    const css = await readFile(file, 'utf8');
    const vars = themeVars(css);
    for (const [mode, v] of [
      ['CLARO', vars.light],
      ['ESCURO', vars.dark],
    ]) {
      console.log(`\n${mode} (mínimo ${min}:1)`);
      for (const pair of textPairs(v)) {
        const ratio = contrastRatio(pair.fg, pair.bg);
        const ok = ratio >= min;
        if (!ok) failures += 1;
        console.log(`  ${mark(ok)} ${ratio.toFixed(2).padStart(5)}:1  ${pair.name}`);
      }
    }
  }

  if (opts.tokens) {
    const css = await readFile(file ?? '', 'utf8').catch(() => null);
    if (!css) throw new Error('Para --tokens, informe também o arquivo CSS.');
    const md = await readFile(opts.tokens, 'utf8');
    const { rows, problems } = checkTokenTable(md, css);
    console.log(`\nTokens: ${rows} linha(s) comparada(s) com ${path.basename(file)}`);
    for (const p of problems) console.log(`  FALHA ${p}`);
    if (problems.length === 0) console.log('  OK    todos os valores batem');
    failures += problems.length;
  }

  if (!opts.fg && !file) {
    console.log('Uso: node scripts/contrast.mjs <arquivo.css> [--min 4.5] [--tokens references/tokens.md]');
    console.log('     node scripts/contrast.mjs --fg "#ffffff" --bg "#0071ec" [--min 4.5]');
    process.exitCode = 2;
    return;
  }

  console.log(failures ? `\n${failures} verificação(ões) falharam.` : '\nTodas as verificações passaram.');
  process.exitCode = failures ? 1 : 0;
}

const isMain = process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  main().catch((err) => {
    console.error(err.message);
    process.exitCode = 2;
  });
}
