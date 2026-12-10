#!/usr/bin/env python3
"""Resize the supplied DouCun logo into the iPhone/iPad AppIcon slots.

Uses macOS sips. The artwork must be square and opaque; its full canvas is
preserved. With no --source, regenerate all sizes from AppIcon-1024.png.
"""
from pathlib import Path
import argparse
import json
import shutil
import struct
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
ICONSET = ROOT / 'DouCun/Resources/Assets.xcassets/AppIcon.appiconset'
TARGET = ICONSET / 'AppIcon-1024.png'


def png_dimensions(path):
    data = path.read_bytes()
    assert data[:8] == b'\x89PNG\r\n\x1a\n' and data[12:16] == b'IHDR'
    return struct.unpack('>II', data[16:24])


def resize(source, output, pixels):
    subprocess.run(['/usr/bin/sips', '--setProperty', 'format', 'png',
                    '--resampleHeightWidth', str(pixels), str(pixels),
                    str(source), '--out', str(output)],
                   check=True, stdout=subprocess.DEVNULL)
    assert png_dimensions(output) == (pixels, pixels)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source', type=Path, default=TARGET)
    args = parser.parse_args()
    source = args.source.resolve()
    dimensions = png_dimensions(source)
    if dimensions[0] != dimensions[1]:
        raise SystemExit('The icon source must be square; no automatic crop is applied.')
    properties = subprocess.check_output(['/usr/bin/sips', '-g', 'hasAlpha', str(source)], text=True)
    if 'hasAlpha: no' not in properties:
        raise SystemExit('The icon source must be opaque.')
    images = []
    for idiom, points, scales in [
        ('iphone', [20, 29, 40, 60], [2, 3]),
        ('ipad', [20, 29, 40, 76], [1, 2]),
        ('ipad', [83.5], [2]),
        ('ios-marketing', [1024], [1]),
    ]:
        for size in points:
            for scale in scales:
                pixels = round(size * scale)
                images.append({'filename': f'AppIcon-{pixels}.png', 'idiom': idiom,
                               'scale': f'{scale}x', 'size': f'{size}x{size}'})
    ICONSET.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='doucun-icons-') as directory:
        staged = Path(directory)
        master = staged / TARGET.name
        if dimensions == (1024, 1024):
            shutil.copy2(source, master)
        else:
            resize(source, master, 1024)
        for pixels in sorted({round(float(item['size'].split('x')[0]) * int(item['scale'][0])) for item in images}):
            output = staged / f'AppIcon-{pixels}.png'
            if pixels != 1024:
                resize(master, output, pixels)
            shutil.copy2(output, ICONSET / output.name)
    (ICONSET / 'Contents.json').write_text(json.dumps({
        'images': images, 'info': {'author': 'xcode', 'version': 1}}, indent=2) + '\n')
    print(json.dumps({'master': str(TARGET), 'slots': len(images),
                      'pixelSizes': sorted({round(float(i['size'].split('x')[0]) * int(i['scale'][0])) for i in images}),
                      'squareCanvasPreserved': True, 'alpha': False}))


if __name__ == '__main__':
    main()
