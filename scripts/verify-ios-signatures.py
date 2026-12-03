#!/usr/bin/env python3
"""Verify every embedded Mach-O, including Xcode's root-level debug dylibs.

Run on macOS before packaging/installing a device build:
    python3 scripts/verify-ios-signatures.py Payload/Darvis.app --team TEAM_ID
Bundle-only codesign --deep verification can miss root-level dylibs.
"""
import argparse
import json
from pathlib import Path
import subprocess
import sys

MACHO_MAGIC = {
    bytes.fromhex(value) for value in
    ('feedface', 'cefaedfe', 'feedfacf', 'cffaedfe',
     'cafebabe', 'bebafeca', 'cafebabf', 'bfbafeca')
}


def verify(app, team):
    binaries = []
    errors = []
    for path in sorted(app.rglob('*')):
        if not path.is_file():
            continue
        with path.open('rb') as stream:
            if stream.read(4) not in MACHO_MAGIC:
                continue
        relative = str(path.relative_to(app))
        binaries.append(relative)
        check = subprocess.run(['codesign', '--verify', '--strict', str(path)], capture_output=True, text=True)
        info = subprocess.run(['codesign', '-d', '--verbose=4', str(path)], capture_output=True, text=True)
        if check.returncode or info.returncode:
            errors.append({'path': relative, 'reason': (check.stderr + info.stderr).strip()})
        elif 'TeamIdentifier=' + team not in info.stderr.splitlines():
            errors.append({'path': relative, 'reason': 'Missing or unexpected signing team'})
    if not binaries:
        errors.append({'path': '.', 'reason': 'No Mach-O binaries found'})
    check = subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], capture_output=True, text=True)
    if check.returncode:
        errors.append({'path': '.', 'reason': check.stderr.strip()})
    return {'app': str(app), 'team': team, 'binaries': binaries, 'errors': errors, 'passed': not errors}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--team', required=True)
    args = parser.parse_args()
    result = verify(args.app.resolve(), args.team)
    print(json.dumps(result, indent=2))
    sys.exit(0 if result['passed'] else 1)
