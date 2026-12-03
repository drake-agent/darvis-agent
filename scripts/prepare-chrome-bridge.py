#!/usr/bin/env python3
"""Prepare a reviewable native-messaging manifest. Registration requires --install."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import tempfile
import time


def main():
    root = Path(__file__).resolve().parent.parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("extension_id", help="ID shown by chrome://extensions after loading the Darvis folder")
    parser.add_argument("--app", type=Path, default=root / "build/Darvis.app")
    parser.add_argument("--install", action="store_true", help="Register for this macOS user after approval")
    args = parser.parse_args()
    if not re.fullmatch(r"[a-p]{32}", args.extension_id):
        parser.error("extension_id must contain 32 lowercase letters a–p")
    binary = args.app.resolve() / "Contents/MacOS/darvis-chrome-bridge"
    if not binary.is_file() or not os.access(binary, os.X_OK):
        parser.error("Build the Darvis Mac app first.")
    manifest = {
        "name": "app.darvis.chrome",
        "description": "Darvis selected Chrome tab reader",
        "path": str(binary), "type": "stdio",
        "allowed_origins": [f"chrome-extension://{args.extension_id}/"],
    }
    payload = json.dumps(manifest, ensure_ascii=False, indent=2) + "\n"
    prepared = root / "build/chrome-bridge/app.darvis.chrome.json"
    prepared.parent.mkdir(parents=True, exist_ok=True)
    prepared.write_text(payload)
    print(f"Prepared: {prepared}")
    if not args.install:
        print("Chrome settings unchanged. Registration requires --install.")
        return
    destination = Path.home() / "Library/Application Support/Google/Chrome/NativeMessagingHosts/app.darvis.chrome.json"
    destination.parent.mkdir(parents=True, exist_ok=True)
    if destination.is_symlink():
        parser.error("Refusing to replace a symlink.")
    if destination.exists():
        backup = prepared.parent / f"previous-{time.time_ns()}.json"
        shutil.copy2(destination, backup)
        print(f"Previous registration: {backup}")
    descriptor, temporary = tempfile.mkstemp(dir=destination.parent, prefix=".darvis-")
    try:
        with os.fdopen(descriptor, "w") as handle:
            handle.write(payload)
        os.replace(temporary, destination)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)
    if json.loads(destination.read_text()) != manifest:
        raise RuntimeError("Registration verification failed")
    print(f"Registered: {destination}")


if __name__ == "__main__":
    main()
