#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Builds the web-sized artwork the site and the social cards use.

The README and the repository keep the full-resolution PNGs (docs/assets/*.png); this writes the
smaller siblings next to them, so a page load never ships a 2.4 MB illustration:

    hero-900.webp / hero-1800.webp        the overview illustration, two widths
    hero-1800.png                         fallback for a browser without WebP
    banner-{light,dark}-1440.webp/.png    the README banner, half resolution
    og.png                                1200×630 social card (Open Graph / Twitter)
    favicon-32.png, apple-touch-icon.png, icon-192.png, icon-512.png

    ./tools/optimize-site-images.py            # rewrite everything
    ./tools/optimize-site-images.py --check     # fail if an output is missing or stale

Needs Pillow (`python3 -m pip install --user pillow`).
"""
import hashlib
import json
import os
import sys

try:  # Pillow is only needed to render; --check runs in CI images that do not carry it.
    from PIL import Image, ImageDraw, ImageFont
    HAVE_PIL = True
except ImportError:  # pragma: no cover - the message below is the whole point
    HAVE_PIL = False

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
ASSETS = os.path.join(ROOT, "docs", "assets")

NIGHT = (14, 20, 48)
NIGHT_2 = (26, 35, 80)
GLOW = (126, 168, 255)
MUTED = (186, 199, 232)
WHITE = (255, 255, 255)

FONT_DISPLAY = "/System/Library/Fonts/HelveticaNeue.ttc"  # Bold at index 1
FONT_TEXT = "/System/Library/Fonts/Helvetica.ttc"  # Regular at index 0


def require_pillow():
    if not HAVE_PIL:
        sys.exit("Pillow is required to render the artwork: python3 -m pip install --user pillow")


def load_font(path, size, index=0):
    try:
        return ImageFont.truetype(path, size, index=index)
    except OSError:
        return ImageFont.truetype("/System/Library/Fonts/Supplemental/Arial.ttf", size)


def save(image, name, quality=86):
    path = os.path.join(ASSETS, name)
    if name.endswith(".webp"):
        image.save(path, "WEBP", quality=quality, method=6)
    elif name.endswith(".png"):
        image.save(path, "PNG", optimize=True)
    return path


def resized(image, width):
    ratio = width / image.width
    return image.resize((width, max(1, round(image.height * ratio))), Image.LANCZOS)


def gradient(width, height):
    """The site's night background, darkest at the top left."""
    image = Image.new("RGB", (width, height), NIGHT)
    draw = ImageDraw.Draw(image)
    for y in range(height):
        t = y / max(1, height - 1)
        color = tuple(round(NIGHT[i] + (NIGHT_2[i] - NIGHT[i]) * t) for i in range(3))
        draw.line([(0, y), (width, y)], fill=color)
    return image


def build_hero():
    require_pillow()
    hero = Image.open(os.path.join(ASSETS, "hero.png")).convert("RGBA")
    small = resized(hero, 900)
    large = resized(hero, 1800)
    save(small, "hero-900.webp")
    save(large, "hero-1800.webp")
    save(large, "hero-1800.png")


def build_screenshots():
    require_pillow()
    """The feature grid: 11 shots, each a UI render with flat areas that compress well as WebP."""
    folder = os.path.join(ASSETS, "screenshots")
    for name in sorted(os.listdir(folder)):
        if not name.endswith(".png"):
            continue
        source = Image.open(os.path.join(folder, name)).convert("RGBA")
        source.save(os.path.join(folder, name[:-4] + ".webp"), "WEBP", quality=84, method=6)


def build_banners():
    require_pillow()
    for name in ("light", "dark"):
        banner = Image.open(os.path.join(ASSETS, f"banner-{name}.png")).convert("RGBA")
        half = resized(banner, 1440)
        save(half, f"banner-{name}-1440.webp")
        save(half, f"banner-{name}-1440.png")


def build_icons():
    require_pillow()
    icon = Image.open(os.path.join(ASSETS, "icon-256.png")).convert("RGBA")
    for size, name in ((32, "favicon-32.png"), (180, "apple-touch-icon.png"),
                       (192, "icon-192.png"), (512, "icon-512.png")):
        resized(icon, size).save(os.path.join(ASSETS, name), "PNG", optimize=True)


def build_og():
    require_pillow()
    """1200×630, what Slack, X, LinkedIn and iMessage show for the link."""
    card = gradient(1200, 630)
    draw = ImageDraw.Draw(card)

    # A soft accent glow behind the icon, so the card does not read as a flat rectangle.
    glow = Image.new("RGBA", (700, 700), (0, 0, 0, 0))
    g = ImageDraw.Draw(glow)
    for i in range(120, 0, -1):
        alpha = round(26 * (1 - i / 120))
        g.ellipse([350 - i * 2.6, 350 - i * 2.6, 350 + i * 2.6, 350 + i * 2.6],
                  fill=GLOW + (alpha,))
    card.paste(glow, (-140, -180), glow)

    icon = Image.open(os.path.join(ASSETS, "icon-256.png")).convert("RGBA").resize((104, 104), Image.LANCZOS)
    card.paste(icon, (76, 68), icon)

    display = load_font(FONT_DISPLAY, 62, index=1)
    body = load_font(FONT_TEXT, 30)
    small = load_font(FONT_TEXT, 24)

    draw.text((196, 84), "AltSpace", font=display, fill=WHITE)
    draw.text((196, 152), "for macOS", font=body, fill=MUTED)

    headline = ["Every Space, window and app", "in one fluid overview."]
    y = 268
    for line in headline:
        draw.text((76, y), line, font=display, fill=WHITE)
        y += 78

    draw.text((76, 452), "Instant Space switching · window switcher · Exposé · Snap · Launchpad",
              font=small, fill=MUTED)
    draw.text((76, 500), "Free and open source (GPL-3.0) · macOS 14 or later", font=small, fill=GLOW)

    # The three fixed Space labels, as a quiet footer instead of a screenshot.
    chips = ["Work", "Design", "Code", "Chat", "Personal"]
    x = 76
    chip_font = load_font(FONT_TEXT, 20)
    for chip in chips:
        width = draw.textlength(chip, font=chip_font) + 30
        draw.rounded_rectangle([x, 552, x + width, 594], radius=21,
                               fill=(38, 49, 92), outline=(66, 82, 132))
        draw.text((x + 15, 561), chip, font=chip_font, fill=MUTED)
        x += width + 12

    save(card.convert("RGB"), "og.png")


def expected_outputs():
    """output name -> the PNG it is rendered from."""
    outputs = {
        "hero-900.webp": "hero.png",
        "hero-1800.webp": "hero.png",
        "hero-1800.png": "hero.png",
        "og.png": "icon-256.png",
        "favicon-32.png": "icon-256.png",
        "apple-touch-icon.png": "icon-256.png",
        "icon-192.png": "icon-256.png",
        "icon-512.png": "icon-256.png",
    }
    for name in ("light", "dark"):
        outputs[f"banner-{name}-1440.webp"] = f"banner-{name}.png"
        outputs[f"banner-{name}-1440.png"] = f"banner-{name}.png"
    folder = os.path.join(ASSETS, "screenshots")
    for name in sorted(os.listdir(folder)):
        if name.endswith(".png"):
            outputs[f"screenshots/{name[:-4]}.webp"] = f"screenshots/{name}"
    return outputs


MANIFEST = os.path.join(ASSETS, "artwork.json")


def source_hashes(outputs):
    """SHA-256 of every source PNG. Checked into the tree so --check is deterministic in CI,
    where checkout mtimes say nothing useful."""
    hashes = {}
    for source in sorted(set(outputs.values())):
        path = os.path.join(ASSETS, source)
        if not os.path.exists(path):
            continue
        with open(path, "rb") as handle:
            hashes[source] = hashlib.sha256(handle.read()).hexdigest()
    return hashes


def main():
    outputs = expected_outputs()
    if "--check" in sys.argv[1:]:
        problems = []
        for output in outputs:
            if not os.path.exists(os.path.join(ASSETS, output)):
                problems.append(f"missing: docs/assets/{output}")
        try:
            recorded = json.load(open(MANIFEST))["sources"]
        except (OSError, ValueError, KeyError):
            recorded = None
        if recorded is None:
            problems.append("missing: docs/assets/artwork.json (run tools/optimize-site-images.py)")
        elif recorded != source_hashes(outputs):
            changed = sorted(set(recorded.items()) ^ set(source_hashes(outputs).items()))
            problems.append("stale artwork: sources changed (" +
                            ", ".join({name for name, _ in changed}) +
                            "); run tools/optimize-site-images.py")
        for line in problems:
            print(line)
        sys.exit(1 if problems else 0)

    build_hero()
    build_screenshots()
    build_banners()
    build_icons()
    build_og()
    with open(MANIFEST, "w") as handle:
        json.dump({"sources": source_hashes(outputs)}, handle, indent=2, sort_keys=True)
        handle.write("\n")
    total = 0
    for name in outputs:
        path = os.path.join(ASSETS, name)
        size = os.path.getsize(path)
        total += size
        print(f"{size / 1024:7.1f} KB  docs/assets/{name}")
    print(f"{total / 1024:7.1f} KB  total")


if __name__ == "__main__":
    main()
