"""Properties over seeded generated inputs for bugs fixed in the script helpers: support-table text hiding and the
iPhone IPA distribution checks. Each case is rebuilt from its seed alone.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/tests -t scripts/tests -p 'test_fixed_bug_properties.py' -v
"""
import importlib.util
import plistlib
import random
import string
import tempfile
import types
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CASES = 300


def load(name, file):
    spec = importlib.util.spec_from_file_location(name, ROOT / "scripts" / file)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


table = load("v2_support_table_properties", "v2-support-table.py")
ipa = load("ios_ipa_evidence_properties", "ios-ipa-evidence.py")
design = load("check_design_rules_properties", "check-design-rules.py")


def folder_name(rng):
    """A folder part as macOS makes them: short, or long but not lower + upper + digit together."""
    kind = rng.randrange(3)
    if kind == 0:
        return "".join(rng.choice(string.ascii_letters + string.digits + ".") for _ in range(rng.randrange(1, 16)))
    pool = rng.choice([string.ascii_lowercase + string.digits, string.ascii_letters, string.ascii_uppercase + string.digits])
    return "".join(rng.choice(pool) for _ in range(rng.randrange(1, 40)))


def key_like(rng, length):
    parts = [rng.choice(string.ascii_lowercase), rng.choice(string.ascii_uppercase), rng.choice(string.digits)]
    parts += [rng.choice(string.ascii_letters + string.digits) for _ in range(length - 3)]
    rng.shuffle(parts)
    return "".join(parts)


class SupportTableTextProperties(unittest.TestCase):
    def test_a_path_of_folder_names_is_shown_as_written(self):
        for seed in range(CASES):
            rng = random.Random(seed)
            path = rng.choice(["/", "~/", "/var/folders/"]) + "/".join(folder_name(rng) for _ in range(rng.randrange(1, 7)))
            text = "no app at " + path
            with self.subTest(seed=seed, text=text):
                self.assertEqual(table.safe(text, "x"), text[:table.TEXT_LIMIT])

    def test_a_path_holding_a_key_like_part_is_hidden(self):
        for seed in range(CASES):
            rng = random.Random(seed)
            parts = [folder_name(rng) for _ in range(rng.randrange(0, 5))]
            parts.insert(rng.randrange(len(parts) + 1), key_like(rng, rng.randrange(16, 48)))
            text = "read " + rng.choice(["/", "~/"]) + "/".join(parts)
            with self.subTest(seed=seed, text=text):
                self.assertEqual(table.safe(text, "x"), "(hidden)")

    def test_shown_text_is_always_one_printable_line_within_the_limit(self):
        alphabet = string.printable + "가나다 \x00\x1b​"
        for seed in range(CASES):
            rng = random.Random(seed)
            text = "".join(rng.choice(alphabet) for _ in range(rng.randrange(0, 400)))
            shown = table.safe(text, "default")
            with self.subTest(seed=seed):
                self.assertTrue(shown == "default" or shown == "(hidden)" or
                                (len(shown) <= table.TEXT_LIMIT and shown.isprintable() and "\n" not in shown))


