# Tokens

Every value this skill gives you, with where it comes from. Check this file before you state a number.

## Source classes

| Class | Meaning | What to do |
| --- | --- | --- |
| **Apple text** | Stated in a page under `references/hig/`. Cite it by page and heading, as in `buttons.md › Style`. | Treat it as the rule. |
| **Computed** | Calculated from the values in this file with the steps in `web-build.md › Verify`. | Recompute after any change. |
| **Skill suggestion** | Chosen by this skill. Apple gives no number. | Label it as a suggestion when you use it. |
| **Not verifiable here** | Apple publishes the value as an image, or outside the pages in this repository. | Check Apple Design Resources before you ship. |

Checked on 2026-12-04 against the HIG pages generated on 2026-10-28.

## Type scale (iOS and iPadOS, default size)

Apple text: `typography.md › Specifications › iOS, iPadOS Dynamic Type sizes › Large (default)`. The same page has xSmall through xxxLarge and AX1 through AX5. Test layouts at the smallest and largest sizes.

| Style | Weight | Size (pt) | Leading (pt) | Emphasized weight | CSS (rem, root 16 px) |
| --- | --- | --- | --- | --- | --- |
| Large Title | Regular | 34 | 41 | Bold | 2.125rem |
| Title 1 | Regular | 28 | 34 | Bold | 1.75rem |
| Title 2 | Regular | 22 | 28 | Bold | 1.375rem |
| Title 3 | Regular | 20 | 25 | Semibold | 1.25rem |
| Headline | Semibold | 17 | 22 | Semibold | 1.0625rem |
| Body | Regular | 17 | 22 | Semibold | 1.0625rem |
| Callout | Regular | 16 | 21 | Semibold | 1rem |
| Subhead | Regular | 15 | 20 | Semibold | 0.9375rem |
| Footnote | Regular | 13 | 18 | Semibold | 0.8125rem |
| Caption 1 | Regular | 12 | 16 | Semibold | 0.75rem |
| Caption 2 | Regular | 11 | 13 | Semibold | 0.6875rem |

Rules:

- Keep the point values when you adapt a design. Change only the conversion: 1 pt = 1 CSS px at the default size, and rem = px / 16.
- Apple text, `typography.md › Ensuring legibility`: the default size is 17 pt for iOS and iPadOS, with a minimum of 11 pt. For macOS the default is 13 pt, with a minimum of 10 pt.
- Apple text, same heading: avoid Ultralight, Thin, and Light weights for small text.
- Apple text, `typography.md › Using system fonts`: do not embed system fonts in your app or game. On the web, use the system font stack instead.

## Contrast, hit regions, and control sizes

