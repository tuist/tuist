# Luft brand

Luft has one logo, the breath mark: the ʊ of /lʊft/ with a breath leaving it, in
white on a sky blue gradient. The app icons, sign-in screens, favicon, homepage,
link previews, X avatar and X header all use it. `icon.svg` is the
source, `icon.png` its 1024 × 1024 render, and `mark.png` the same render without
the gradient, for placing on a larger sky. Do not redraw or recolor it.

The marketing page is the name itself: a giant "luft" on the icon's sky, whose u
is the mark's ʊ. The breath comes and goes, so the name does not read as "lüft".
The line is **A new way to work is in the air**.

## X profile

- Display name: **Luft**
- Website: **https://luft.work**
- Header: `x-header.png`, 1500 × 500. Breath mark on sky blue, no text, with a quiet
  left side for X's overlapping avatar.
- Avatar: `x-avatar.png`, 400 × 400, unmasked. X applies the circular crop.
- Bio:

  A new way to work is in the air. Exploring what organizations could become. /lʊft/ · air.

## Type and color

The sky runs from `#7cc8ff` at the top through `#3f8ff2` to `#1b52cf`. Set white
text only on its deep lower part, and use `#1b52cf` for text on white. Headings
and spoken words use Archivo Black; body copy uses plain Arial/Helvetica. Native
apps keep their platform controls and text styles.

On the marketing page, choosing an example lets the breath out until it fills the
screen with those words. Each example is a fragment link shown with `:target`, so
the page needs no JavaScript or third-party requests, and Back, sharing and the
keyboard work. On narrow screens the ʊ stands alone. Reduced-motion preferences
keep the breath still.

Archivo Black is a Latin subset under the SIL Open Font License, in
`../../luft-server/priv/static/brand/`. Source:
<https://github.com/google/fonts/tree/main/ofl/archivoblack>.

## Exports

After changing `icon.svg`, render it in a browser at 1024 × 1024 and save it as
an opaque `icon.png`, then again without the background path as a transparent
`mark.png`. The mark's rim light and shadow are SVG filters, which many
converters drop.

Run `bash apple/generate-icons.sh` from `luft/` with Python 3 and Pillow 12 to
refresh native icons, the X header and avatar, and the web images.
iOS gets an opaque square; the system masks it. Desktop exports include rounded
corners and Apple's 824/1024 safe-area padding. These are flat raster assets,
not layered Icon Composer files.
