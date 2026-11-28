#!/usr/bin/env python3
"""Generate launch screen images for iOS."""
from PIL import Image
from pathlib import Path

LOGO = Path("C:/Users/AdamM11h/Documents/Kernl_Flutter/assets/branding/kernl_logo.png")
DEST_DIR = Path("C:/Users/AdamM11h/Documents/Kernl_Flutter/ios/Runner/Assets.xcassets/LaunchImage.imageset")
BG = (18, 18, 18, 255)

sizes = [120, 240, 360]

def main():
    logo = Image.open(LOGO).convert("RGBA")
    DEST_DIR.mkdir(parents=True, exist_ok=True)

    for size in sizes:
        canvas = Image.new("RGBA", (size, size), BG)
        fit = int(size * 0.85)
        thumb = logo.copy()
        thumb.thumbnail((fit, fit), Image.LANCZOS)
        x = (size - thumb.width) // 2
        y = (size - thumb.height) // 2
        canvas.paste(thumb, (x, y), thumb)
        canvas = canvas.convert("RGB")

        if size == 120:
            fname = "LaunchImage.png"
        elif size == 240:
            fname = "LaunchImage@2x.png"
        else:
            fname = "LaunchImage@3x.png"

        canvas.save(DEST_DIR / fname, "PNG")
        print(f"Wrote {fname} ({size}x{size})")

if __name__ == "__main__":
    main()