| Value | Source | Class |
| --- | --- | --- |
| Text up to 17 pt: 4.5:1 | `accessibility.md › Vision` | Apple text |
| Text 18 pt or larger, and bold text: 3:1 | `accessibility.md › Vision` | Apple text |
| All text: 4.5:1 (this skill's rule) | This file | Skill suggestion, stricter than Apple's floor for large and bold text |
| Small custom text: aim for 7:1 | `dark-mode.md › Dark Mode colors` | Apple text |
| iOS and iPadOS: 44×44 pt default, 28×28 pt minimum | `accessibility.md › Mobility` | Apple text |
| iOS hit region: 44×44 pt | `buttons.md › Best practices` | Apple text |
| macOS: 28×28 pt default, 20×20 pt minimum | `accessibility.md › Mobility` | Apple text |
| visionOS: 60×60 pt default, 28×28 pt minimum; tvOS: 66×66 pt and 56×56 pt; watchOS: 44×44 pt and 28×28 pt | Apple's full Accessibility page, not in this repository (`accessibility.md` covers iOS, iPadOS, and macOS only) | Not verifiable here |

## Color

| Value | Source | Class |
| --- | --- | --- |
| Semantic names such as `systemBlue`, `label`, `separator` | `color.md › Specifications › System colors` | Apple text (names) |
| Hex and RGB values for system colors | Not in the page text; Apple publishes them as images | Not verifiable here |

The palette in `assets/apple-style.css` uses the semantic names above with values chosen by this skill. The values in the table below are what the stylesheet uses; they are not Apple's published values.

## Liquid Glass and materials

| Value | Source | Class |
| --- | --- | --- |
| Liquid Glass forms a functional layer for controls and navigation, not for content | `materials.md › Liquid Glass` | Apple text |
| Clear Liquid Glass over bright content: a dark dimming layer at 35% opacity | `materials.md › Liquid Glass` | Apple text |
| Standard materials for the content layer: ultra-thin, thin, regular (default), thick | `materials.md › Standard materials` | Apple text |
| Concentric margins between rounded shapes and the container edge | `live-activities.md › Creating Live Activity layouts` | Apple text, stated for Live Activities; applying it to web radii is a skill suggestion |

## Tokens in `assets/apple-style.css`

The table is generated from the stylesheet and matches it value for value.

<!-- repository-only -->
In the repository, `scripts/contrast.mjs --tokens` fails if the two differ.
<!-- /repository-only -->

| Token | Claro | Escuro | Source class | Checked | Note |
| --- | --- | --- | --- | --- | --- |
| `--accent` | `#007aff` | `#0a84ff` | Skill suggestion | 2026-12-04 | Focus ring and icon accents. Not used for body text. |
| `--accent-fill` | `#0071ec` | `#0974df` | Computed | 2026-12-04 | Background of the prominent button; white text reaches 4.5:1 or more. |
| `--accent-text` | `#0062ce` | `#3f9eff` | Computed | 2026-12-04 | Blue text on tinted and cell backgrounds; 4.5:1 or more. |
| `--label` | `#000000` | `#ffffff` | Not verifiable here | 2026-12-04 | Apple semantic name (`label`); the value is in an image on the color page. |
| `--label-2` | `rgba(60, 60, 67, 0.73)` | `rgba(235, 235, 245, 0.6)` | Computed | 2026-12-04 | Secondary text; 4.5:1 or more on cell and grouped backgrounds. Light value raised from 60% to 73% for this. |
| `--placeholder` | `rgba(60, 60, 67, 0.76)` | `rgba(235, 235, 245, 0.6)` | Computed | 2026-12-04 | Field hint text; 4.5:1 or more on the field. Light value raised from 30% to 76%. |
| `--bg-cell` | `#ffffff` | `#1c1c1e` | Not verifiable here | 2026-12-04 | Apple semantic name (`secondarySystemGroupedBackground`). |
| `--bg-grouped` | `#f2f2f7` | `#000000` | Not verifiable here | 2026-12-04 | Apple semantic name (`systemGroupedBackground`). |
| `--fill-2` | `rgba(120, 120, 128, 0.12)` | `rgba(120, 120, 128, 0.24)` | Skill suggestion | 2026-12-04 | Tinted control fill and field fill. |

Changes on 2026-12-04: light `--label-2` raised to 73%, light `--placeholder` raised to 76%, and `--accent-fill` and `--accent-text` added so that white text on blue and blue text on light backgrounds reach 4.5:1. The system blue `#007aff` gives only 4.02:1 with white text.

## Spacing, radii, and motion

| Value | Class | Note |
| --- | --- | --- |
| Spacing scale: 4, 8, 12, 16, 20, 24, 32 px | Skill suggestion | Apple gives no spacing scale. Counts of "5 pt", "12 pt", "16 pt", and "20 pt" in the pages measure type sizes and strokes too, so they are not evidence for a scale. |
| Radii: 10, 14, 22 px | Skill suggestion | The concentric rule is Apple text (see above). |
| Container margins: 16 to 20 px | Skill suggestion | Confirm on Apple Design Resources before treating as Apple's values. |
| Sidebar layout from 900 px wide | Skill suggestion | Apple adapts by size class, not by pixel width: `layout.md › Adaptability › Size classes`. |
| Motion: 0.3 to 0.4 s, `cubic-bezier(0.32, 0.72, 0, 1)` | Skill suggestion | Reduce motion must still work (`prefers-reduced-motion`). |