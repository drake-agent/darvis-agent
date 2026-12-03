#!/usr/bin/env python3
"""Fail when Swift UI code gains raw design values instead of Darvis tokens.

A ratchet: scripts/design-rules-baseline.json holds how many raw values each file
already has, per rule. A file may keep or lower its count; it may not raise it, and
a new file starts at zero. So old code keeps working and every new line uses
DarvisTheme (colors) and DarvisScale (DarvisSpace, DarvisRadius, DarvisTextSize, DarvisTarget,
DarvisOpacity). The call window's palette (CallPalette.swift) is the one other place a color may be spelled out.

  python3 scripts/check-design-rules.py            # check (the default selftest runs this)
  python3 scripts/check-design-rules.py --update   # write lowered counts back; never raises one
  python3 scripts/check-design-rules.py --fix [PATH ...]  # swap values equal to a token step (same look)

Escapes, for a value that truly is not a design token (artwork, a measured layout):
  a comment on the line (or any line of a multi-line call)   // design-ok: <why>
  a comment in the first 30 lines   // design-ok-file: <why>
Raising a count in the baseline by hand is allowed only with a reason in the PR.
"""
from __future__ import annotations

from bisect import bisect_right
import argparse
import json
import os
import re
import tempfile
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BASELINE = ROOT / "scripts" / "design-rules-baseline.json"
SCAN_DIRS = ("src/Sources/DarvisUI", "src/Sources/DarvisMac", "src/iOS")
TOKEN_FILES = {"src/Sources/DarvisUI/DarvisTheme.swift", "src/Sources/DarvisUI/DarvisScale.swift"}
PALETTE_FILES = {"src/Sources/DarvisUI/CallPalette.swift"}
HARNESS_NAMES = (
    "DarvisMac/AgentAskRender.swift", "DarvisMac/AgentConnectRender.swift", "DarvisMac/AttentionLiveCheck.swift",
    "DarvisMac/BlueyChecks.swift",
    "DarvisMac/CallPillRender.swift", "DarvisMac/CallSinceLookRender.swift",
    "DarvisMac/CallWindowRender+CanvasRender.swift", "DarvisMac/CallWindowRender+StageRender.swift",
    "DarvisMac/CallWindowRender.swift", "DarvisMac/CanvasBoardLiveCheck.swift", "DarvisMac/ChoreoCheck.swift",
    "DarvisMac/DarvisMacApp+ACPRender.swift", "DarvisMac/DarvisMacApp+Render.swift", "DarvisMac/DasksRender.swift",
    "DarvisMac/EchoCheck.swift", "DarvisMac/EffectsRenderCheck.swift", "DarvisMac/GuestOnboardingRenderCheck.swift",
    "DarvisMac/HomeDeckRender.swift", "DarvisMac/KeepAwakeLiveCheck.swift", "DarvisMac/MainConvoDemo.swift",
    "DarvisMac/MissionRenderCheck.swift", "DarvisMac/NativeActionsCheck.swift",
    "DarvisMac/NotchFrameTimeCheck.swift", "DarvisMac/PanelChecks.swift",
    "DarvisMac/PointAskRenderCheck.swift",
    "DarvisMac/ResultCardAttentionCheck.swift", "DarvisMac/ResultCardCheck.swift",
    "DarvisMac/ResultCardReviewCheck.swift", "DarvisMac/ResultStripRender.swift", "DarvisMac/SettingsRenderCheck.swift",
    "DarvisMac/ShortcutRecorderCheck.swift", "DarvisMac/SteerBoxRender.swift", "DarvisMac/TextGrabRenderCheck.swift",
    "DarvisMac/ThoughtRenderCheck.swift",
)
HARNESS_FILES = frozenset("src/Sources/" + name for name in HARNESS_NAMES) | {"src/iOS/Tests/WidgetContractChecks.swift"}


def is_harness(rel: str) -> bool:
    return rel in HARNESS_FILES

NUM = (r"(?P<num>-?(?:0[xX][0-9A-Fa-f_]+(?:\.[0-9A-Fa-f_]+)?(?:[pP][-+]?[0-9_]+)?"
       r"|0[oO][0-7_]+|0[bB][01_]+|[0-9][0-9_]*(?:\.[0-9][0-9_]*)?(?:[eE][-+]?[0-9_]+)?))")
