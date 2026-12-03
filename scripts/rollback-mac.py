"""Restore a retained Darvis app only when release fingerprints still match."""
import argparse
import hashlib
import json
import os
import subprocess
import time
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument('release_dir', type=Path)
root = parser.parse_args().release_dir.resolve()
app = Path('/Applications/Darvis.app')
previous = root / 'Darvis-before.app'
failed = root / 'Darvis-rolled-back.app'
receipt = json.loads((root / 'install-result.json').read_text())

def digest(path):
    return hashlib.sha256((path / 'Contents/MacOS/darvis').read_bytes()).hexdigest()

def pids():
    result = subprocess.run(['pgrep', '-f', '^/Applications/Darvis.app/Contents/MacOS/darvis( |$)'], capture_output=True, text=True)
    if result.returncode not in (0, 1):
        raise RuntimeError('Cannot inspect installed process')
    return [int(value) for value in result.stdout.split()]

assert digest(app) == receipt['installed_sha256'], 'Current installation has changed'
assert digest(previous) == receipt['previous_sha256'], 'Rollback app has changed'
assert not failed.exists(), 'Rollback destination already exists'
subprocess.run(['codesign', '--verify', '--deep', '--strict', str(previous)], check=True)
running = pids()
assert len(running) <= 1, 'Multiple installed processes'
for pid in running:
    os.kill(pid, 15)
for _ in range(100):
    if not pids():
        break
    time.sleep(0.1)
else:
    raise RuntimeError('Installed app did not stop')
assert digest(app) == receipt['installed_sha256']
app.rename(failed)
try:
    previous.rename(app)
except BaseException:
    failed.rename(app)
    subprocess.run(['open', '-n', str(app)], check=True)
    raise
subprocess.run(['open', '-n', str(app)], check=True)
time.sleep(5)
assert len(pids()) == 1 and digest(app) == receipt['previous_sha256']
print(json.dumps({'rollback_sha256': digest(app), 'records_and_preferences_restored': False}))
