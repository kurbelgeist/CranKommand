#!/usr/bin/env python3
"""Generate CranKommand launcher cards from the finished banner illustration.

The high-resolution illustrated banner has effectively the same aspect ratio as
a Playdate launcher card, so the complete scene survives the downscale.

Outputs:
  source/images/card.png
  source/images/card-pressed.png
  source/images/card-highlighted/1.png ... 10.png
  source/images/card-highlighted/animation.txt
  card_3x.png

Run from any directory with: python3 generate_cards.py
"""

import os

from PIL import Image, ImageOps


ROOT = os.path.dirname(os.path.abspath(__file__))
IMAGES = os.path.join(ROOT, "source", "images")
HIGHLIGHT = os.path.join(IMAGES, "card-highlighted")
BANNER = os.path.join(ROOT, "CranKommand-banner3.png")

CARD_W, CARD_H = 350, 155
HIGHLIGHT_FRAMES = 10
MAX_ZOOM = 0.04


def crop_to_ratio(image, ratio):
    """Return the largest centred crop of image with the requested ratio."""
    width, height = image.size
    if width / height > ratio:
        crop_width = int(height * ratio)
        left = (width - crop_width) // 2
        return image.crop((left, 0, left + crop_width, height))

    crop_height = int(width / ratio)
    top = (height - crop_height) // 2
    return image.crop((0, top, width, top + crop_height))


def prepare_banner(image):
    """Convert to full-range greyscale for Playdate's 1-bit compiler."""
    return ImageOps.autocontrast(image.convert("L"), cutoff=1)


def make_card(source):
    card = source.resize((CARD_W, CARD_H), Image.Resampling.LANCZOS)
    card.save(os.path.join(IMAGES, "card.png"))
    ImageOps.invert(card).save(os.path.join(IMAGES, "card-pressed.png"))


def make_highlight_frames(source):
    """Create the same subtle looped zoom used by CrankAttack."""
    width, height = source.size
    for index in range(HIGHLIGHT_FRAMES):
        position = index / (HIGHLIGHT_FRAMES - 1)
        pulse = 1 - abs(position * 2 - 1)
        trim = MAX_ZOOM * pulse
        box = (
            int(width * trim / 2),
            int(height * trim / 2),
            int(width * (1 - trim / 2)),
            int(height * (1 - trim / 2)),
        )
        frame = source.crop(box).resize(
            (CARD_W, CARD_H), Image.Resampling.LANCZOS
        )
        frame.save(os.path.join(HIGHLIGHT, f"{index + 1}.png"))

    with open(
        os.path.join(HIGHLIGHT, "animation.txt"), "w", encoding="utf-8"
    ) as animation:
        animation.write("loopCount = 0\n")
        animation.write(
            "frames = "
            + ", ".join(str(index + 1) for index in range(HIGHLIGHT_FRAMES))
            + "\n"
        )


def make_marketing_card(source):
    preview = source.resize((CARD_W * 3, CARD_H * 3), Image.Resampling.LANCZOS)
    preview.save(os.path.join(ROOT, "card_3x.png"))


def main():
    os.makedirs(HIGHLIGHT, exist_ok=True)
    with Image.open(BANNER) as banner:
        source = prepare_banner(crop_to_ratio(banner, CARD_W / CARD_H))

    make_card(source)
    make_highlight_frames(source)
    make_marketing_card(source)
    print(f"wrote CranKommand card assets to {IMAGES}")


if __name__ == "__main__":
    main()