END = r"\s*[,)]"
RULES: dict[str, tuple[re.Pattern[str], str]] = {
    "raw-color": (
        re.compile(r"\b(?:Color|NSColor|UIColor|CGColor)\(\s*(?:\.[A-Za-z0-9]+\s*,\s*)?"
                   r"(?:red|white|gray|hue|srgbRed|calibratedRed|calibratedWhite|calibratedHue|displayP3Red|deviceRed|deviceWhite|hex)\s*:"
                   r"\s*[(\s]*(?:(?:Double|CGFloat|Float)\(\s*)*-?(?:[0-9]|0x)"
                   r"|\bDarvisRGB\(\s*red:\s*[(\s]*(?:(?:Double|CGFloat|Float)\(\s*)*-?(?:[0-9]|0x)"
                   r"|\b(?:night|day|dark|light|rgb):\s*\(\s*[0-9]+\s*,\s*[0-9]+\s*,\s*[0-9]+\s*\)"),
        "use a DarvisTheme color role (accent, cardFill, attention, success, error, statusColor …)",
    ),
    "raw-font-size": (
        re.compile(r"(?:\.system\(\s*size:|[sS]ystemFont\(\s*ofSize:|\bFont\(\s*name:[^()]*?,\s*size:|\.custom\([^()]*?,\s*size:)\s*"
                   + NUM + END),
        "use a text style (.body, .caption) or .darvisFont(DarvisTextSize); on AppKit, DarvisTextSize.<step>.value",
    ),
    "raw-radius": (
        re.compile(r"(?:\bcornerRadius:|\.cornerRadius\()\s*" + NUM + END),
        "use DarvisRadius (.chip, .control, .field, .card, .panel).value or .darvisCorner(_:)",
    ),
    "raw-padding": (
        re.compile(r"\.padding\(\s*(?:(?P<edges>\.[A-Za-z]+|\[[^\]]*\])\s*,\s*)?" + NUM + r"\s*\)"),
        "use .darvisPadding(DarvisSpace) or .darvisPadding(edges, DarvisSpace)",
    ),
    "raw-spacing": (
        re.compile(r"\bspacing:\s*" + NUM + END),
        "use DarvisSpace (.hairline, .tight, .compact, .regular, .roomy, .loose, .section).value",
    ),
    "raw-ternary": (
        re.compile(r"(?:\.padding\(|\bspacing:|\bsize:|\bradius:)[^)\n]*?\?\s*" + NUM + r"\s*:"),
        "use DarvisSpace / DarvisTextSize / DarvisRadius values in both arms (compact ? DarvisSpace.regular.value : …)",
    ),
    "raw-ternary-else": (
        re.compile(r"(?:\.padding\(|\bspacing:|\bsize:|\bradius:)[^)\n]*?\?[^:\n]*:\s*" + NUM + END),
        "use DarvisSpace / DarvisTextSize / DarvisRadius values in both arms (compact ? … : DarvisSpace.roomy.value)",
    ),
    "raw-radius-param": (
        re.compile(r"\.(?!blur\b|shadow\b)[A-Za-z]+\(\s*radius:\s*" + NUM + END),
        "use DarvisRadius (.panel, .hero …).value",
    ),
    "retired-text-style": (
        re.compile(r"(?:(?<![A-Za-z0-9_])|(?<=Font)|(?<=TextStyle))\.(?:subheadline|footnote)\b"),
        "use .callout instead of .subheadline and .caption instead of .footnote",
    ),
    "raw-line-spacing": (
        re.compile(r"\.lineSpacing\(\s*" + NUM + r"\s*\)"),
        "use DarvisLeading (.tight, .prose).value",
    ),
}
ZERO_OK = {"raw-padding", "raw-spacing", "raw-ternary", "raw-ternary-else"}
COLOR_RULES = frozenset({"raw-color"})

CALL_RULES: dict[str, tuple[str, str]] = {
    "raw-frame": (".frame(", "use DarvisTarget.minimum (44) or a DarvisScale step; a measured layout ends the line "
                             "with // design-ok: <why>"),
    "raw-opacity": (".opacity(", "use DarvisOpacity (.wash, .edge, .line, .disabled, .half, .secondary).value"),
}
FRAME_LABEL = re.compile(r"\s*(?:min|ideal|max)?(?:[wW]idth|[hH]eight)\s*:(?P<expr>.*)", re.S)
FREE_OPACITY = {0.0, 1.0}
_NUM_ONLY = re.compile(r"\s*" + NUM + r"\s*")
LINE_OK = "design-ok:"
FILE_OK = "design-ok-file:"


