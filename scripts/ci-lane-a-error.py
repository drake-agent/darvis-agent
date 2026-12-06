#!/usr/bin/env python3
"""Print the one `::error::` annotation for a red lane A (the default selftest suite) of CI's selftest step.

Usage: ci-lane-a-error.py <lane A log> <lane A exit code, may be empty>

A failing default-suite check throws `CheckError.failed("<message>")`, and the log ends in Swift's
`Fatal error: Error raised at top level: DarvisSelfTest.CheckError.failed("<message>")` (exit 133). Without this line
every red lane A reads the same (`default(rc=133)`), so the annotation carries that message, which starts with the
check's name. When the message is only a count (`pattern guard: 4 failed`), the first `FAIL:` line that check printed
is added, so two different violations with one count read as two causes. Exit code 0 prints nothing.
The message is already in the job log (the step prints lane A's log); it is put on one line, workflow-command
characters encoded and cut to MAX_MESSAGE characters.
"""

import re
import sys

MAX_MESSAGE = 400
PREFIX = "default suite failed"
MARKER = "CheckError.failed(\""
TOP_LEVEL = "Error raised at top level: "
COUNT_ONLY = re.compile(r"^(?P<name>.+?): \d+ failed\.?$")
SWIFT_ESCAPES = {"n": "\n", "r": "\r", "t": "\t", "0": "\0", "\\": "\\", '"': '"', "'": "'"}


def swift_unescape(text):
    """Undo the escapes of Swift's debug description of a String (`\\"`, `\\\\`, `\\n`, `\\u{…}`)."""
    out, i = [], 0
    while i < len(text):
        ch = text[i]
        if ch == "\\" and i + 1 < len(text):
            nxt = text[i + 1]
            if nxt in SWIFT_ESCAPES:
                out.append(SWIFT_ESCAPES[nxt])
                i += 2
                continue
            match = re.match(r"u\{([0-9A-Fa-f]{1,8})\}", text[i + 1:])
            if match:
                try:
                    out.append(chr(int(match.group(1), 16)))
                except ValueError:
                    out.append(match.group(0))
                i += 1 + len(match.group(0))
                continue
        out.append(ch)
        i += 1
    return "".join(out)


def failure_message(lines):
    """The text inside the last `CheckError.failed("…")` line of the log; for another error Swift raised at top level
    (a file write that failed, …), that error as Swift printed it; else None."""
    for line in reversed(lines):
        start = line.rfind(MARKER)
        if start >= 0:
            body = line[start + len(MARKER):].rstrip()
            end = body.rfind('")')
            return swift_unescape(body[:end] if end >= 0 else body)
        start = line.find(TOP_LEVEL)
        if start >= 0 and line[start + len(TOP_LEVEL):].strip():
            return line[start + len(TOP_LEVEL):].strip()
    return None


def first_detail(lines, name):
    """The first `FAIL: <name>` line the check printed (`FAIL: pattern guard <rule>: …` or `FAIL: pattern guard: …`)."""
    for line in lines:
        text = line.strip()
        if text.startswith("FAIL: " + name):
            return text[len("FAIL: "):]
    return None


def one_line(text, limit=MAX_MESSAGE):
    text = " ".join(text.split())
    if len(text) > limit:
        text = text[: limit - 1] + "…"
    return text.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")


def annotation(log_text, rc):
    """The annotation line for lane A, or None when it passed (exit code 0)."""
    rc = (rc or "").strip()
    if rc == "0":
        return None
    rc_text = rc or "none"
    if log_text is None:
        return f"::error::{PREFIX} with no log (rc={rc_text})"
    lines = log_text.splitlines()
    message = failure_message(lines)
    if not message:
        return f"::error::{PREFIX} with no failure message (rc={rc_text})"
    count_only = COUNT_ONLY.match(message.strip())
    if count_only:
        detail = first_detail(lines, count_only.group("name"))
        if detail:
            message = f"{message.strip()} — first: {detail}"
    return f"::error::{PREFIX}: {one_line(message)} (rc={rc_text})"


def main(argv):
    if len(argv) != 3:
        print("usage: ci-lane-a-error.py <lane A log> <exit code>", file=sys.stderr)
        return 2
    try:
        with open(argv[1], encoding="utf-8", errors="replace") as handle:
            log_text = handle.read()
    except OSError:
        log_text = None
    line = annotation(log_text, argv[2])
    if line:
        print(line)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
