#!/usr/bin/env python3
"""Stamp a built Darvis.app with the source, store schema, toolchain, bundle and channel it came from (FR-163).

build-mac.sh writes Contents/Resources/release-manifest.json before codesign, so the Resources seal covers it and
v2-baseline.py can compare it with a checkout. Stdlib only, Python 3.9+. The main binary hash is not recorded:
codesign rewrites the executable after this runs, and v2-baseline.py hashes it live.
"""
import argparse
import datetime
import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import sys

MANIFEST_VERSION = 1
MANIFEST = Path("Contents/Resources/release-manifest.json")
STORE_SOURCES = ("src/Sources/DarvisCore/TaskStore.swift", "src/Sources/DarvisCore/SwarmStore.swift",
                 "src/Sources/DarvisCore/CallJobPool.swift")
CHANNELS = {"alex": "alex-local", "guest": "guest", "stable": "stable"}
BUNDLE_IDS = {"alex": "app.darvis", "guest": "app.darvis.guest", "stable": "app.darvis"}


class ManifestError(Exception):
    pass


def git(repo, *args):
    try:
        return subprocess.run(["git", "-C", str(repo), *args], check=True, capture_output=True,
                              text=True).stdout.strip()
    except (OSError, subprocess.CalledProcessError) as error:
        raise ManifestError("git %s failed in %s: %s" % (" ".join(args), repo, error)) from error


def swift_version():
    try:
        result = subprocess.run(["swift", "--version"], capture_output=True, text=True)
    except OSError:
        return "unverified: swift not found"
    lines = (result.stdout or result.stderr).strip().splitlines()
    return lines[0] if result.returncode == 0 and lines else "unverified: swift --version failed"


def schema(repo):
    files = {}
    for path in STORE_SOURCES:
        if not (Path(repo) / path).is_file():
            raise ManifestError("store source missing: " + path)
        files[path] = git(repo, "hash-object", "--", path)
    lines = "".join("%s\t%s\n" % (path, files[path]) for path in sorted(files))
    return {"files": files, "fingerprint": hashlib.sha256(lines.encode("utf-8")).hexdigest()}


def collect(repo, profile):
    """Everything in the manifest that comes from the checkout and toolchain (no bundle, no build time)."""
    if profile not in CHANNELS:
        raise ManifestError("unknown profile: %s" % profile)
    repo = Path(repo)
    if git(repo, "rev-parse", "--is-inside-work-tree") != "true":
        raise ManifestError("not a git work tree: %s" % repo)
    top = Path(git(repo, "rev-parse", "--show-toplevel")).resolve()
    if top != repo.resolve():
        raise ManifestError("%s is not the top of a git work tree (it sits inside %s); build from a clone or "
                            "`git worktree add --detach <dir> <commit>`, not a `git archive` export" % (repo, top))
    return {
        "manifest_version": MANIFEST_VERSION,
        "source": {"commit": git(repo, "rev-parse", "HEAD"),
                   "branch": git(repo, "branch", "--show-current") or None,
                   "dirty": bool(git(repo, "status", "--porcelain"))},
        "schema": schema(repo),
        "runtime": {"swift": swift_version(), "agent_runtimes": "unverified: no RuntimeAdapter before W07"},
        "channel": CHANNELS[profile],
    }


def write(app, profile, repo):
    app = Path(app)
    manifest = collect(repo, profile)
    try:
        with (app / "Contents/Info.plist").open("rb") as stream:
            info = plistlib.load(stream)
    except (OSError, plistlib.InvalidFileException) as error:
        raise ManifestError("cannot read %s/Contents/Info.plist: %s" % (app, error)) from error
    manifest["bundle"] = {"id": info.get("CFBundleIdentifier"), "version": info.get("CFBundleShortVersionString"),
                          "build": info.get("CFBundleVersion")}
    manifest["built_at"] = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0).isoformat()
    text = json.dumps(manifest, indent=2, sort_keys=True, ensure_ascii=False) + "\n"
    (app / MANIFEST).parent.mkdir(parents=True, exist_ok=True)
    (app / MANIFEST).write_text(text, encoding="utf-8")
    return manifest


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    commands = parser.add_subparsers(dest="command", required=True)
    writer = commands.add_parser("write", help="write <app>/" + str(MANIFEST))
    writer.add_argument("app", type=Path)
    writer.add_argument("--profile", choices=sorted(CHANNELS), required=True)
    writer.add_argument("--repo", type=Path, default=Path(__file__).resolve().parent.parent)
    args = parser.parse_args(argv)
    try:
        write(args.app, args.profile, args.repo)
    except ManifestError as error:
        print("release_manifest: " + str(error), file=sys.stderr)
        return 1
    print("release_manifest: wrote " + str(args.app / MANIFEST))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