def number_value(text: str) -> float | None:
    """The value of a Swift number literal, or None when it does not parse."""
    t = text.replace("_", "")
    sign = -1.0 if t.startswith("-") else 1.0
    t = t.lstrip("-")
    try:
        if t[:2] in ("0x", "0X"):
            return sign * float.fromhex(t)
        if t[:2] in ("0o", "0O"):
            return sign * int(t[2:], 8)
        if t[:2] in ("0b", "0B"):
            return sign * int(t[2:], 2)
        return sign * float(t)
    except ValueError:
        return None


_CODE_TOKEN = re.compile(r'//[^\n]*|/\*|\*/|#+"""|#+"|"""|"|\n')
_CODE_TOKEN_INTERP = re.compile(r'//[^\n]*|/\*|\*/|#+"""|#+"|"""|"|\(|\)|\n')
_BLOCK_COMMENT_TOKEN = re.compile(r'/\*|\*/')
_NON_NEWLINE = re.compile(r'[^\n]+')


def mask(text: str) -> tuple[str, dict[int, str]]:
    r"""Blank out comments and string literals (newlines kept, so line numbers hold).

    Returns the code-only text and each line's comment text, which is where the
    design-ok escapes are read from. Handles nested /* */, // inside strings,
    escapes, multi-line \"\"\" strings, raw #"…"# strings (and their \#" escapes),
    and string interpolation \( … ), whose inside is code again.
    """
    out: list[str] = []
    comment_parts: dict[int, list[str]] = {}
    line = 1
    n = len(text)

    def blank(i: int, j: int, comment: bool) -> None:
        nonlocal line
        if i >= j:
            return
        seg = text[i:j]
        if "\n" not in seg:
            out.append(" " * len(seg))
            if comment:
                comment_parts.setdefault(line, []).append(seg)
            return
        parts = seg.split("\n")
        out.append("\n".join(" " * len(p) for p in parts))
        if comment:
            for offset, part in enumerate(parts):
                if part:
                    comment_parts.setdefault(line + offset, []).append(part)
        line += len(parts) - 1

    def code(i: int, in_interpolation: bool) -> int:
        """Lex code from i; inside an interpolation, stop after its closing paren."""
        nonlocal line
        depth = 0
        pattern = _CODE_TOKEN_INTERP if in_interpolation else _CODE_TOKEN
        while i < n:
            m = pattern.search(text, i)
            if m is None:
                out.append(text[i:])
                return n
            start = m.start()
            if start > i:
                out.append(text[i:start])
            tok = m.group(0)
            if tok == "\n":
                out.append("\n")
                line += 1
                i = m.end()
            elif tok.startswith("//"):
                blank(start, m.end(), True)
                i = m.end()
            elif tok == "/*":
                level, j = 1, m.end()
                while level > 0:
                    bm = _BLOCK_COMMENT_TOKEN.search(text, j)
                    if bm is None:
                        j = n
                        break
                    level += 1 if bm.group(0) == "/*" else -1
                    j = bm.end()
                blank(start, j, True)
                i = j
            elif tok == "*/":
                out.append(tok)
                i = m.end()
            elif tok == "(":
                depth += 1
                out.append("(")
                i = m.end()
            elif tok == ")":
                if depth == 0:
                    blank(start, start + 1, False)
                    return start + 1
                depth -= 1
                out.append(")")
                i = m.end()
            else:
                i = string(start)
        return i

    def string(i: int) -> int:
        """Blank one string literal starting at i (its interpolations stay code); return the index after it."""
        hashes = 0
        while i + hashes < n and text[i + hashes] == "#":
            hashes += 1
        q = i + hashes
        triple = text.startswith('"""', q)
        closer = ('"""' if triple else '"') + "#" * hashes
        escape = "\\" + "#" * hashes
        j = q + (3 if triple else 1)
        blank(i, j, False)
        start = j
        esc_char = escape[0]
        close_char = closer[0]
        while j < n:
            ne = text.find(escape, j)
            nc = text.find(closer, j)
            nn = -1 if triple else text.find("\n", j)
            candidates = [p for p in (ne, nc, nn) if p >= 0]
            if not candidates:
                j = n
                break
            nxt = min(candidates)
            if nxt == ne:
                after = nxt + len(escape)
                if after < n and text[after] == "(":
                    blank(start, after + 1, False)
                    j = code(after + 1, True)
                    start = j
                    continue
                j = after + 1
                continue
            if nxt == nc:
                blank(start, nxt + len(closer), False)
                return nxt + len(closer)
            j = nxt
            break
        blank(start, j, False)
        return j

    code(0, False)
    comments = {ln: "".join(parts) for ln, parts in comment_parts.items()}
    return "".join(out), comments


