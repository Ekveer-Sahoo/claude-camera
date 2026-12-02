"""Frames the pictures the README shows: a thin white border and G2 (squircle) corners.
Reads docs/src/raw, writes docs/images. Run after build.mjs."""
import hashlib, re
from pathlib import Path
import numpy as np
from PIL import Image, ImageChops

here = Path(__file__).resolve().parent
raw, out = here / 'raw', here.parent / 'images'
out.mkdir(exist_ok=True)
shown = {'banner': 'claude-camera-banner', 'flow': 'flow', 'button': 'button',
         'iphone': 'iphone', 'mac-waiting': 'mac-waiting', 'mac-photo': 'mac-photo', 'mac-crop': 'mac-crop'}

CORNER_CSS = 16   # corner radius as it appears on the page
BORDER_CSS = 1    # border width as it appears on the page
EXPONENT = 5      # superellipse exponent: > 2 keeps curvature continuous where the curve meets the edge


def corner_tile(r, ss=4):
    """Top-left corner of a superellipse corner, r x r, anti-aliased by supersampling."""
    size = r * ss
    ys, xs = np.mgrid[0:size, 0:size]
    d = ((size - xs - 0.5) / size) ** EXPONENT + ((size - ys - 0.5) / size) ** EXPONENT
    tile = Image.fromarray(((d <= 1) * 255).astype('uint8'))
    return tile.resize((r, r), Image.LANCZOS)


def squircle_mask(w, h, r):
    r = min(r, w // 2, h // 2)
    m = Image.new('L', (w, h), 255)
    t = corner_tile(r)
    m.paste(t, (0, 0))
    m.paste(t.transpose(Image.FLIP_LEFT_RIGHT), (w - r, 0))
    m.paste(t.transpose(Image.FLIP_TOP_BOTTOM), (0, h - r))
    m.paste(t.transpose(Image.ROTATE_180), (w - r, h - r))
    return m


for name, target in shown.items():
    im = Image.open(raw / f'{name}.png').convert('RGBA')
    # Full-width pictures show at about 880px on the page, the Mac captures at 80% of that.
    scale = im.width / (704 if name.startswith('mac-') else 880)
    b = max(2, round(BORDER_CSS * scale))
    r = round(CORNER_CSS * scale)
    inner = im.copy()
    inner.putalpha(ImageChops.multiply(im.getchannel('A'), squircle_mask(im.width, im.height, r)))
    fw, fh = im.width + 2 * b, im.height + 2 * b
    frame = Image.new('RGBA', (fw, fh), (255, 255, 255, 255))
    frame.putalpha(squircle_mask(fw, fh, r + b))
    frame.alpha_composite(inner, (b, b))
    # The file name carries a hash of the picture, so GitHub's image cache can never serve an old one.
    tmp = out / f'{target}.tmp.png'
    frame.save(tmp, optimize=True)
    tag = hashlib.sha1(tmp.read_bytes()).hexdigest()[:8]
    for old in out.glob(f'{target}*.png'):
        old.unlink() if old != tmp else None
    final = out / f'{target}.{tag}.png'
    tmp.rename(final)
    readme = here.parent.parent / 'README.md'
    text = readme.read_text()
    text = re.sub(rf'docs/images/{re.escape(target)}(\.[0-9a-f]{{8}})?\.png(\?v=\d+)?', f'docs/images/{final.name}', text)
    readme.write_text(text)
    print('framed', final.name)
