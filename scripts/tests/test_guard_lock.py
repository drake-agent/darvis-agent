"""Anti-tampering guard lock for Darvis.

Protects risk-paths.txt, baselines, CI workflows, contract/golden-paths.json, bans XCTSkip in Swift
sources/tests, and bans unconditional Python skips and type-ignore suppressions in scripts/.
"""

import os
from pathlib import Path
import re
import unittest

REPO = Path(__file__).resolve().parents[2]

PROTECTED_GUARDS = (
    "risk-paths.txt",
    "contract/golden-paths.json",
    ".github/workflows/**",
    "scripts/design-rules-baseline.json",
    "scripts/golden_paths_lock.py",
    "scripts/check-design-rules.py",
    "scripts/check-widget-contracts.sh",
    "scripts/check-selftest-trace-isolation.sh",
    "scripts/tests/test_guard_lock.py",
    "scripts/tests/test_golden_paths_lock.py",
)

XCTSKIP_RE = re.compile(r"\bXCTSkip\b")
PY_SKIP_RE = re.compile(r"(?:@unittest\.skip\s*\(|@pytest\.mark\.skip\s*\(|@pytest\.mark\.xfail\b)")
PY_TYPE_IGNORE_RE = re.compile(r"#\s*type:\s*ignore\b")


def parse_risk_paths(text):
    out = set()
    for raw in text.splitlines():
        clean = raw.split("#", 1)[0].strip()
        if clean:
            out.add(clean)
    return out


def scan_swift_skips(text):
    hits = []
    for idx, line in enumerate(text.splitlines(), 1):
        stripped = line.strip()
        if stripped.startswith("//"):
            continue
        if XCTSKIP_RE.search(line):
            hits.append((idx, stripped[:120]))
    return hits


def scan_py_bypasses(text):
    hits = []
    for idx, line in enumerate(text.splitlines(), 1):
        stripped = line.strip()
        if stripped.startswith("#"):
            if PY_TYPE_IGNORE_RE.search(line):
                hits.append((idx, stripped[:120]))
            continue
        if PY_SKIP_RE.search(line) or PY_TYPE_IGNORE_RE.search(line):
            hits.append((idx, stripped[:120]))
    return hits


def walk_ext(root, rel_dir, ext):
    base = Path(root) / rel_dir
    if not base.is_dir():
        return
    for dirpath, dirnames, filenames in os.walk(base):
        dirnames[:] = sorted(d for d in dirnames if d not in ("__pycache__", ".build", ".git", "fixtures"))
        for name in sorted(filenames):
            if name.endswith(ext):
                full = Path(dirpath) / name
                yield full.relative_to(root).as_posix(), full


class GuardLockTest(unittest.TestCase):
    def test_risk_paths_protects_all_guards_and_has_no_stale_entries(self):
        entries = parse_risk_paths((REPO / "risk-paths.txt").read_text(encoding="utf-8"))
        missing = [p for p in PROTECTED_GUARDS if p not in entries]
        self.assertEqual(missing, [], "Add missing guard path(s) to risk-paths.txt:\n  " + "\n  ".join(missing))
        stale = sorted(p for p in entries if "*" not in p and not (REPO / p).exists())
        self.assertEqual(stale, [], "Stale entries in risk-paths.txt:\n  " + "\n  ".join(stale))

    def test_zero_xctskip_in_swift_sources(self):
        violations = []
        for rel, full in walk_ext(REPO, "src", ".swift"):
            for lineno, snippet in scan_swift_skips(full.read_text(encoding="utf-8", errors="replace")):
                violations.append("%s:%d: %s" % (rel, lineno, snippet))
        self.assertEqual(violations, [], "Fix failing Swift tests instead of adding XCTSkip:\n  " + "\n  ".join(violations))

    def test_zero_unconditional_skips_or_type_ignores_in_scripts(self):
        violations = []
        for rel, full in walk_ext(REPO, "scripts", ".py"):
            for lineno, snippet in scan_py_bypasses(full.read_text(encoding="utf-8", errors="replace")):
                violations.append("%s:%d: %s" % (rel, lineno, snippet))
        self.assertEqual(
            violations,
            [],
            "Remove unconditional skip/xfail/type-ignore from scripts/:\n  " + "\n  ".join(violations),
        )

    def test_negative_self_test_catches_synthetic_tampering(self):
        self.assertEqual(len(scan_swift_skips("throw XCT" + 'Skip("flaky")\n')), 1)
        self.assertEqual(len(scan_swift_skips("// comment mentioning XCT" + "Skip\n")), 0)

        py_sample = "@" + "unittest.skip('flaky')\nx = 1  # " + "type: ignore\n"
        self.assertEqual(len(scan_py_bypasses(py_sample)), 2)
        self.assertEqual(len(scan_py_bypasses("x = 1  # normal comment\n")), 0)


if __name__ == "__main__":
    unittest.main()
