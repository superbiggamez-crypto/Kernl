#!/usr/bin/env python3
"""Generate Kernl app icons and in-app logo from the source JPEG.

Produces:
  assets/branding/kernl_logo_source.jpg   - copy of the original source
  assets/branding/app_icon_1024.png       - 1024x1024 PNG, no alpha, no corners
  assets/branding/kernl_logo.png          - >=512px high-res logo (transparent bg)

Run from the repo root:
    python tool/make_icons.py
"""

import os
import sys
from pathlib import Path

from PIL import Image

REPO_ROOT = Path(__file__).resolve().parent.parent
BRANDING_DIR = REPO_ROOT / "assets" / "branding"
SOURCE = Path("C:/Users/AdamM11h/Downloads/Kernl.jfif")

# iOS app background (near-black used by the app).
APP_BG = (18, 18, 18, 255)


def ensure_dir(path: Path) -> None:
    path.mkdir(parents=True, exist_ok=True)


def load_source() -> Image.Image:
    if not SOURCE.exists():
        print(f"ERROR: source image not found: {SOURCE}")
        sys.exit(1)
    img = Image.open(SOURCE)
    return img.convert("RGBA")


def square_on_background(img: Image.Image, size: int, bg=APP_BG) -> Image.Image:
    """Centre `img` on a square canvas of `size` filled with `bg`.

    Keeps the aspect ratio (no stretching). The logo is scaled so its longest
    edge fits within 80% of the canvas so iOS corner rounding won't clip it.
    """
    canvas = Image.new("RGBA", (size, size), bg)
    # Fit within 80% of the canvas so rounded corners don't clip the logo.
    fit = int(size * 0.80)
    img.thumbnail((fit, fit), Image.LANCZOS)
    x = (size - img.width) // 2
    y = (size - img.height) // 2
    canvas.paste(img, (x, y), img)
    return canvas


def remove_alpha(img: Image.Image, bg=APP_BG) -> Image.Image:
    """Flatten an RGBA image onto a solid background (no alpha channel)."""
    if img.mode != "RGBA":
        img = img.convert("RGBA")
    background = Image.new("RGBA", img.size, bg)
    background.paste(img, (0, 0), img)
    return background.convert("RGB")


def main() -> None:
    ensure_dir(BRANDING_DIR)
    src = load_source()

    # 1. Copy the original source (untouched).
    source_dest = BRANDING_DIR / "kernl_logo_source.jpg"
    src.convert("RGB").save(source_dest, "JPEG", quality=92)
    print(f"Wrote {source_dest}")

    # 2. App icon: 1024x1024, no alpha, no corners, logo centred at 80%.
    icon = square_on_background(src, 1024)
    icon = remove_alpha(icon, APP_BG)
    icon_path = BRANDING_DIR / "app_icon_1024.png"
    icon.save(icon_path, "PNG", optimize=True)
    print(f"Wrote {icon_path} ({icon.size})")

    # 3. In-app logo: at least 512px, transparent background allowed.
    logo = src.copy()
    logo.thumbnail((1024, 1024), Image.LANCZOS)
    # Ensure at least 512px on the longest edge.
    if max(logo.size) < 512:
        logo = logo.resize((512, 512), Image.LANCZOS)
    logo_path = BRANDING_DIR / "kernl_logo.png"
    logo.save(logo_path, "PNG", optimize=True)
    print(f"Wrote {logo_path} ({logo.size})")

    print("Done.")


if __name__ == "__main__":
    main()
