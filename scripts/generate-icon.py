#!/usr/bin/env python3
"""Render LightSave's original white, softly dimensional iOS icon.

Requires Pillow. iOS applies its own outer corner mask; the delivered PNG is
opaque RGB, not an imitation system badge. Pass --replace after inspecting an
existing render. This script owns only AppIcon.appiconset, not the catalog root.
"""
from pathlib import Path
import argparse
import json
from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageOps

ROOT = Path(__file__).resolve().parents[1]
ICONSET = ROOT / 'LinkVideo/Resources/Assets.xcassets/AppIcon.appiconset'
TARGET = ICONSET / 'AppIcon-1024.png'
SCALE = 3
SIZE = 1024 * SCALE


def rect(values):
    return tuple(round(value * SCALE) for value in values)


def points(values):
    return [(round(x * SCALE), round(y * SCALE)) for x, y in values]


def layer():
    return Image.new('RGBA', (SIZE, SIZE))


def rounded_mask(bounds, radius):
    mask = Image.new('L', (SIZE, SIZE))
    ImageDraw.Draw(mask).rounded_rectangle(rect(bounds), radius=round(radius * SCALE), fill=255)
    return mask


def gradient(bounds, radius, top, bottom):
    mask = rounded_mask(bounds, radius)
    x1, y1, x2, y2 = rect(bounds)
    ramp = Image.linear_gradient('L').resize((max(1, x2-x1), max(1, y2-y1)))
    fill = ImageOps.colorize(ramp, top, bottom).convert('RGBA')
    image = layer()
    image.paste(fill, (x1, y1))
    image.putalpha(mask)
    return image


def composite(base, image):
    return Image.alpha_composite(base, image)


def shadow(mask, color, blur, offset=(0, 0)):
    shifted = Image.new('L', (SIZE, SIZE))
    shifted.paste(mask, (round(offset[0]*SCALE), round(offset[1]*SCALE)))
    shifted = shifted.filter(ImageFilter.GaussianBlur(blur*SCALE))
    shifted = shifted.point(lambda value: round(value * color[3] / 255))
    result = Image.new('RGBA', (SIZE, SIZE), color[:3] + (0,))
    result.putalpha(shifted)
    return result


def rotate(image, angle, center):
    return image.rotate(angle, resample=Image.Resampling.BICUBIC,
                        center=(round(center[0]*SCALE), round(center[1]*SCALE)))


def bezier(start, control1, control2, end, steps=80):
    result = []
    for index in range(steps+1):
        t = index/steps
        mt = 1-t
        result.append((mt**3*start[0]+3*mt**2*t*control1[0]+3*mt*t**2*control2[0]+t**3*end[0],
                       mt**3*start[1]+3*mt**2*t*control1[1]+3*mt*t**2*control2[1]+t**3*end[1]))
    return result


def rounded_line(draw, path, color, width):
    draw.line(points(path), fill=color, width=round(width*SCALE), joint='curve')
    radius = width/2
    for x, y in [path[0], path[-1]]:
        draw.ellipse(rect((x-radius,y-radius,x+radius,y+radius)), fill=color)