_RULE_GATES: dict[str, tuple[str, ...]] = {
    "raw-color": ("Color(", "DarvisRGB(", ": ("),
    "raw-font-size": (".system(", "ystemFont(", "Font(", ".custom("),
    "raw-radius": ("cornerRadius",),
    "raw-padding": (".padding(",),
    "raw-spacing": ("spacing:",),
    "raw-ternary": ("?",),
    "raw-ternary-else": ("?",),
    "raw-radius-param": ("radius:",),
    "retired-text-style": (".subheadline", ".footnote"),
    "raw-line-spacing": (".lineSpacing(",),
}


def _top_level(expr: str, chars: str) -> list[int]:
    """Offsets of `chars` in expr outside any (), [] or {}."""
    depth, at = 0, []
    for i, ch in enumerate(expr):
        if ch in "([{":
            depth += 1
        elif ch in ")]}":
            depth -= 1
        elif depth == 0 and ch in chars:
            at.append(i)
    return at


def _literal_spans(expr: str, base: int) -> list[tuple[int, int, float]]:
    """(start, end, value) of the literal that is the whole expression or one arm of a ternary in it."""
    whole = _NUM_ONLY.fullmatch(expr)
    if whole:
        value = number_value(whole.group("num"))
        return [] if value is None else [(base + whole.start("num"), base + whole.end("num"), value)]
    marks = _top_level(expr, "?")
    if len(marks) != 1:
        return []
    q = marks[0]
    colons = _top_level(expr[q + 1:], ":")
    if len(colons) != 1:
        return []
    c = q + 1 + colons[0]
    spans = []
    for lo, hi in ((q + 1, c), (c + 1, len(expr))):
        arm = _NUM_ONLY.fullmatch(expr[lo:hi])
        if arm:
            value = number_value(arm.group("num"))
            if value is not None:
                spans.append((base + lo + arm.start("num"), base + lo + arm.end("num"), value))
    return spans


def call_literals(code: str, rule: str) -> list[tuple[int, int, int, int, float]]:
    """(call start, call end, literal start, literal end, value) for each raw literal of a CALL_RULES rule."""
    opener = CALL_RULES[rule][0]
    found = []
    i = code.find(opener)
    while i >= 0:
        start = i + len(opener)
        depth, j = 1, start
        while j < len(code) and depth:
            depth += {"(": 1, ")": -1}.get(code[j], 0)
            j += 1
        args = code[start:j - 1]
        cuts = [-1] + _top_level(args, ",") + [len(args)]
        for lo, hi in zip(cuts, cuts[1:]):
            arg = args[lo + 1:hi]
            if rule == "raw-frame":
                label = FRAME_LABEL.fullmatch(arg)
                if not label:
                    continue
                spans = _literal_spans(label.group("expr"), start + lo + 1 + label.start("expr"))
                spans = [s for s in spans if s[2] != 0]
            else:
                spans = [s for s in _literal_spans(arg, start + lo + 1) if s[2] not in FREE_OPACITY]
            found.extend((i, j, a, b, v) for a, b, v in spans)
        i = code.find(opener, start)
    return found


def scan_text(text: str, skip: frozenset[str] = frozenset()) -> dict[str, list[int]]:
    """Rule id -> line numbers with a raw value, for one file's text (rules in `skip` are not read)."""
    active = [
        (rule, pattern)
        for rule, (pattern, _) in RULES.items()
        if rule not in skip and any(tok in text for tok in _RULE_GATES[rule])
    ]
    calls = [rule for rule, (opener, _) in CALL_RULES.items() if rule not in skip and opener in text]
    if not active and not calls:
        return {}
    code, comments = mask(text)
    if any(FILE_OK in comments.get(number, "") for number in range(1, 31)):
        return {}
    newlines: list[int] | None = None
    hits: dict[str, list[int]] = {}
    for rule, pattern in active:
        if not any(tok in code for tok in _RULE_GATES[rule]):
            continue
        for match in pattern.finditer(code):
            if "num" in pattern.groupindex and rule in ZERO_OK and number_value(match.group("num")) == 0:
                continue
            if newlines is None:
                newlines = [idx for idx, ch in enumerate(code) if ch == "\n"]
            first = bisect_right(newlines, match.start()) + 1
            last = first + match.group(0).count("\n")
            if any(LINE_OK in comments.get(number, "") for number in range(first, last + 1)):
                continue
            hits.setdefault(rule, []).append(first)
    for rule in calls:
        for call_start, call_end, lit_start, _, _ in call_literals(code, rule):
            if newlines is None:
                newlines = [idx for idx, ch in enumerate(code) if ch == "\n"]
            first = bisect_right(newlines, call_start) + 1
            last = bisect_right(newlines, call_end - 1) + 1
            if any(LINE_OK in comments.get(number, "") for number in range(first, last + 1)):
                continue
            hits.setdefault(rule, []).append(bisect_right(newlines, lit_start) + 1)
    for lines in hits.values():
        lines.sort()
    return hits


