"""Recolor the Hozon icon's green card for each accent preset (iOS dark-mode system colors).

Usage, from the repository root: python3 docs/branding/recolor_icons.py . preview.png
Writes AppIcon-<Color>.appiconset for each preset and a preview sheet of all of them.
"""
import json
import os
import sys

import numpy as np
from PIL import Image

repo = sys.argv[1]
out_preview = sys.argv[2]
src = np.asarray(Image.open(os.path.join(repo, 'docs/branding/icon.png')).convert('RGB')).astype(np.float64)

G = np.array([97, 133, 50], dtype=np.float64)     # the card's green
W = np.array([234, 227, 213], dtype=np.float64)   # the cream cards

# Every pixel is green, cream or a blend of them with black: p = a*G + b*W (+ residual).
M = np.stack([G, W], axis=1)                      # 3x2
pinv = np.linalg.pinv(M)                          # 2x3
flat = src.reshape(-1, 3)
coef = flat @ pinv.T                              # N x 2
coef = np.clip(coef, 0, None)
recon = coef @ M.T
residual = flat - recon

presets = {
    'Blue': (0x0A, 0x84, 0xFF),
    'Indigo': (0x5E, 0x5C, 0xE6),
    'Purple': (0xBF, 0x5A, 0xF2),
    'Pink': (0xFF, 0x37, 0x5F),
    'Red': (0xFF, 0x45, 0x3A),
    'Orange': (0xFF, 0x9F, 0x0A),
    'Yellow': (0xFF, 0xD6, 0x0A),
    'Green': (0x30, 0xD1, 0x58),
    'Mint': (0x63, 0xE6, 0xE2),
    'Teal': (0x40, 0xC8, 0xE0),
    'Cyan': (0x64, 0xD2, 0xFF),
}

icons_dir = os.path.join(repo, 'iTorrent/Core/Assets/Assets.xcassets/AppIcons')
previews = [Image.fromarray(src.astype(np.uint8)).resize((160, 160), Image.LANCZOS)]
for name, color in presets.items():
    C = np.array(color, dtype=np.float64)
    out = coef[:, :1] * C + coef[:, 1:] * W + residual
    img = Image.fromarray(np.clip(out, 0, 255).round().astype(np.uint8).reshape(src.shape), 'RGB')
    folder = os.path.join(icons_dir, f'AppIcon-{name}.appiconset')
    os.makedirs(folder, exist_ok=True)
    for f in os.listdir(folder):
        os.remove(os.path.join(folder, f))
    filename = f'AppIcon-{name}.png'
    img.save(os.path.join(folder, filename), optimize=True)
    image = {'filename': filename, 'idiom': 'universal', 'platform': 'ios', 'size': '1024x1024'}
    dark = dict(image, appearances=[{'appearance': 'luminosity', 'value': 'dark'}])
    with open(os.path.join(folder, 'Contents.json'), 'w') as fh:
        json.dump({'images': [image, dark], 'info': {'author': 'xcode', 'version': 1}}, fh, indent=2)
        fh.write('\n')
    previews.append(img.resize((160, 160), Image.LANCZOS))

cols = 6
sheet = Image.new('RGB', (cols * 170, ((len(previews) + cols - 1) // cols) * 170), (128, 128, 128))
for i, p in enumerate(previews):
    sheet.paste(p, ((i % cols) * 170 + 5, (i // cols) * 170 + 5))
sheet.save(out_preview)
print('max residual', np.abs(residual).max(), 'mean', np.abs(residual).mean())
