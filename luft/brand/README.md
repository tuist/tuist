# Luft brand

A pen-written wind wave in black ink on white. Painter generated the mark in
`wind-wave.png`. The homepage reads as a short letter about designing
organizations from the ground up for what people and AI can do together.
The line is **A new way to work is in the air**.

## X profile

- Display name: **Luft**
- Website: **https://luft.work**
- Header: `x-header.png`, 1500 × 500. Wind-wave mark only, no text, with a quiet
  left side for X's overlapping avatar.
- Avatar: `x-avatar.png`, 400 × 400, unmasked. X applies the circular crop.
- Bio:

  A new way to work is in the air. Exploring what organizations could become. /lʊft/ · air.

## Type and color

Use black `#191919` on white `#ffffff`, with `#696761` for secondary text.
Use Caveat for the wordmark and handwritten headings, and the platform's
Palatino/Georgia serif for readable body copy. Keep long passages out of the
handwritten face. Native apps keep their platform controls and text styles.

The self-hosted Caveat font and its SIL Open Font License live in
`../../luft-server/priv/static/brand/`. Source:
<https://github.com/google/fonts/tree/main/ofl/caveat>.

## Exports

Run `bash apple/generate-icons.sh` from `luft/` with Python 3 and Pillow 12 to
refresh native icons, the X header and avatar, and marketing image derivatives.
iOS gets an opaque square; the system masks it. Desktop exports include rounded
corners and Apple's 824/1024 safe-area padding. The web mark separates ink from
paper into a transparent, tightly cropped WebP. These are flat raster assets,
not layered Icon Composer files.