def scan(root: Path) -> dict[str, dict[str, list[int]]]:
    result: dict[str, dict[str, list[int]]] = {}
    for folder in SCAN_DIRS:
        base = root / folder
        if not base.is_dir():
            continue
        for path in sorted(base.rglob("*.swift")):
            rel = path.relative_to(root).as_posix()
            if rel in TOKEN_FILES or is_harness(rel):
                continue
            skip = COLOR_RULES if rel in PALETTE_FILES else frozenset()
            hits = scan_text(path.read_text(encoding="utf-8", errors="replace"), skip)
            if hits:
                result[rel] = hits
    return result


def load_baseline(path: Path) -> dict[str, dict[str, int]]:
    if not path.exists():
        return {}
    data = json.loads(path.read_text(encoding="utf-8"))
    return data.get("files", {})


def write_baseline(path: Path, files: dict[str, dict[str, int]]) -> None:
    """One line per file, so a cleanup's diff shows only the files it touched."""
    rows = [f"    {json.dumps(name)}: {json.dumps(dict(sorted(rules.items())))}"
            for name, rules in sorted(files.items()) if rules]
    about = "Raw design values each file may still hold (scripts/check-design-rules.py). Lower only."
    files_body = ("\n" + ",\n".join(rows) + "\n  ") if rows else ""
    path.write_text("{\n" + f'  "about": {json.dumps(about)},\n' + '  "files": {' + files_body + "}\n}\n",
                    encoding="utf-8")


def check(root: Path, baseline_path: Path, update: bool, init: bool) -> int:
    found = scan(root)
    counts = {name: {rule: len(lines) for rule, lines in hits.items()} for name, hits in found.items()}
    if init:
        write_baseline(baseline_path, counts)
        print(f"design-rules: wrote baseline for {len(counts)} files")
        return 0
    baseline = load_baseline(baseline_path)
    failures: list[str] = []
    lowered: dict[str, dict[str, int]] = {}
    for name in sorted(set(counts) | set(baseline)):
        have = counts.get(name, {})
        allowed = baseline.get(name, {})
        kept: dict[str, int] = {}
        for rule in sorted(set(have) | set(allowed)):
            now, limit = have.get(rule, 0), allowed.get(rule, 0)
            if now > limit:
                lines = ", ".join(str(n) for n in found[name][rule])
                hint = RULES[rule][1] if rule in RULES else CALL_RULES[rule][1]
                failures.append(f"{name}: {rule} {now} > allowed {limit} (lines {lines})\n    fix: {hint}")
            kept[rule] = min(now, limit)
        if any(kept.values()):
            lowered[name] = {rule: count for rule, count in kept.items() if count}
    if update:
        write_baseline(baseline_path, lowered)
        print("design-rules: baseline updated (lowered counts only)")
    if failures:
        print("design-rules: FAIL — new raw design values. Use the Darvis tokens:")
        for failure in failures:
            print("  " + failure)
        print("  A value that is truly not a token (artwork, measured layout): end the line with "
              "`// design-ok: <why>`.")
        return 1
    total = sum(sum(rules.values()) for rules in counts.values())
    slack = sum(sum(rules.values()) for rules in baseline.values()) - total
    note = f"; {slack} below baseline, run --update to lock it in" if slack > 0 and not update else ""
    print(f"design-rules: PASS ({total} old raw values left in {len(counts)} files{note})")
    return 0


SCALE_FILE = "src/Sources/DarvisUI/DarvisScale.swift"
SCALE_FOR = {"raw-padding": "DarvisSpace", "raw-spacing": "DarvisSpace", "raw-radius": "DarvisRadius",
             "raw-font-size": "DarvisTextSize"}


