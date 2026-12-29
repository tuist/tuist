# Luft brand

Luft has one logo, the breath mark: the ʊ of /lʊft/ with a breath leaving it, in
white on a sky blue gradient. The app icons, sign-in screens, favicon, homepage,
link previews, X avatar and X header all use it. `icon.svg` is the
source, `icon.png` its 1024 × 1024 render, and `mark.png` the same render without
the gradient, for placing on a larger sky. Do not redraw or recolor it.

The marketing page is a poster: the mark at full size on flat `#7cc8ff`, with the
icon's edges and shadow. Its breath is a balloon that people keep in the air.
When it lands, the headline says the new way to work is on the floor, and the
letter blows it back up.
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

The icon's sky runs from `#7cc8ff` through `#3f8ff2` to `#1b52cf`. Keep that
gradient for the icon and banners; pages use flat `#7cc8ff` with `#060d1f` text.
White text disappears when the breath passes behind it. Type is Libre Franklin,
bold for headings and regular for body copy. Native apps keep their platform
controls and text styles.

The marketing page has one inline script, for the balloon, and no third-party
requests. The logo is complete without it, and stays still for people who prefer
reduced motion. `icon.svg`'s filter gives the page's mark its light, so change
both together.

Libre Franklin is a Latin subset under the SIL Open Font License, in
`../../luft-server/priv/static/brand/`. Source:
<https://github.com/google/fonts/tree/main/ofl/librefranklin>.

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
