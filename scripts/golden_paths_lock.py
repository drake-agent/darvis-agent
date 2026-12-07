#!/usr/bin/env python3
"""Golden-path SHA-256 drift lock for Darvis.

CI fails whenever a golden-path Swift owner file in contract/golden-paths.json changes without
re-verifying invariants and refreshing the lock via `python3 scripts/golden_paths_lock.py --update`.
"""

import hashlib
import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
CONTRACT_REL = "contract/golden-paths.json"


def sha256_file(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def collect_owner_files(contract):
    owners = set()
    for item in contract.get("paths", []):
        for rel in item.get("ownerFiles", []):
            owners.add(rel)
    return sorted(owners)


def verify_lock(root=ROOT, contract_rel=CONTRACT_REL):
    root = Path(root)
    contract = json.loads((root / contract_rel).read_text(encoding="utf-8"))
    owners = collect_owner_files(contract)
    owner_set = set(owners)
    paths_by_file = {}
    missing_targets = []

    for item in contract.get("paths", []):
        pid = item["id"]
        spec_test = item.get("specTest", "")
        if spec_test and not (root / spec_test).is_file():
            missing_targets.append("%s: missing specTest %s" % (pid, spec_test))
        for rel in item.get("ownerFiles", []):
            paths_by_file.setdefault(rel, []).append(pid)

    drifted = []
    recorded = contract.get("ownerHashes", {})
    for rel in owners:
        target = root / rel
        expected = recorded.get(rel)
        actual = sha256_file(target) if target.is_file() else None
        if expected != actual:
            drifted.append({
                "file": rel,
                "expected": expected,
                "actual": actual,
                "paths": paths_by_file.get(rel, []),
            })

    stale = sorted(k for k in recorded.keys() if k not in owner_set)
    return {
        "ok": not drifted and not stale and not missing_targets,
        "drifted": drifted,
        "stale": stale,
        "missingTargets": missing_targets,
    }


def update_lock(root=ROOT, contract_rel=CONTRACT_REL):
    root = Path(root)
    contract_path = root / contract_rel
    contract = json.loads(contract_path.read_text(encoding="utf-8"))
    hashes = {}
    for rel in collect_owner_files(contract):
        target = root / rel
        if not target.is_file():
            raise FileNotFoundError("owner file not found: %s" % rel)
        hashes[rel] = sha256_file(target)
    contract["ownerHashes"] = hashes
    contract_path.write_text(json.dumps(contract, indent=2) + "\n", encoding="utf-8")
    return contract


def format_failure(res):
    lines = ["Golden-path spec drift lock failed (contract/golden-paths.json):"]
    for item in res["drifted"]:
        lines.append("  - %s (golden path: %s)" % (item["file"], ", ".join(item["paths"])))
        lines.append("      expected: %s" % (item["expected"] or "(missing)"))
        lines.append("      actual:   %s" % (item["actual"] or "(deleted)"))
    for key in res["stale"]:
        lines.append("  - stale hash entry in ownerHashes: %s" % key)
    for msg in res["missingTargets"]:
        lines.append("  - %s" % msg)
    lines.append(
        "Fix: re-verify the golden-path invariants and Swift selftests, then run "
        "`python3 scripts/golden_paths_lock.py --update`."
    )
    return "\n".join(lines)


def main(argv=None):
    args = list(sys.argv[1:] if argv is None else argv)
    if "--update" in args:
        updated = update_lock(ROOT)
        print("golden-paths-lock: updated %d owner hashes in %s" % (len(updated["ownerHashes"]), CONTRACT_REL))
        return 0
    res = verify_lock(ROOT)
    if not res["ok"]:
        sys.stderr.write(format_failure(res) + "\n")
        return 1
    print("golden-paths-lock: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
