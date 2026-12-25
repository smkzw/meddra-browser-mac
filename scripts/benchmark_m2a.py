#!/usr/bin/env python3
"""Read-only licensed dictionary benchmark. Uses independent release executables.
All cache data is confined to TemporaryDirectory and removed, even on failure.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('dictionary_root', type=Path)
parser.add_argument('--test', action='store_true')
args = parser.parse_args()
# Hash ASC inputs, including synonym data; avoid walking any Git working trees.
files = []
queue = [(args.dictionary_root, 0)]
visited = 0
while queue and visited < 4000:
    folder, depth = queue.pop(0)
    visited += 1
    for child in sorted(folder.iterdir()):
        if child.is_symlink():
            continue
        if child.is_file() and child.suffix.lower() == '.asc':
            files.append(child)
        elif child.is_dir() and depth < 6 and not child.name.startswith('.') and not (child / '.git').exists():
            queue.append((child, depth + 1))

def snapshot():
    return {str(p): (p.stat().st_size, p.stat().st_mtime_ns,
                    hashlib.sha256(p.read_bytes()).hexdigest()) for p in files}

before = snapshot()
subprocess.run(['swift', 'build', '-c', 'release'], cwd=root, check=True)
binary = root / '.build/release/MedDRABenchmark'
try:
    with tempfile.TemporaryDirectory(prefix='meddra-m2a-') as temporary:
        index = str(Path(temporary) / '29.1.mdx2')
        golden = str(root / 'Tests/MedDRACoreTests/Resources/golden_clinical_queries.json')
        for mode in [('build', index, str(args.dictionary_root)), ('read', index), ('read', index, golden)]:
            subprocess.run([str(binary), *mode], cwd=root, check=True)
        if args.test:
            test_cache = Path(temporary) / "test-build"
            test_cache.mkdir()
            env = dict(os.environ, MEDDRA_EXISTING_INDEX=index,
                       MEDDRA_BENCHMARK_ROOT=str(args.dictionary_root),
                       MEDDRA_BENCHMARK_CACHE=str(test_cache))
            subprocess.run(['swift', 'test', '-c', 'release'], cwd=root, env=env, check=True)
finally:
    if snapshot() != before:
        raise SystemExit('SOURCE INTEGRITY CHECK FAILED')
    print(f'SOURCE_READONLY_VERIFIED {len(files)} ASC files: SHA-256, size and mtime unchanged')
