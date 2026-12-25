#!/usr/bin/env python3
"""Regenerate the committed offline table using Apple's Foundation transliterator.
Run with --ascii pointing to the licensed Chinese MedDRA ASCII directory.
Only reads the source. Output stays under this repository's Resources directory.
Record the Swift/macOS version when regenerating: Apple's ICU data can change.
"""
import argparse
import json
from pathlib import Path
import subprocess
import zlib

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--ascii', type=Path, required=True)
args = parser.parse_args()
raw = subprocess.check_output(['swift', str(root / 'scripts/generate_pinyin.swift')])
all_readings = json.loads(raw)
characters = set('寻梅安泄搔峦仲奇荨咯')
for high in range(0xB0, 0xF8):
    for low in range(0xA1, 0xFF):
        try:
            characters.update(bytes([high, low]).decode('gb2312'))
        except UnicodeDecodeError:
            pass
for name in ('soc', 'hlgt', 'hlt', 'pt', 'llt'):
    characters.update((args.ascii / (name + '.asc')).read_text(encoding='utf-8'))
table = {c: all_readings[c] for c in sorted(characters) if c in all_readings}
content = json.dumps(table, ensure_ascii=False, separators=(',', ':'), sort_keys=True).encode()
compressed = zlib.compress(content, 9)
(root / 'Sources/MedDRACore/Resources/pinyin_core.zlib').write_bytes(compressed)
print(f'{len(table)} characters; {len(compressed)} compressed bytes')
