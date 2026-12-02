"""Adds a white border to the pictures the README shows.
Reads docs/src/raw, writes docs/images. Run after build.mjs."""
from pathlib import Path
from PIL import Image, ImageDraw

here = Path(__file__).resolve().parent
raw, out = here / 'raw', here.parent / 'images'
out.mkdir(exist_ok=True)
shown = {'banner': 'claude-camera-banner', 'flow': 'flow', 'button': 'button',
         'iphone': 'iphone', 'mac-waiting': 'mac-waiting', 'mac-photo': 'mac-photo', 'mac-crop': 'mac-crop'}

for name, target in shown.items():
    im = Image.open(raw / f'{name}.png').convert('RGBA')
    # About 1 CSS pixel on the README page: full-width images show at ~880px, the Mac captures at 80%.
    shown_width = 704 if name.startswith('mac-') else 880
    b = max(2, round(im.width / shown_width))
    # Windows captured with rounded corners keep a rounded frame.
    r = 40 if im.getpixel((0, 0))[3] == 0 else 0
    frame = Image.new('RGBA', (im.width + 2 * b, im.height + 2 * b), (0, 0, 0, 0))
    ImageDraw.Draw(frame).rounded_rectangle([0, 0, frame.width - 1, frame.height - 1], r + b if r else 0, fill=(255, 255, 255, 255))
    frame.alpha_composite(im, (b, b))
    frame.save(out / f'{target}.png', optimize=True)
    print('framed', target)
