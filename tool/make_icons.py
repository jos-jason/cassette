#!/usr/bin/env python3
"""Makes the selectable app icons from assets/icon_source/watercolor.webp and
the original iOS icon. Needs Pillow. Run from the repo root."""
import json, os
from PIL import Image, ImageDraw

ORIGINAL = Image.open('ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-1024x1024@1x.png').convert('RGB')
WATER = Image.open('assets/icon_source/watercolor.webp').convert('RGB')
CREAM = WATER.getpixel((20, 20))
RES = 'android/app/src/main/res'
S = 4  # supersampling for smooth edges

# The cassette alone: the part of the original that is all black and white lines.
GLYPH = ORIGINAL.crop((60, 210, 964, 814))
# The painted circle with a little of the paper round it.
ART = WATER.crop((286, 270, 986, 970))


def square(art, width, size, bg):
    """[art] scaled to [width] of a [size] square, centred on [bg]."""
    out = Image.new('RGB', (size, size), bg)
    w = round(size * width)
    h = round(w * art.height / art.width)
    out.paste(art.resize((w, h), Image.LANCZOS), ((size - w) // 2, (size - h) // 2))
    return out


def masked(img, size, inset, radius):
    """[img] cut to a rounded square (radius .5 = a circle) with clear margin."""
    big = size * S
    a, b = round(big * inset), big - round(big * inset)
    mask = Image.new('L', (big, big), 0)
    ImageDraw.Draw(mask).rounded_rectangle((a, a, b - 1, b - 1), radius=(b - a) * radius, fill=255)
    out = Image.new('RGBA', (size, size), (0, 0, 0, 0))
    body = Image.new('RGB', (size, size), img.getpixel((0, 0)))
    inner = size - 2 * round(size * inset)
    body.paste(img.resize((inner, inner), Image.LANCZOS), (round(size * inset),) * 2)
    out.paste(body, (0, 0), mask.resize((size, size), Image.LANCZOS))
    return out


def save(img, path):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    img.save(path)


# Android: adaptive icons (108dp = 432px at xxxhdpi), the middle 66dp is safe.
save(square(ART, 0.66, 432, CREAM), f'{RES}/mipmap-xxxhdpi/ic_watercolor_foreground.png')
save(square(GLYPH, 0.51, 432, (0, 0, 0)), f'{RES}/mipmap-xxxhdpi/ic_round_foreground.png')
water_circle = square(ART, 0.94, 1024, CREAM)
round_black = square(GLYPH, 0.74, 1024, (0, 0, 0))
save(masked(water_circle, 192, 0.04, 0.5), f'{RES}/mipmap-xxxhdpi/ic_launcher_watercolor.png')
save(masked(round_black, 192, 0.04, 0.5), f'{RES}/mipmap-xxxhdpi/ic_launcher_round.png')

# iOS: one full square; the system rounds it.
ios = 'ios/Runner/Assets.xcassets/AppIconWatercolor.appiconset'
save(square(ART, 0.86, 1024, CREAM), f'{ios}/icon.png')
with open(f'{ios}/Contents.json', 'w') as f:
    json.dump({'images': [{'filename': 'icon.png', 'idiom': 'universal', 'platform': 'ios', 'size': '1024x1024'}],
               'info': {'author': 'xcode', 'version': 1}}, f, indent=2)
    f.write('\n')

# Previews for the picker; the Mac also uses the watercolor one in the Dock.
save(masked(ORIGINAL, 512, 0.0, 0.22), 'assets/app_icons/original.png')
save(masked(square(ART, 0.9, 1024, CREAM), 512, 0.09, 0.22), 'assets/app_icons/watercolor.png')
save(masked(round_black, 512, 0.0, 0.5), 'assets/app_icons/round.png')
