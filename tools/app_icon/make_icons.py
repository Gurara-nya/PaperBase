"""Draws the app's icon and puts it where each platform looks for it.

    python tools/app_icon/make_icons.py

Two papers, and what the front one says as a small graph. Small sizes show
lines of text instead, as the graph would blur.
"""

import json
import math
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw

CLIENT = Path(__file__).resolve().parents[2] / 'client'
TOP, BOTTOM, INK = (64, 158, 255), (0, 100, 222), (10, 112, 236)


def scale_of(size):
    """How much larger to draw what is then scaled down to [size]."""
    return 8 if size <= 128 else 4 if size <= 300 else 2


def squircle(size, inset):
    """A mask in the shape the app's own corners have."""
    mask = Image.new('L', (size, size), 0)
    half = size / 2
    reach = half - inset
    points = []
    for step in range(720):
        angle = math.tau * step / 720
        x, y = math.cos(angle), math.sin(angle)
        points.append(
            (
                half + reach * math.copysign(abs(x) ** (2 / 5), x),
                half + reach * math.copysign(abs(y) ** (2 / 5), y),
            )
        )
    ImageDraw.Draw(mask).polygon(points, fill=255)
    return mask


def ground(size):
    column = Image.new('RGB', (1, size))
    for y in range(size):
        share = y / (size - 1)
        column.putpixel(
            (0, y),
            tuple(round(a + (b - a) * share) for a, b in zip(TOP, BOTTOM)),
        )
    return column.resize((size, size))


def papers(size, plain, reach=1.0):
    """The drawing alone. [reach] is the share of the icon it spreads over."""
    layer = Image.new('RGBA', (size, size), (255, 255, 255, 0))
    unit = size * reach

    def at(x, y):
        return size / 2 + (x - 0.5) * unit, size / 2 + (y - 0.5) * unit

    def sheet(x, y, alpha, wider=0.0):
        mask = Image.new('L', (size, size), 0)
        ImageDraw.Draw(mask).rounded_rectangle(
            (*at(x - wider, y - wider), *at(x + 0.42 + wider, y + 0.53 + wider)),
            radius=unit * (0.07 + wider),
            fill=alpha,
        )
        return mask

    white = Image.new('RGBA', (size, size), (255, 255, 255, 255))
    back, front = sheet(0.365, 0.16, 140), sheet(0.215, 0.31, 255)
    # The front one stands clear of the other by a line of the ground.
    layer.paste(white, mask=ImageChops.subtract(back, sheet(0.215, 0.31, 255, 0.014)))
    layer.paste(white, mask=front)
    draw = ImageDraw.Draw(layer)
    if plain:
        for y, end in ((0.45, 0.55), (0.565, 0.55), (0.68, 0.45)):
            draw.rounded_rectangle(
                (*at(0.30, y - 0.026), *at(end, y + 0.026)),
                radius=unit * 0.026,
                fill=INK,
            )
        return layer
    nodes = [(0.325, 0.455, 0.036), (0.525, 0.545, 0.050), (0.365, 0.705, 0.060)]
    for one, other in ((0, 1), (1, 2), (2, 0)):
        draw.line(
            (*at(*nodes[one][:2]), *at(*nodes[other][:2])),
            fill=INK,
            width=round(unit * 0.021),
        )
    for x, y, radius in nodes:
        left, top = at(x - radius, y - radius)
        right, bottom = at(x + radius, y + radius)
        draw.ellipse((left, top, right, bottom), fill=INK)
    return layer


def icon(size, *, inset=0.03, bleeds=False, reach=1.0):
    big = size * scale_of(size)
    picture = ground(big).convert('RGBA')
    picture.alpha_composite(papers(big, plain=size < 40, reach=reach))
    if not bleeds:
        picture.putalpha(squircle(big, big * inset))
    return picture.resize((size, size), Image.LANCZOS)


def windows():
    sizes = [16, 20, 24, 32, 40, 48, 64, 128, 256]
    pictures = [icon(size, inset=0.02) for size in sizes]
    pictures[-1].save(
        CLIENT / 'windows/runner/resources/app_icon.ico',
        sizes=[(size, size) for size in sizes],
        append_images=pictures[:-1],
    )


def android():
    res = CLIENT / 'android/app/src/main/res'
    for name, ratio in (
        ('mdpi', 1),
        ('hdpi', 1.5),
        ('xhdpi', 2),
        ('xxhdpi', 3),
        ('xxxhdpi', 4),
    ):
        icon(round(48 * ratio)).save(res / f'mipmap-{name}/ic_launcher.png')
        # A launcher cuts its own shape out of the middle two thirds.
        size = round(108 * ratio)
        front = papers(size * scale_of(size), plain=False, reach=0.66)
        front.resize((size, size), Image.LANCZOS).save(
            res / f'mipmap-{name}/ic_launcher_foreground.png'
        )
    folder = res / 'mipmap-anydpi-v26'
    folder.mkdir(exist_ok=True)
    (folder / 'ic_launcher.xml').write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
        '    <background android:drawable="@drawable/ic_launcher_background" />\n'
        '    <foreground android:drawable="@mipmap/ic_launcher_foreground" />\n'
        '</adaptive-icon>\n',
        encoding='utf-8',
    )
    (res / 'drawable/ic_launcher_background.xml').write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<shape xmlns:android="http://schemas.android.com/apk/res/android">\n'
        '    <gradient\n'
        '        android:angle="270"\n'
        f'        android:startColor="#{"%02X%02X%02X" % TOP}"\n'
        f'        android:endColor="#{"%02X%02X%02X" % BOTTOM}" />\n'
        '</shape>\n',
        encoding='utf-8',
    )


def apple(platform, **look):
    folder = CLIENT / platform / 'Runner/Assets.xcassets/AppIcon.appiconset'
    for entry in json.loads((folder / 'Contents.json').read_text())['images']:
        size = float(entry['size'].split('x')[0]) * int(entry['scale'][0])
        picture = icon(round(size), **look)
        if look.get('bleeds'):
            picture = picture.convert('RGB')
        picture.save(folder / entry['filename'])


if __name__ == '__main__':
    windows()
    android()
    # The system rounds the corners itself.
    apple('ios', bleeds=True)
    apple('macos', inset=0.098, reach=0.82)
    icon(256).save(CLIENT / 'assets/app_icon.png')