def read_scale(root: Path) -> dict[str, dict[float, str]]:
    """enum name -> {value: case} from DarvisScale.swift, so --fix always matches the real tokens.

    DarvisTarget's `static let` sizes come back as {value: "DarvisTarget.<name>"}."""
    text = (root / SCALE_FILE).read_text(encoding="utf-8")
    scale: dict[str, dict[float, str]] = {}
    for enum, body in re.findall(r"enum (Darvis\w+): (?:CGFloat|Double)[^{]*\{(.*?)\n\}", text, re.S):
        scale[enum] = {float(v): name for name, v in re.findall(r"\bcase (\w+) = ([0-9.]+)", body)}
    for body in re.findall(r"enum DarvisTarget \{(.*?)\n\}", text, re.S):
        scale["DarvisTarget"] = {float(v): f"DarvisTarget.{name}"
                                 for name, v in re.findall(r"static let (\w+): CGFloat = ([0-9.]+)", body)}
    return scale


def fix_text(text: str, scale: dict[str, dict[float, str]]) -> tuple[str, int]:
    """Swap raw values that equal a token step for that token; the look does not change.

    Values between steps (5, 7, 18 …) and colors are left alone: changing them changes
    the look, so they wait for a design decision.
    """
    code, comments = mask(text)
    if any(FILE_OK in comments.get(number, "") for number in range(1, 31)):
        return text, 0
    edits: list[tuple[int, int, str]] = []
    for rule, enum in SCALE_FOR.items():
        pattern = RULES[rule][0]
        for match in pattern.finditer(code):
            value = number_value(match.group("num"))
            step = scale.get(enum, {}).get(value) if value is not None else None
            if step is None:
                continue
            first = code.count("\n", 0, match.start()) + 1
            last = first + match.group(0).count("\n")
            if any(LINE_OK in comments.get(n, "") for n in range(first, last + 1)):
                continue
            if rule == "raw-padding":
                edges = text[match.start("edges"):match.end("edges")] if match.group("edges") else None
                new = f".darvisPadding({edges}, .{step})" if edges else f".darvisPadding(.{step})"
                edits.append((match.start(), match.end(), new))
            else:
                edits.append((match.start("num"), match.end("num"), f"{enum}.{step}.value"))
    for rule, enum in (("raw-frame", "DarvisTarget"), ("raw-opacity", "DarvisOpacity")):
        for call_start, call_end, lit_start, lit_end, value in call_literals(code, rule):
            step = scale.get(enum, {}).get(value)
            if step is None:
                continue
            first = code.count("\n", 0, call_start) + 1
            last = first + code.count("\n", call_start, call_end)
            if any(LINE_OK in comments.get(n, "") for n in range(first, last + 1)):
                continue
            edits.append((lit_start, lit_end, step if enum == "DarvisTarget" else f"{enum}.{step}.value"))
    for start, end, new in sorted(edits, reverse=True):
        text = text[:start] + new + text[end:]
    return text, len(edits)


def fix(root: Path, paths: list[str]) -> int:
    scale = read_scale(root)
    total = 0
    targets = [root / p for p in paths] if paths else [root / d for d in SCAN_DIRS]
    for target in targets:
        files = [target] if target.is_file() else sorted(target.rglob("*.swift"))
        for path in files:
            rel = path.relative_to(root).as_posix()
            if rel in TOKEN_FILES or is_harness(rel) or not any(rel.startswith(d + "/") for d in SCAN_DIRS):
                continue
            old = path.read_text(encoding="utf-8")
            new, count = fix_text(old, scale)
            if count:
                fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.", suffix=".fix")
                try:
                    with os.fdopen(fd, "w", encoding="utf-8") as handle:
                        handle.write(new)
                    os.chmod(tmp, path.stat().st_mode & 0o7777)
                    os.replace(tmp, path)
                except BaseException:
                    os.unlink(tmp)
                    raise
                print(f"{rel}: {count} values -> tokens")
                total += count
    print(f"design-rules: --fix swapped {total} values; build, then run --update")
    return 0


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--update", action="store_true", help="write lowered counts back (never raises one)")
    parser.add_argument("--fix", nargs="*", metavar="PATH", default=None,
                        help="swap raw values equal to a token step for the token (same look); then build and --update")
    parser.add_argument("--init", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("--root", type=Path, default=ROOT, help=argparse.SUPPRESS)
    parser.add_argument("--baseline", type=Path, default=None, help=argparse.SUPPRESS)
    args = parser.parse_args(argv)
    baseline = args.baseline or args.root / "scripts" / "design-rules-baseline.json"
    if args.fix is not None:
        return fix(args.root, args.fix)
    return check(args.root, baseline, args.update, args.init)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
