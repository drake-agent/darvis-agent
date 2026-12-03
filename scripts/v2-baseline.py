#!/usr/bin/env python3
"""Read source and installed-bundle identity without launching or changing Darvis."""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shlex
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import release_manifest

FIELDS = ("source.commit", "source.dirty", "schema.fingerprint", "runtime.swift", "bundle.id", "channel")
PHONE_BUNDLE_ID = "app.darvis.phone"


def digest(path):
    sha = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1 << 20), b""):
            sha.update(chunk)
    return sha.hexdigest()


def git(repo, *args):
    return subprocess.check_output(["git", "-C", str(repo), *args], text=True).strip()


def codesign_verify(app):
    """True when the bundle's seal (which covers Contents/Resources/release-manifest.json) is intact."""
    try:
        return subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)],
                              capture_output=True).returncode == 0
    except OSError:
        return False


def pick(data, path):
    for key in path.split("."):
        if not isinstance(data, dict):
            return None
        data = data.get(key)
    return data


def read_manifest(app):
    path = app / release_manifest.MANIFEST
    if not path.is_file():
        return "missing", None
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return "invalid", None
    if not isinstance(data, dict) or data.get("manifest_version") != release_manifest.MANIFEST_VERSION:
        return "invalid", None
    return "observed", data


def compare_manifest(app, source, info):
    status, installed = read_manifest(app)
    profile = "guest" if (info or {}).get("DarvisProfile") == "guest" else "alex"
    if profile == "alex" and isinstance(installed, dict) and installed.get("channel") == "stable":
        profile = "stable"
    result = {"status": status, "path": str(app / release_manifest.MANIFEST), "profile": profile}
    reason, checkout = None, None
    if status == "missing":
        reason = "no_release_manifest_in_bundle"
    elif status == "invalid":
        reason = "release_manifest_invalid"
    elif not codesign_verify(app):
        reason = "manifest_signature_invalid"
    result["signature_valid"] = None if status != "observed" else reason is None
    try:
        checkout = release_manifest.collect(source, profile)
        checkout["bundle"] = {"id": release_manifest.BUNDLE_IDS[profile]}
    except release_manifest.ManifestError as error:
        result["source_error"] = str(error)
    fields = {}
    for name in FIELDS:
        have, want = pick(installed, name), pick(checkout, name)
        field = {"installed": have, "source": want}
        if reason:
            field.update(state="unverified", reason=reason)
        elif checkout is None:
            field.update(state="unverified", reason="source_checkout_unreadable")
        elif name == "runtime.swift" and any(str(v).startswith("unverified") for v in (have, want)):
            field.update(state="unverified", reason="swift_version_unknown")
        else:
            field.update(state="same" if have == want else "different", reason=None)
        fields[name] = field
    result["fields"] = fields
    return result, installed if reason is None else None


def devicectl(*args):
    prefix = shlex.split(os.environ.get("DARVIS_DEVICECTL", "xcrun devicectl"))
    with tempfile.TemporaryDirectory() as scratch:
        output = Path(scratch) / "out.json"
        try:
            run = subprocess.run([*prefix, *args, "--json-output", str(output)], capture_output=True, timeout=120)
        except (OSError, subprocess.TimeoutExpired) as error:
            raise RuntimeError("devicectl_unavailable: " + type(error).__name__) from error
        if run.returncode != 0:
            raise RuntimeError("devicectl_failed: exit %d" % run.returncode)
        try:
            return json.loads(output.read_text(encoding="utf-8"))
        except (OSError, ValueError) as error:
            raise RuntimeError("devicectl_output_unreadable: " + type(error).__name__) from error


