"""Locked acceptance test: the `darvis: hidden` opt-out in darvis-recall.py fails closed.

Every fixture lives in its own temp wiki next to one visible control record. Each wiki is run through all three entry
points of the script (stdin search, `--hot`, `--explain`) as a subprocess. A hidden fixture's marker word must never
reach search or `--hot` output; the control proves search works in that same wiki. Fixtures are synthetic only.
Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/eve/tests -p 'test_*.py' -v
"""
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "darvis-recall.py"
STORE = "fixtures"
CONTROL = "control"
CONTROL_MARKER = "zctrlmarkq"
VISIBLE_REASON = "distilled (all visible; opt-out with darvis: hidden)"

SEARCH_KEYS = {"schema", "status", "stores", "query_terms", "visible_total", "results", "elapsed_ms"}
RESULT_KEYS = {"id", "store", "title", "text", "since", "rule", "score", "matched"}
HOT_KEYS = {"schema", "status", "count", "facts", "elapsed_ms"}
FACT_KEYS = {"id", "text", "since", "rule"}


def load_module():
    spec = importlib.util.spec_from_file_location("darvis_recall", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def doc(marker, *front, nl="\n"):
    """A record with frontmatter lines `front` (title and promoted_at added) and the marker in title and body."""
    lines = ["---", "title: Fixture " + marker, "promoted_at: 2026-10-01"] + list(front) + ["---",
             "Synthetic body " + marker + " for the visibility table.", ""]
    return nl.join(lines).encode("utf-8")


FIXTURES = [
    ("no_frontmatter", lambda m: ("Synthetic body " + m + " without frontmatter.\n").encode("utf-8"),
     True, False, VISIBLE_REASON),
    ("no_darvis_key", lambda m: doc(m), True, False, VISIBLE_REASON),
    ("plain_hidden", lambda m: doc(m, "darvis: hidden"), False, False, "darvis: hidden"),
    ("double_quoted", lambda m: doc(m, 'darvis: "hidden"'), False, False, "darvis: hidden"),
    ("single_quoted", lambda m: doc(m, "darvis: 'hidden'"), False, False, "darvis: hidden"),
    ("upper_value", lambda m: doc(m, "darvis: HIDDEN"), False, False, "darvis: hidden"),
    ("capital_key", lambda m: doc(m, "Darvis: hidden"), False, False, "darvis: hidden"),
    ("space_before_colon", lambda m: doc(m, "darvis : hidden"), False, False, "darvis: hidden"),
    ("no_space_after_colon", lambda m: doc(m, "darvis:hidden"), False, False, "darvis: hidden"),
    ("trailing_comment", lambda m: doc(m, "darvis: hidden # private"), False, False, "darvis: hidden"),
    ("flow_list", lambda m: doc(m, "darvis: [hidden]"), False, False, "darvis: hidden"),
    ("flow_list_quoted", lambda m: doc(m, "darvis: ['hidden']"), False, False, "darvis: hidden"),
    ("block_list", lambda m: doc(m, "darvis:", "  - hidden"), False, False, "darvis: hidden"),
    ("indented_key", lambda m: doc(m, "  darvis: hidden"), False, False, "unparseable darvis tag"),
    ("duplicate_key", lambda m: doc(m, "darvis: hidden", "darvis: hot"), False, False, "duplicate darvis tag"),
    ("typo_value", lambda m: doc(m, "darvis: hiden"), False, False, "unparseable darvis tag: hiden"),
    ("unknown_value", lambda m: doc(m, "darvis: private"), False, False, "unparseable darvis tag: private"),
    ("explicit_visible", lambda m: doc(m, "darvis: visible"), True, False, VISIBLE_REASON),
    ("hot", lambda m: doc(m, "darvis: hot"), True, True, VISIBLE_REASON),
    ("hot_quoted", lambda m: doc(m, "darvis: 'hot'"), True, True, VISIBLE_REASON),
    ("bom_hidden", lambda m: b"\xef\xbb\xbf" + doc(m, "darvis: hidden"), False, False, "darvis: hidden"),
    ("crlf_hidden", lambda m: doc(m, "darvis: hidden", nl="\r\n"), False, False, "darvis: hidden"),
    ("unterminated", lambda m: ("---\ntitle: Fixture " + m + "\ndarvis: hidden\nSynthetic body " + m + ".\n")
     .encode("utf-8"), False, False, "unterminated frontmatter"),
    ("invalid_utf8", lambda m: doc(m)[:-1] + b" \xff\xfe\xc3(\n", False, False, "unreadable file"),
]


class RecallVisibilityTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.module = load_module()

    def run_script(self, wiki, *args, stdin=""):
        proc = subprocess.run([sys.executable, "-I", "-B", str(SCRIPT), "--wiki", wiki] + list(args),
                              input=stdin, capture_output=True, text=True, timeout=60,
                              env={k: v for k, v in os.environ.items() if k != "WIKI_DIR"})
        self.assertEqual(proc.returncode, 0, "exit %d, stderr: %s" % (proc.returncode, proc.stderr[-500:]))
        return proc.stdout

    def search(self, wiki, query):
        out = self.run_script(wiki, stdin=query)
        data = json.loads(out)
        self.assertEqual(data["schema"], self.module.SCHEMA)
        self.assertEqual(set(data), SEARCH_KEYS)
        for result in data["results"]:
            self.assertEqual(set(result), RESULT_KEYS)
        return out, data

    def hot(self, wiki):
        out = self.run_script(wiki, "--hot")
        data = json.loads(out)
        self.assertEqual(data["schema"], self.module.HOT_SCHEMA)
        self.assertEqual(set(data), HOT_KEYS)
        for fact in data["facts"]:
            self.assertEqual(set(fact), FACT_KEYS)
        return out, data

    def explain(self, wiki):
        lines = {}
        for line in self.run_script(wiki, "--explain").splitlines():
            state, rest = line[:8], line[8:]
            rec_id, _, reason = rest.partition("  — ")
            lines[rec_id] = (state.strip(), reason)
        return lines

    def build(self, root, name, data):
        store = Path(root) / "distilled" / STORE
        store.mkdir(parents=True, exist_ok=True)
        (store / (name + ".md")).write_bytes(data)
        (store / (CONTROL + ".md")).write_bytes(doc(CONTROL_MARKER))

    def test_decision_table(self):
        for index, (name, builder, visible, in_hot, reason) in enumerate(FIXTURES):
            marker = "zfixmark%02dq" % index
            with self.subTest(fixture=name), tempfile.TemporaryDirectory() as root:
                self.build(root, name, builder(marker))
                rec_id = STORE + "/" + name

                explained = self.explain(root)
                self.assertIn(rec_id, explained)
                self.assertEqual(explained[rec_id][0], "VISIBLE" if visible else "hidden")
                self.assertTrue(explained[rec_id][1].startswith(reason), explained[rec_id][1])
                self.assertEqual(explained[STORE + "/" + CONTROL][0], "VISIBLE")

                _, control = self.search(root, CONTROL_MARKER)
                self.assertIn(STORE + "/" + CONTROL, [r["id"] for r in control["results"]])

                found_out, found = self.search(root, marker)
                hot_out, hot = self.hot(root)
                hot_ids = [f["id"] for f in hot["facts"]]
                if visible:
                    self.assertIn(rec_id, [r["id"] for r in found["results"]])
                else:
                    self.assertNotIn(marker, found_out.replace(json.dumps(found["query_terms"], ensure_ascii=False), ""))
                    self.assertNotIn(marker, json.dumps(found["results"], ensure_ascii=False))
                    self.assertNotIn(marker, hot_out)
                    self.assertNotIn(rec_id, hot_ids)
                    for result in found["results"] + control["results"]:
                        self.assertNotIn(marker, result["title"])
                self.assertEqual(rec_id in hot_ids, in_hot)


if __name__ == "__main__":
    unittest.main()
