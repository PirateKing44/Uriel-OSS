#!/usr/bin/env python3
"""Scan unpacked release files against a private list, without logging values."""
from pathlib import Path
from urllib.parse import quote
import mmap
import os
import sys

if len(sys.argv) < 3:
    sys.exit('Usage: scan-artifacts.py PRIVATE_LIST DIRECTORY ...')
source = Path(sys.argv[1]).resolve(strict=True)
if Path(__file__).resolve().parents[1] in source.parents:
    sys.exit('Keep the scan list outside the repository.')
markers = set()
for line in source.read_text().splitlines():
    if line.strip() and not line.startswith('#'):
        for variant in (line, quote(line), quote(line, safe='')):
            markers.update([variant.encode(), variant.encode('utf-16-le')])
if not markers:
    sys.exit('Empty scan list')
count = 0
for folder in sys.argv[2:]:
    root = Path(folder).resolve(strict=True)
    if not root.is_dir():
        sys.exit('Expected unpacked artifact directory')
    for directory, folders, files in os.walk(root, onerror=lambda e: sys.exit(str(e))):
        for name in folders + files:
            path = Path(directory) / name
            if any(marker in os.fsencode(str(path.relative_to(root))) for marker in markers):
                sys.exit('Private identifier in file name')
            if path.is_symlink():
                if root not in path.resolve(strict=True).parents or os.path.isabs(os.readlink(path)):
                    sys.exit('Unexpected external link')
                continue
            if path.is_dir() or not path.stat().st_size:
                continue
            with path.open('rb') as handle, mmap.mmap(handle.fileno(), 0, access=mmap.ACCESS_READ) as data:
                if any(data.find(marker) >= 0 for marker in markers):
                    sys.exit('Private identifier detected in release contents')
            count += 1
if not count:
    sys.exit('No files found')
print(f'Checked {count} unpacked files.')
