"""Properties of the darvis: opt-out over seeded generated records: a record tagged hidden in any spelling stays hidden,
an unreadable tag hides its record, and no file content makes load() crash.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/eve/tests -p 'test_darvis_recall_properties.py' -v
"""
import importlib.util
import os
import random
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "darvis-recall.py"
_spec = importlib.util.spec_from_file_location("darvis_recall_properties", SCRIPT)
recall = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(recall)
CASES = 200


def hidden_spelling(rng):
    """`darvis: hidden` as YAML allows it: key and value in any case or quotes, spaces or a tab after the colon, a
    comment, a one-item flow list or a block list (at the key's indent or deeper, after a comment line)."""
    key = rng.choice(["darvis", "DARVIS", "Darvis", '"darvis"', "'darvis'"]) + rng.choice(["", " ", "  "]) + ":"
    value = "".join(ch.upper() if rng.random() < 0.5 else ch for ch in "hidden")
    value = rng.choice([value, '"' + value + '"', "'" + value + "'"])
    comment = rng.choice(["", " # private", "  #x"])
    form = rng.randrange(3)
    if form == 0:
        return [key + rng.choice([" ", "\t", "  "]) + value + comment]
    if form == 1:
        return [key + " [" + rng.choice(["", " "]) + value + rng.choice(["", " "]) + "]" + comment]
    return [key + comment] + rng.choice([[], ["  # note"], [""]]) + [rng.choice(["", "  ", "    "]) + "- " + value]


def other_lines(rng):
    return [rng.choice(["status: distilled", "tags: [a, b]", "source: inbox", "# comment", "", "note: darvis hidden"])
            for _ in range(rng.randrange(4))]


def record(front, rng, marker):
    newline = rng.choice(["\n", "\r\n"])
    lines = ["---", "title: Fixture " + marker] + front + ["---", "body " + marker, ""]
    return (("﻿" if rng.random() < 0.2 else "") + newline.join(lines)).encode("utf-8")


class DarvisTagProperties(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.path = os.path.join(self.folder.name, "record.md")

    def tearDown(self):
        self.folder.cleanup()

    def load(self, data):
        with open(self.path, "wb") as handle:
            handle.write(data)
        return recall.load(self.path)

    def test_a_record_tagged_hidden_in_any_spelling_is_never_visible(self):
        for seed in range(CASES):
            rng = random.Random(seed)
            front = other_lines(rng)
            front[rng.randrange(len(front) + 1):0] = hidden_spelling(rng)
            data = record(front, rng, "m%d" % seed)
            with self.subTest(seed=seed, data=data):
                self.assertFalse(self.load(data)[3])

    def test_a_tag_written_twice_indented_or_split_by_an_odd_line_break_hides_the_record(self):
        for seed in range(CASES):
            rng = random.Random(seed)
            value = rng.choice(["visible", "hot", "hidden"])
            broken = rng.choice([
                ["darvis: " + value, "darvis: visible"],
                [rng.choice([" ", "\t", "  "]) + "darvis: " + value],
                ["darvis:" + rng.choice([" ", "\v", "\x85", "\f"]) + value],
                ["note: x" + rng.choice([" ", "\x1c", "\r"]) + "darvis: " + value],
                ["darvis:", "  - " + value, "  - visible"],
                ["darvis: " + rng.choice(["", '""', "[]", "maybe", "[hidden, hot]"])],
            ])
            front = other_lines(rng) + broken
            data = record(front, rng, "m%d" % seed)
            with self.subTest(seed=seed, data=data):
                self.assertFalse(self.load(data)[3])

    def test_no_file_content_makes_load_crash(self):
        for seed in range(CASES):
            rng = random.Random(seed)
            pieces = [b"---", b"\n", b"\r\n", b"darvis:", b" hidden", b"\xef\xbb\xbf", b"\xff", b"\xc3", b"- ", b"#",
                      b'"', b"'", b"[", b"]", b"\xe2\x80\xa8", b"title: x", b"\x00"]
            data = b"".join(rng.choice(pieces) for _ in range(rng.randrange(30)))
            with self.subTest(seed=seed, data=data):
                meta, body, flag, visible, reason = self.load(data)
                if b"darvis" in data.lower() and visible:
                    self.assertIn(flag, (None, "visible", "hot"))


if __name__ == "__main__":
    unittest.main()