def observe_iphone():
    try:
        listed = pick(devicectl("list", "devices"), "result.devices")
    except RuntimeError as error:
        return {"status": "unverified", "reason": str(error)}
    reachable = [device for device in listed or [] if isinstance(device, dict) and device.get("identifier")
                 and pick(device, "connectionProperties.tunnelState") in ("connected", "disconnected")
                 and pick(device, "hardwareProperties.platform") in (None, "iOS")]
    if not reachable:
        return {"status": "unverified", "reason": "no_reachable_device"}
    devices = []
    for device in reachable:
        entry = {"name": pick(device, "deviceProperties.name"), "version": None, "build": None}
        try:
            apps = pick(devicectl("device", "info", "apps", "--device", device["identifier"],
                                  "--bundle-id", PHONE_BUNDLE_ID), "result.apps") or []
            app = next((a for a in apps if isinstance(a, dict) and a.get("bundleIdentifier") == PHONE_BUNDLE_ID), None)
            if app is None:
                entry["error"] = "app_not_installed"
            else:
                entry.update(version=app.get("version"), build=app.get("bundleVersion"))
        except RuntimeError as error:
            entry["error"] = str(error)
        devices.append(entry)
    failures = [entry["error"] for entry in devices if entry.get("error", "").startswith("devicectl_")]
    if len(failures) == len(devices):
        return {"status": "unverified", "reason": "app_query_failed: " + failures[0]}
    return {"status": "observed", "devices": devices, "source_binding": "unverified: iphone bundle has no manifest"}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=Path("/Applications/Darvis.app"))
    parser.add_argument("--expect-binary-sha256")
    parser.add_argument("--source", type=Path, default=Path(__file__).resolve().parent.parent,
                        help="checkout to compare the bundle's release manifest with (default: this script's repo)")
    parser.add_argument("--iphone", action="store_true",
                        help="list app.darvis.phone on reachable devices through devicectl (read only)")
    args = parser.parse_args(argv)
    repo = args.source
    report = {
        "observed_at": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        "source": {"path": str(repo)},
        "installed_mac": {"path": str(args.app), "status": "unverified",
                          "source_commit": None, "source_binding": "no_install_receipt_verified"},
        "iphone": {"status": "unverified", "reason": "not_observed_by_this_command"},
        "runtime": {"status": "unverified", "reason": "no_app_or_provider_launched"},
        "data": {"status": "not_read", "reason": "user_stores_and_preferences_untouched"},
    }
    try:
        report["source"].update(commit=git(repo, "rev-parse", "HEAD"), branch=git(repo, "branch", "--show-current"),
                                dirty=bool(git(repo, "status", "--porcelain")))
    except (OSError, subprocess.CalledProcessError) as error:
        report["source"]["error"] = type(error).__name__
    info = None
    try:
        with (args.app / "Contents/Info.plist").open("rb") as stream:
            info = plistlib.load(stream)
        executable = info["CFBundleExecutable"]
        if not isinstance(executable, str) or Path(executable).name != executable:
            raise ValueError("invalid bundle executable name")
        actual = digest(args.app / "Contents/MacOS" / executable)
        report["installed_mac"].update(status="observed", binary_sha256=actual,
            bundle_id=info.get("CFBundleIdentifier"), version=info.get("CFBundleShortVersionString"),
            build=info.get("CFBundleVersion"))
    except (OSError, ValueError, KeyError, plistlib.InvalidFileException) as error:
        report["installed_mac"]["error"] = type(error).__name__
    report["release_manifest"], signed = compare_manifest(args.app, repo, info if isinstance(info, dict) else None)
    if signed:
        report["installed_mac"].update(source_commit=pick(signed, "source.commit"),
                                       source_binding="signed_release_manifest")
    if args.iphone:
        report["iphone"] = observe_iphone()
    expected = args.expect_binary_sha256
    if expected:
        report["installed_mac"]["expected_binary_match"] = report["installed_mac"].get("binary_sha256") == expected.lower()
    print(json.dumps(report, ensure_ascii=False, indent=2))
    if expected and not report["installed_mac"]["expected_binary_match"]:
        return 2
    return 3 if any(f["state"] == "different" for f in report["release_manifest"]["fields"].values()) else 0


if __name__ == "__main__":
    raise SystemExit(main())
