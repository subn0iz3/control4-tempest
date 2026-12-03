#!/usr/bin/env python3
"""Draw the WeatherFlow drivers' device icons with Pillow.

Writes www/icons/device_sm.png (16x16) and device_lg.png (32x32) for each driver: a sun
behind a cloud for the station, an antenna mast with broadcast arcs for the bridge, and
the Display's own cloudy weather icon (www/icons/weather/cloudy_300.png) for the Display.
Each icon is drawn at 512x512 and scaled down, so the small sizes stay smooth. The
proxy in each driver.xml points at these files.

Also writes each driver's documentation header, www/documentation/images/header.png:
the icon beside the driver's name, 96 px tall and as wide as the name needs. It is drawn\nat about twice the size the docs show it, so it stays sharp.
The bridge's header is copied to images/header.png for the repo README.

    python3 tools/make_icons.py
"""

from __future__ import annotations

import argparse
import math
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

CANVAS = 512
SIZES = {"device_sm.png": 16, "device_lg.png": 32}

SUN = (247, 181, 41, 255)
CLOUD = (236, 241, 247, 255)
CLOUD_EDGE = (120, 138, 160, 255)
MAST = (64, 112, 176, 255)
WAVES = (41, 160, 216, 255)


def station(draw: ImageDraw.ImageDraw) -> None:
    """A sun in the upper left, partly behind a cloud in the lower right."""
    cx, cy, r = 190, 190, 92
    for i in range(8):
        a = math.radians(i * 45 + 22.5)
        inner, outer = r + 26, r + 74
        draw.line(
            [
                (cx + inner * math.cos(a), cy + inner * math.sin(a)),
                (cx + outer * math.cos(a), cy + outer * math.sin(a)),
            ],
            fill=SUN,
            width=34,
        )
    draw.ellipse([cx - r, cy - r, cx + r, cy + r], fill=SUN)

    # The cloud: three puffs on a rounded base, outlined so it reads on light and dark.
    puffs = [(250, 330, 88), (348, 286, 108), (430, 352, 70)]
    base = [168, 330, 494, 470]
    edge = 16
    for x, y, pr in puffs:
        draw.ellipse(
            [x - pr - edge, y - pr - edge, x + pr + edge, y + pr + edge],
            fill=CLOUD_EDGE,
        )
    draw.rounded_rectangle(
        [base[0] - edge, base[1] - edge, base[2] + edge, base[3] + edge],
        radius=70 + edge,
        fill=CLOUD_EDGE,
    )
    for x, y, pr in puffs:
        draw.ellipse([x - pr, y - pr, x + pr, y + pr], fill=CLOUD)
    draw.rounded_rectangle(base, radius=70, fill=CLOUD)


def bridge(draw: ImageDraw.ImageDraw) -> None:
    """An antenna mast on a base, with two broadcast arcs on each side of its tip."""
    tip = (256, 170)
    draw.polygon([(256, 196), (176, 480), (336, 480)], fill=MAST)
    draw.polygon([(256, 280), (222, 480), (290, 480)], fill=(0, 0, 0, 0))
    draw.rounded_rectangle([140, 456, 372, 496], radius=20, fill=MAST)
    r = 44
    draw.ellipse([tip[0] - r, tip[1] - r, tip[0] + r, tip[1] + r], fill=WAVES)
    for radius in (110, 180):
        box = [tip[0] - radius, tip[1] - radius, tip[0] + radius, tip[1] + radius]
        draw.arc(box, start=-50, end=50, fill=WAVES, width=34)
        draw.arc(box, start=130, end=230, fill=WAVES, width=34)


def weather_icon(name: str):
    """A drawer that returns one of the Display's weather icons, read from its 300 px PNG."""

    def paint(_draw: ImageDraw.ImageDraw) -> Image.Image:
        root = Path(__file__).resolve().parent.parent
        path = root / "drivers" / "weatherflow_display" / "www" / "icons" / "weather"
        icon = Image.open(path / f"{name}_300.png").convert("RGBA")
        return icon.resize((CANVAS, CANVAS), Image.Resampling.LANCZOS)

    return paint


DRIVERS = {
    "weatherflow_station": station,
    "weatherflow_bridge": bridge,
    "weatherflow_display": weather_icon("cloudy"),
}
TITLES = {
    "weatherflow_station": "Station",
    "weatherflow_bridge": "Bridge",
    "weatherflow_display": "Display",
}

HEADER_HEIGHT = 96
HEADER_TEXT = (33, 49, 74, 255)
HEADER_ACCENT = (41, 160, 216, 255)
FONT_BOLD = "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"
FONT_REGULAR = "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"


def header(icon: Image.Image, title: str) -> Image.Image:
    """The icon on the left, then "WeatherFlow" in bold and the driver's title.

    The canvas is as wide as the text needs, so a long title is never cut off.
    """
    height = HEADER_HEIGHT
    side = height - 8
    bold = ImageFont.truetype(FONT_BOLD, 40)
    regular = ImageFont.truetype(FONT_REGULAR, 40)
    measure = ImageDraw.Draw(Image.new("RGBA", (1, 1)))
    gap = 18
    word = measure.textlength("WeatherFlow ", font=bold)
    width = int(side + gap + word + measure.textlength(title, font=regular) + 8)
    image = Image.new("RGBA", (width, height), (0, 0, 0, 0))
    image.alpha_composite(icon.resize((side, side), Image.Resampling.LANCZOS), (0, 4))
    draw = ImageDraw.Draw(image)
    x = side + gap
    y = (height - 40) // 2 - 6
    draw.text((x, y), "WeatherFlow", font=bold, fill=HEADER_TEXT)
    draw.text((x + word, y), title, font=regular, fill=HEADER_ACCENT)
    return image


def render(drawer) -> Image.Image:
    """The drawer's picture at CANVAS size: what it drew, or the image it returned."""
    image = Image.new("RGBA", (CANVAS, CANVAS), (0, 0, 0, 0))
    drawn = drawer(ImageDraw.Draw(image))
    return drawn if drawn is not None else image


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    root = Path(__file__).resolve().parent.parent
    parser.add_argument("--drivers", type=Path, default=root / "drivers")
    args = parser.parse_args(argv)

    for folder, drawer in DRIVERS.items():
        driver = args.drivers / folder
        if not driver.is_dir():
            print(f"no driver folder {driver}", file=sys.stderr)
            return 1
        big = render(drawer)
        out = driver / "www" / "icons"
        out.mkdir(parents=True, exist_ok=True)
        for name, size in SIZES.items():
            big.resize((size, size), Image.Resampling.LANCZOS).save(
                out / name, optimize=True
            )
            print(f"wrote {out / name} ({size}x{size})")
        banner = header(big, TITLES[folder])
        docs = driver / "www" / "documentation" / "images"
        docs.mkdir(parents=True, exist_ok=True)
        banner.save(docs / "header.png", optimize=True)
        print(f"wrote {docs / 'header.png'} {banner.size}")
        if folder == "weatherflow_bridge":
            top = args.drivers.parent / "images"
            top.mkdir(parents=True, exist_ok=True)
            banner.save(top / "header.png", optimize=True)
            print(f"wrote {top / 'header.png'} {banner.size}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
