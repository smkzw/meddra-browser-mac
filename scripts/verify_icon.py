#!/usr/bin/env python3
"""Fail closed on transparent app-icon packaging and outer-ring pixels. Requires Pillow."""
import argparse
import json
from pathlib import Path
import plistlib
import subprocess
import tempfile
try:
    from PIL import Image
except ModuleNotFoundError as error:
    if error.name != 'PIL':
        raise
    raise SystemExit('图标校验需要 Pillow，请在当前 Python 环境运行 python3 -m pip install Pillow。') from None

def verify(app):
    app = Path(app)
    info = plistlib.loads((app/'Contents/Info.plist').read_bytes())
    assert info.get('CFBundleIconFile') == 'AppIcon'
    assert info.get('CFBundleIconName') == 'AppIcon'
    resources = app/'Contents/Resources'
    assets = json.loads(subprocess.check_output(['xcrun','assetutil','--info',str(resources/'Assets.car')]))
    icons = [a for a in assets if a.get('AssetType') == 'Icon Image']
    assert len(icons) == 10, f'Expected 10 asset icons, got {len(icons)}'
    assert all(a.get('Opaque') is False and a.get('Encoding') == 'ARGB' for a in icons)
    results = []
    with tempfile.TemporaryDirectory(prefix='meddra-icon-',dir='/tmp') as tmp:
        iconset = Path(tmp)/'AppIcon.iconset'
        subprocess.run(['iconutil','-c','iconset',str(resources/'AppIcon.icns'),'-o',str(iconset)],check=True)
        sizes = set()
        for file in sorted(iconset.glob('*.png')):
            original = Image.open(file)
            w,h = original.size
            if w not in (128,256,512,1024): continue
            assert 'A' in original.getbands(), 'Alpha channel missing'
            im = original.convert('RGBA'); pixels = im.load()
            alpha = im.getchannel('A'); box = alpha.getbbox(); assert box
            ratio = (box[2]-box[0])/w
            assert .78 <= ratio <= .84, (w,ratio)
            outer_white = 0
            for y in range(h):
                for x in range(w):
                    r,g,b,a = pixels[x,y]
                    if x < int(w*.02) or x >= w-int(w*.02) or y < int(h*.02) or y >= h-int(h*.02): assert a == 0
                    if x < w*.08 or x > w*.92 or y < h*.08 or y > h*.92:
                        outer_white += int(a == 255 and min(r,g,b) >= 245)
                    # The boundary must remain amber when composited on black, gray or white.
                    if 0 < a < 255:
                        for bg in (0,128,245):
                            rgb = tuple(round(c*a/255+bg*(1-a/255)) for c in (r,g,b))
                            assert rgb[0] >= rgb[2], 'Non-amber edge halo'
                        assert b < 100, 'White matte on antialiased edge'
            assert outer_white == 0
            sizes.add(w);results.append(dict(size=w,fillRatio=ratio,outerWhite=outer_white))
        assert sizes == {128,256,512,1024}
    return dict(assetIcons=len(icons),pixels=results)
if __name__ == '__main__':
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('app')
    print(json.dumps(verify(parser.parse_args().app),sort_keys=True))
