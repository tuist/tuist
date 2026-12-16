#!/bin/bash
# Export Luft's own Painter artwork for native bundles and the marketing page.
# Requires Python 3 and Pillow 12 (python3 -m pip install Pillow==12.0.0).
set -euo pipefail
cd "$(dirname "$0")/.."
python3 - <<'PY'
from pathlib import Path

from PIL import Image, ImageDraw, ImageOps

icon_source = Image.open("brand/wind-star.png").convert("RGB")
icon_source = icon_source.resize((1024, 1024), Image.Resampling.LANCZOS)
web = Path("../luft-server/priv/static/brand")
web.mkdir(parents=True, exist_ok=True)

# Separate ink from paper for the monochrome wind-wave mark used on the X header and web.
wave_source = Image.open("brand/wind-wave.png").convert("RGB")
wave_source = wave_source.resize((1024, 1024), Image.Resampling.LANCZOS)
alpha = ImageOps.invert(wave_source.convert("L")).point(lambda value: 0 if value < 12 else value)
ink = Image.new("RGBA", wave_source.size, (25, 25, 25, 255))
ink.putalpha(alpha)
ink = ink.crop(alpha.getbbox())
ink.save(web / "wind-wave.webp", lossless=True, method=6)

wave_tile = Image.new("RGB", (1024, 1024), "white")
mark = ink.resize((800, round(800 * ink.height / ink.width)), Image.Resampling.LANCZOS)
wave_tile.paste(mark, (112, (1024 - mark.height) // 2), mark)
wave_tile.save(web / "wind-wave.png", optimize=True)

# App icon, browser favicon, and X avatar use the sculpted wind star.
icon_source.resize((64, 64), Image.Resampling.LANCZOS).save(web / "favicon.png", optimize=True)
icon_source.resize((400, 400), Image.Resampling.LANCZOS).save("brand/x-avatar.png", optimize=True)

# Keep X's avatar overlap area clear; use the monochrome wind-wave mark.
header = Image.new("RGB", (1500, 500), "white")
mark = ink.resize((380, round(380 * ink.height / ink.width)), Image.Resampling.LANCZOS)
header.paste(mark, (860, 170), mark)
header.save("brand/x-header.png", optimize=True)

# iOS applies its own mask. Keep its images opaque and square.
for path, size in [
    ("ios/Resources/AppIcon60x60@2x.png", 120),
    ("ios/Resources/AppIcon60x60@3x.png", 180),
    ("ios/Resources/AppIcon76x76@2x~ipad.png", 152),
]:
    icon_source.resize((size, size), Image.Resampling.LANCZOS).save(path, optimize=True)

# Desktop and legacy Android drawable icons have no automatic system mask.
# Draw at source resolution before downsampling to preserve smooth edges.
mask = Image.new("L", (1024, 1024))
ImageDraw.Draw(mask).rounded_rectangle((0, 0, 1023, 1023), radius=224, fill=255)
rounded = icon_source.convert("RGBA")
rounded.putalpha(mask)
for path in ["android/res/drawable-nodpi/app_icon.png", "gpui/resources/rounded-icon.png"]:
    rounded.resize((192, 192), Image.Resampling.LANCZOS).save(path, optimize=True)
# The Apple apps show the icon in their sign-in and empty states at 64pt.
for suffix, size in [("", 64), ("@2x", 128), ("@3x", 192)]:
    rounded.resize((size, size), Image.Resampling.LANCZOS).save(
        f"apple/Resources/Assets.xcassets/LuftIcon.imageset/LuftIcon{suffix}.png", optimize=True
    )

# An 824pt body on Apple's 1024pt grid keeps the Dock size consistent.
desktop = Image.new("RGBA", (1024, 1024))
body = rounded.resize((824, 824), Image.Resampling.LANCZOS)
desktop.paste(body, (100, 100))
desktop.save("macos/Resources/AppIcon.icns", format="ICNS")
desktop.resize((256, 256), Image.Resampling.LANCZOS).save("gpui/resources/icon.png", optimize=True)
PY