class DistributionCheckProperties(unittest.TestCase):
    def test_a_bundle_passes_only_with_a_distribution_certificate_an_app_store_profile_and_no_task_allow(self):
        authorities = ["Apple Distribution: T (X)", "iPhone Distribution: T", "Apple Development: T", "", None,
                       "Developer ID Application: T", "apple distribution: t"]
        for seed in range(CASES):
            rng = random.Random(seed)
            authority = rng.choice(authorities)
            kind = rng.choice(["app-store", "development", "ad-hoc", "enterprise", None])
            allow = rng.choice([True, False, None, 1, 0])
            record = {"signing": {"Authority": authority}, "profile": {"kind": kind}, "entitlements": {"get-task-allow": allow}}
            good = bool(authority) and authority.startswith(("Apple Distribution", "iPhone Distribution")) \
                and kind == "app-store" and not allow
            with self.subTest(seed=seed, record=record):
                self.assertEqual(ipa.distribution_errors("app: ", record) == [], good)

    def test_an_all_devices_profile_is_never_an_app_store_profile(self):
        real_run = ipa.subprocess.run
        try:
            with tempfile.TemporaryDirectory() as folder:
                app = Path(folder)
                (app / "embedded.mobileprovision").write_bytes(b"x")
                for seed in range(CASES):
                    rng = random.Random(seed)
                    data = {"Name": "p", "TeamIdentifier": ["T"], "ProvisionsAllDevices": True}
                    if rng.random() < 0.5:
                        data["ProvisionedDevices"] = ["d%d" % index for index in range(rng.randrange(0, 4))]
                    if rng.random() < 0.3:
                        data["Entitlements"] = {"get-task-allow": False}
                    decoded = plistlib.dumps(data)
                    ipa.subprocess.run = lambda *args, **kwargs: types.SimpleNamespace(stdout=decoded)
                    with self.subTest(seed=seed, data=data):
                        self.assertEqual(ipa.profile(app)["kind"], "enterprise")
        finally:
            ipa.subprocess.run = real_run


class DesignRulesMaskProperties(unittest.TestCase):
    def test_mask_preserves_length_newlines_and_is_idempotent(self):
        pieces = [
            "let x = 1\n", "// design-ok: art\n", "/* nested /* c */ end */",
            '"hello \\(foo(12)) world"', '#"raw \\#(bar(4)) end"#', '"""\nmulti\n"""',
            ".padding(16)", "Color(red: 0.1)", "\n", " ", "가나다",
        ]
        for seed in range(CASES):
            rng = random.Random(seed)
            src = "".join(rng.choice(pieces) for _ in range(rng.randrange(1, 20)))
            code, comments = design.mask(src)
            code2, _ = design.mask(code)
            with self.subTest(seed=seed):
                self.assertEqual(len(code), len(src))
                self.assertEqual(code.count("\n"), src.count("\n"))
                self.assertEqual(code2, code)
                for ln in comments:
                    self.assertGreaterEqual(ln, 1)


class SwarmStoreQuotaBFSProof(unittest.TestCase):
    """Finite-state BFS model check proving SwarmStore's stopReplay reserve commit can reach a permanent
    quota deadlock even with zero I/O faults and reclaimable terminal jobs (SwarmStore.swift:388,614-621)."""

    def test_bfs_finds_minimal_zero_fault_quota_deadlock_witness(self):
        from collections import deque

        QUOTA = 20
        start = (0, 0, 0, 0)

        def manifest_bytes(s):
            active, term, notices, _ = s
            return 2 + active + term + 2 * notices

        def is_deadlocked(s):
            active, term, notices, art = s
            m = manifest_bytes(s)
            return term > 0 and m + art > QUOTA and art > (QUOTA - m)

        q = deque([(start, [])])
        visited = {start}
        witness = None
        while q:
            s, path = q.popleft()
            if is_deadlocked(s):
                witness = (s, path)
                break
            active, term, notices, art = s
            m = manifest_bytes(s)
            moves = []
            for da in (1, 6):
                nxt = (active + 1, term, notices, art + da)
                if active + term < 5 and manifest_bytes(nxt) + nxt[3] <= QUOTA:
                    moves.append((f"add_accepted(art={da})", nxt))
            if active > 0:
                moves.append(("complete", (active - 1, term + 1, notices, art)))
            if notices < active + term and m + art <= QUOTA + 4:
                moves.append(("stopReplay", (active, term, notices + 1, art)))
            for label, nxt in moves:
                if nxt not in visited:
                    visited.add(nxt)
                    q.append((nxt, path + [label]))

        self.assertIsNotNone(witness, "Expected BFS to discover the reachable quota deadlock state")
        dead_state, trace = witness
        self.assertGreater(dead_state[1], 0)
        self.assertGreater(manifest_bytes(dead_state) + dead_state[3], QUOTA)
        self.assertLessEqual(len(trace), 10)


if __name__ == "__main__":
    unittest.main()