def render():
    # Large clean white margin is intentional, including all four outer corners.
    canvas = Image.new('RGBA', (SIZE, SIZE), '#FFFFFF')

    # Restrained ground contact, not a colored full-canvas glow.
    ground = Image.new('L', (SIZE, SIZE))
    ImageDraw.Draw(ground).ellipse(rect((235,748,815,817)), fill=125)
    canvas = composite(canvas, shadow(ground, (71,96,121,38), 24))

    # A softly translucent lavender sheet behind the main photographic tile.
    back = gradient((314,227,797,665), 73, '#E5E0FF', '#C5BCEE')
    edge = ImageDraw.Draw(back)
    edge.rounded_rectangle(rect((314,227,797,665)), radius=73*SCALE,
                           outline=(255,255,255,178), width=3*SCALE)
    back = rotate(back, -11, (555,446))
    canvas = composite(canvas, shadow(back.getchannel('A'), (111,104,160,40), 20, (5,18)))
    canvas = composite(canvas, back)

    # The main object has a porcelain rim, subtle bevel, and an airy aqua inset.
    front = gradient((211,304,755,766), 78, '#FFFFFF', '#F2F8FA')
    draw = ImageDraw.Draw(front)
    draw.rounded_rectangle(rect((211,304,755,766)), radius=78*SCALE,
                           outline=(223,233,238,255), width=2*SCALE)
    inset_bounds = (250,344,716,652)
    art = gradient(inset_bounds, 44, '#C4F3F0', '#72D7D7')
    scene = layer()
    scene_draw = ImageDraw.Draw(scene)
    # A pearl-like sun, entirely original geometric construction.
    sun_shadow = Image.new('L', (SIZE, SIZE))
    ImageDraw.Draw(sun_shadow).ellipse(rect((585,387,642,444)), fill=255)
    scene = composite(scene, shadow(sun_shadow, (30,128,137,34), 8, (0,6)))
    scene_draw = ImageDraw.Draw(scene)
    scene_draw.ellipse(rect((581,380,644,443)), fill='#F9FFFF')
    scene_draw.arc(rect((585,384,641,440)), 205, 290, fill=(255,255,255,240), width=3*SCALE)
    # Soft sculpted ridges replace the old sharp stock-photo mountain motif.
    ridge1 = bezier((238,598),(320,580),(336,441),(406,479))
    ridge1 += bezier((406,479),(453,502),(467,581),(516,563))
    ridge1 += bezier((516,563),(572,535),(587,490),(628,517))
    ridge1 += bezier((628,517),(663,538),(692,575),(728,587))
    scene_draw.polygon(points(ridge1+[(728,668),(238,668)]), fill='#4BBFBE')
    ridge2 = bezier((240,647),(330,605),(372,541),(429,579))
    ridge2 += bezier((429,579),(503,629),(548,552),(603,583))
    ridge2 += bezier((603,583),(659,616),(690,613),(731,630))
    scene_draw.polygon(points(ridge2+[(731,668),(240,668)]), fill='#159FA8')
    scene.putalpha(ImageChops.multiply(scene.getchannel('A'), rounded_mask(inset_bounds,44)))
    art = composite(art, scene)
    front = composite(front, art)
    draw = ImageDraw.Draw(front)
    # One quiet capsule line suggests an album without typography or decoration noise.
    draw.rounded_rectangle(rect((258,697,407,711)), radius=7*SCALE, fill='#D5E8EB')
    draw.rounded_rectangle(rect((258,697,335,703)), radius=3*SCALE, fill='#E3F0F2')
    front = rotate(front, 7, (483,535))
    canvas = composite(canvas, shadow(front.getchannel('A'), (40,76,95,35), 28, (0,22)))
    canvas = composite(canvas, shadow(front.getchannel('A'), (45,82,99,24), 5, (0,5)))
    canvas = composite(canvas, front)

    # Compact integrated download gesture. No circle, notification, or system badge.
    arrow_mask = Image.new('L', (SIZE,SIZE))
    mask_draw = ImageDraw.Draw(arrow_mask)
    rounded_line(mask_draw, [(734,620),(734,724)], 255, 30)
    rounded_line(mask_draw, [(690,686),(734,731),(778,686)], 255, 30)
    rounded_line(mask_draw, [(677,772),(677,783),(791,783),(791,772)], 255, 19)
    halo = arrow_mask.filter(ImageFilter.MaxFilter(25))
    white_rim = Image.new('RGBA',(SIZE,SIZE),'#FFFFFF')
    white_rim.putalpha(halo)
    canvas = composite(canvas, shadow(halo, (36,99,112,32), 11, (0,7)))
    canvas = composite(canvas, white_rim)
    arrow_fill = ImageOps.colorize(Image.linear_gradient('L').resize((SIZE,SIZE)), '#50D1CA', '#0497A4').convert('RGBA')
    arrow_fill.putalpha(arrow_mask)
    canvas = composite(canvas, shadow(arrow_mask, (3,115,130,70), 0.8, (0,6)))
    canvas = composite(canvas, arrow_fill)
    # Small glint on the stem emphasizes depth without a shiny plastic effect.
    highlight = ImageDraw.Draw(canvas)
    rounded_line(highlight, [(727,630),(727,670)], (186,249,239,165), 4)

    return canvas.convert('RGB').resize((1024,1024),Image.Resampling.LANCZOS)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--replace', action='store_true', help='Replace an icon that has already been inspected.')
    args = parser.parse_args()
    if TARGET.exists() and not args.replace:
        raise SystemExit('Icon exists. Inspect it, then run again with --replace.')
    ICONSET.mkdir(parents=True, exist_ok=True)
    icon = render()
    assert icon.mode == 'RGB' and icon.size == (1024,1024)
    for corner in [(0,0),(1023,0),(0,1023),(1023,1023)]:
        assert icon.getpixel(corner) == (255,255,255)
    icon.save(TARGET, optimize=True)
    (ICONSET/'Contents.json').write_text(json.dumps({
        'images':[{'filename':TARGET.name,'idiom':'universal','platform':'ios','size':'1024x1024'}],
        'info':{'author':'xcode','version':1}},indent=2)+'\n')
    print(TARGET)
    print('Original white-background design; 1024x1024 RGB PNG; no alpha, text, borrowed assets, or system badges.')


if __name__ == '__main__':
    main()
