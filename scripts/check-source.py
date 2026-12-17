#!/usr/bin/env python3
"""Reject operational data and new secret patterns. No raw matches are printed."""
import collections
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
os.chdir(ROOT)
forbidden = re.compile(
    r'(^|/)(\.env($|\.(?!example$))|\.cc-command-center/|worktrees/|xcuserdata/|'
    r'docs/(security/sweep-|reference-strings/)|builtin-skills/pdf/|session\.json$|credentials\.json$|'
    r'ExportOptions\.plist$)|\.(p8|pem|p12|pfx|key|mobileprovision|ipa|dmg|db|sqlite[0-9]*|log)$', re.I)
paths = subprocess.check_output(['git', 'ls-files', '-z']).decode().strip('\0').split('\0')
failures = 0
for path in paths:
    if forbidden.search(path) or Path(path).is_symlink() or not Path(path).is_file():
        print('Review tracked path:', path)
        failures += 1
for required in ['LICENSE', 'NOTICE', 'THIRD_PARTY_NOTICES.md', 'services/aioncore/Cargo.lock',
                 'apps/aionui/bun.lock', 'scripts/uriel-control/package-lock.json']:
    if required not in paths:
        print('Missing required file:', required)
        failures += 1
# Only reviewed exact fixture values at their original paths are accepted.
allowed = {(item['rule'], item['file'], item['sha256']): item['count']
           for item in json.loads(Path('scripts/scan-fixtures.json').read_text())}
args = ['gitleaks', 'git', '--log-opts=--all', '--ignore-gitleaks-allow',
        '--no-banner', '--no-color', '--log-level=error', '--exit-code=0', '-r', '-', '-f', 'json', '.']
report = json.loads(subprocess.check_output(args, env=dict(os.environ, GOMAXPROCS='3')))
counts = collections.Counter((i['RuleID'], i['File'], hashlib.sha256(i['Secret'].encode()).hexdigest()) for i in report)
for key, count in counts.items():
    if count > allowed.get(key, 0):
        print('Review', key[0], 'in', key[1])
        failures += 1
print(f'{len(paths)} tracked paths, {len(report)} scanner matches, {failures} issues to review')
sys.exit(1 if failures else 0)
