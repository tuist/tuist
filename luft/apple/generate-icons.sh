#!/bin/bash
# Export Luft's icon artwork for native bundles and the web.
# Requires Python 3 and Pillow 12 (python3 -m pip install Pillow==12.0.0).
set -euo pipefail
cd "$(dirname "$0")/.."
python3 - <<'PY'
from pathlib import Path

from PIL import Image, ImageDraw

icon_source = Image.open("brand/icon.png").convert("RGB")
icon_source = icon_source.resize((1024, 1024), Image.Resampling.LANCZOS)
web = Path("../luft-server/priv/static/brand")
web.mkdir(parents=True, exist_ok=True)

def sky(size):
    """The icon's vertical gradient, at any size."""
    stops = [(0x7C, 0xC8, 0xFF), (0x3F, 0x8F, 0xF2), (0x1B, 0x52, 0xCF)]
    strip = Image.new("RGB", (1, 3))
    strip.putdata(stops)
    # Sample from the center of the first stop to the center of the last.
    return strip.resize(size, Image.Resampling.BILINEAR, box=(0, 0.5, 1, 2.5))


def banner(size, mark_height, center):
    image = sky(size)
    mark = Image.open("brand/mark.png").resize((mark_height, mark_height), Image.Resampling.LANCZOS)
    image.paste(mark, (center[0] - mark_height // 2, center[1] - mark_height // 2), mark)
    return image


icon_source.resize((400, 400), Image.Resampling.LANCZOS).save("brand/x-avatar.png", optimize=True)
# Keep the left side clear, where X overlaps the avatar.
banner((1500, 500), 440, (1090, 250)).save("brand/x-header.png", optimize=True)
# Shown when someone shares a link to luft.work.
banner((1200, 630), 560, (600, 315)).save(web / "share.png", optimize=True)
# iOS masks the home-screen icon of a saved web page itself.
icon_source.resize((180, 180), Image.Resampling.LANCZOS).save(web / "apple-touch-icon.png", optimize=True)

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
rounded.resize((192, 192), Image.Resampling.LANCZOS).save(web / "icon.png", optimize=True)
rounded.resize((64, 64), Image.Resampling.LANCZOS).save(web / "favicon.png", optimize=True)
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
