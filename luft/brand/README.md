# Luft brand

Luft has one logo, the breath mark: the ʊ of /lʊft/ with a breath leaving it, in
white on a sky blue gradient. The app icons, sign-in screens, favicon, homepage
header, link previews, X avatar and X header all use it. `icon.svg` is the
source, `icon.png` its 1024 × 1024 render, and `mark.png` the same render without
the gradient, for placing on a larger sky. Do not redraw or recolor it.

The marketing page is a full-viewport painting, connecting
Luft (air) to the west wind in Botticelli's *The Birth of Venus*.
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

Use black `#191919` on white `#ffffff`, with `#696761` for secondary text.
Use Caveat for the wordmark and handwritten headings, and the platform's
Palatino/Georgia serif for readable body copy. Keep long passages out of the
handwritten face. Native apps keep their platform controls and text styles.

The marketing page leaves the painting's original colors intact, with cream
type and a subtle shade behind the text. It uses bold Arial/Helvetica for the
wordmark and caption, with the same system sans-serif for the note and controls.
It loads no web fonts. Keep the typography heavy and plain, without decorative
serifs or italic headlines, so the painting supplies the ornament.

Its artwork is Botticelli's public-domain *The Birth of Venus* (c. 1484–1486),
downloaded from [Wikimedia Commons](https://commons.wikimedia.org/wiki/File:Sandro_Botticelli_-_La_nascita_di_Venere_-_Google_Art_Project_-_edited.jpg)
and resized to 2600 pixels wide as `birth-of-venus.webp` (WebP quality 88).
The interactive adaptation uses four aligned 1583 × 993 layers: a reconstructed
landscape (`venus-landscape.webp`), the flying wind figures (`venus-wind.webp`),
Venus with her shell (`venus-figure.webp`), and the woman with the cloak
(`venus-shore.webp`). Painter extracted the figures onto transparency and filled
the landscape behind them. The foreground extraction was split with alpha masks;
the figure layers are lossless WebP, and the landscape uses WebP quality 90.

On fine-pointer devices, a script-free 7 × 7 hover field translates each layer
independently with eased motion. Foreground figures travel farther than the wind
figures; the landscape moves slightly in the opposite direction. The painting
does not tilt, and the typography stays fixed. A small overscan covers the edges,
and the filled landscape prevents duplicate silhouettes when figures move.
Pointer exit recenters the layers. Stillness, reduced-motion preferences, and
touch devices show the unmodified original without parallax. A native HTML
disclosure holds the product note and adaptation credit. The page uses no
JavaScript or third-party requests.

The self-hosted Caveat font and its SIL Open Font License live in
`../../luft-server/priv/static/brand/`. Source:
<https://github.com/google/fonts/tree/main/ofl/caveat>.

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
