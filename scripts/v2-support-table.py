#!/usr/bin/env python3
"""What works on which device right now: one support table for this Mac, Mac mini services, the other Mac and iPhone.

Every row is `works`, `limited` (with the reason) or `not checked` (with why). Read only: it runs the existing tools as
child commands with a time limit each (the app's `--health-check`, `v2-baseline.py`, `voice-latency.py`), launches no
other app mode and changes no Darvis settings, user stores or devices.

    python3 scripts/v2-support-table.py                          # installed /Applications/Darvis.app, no iPhone
    python3 scripts/v2-support-table.py --app build/Darvis.app --iphone --json /tmp/studio.json
    python3 scripts/v2-support-table.py --include /tmp/macbook.json   # a run from the other Mac as its own group

Exit 0 whenever the table printed (limited and not-checked rows included); 2 for bad arguments or a JSON path that
cannot be written (the table still prints, the file is left as it was).
"""
import argparse
import datetime
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import unicodedata

HERE = Path(__file__).resolve().parent
SCHEMA = "darvis.support-table/1"
HEALTH_SCHEMA = "darvis.health/1"
WORKS, LIMITED, NOT_CHECKED = "works", "limited", "not checked"
STATES = (WORKS, LIMITED, NOT_CHECKED)
TIMEOUTS = {"health": 120, "identity": 90, "latency": 90, "iphone": 300}
HEALTH_MARKER = b"DARVIS_HEALTH_CHECK_OK"
LATENCY_STAGES = ("firstSound", "answerSound")
MACHINES = {"studio": "Mac mini", "macbook": "MacBook"}
TEXT_LIMIT = 200
SECRET_WORDS = re.compile(r"(?i)\b(?:bearer|authorization|api[_-]?key|token|secret|password)\b\s*[:=]|"
                          r"\b(?:sk-[A-Za-z0-9_-]{8,}|gh[pousr]_[A-Za-z0-9]{10,}|xox[abprs]-[A-Za-z0-9-]{8,}|"
                          r"AKIA[0-9A-Z]{12,}|eyJ[A-Za-z0-9_-]{10,}\.)")
LONG_RUN = re.compile(r"[A-Za-z0-9+/_=-]{32,}")


def mixed(text):
    return bool(re.search("[a-z]", text) and re.search("[A-Z]", text) and re.search("[0-9]", text))


def token_like(word):
    """A word with a long run of lower, upper and digit. A word that starts with "/" or "~/" is a file path, and a path
    of folder names (the macOS temp folder /var/folders/<xx>/<random>/T/tmp…) is not a key: it counts only when one
    of its parts has 16+ characters with lower, upper and digit."""
    if word.startswith(("/", "~/")):
        return any(len(part) >= 16 and mixed(part) for part in word.split("/"))
    return any(mixed(run) for run in LONG_RUN.findall(word))


def safe(text, default):
    """One line, cut to the limit; text that looks like a key or token becomes "(hidden)"."""
    if not isinstance(text, str) or not text.strip():
        return default
    line = " ".join("".join(ch if ch.isprintable() else " " for ch in text).split())
    if SECRET_WORDS.search(line) or any(token_like(word) for word in line.split(" ")):
        return "(hidden)"
    return line[:TEXT_LIMIT]


def row(group, item, state, reason=None):
    return {"group": group, "item": safe(item, "?"), "state": state,
            "reason": None if state == WORKS and not reason else safe(reason, "no reason given")}


def run_child(argv, timeout, env=None):
    """(returncode, stdout, stderr) or ("timeout" | "missing", "", ""). A child that runs out is killed with its group."""
    try:
        proc = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                text=True, env=env, start_new_session=True)
    except OSError:
        return "missing", "", ""
    try:
        out, err = proc.communicate(timeout=timeout)
        return proc.returncode, out, err
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except OSError:
            pass
        proc.communicate()
        return "timeout", "", ""


def child_env():
    env = dict(os.environ)
    env["GIT_OPTIONAL_LOCKS"] = "0"
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    return env


def app_executable(app):
    """The bundle's executable, or (None, reason)."""
    try:
        with (app / "Contents/Info.plist").open("rb") as stream:
            info = plistlib.load(stream)
        name = info["CFBundleExecutable"]
        if not isinstance(name, str) or Path(name).name != name:
            return None, "the app's Info.plist names no valid executable"
    except FileNotFoundError:
        return None, "no app at %s" % app
    except (OSError, ValueError, KeyError, TypeError, plistlib.InvalidFileException):
        return None, "the app's Info.plist is unreadable"
    path = app / "Contents/MacOS" / name
    return (path, None) if path.is_file() and os.access(path, os.X_OK) else (None, "the app has no runnable executable")


def has_health_check(path):
    tail = b""
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1 << 20), b""):
            if HEALTH_MARKER in tail + chunk:
                return True
            tail = chunk[-len(HEALTH_MARKER):]
    return False


def health_rows(app, timeout):
    local, studio = "this_mac", "studio"

    def both(reason):
        return [row(local, "health check", NOT_CHECKED, reason), row(studio, "health check", NOT_CHECKED, reason)]

    exe, problem = app_executable(app)
    if exe is None:
        return both(problem)
    try:
        if not has_health_check(exe):
            return both("this build has no --health-check mode; not launched")
    except OSError:
        return both("the app's executable is unreadable")
    with tempfile.TemporaryDirectory(prefix="darvis-support-") as scratch:
        out = Path(scratch) / "health.json"
        code, _, _ = run_child([str(exe), "--health-check", str(out)], timeout)
        if code == "timeout":
            return both("timed out after %d s" % timeout)
        if code != 0:
            return both("the health check failed (exit %s)" % code)
        try:
            report = json.loads(out.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return both("the health check wrote no readable report")
    if not isinstance(report, dict) or report.get("schema") != HEALTH_SCHEMA or not isinstance(report.get("items"), list):
        return both("the health report has an unknown format")
    rows, unreadable = [], 0
    mapping = {"ok": WORKS, "blocked": LIMITED, "unknown": NOT_CHECKED}
    for item in report["items"]:
        if not (isinstance(item, dict) and item.get("machine") in ("local", "studio", "remote") and item.get("state") in mapping
                and isinstance(item.get("title") or item.get("id"), str)):
            unreadable += 1
            continue
        state = mapping[item["state"]]
        reason = None
        if state != WORKS:
            detail = safe(item.get("detail"), "")
            fix = safe(item.get("fix"), "")
            reason = " — ".join(part for part in (detail, fix) if part and part != "(hidden)") or \
                ("(hidden)" if "(hidden)" in (detail, fix) else
                 "blocked, no detail given" if state == LIMITED else "not confirmed, no detail given")
        rows.append(row(local if item["machine"] == "local" else studio, item.get("title") or item["id"], state, reason))
    if unreadable:
        rows.append(row(local, "health report", NOT_CHECKED, "%d unreadable report row(s) left out" % unreadable))
    if not any(r["group"] == local for r in rows):
        rows.append(row(local, "health check", NOT_CHECKED, "the report has no rows for this Mac"))
    if not any(r["group"] == studio for r in rows):
        rows.append(row(studio, "health check", NOT_CHECKED, "the report has no Mac mini rows (a guest build checks none)"))
    return rows


def baseline(app, timeout, iphone):
    argv = [sys.executable, "-I", "-B", str(HERE / "v2-baseline.py"), "--app", str(app)] + (["--iphone"] if iphone else [])
    code, out, _ = run_child(argv, timeout, child_env())
    if code == "timeout":
        return None, "timed out after %d s" % timeout
    if code not in (0, 2, 3):
        return None, "v2-baseline.py failed (exit %s)" % code
    try:
        report = json.loads(out)
    except ValueError:
        return None, "v2-baseline.py printed no readable report"
    return (report, None) if isinstance(report, dict) else (None, "v2-baseline.py printed no readable report")


def short(value):
    text = json.dumps(value) if not isinstance(value, str) else value
    return text[:12] if re.fullmatch(r"[0-9a-f]{40,64}", text) else text[:60]


def identity_rows(app, timeout):
    group = "this_mac"
    report, problem = baseline(app, timeout, iphone=False)
    if report is None:
        return [row(group, "install identity", NOT_CHECKED, problem)]
    fields = (report.get("release_manifest") or {}).get("fields")
    if not isinstance(fields, dict) or not fields:
        return [row(group, "install identity", NOT_CHECKED, "the baseline report has no manifest fields")]
    rows = []
    for name, field in fields.items():
        item = "install identity: %s" % name
        state = field.get("state") if isinstance(field, dict) else None
        if state == "same":
            rows.append(row(group, item, WORKS))
        elif state == "different":
            rows.append(row(group, item, LIMITED, "installed %s, checkout %s" % (short(field.get("installed")),
                                                                                short(field.get("source")))))
        elif state == "unverified":
            rows.append(row(group, item, NOT_CHECKED, safe(field.get("reason"), "unverified")))
        else:
            rows.append(row(group, item, NOT_CHECKED, "unreadable field in the baseline report"))
    return rows


IPHONE_REASONS = {"no_reachable_device": "no reachable iPhone", "app_not_installed": "app not installed"}


def phone_reason(text):
    text = text if isinstance(text, str) else ""
    return IPHONE_REASONS.get(text, safe(text, "device query failed"))


def iphone_rows(app, timeout, asked):
    group = "iphone"
    if not asked:
        return [row(group, "iPhone app", NOT_CHECKED, "not asked (run with --iphone)")]
    report, problem = baseline(app, timeout, iphone=True)
    if report is None:
        return [row(group, "iPhone app", NOT_CHECKED, problem)]
    phone = report.get("iphone") if isinstance(report.get("iphone"), dict) else {}
    devices = phone.get("devices")
    if phone.get("status") != "observed" or not isinstance(devices, list) or not devices:
        return [row(group, "iPhone app", NOT_CHECKED, phone_reason(phone.get("reason")))]
    rows = []
    for index, device in enumerate(devices, 1):
        device = device if isinstance(device, dict) else {}
        item = "iPhone app on %s" % safe(device.get("name"), "device %d" % index)
        error = device.get("error")
        if error == "app_not_installed":
            rows.append(row(group, item, LIMITED, "app not installed"))
        elif error:
            rows.append(row(group, item, NOT_CHECKED, phone_reason(error)))
        else:
            rows.append(row(group, item, WORKS, "version %s (build %s)" % (safe(device.get("version"), "?"),
                                                                            safe(device.get("build"), "?"))))
    return rows


def latency_rows(window, timeout):
    group = "this_mac"
    env = child_env()

    def every(state, reason):
        return [row(group, "voice latency: %s" % stage, state, reason) for stage in LATENCY_STAGES]

    if shutil.which("log", path=env.get("PATH")) is None:
        return every(NOT_CHECKED, "tool missing: log")
    argv = [sys.executable, "-I", "-B", str(HERE / "voice-latency.py")] + (["--last", window] if window else [])
    code, out, _ = run_child(argv, timeout, env)
    if code == "timeout":
        return every(NOT_CHECKED, "timed out after %d s" % timeout)
    if code != 0:
        return every(NOT_CHECKED, "the log read failed (exit %s)" % code)
    span = window or "default window"
    if out.startswith("No Darvis timing lines"):
        return every(NOT_CHECKED, "no log lines in the last %s" % span)
    table = {}
    for line in out.splitlines()[1:]:
        parts = line[:55].split()
        if len(parts) == 5:
            table[parts[0]] = (parts[1:], line[55:].strip())
    rows = []
    for stage in LATENCY_STAGES:
        item = "voice latency: %s" % stage
        if stage not in table:
            rows.append(row(group, item, NOT_CHECKED, "no %s lines in the last %s" % (stage, span)))
            continue
        (n, p50, p90, _), others = table[stage]
        if p50 == "-":
            rows.append(row(group, item, NOT_CHECKED, "no succeeded samples in the last %s (%s)" % (span, others or "none")))
        else:
            rows.append(row(group, item, WORKS, "p50 %s ms, p90 %s ms (n %s, last %s)" % (p50, p90, n, span)))
    return rows


def host_name():
    code, out, _ = run_child(["scutil", "--get", "ComputerName"], 10)
    name = out.strip() if code == 0 else ""
    return safe(name or socket.gethostname(), "this Mac")


def machine_of(host):
    lowered = host.lower()
    return "studio" if "studio" in lowered else "macbook" if "macbook" in lowered else None


def read_include(path):
    """(machine, host, run_at, rows of its own "this Mac" group) or (None, reason)."""
    try:
        if path.is_symlink():
            return None, "%s is a symlink; not read" % path.name
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None, "could not read %s" % path.name
    if not isinstance(data, dict) or data.get("schema") != SCHEMA or not isinstance(data.get("rows"), list):
        return None, "%s is not a support-table JSON" % path.name
    host = safe(data.get("host"), "unknown host")
    machine = data.get("machine") if data.get("machine") in MACHINES else machine_of(host)
    rows = [r for r in data["rows"] if isinstance(r, dict) and r.get("group") == "this_mac" and r.get("state") in STATES]
    return (machine, host, safe(data.get("run_at"), "unknown time"), rows), None


def build(args):
    host = host_name()
    machine = args.machine or machine_of(host)
    results = {}
    jobs = {
        "health": lambda: health_rows(args.app, args.limit("health")),
        "identity": lambda: identity_rows(args.app, args.limit("identity")),
        "latency": lambda: latency_rows(args.last, args.limit("latency")),
        "iphone": lambda: iphone_rows(args.app, args.limit("iphone"), args.iphone),
    }

    def work(name):
        try:
            results[name] = jobs[name]()
        except Exception as error:
            results[name] = [row({"iphone": "iphone", "health": "this_mac"}.get(name, "this_mac"), name, NOT_CHECKED,
                                 "the %s probe broke (%s)" % (name, type(error).__name__))]

    threads = [threading.Thread(target=work, args=(name,), daemon=True) for name in jobs]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    rows = results["health"] + results["identity"] + results["latency"]
    rows.sort(key=lambda r: r["group"] != "this_mac")
    this_label = "This Mac (%s)" % host
    groups = [{"id": "this_mac", "label": this_label}, {"id": "studio", "label": "Mac mini services"}]
    other_machine = {"studio": "macbook", "macbook": "studio"}.get(machine)
    other_rows = []
    included = 0
    for path in args.include:
        found, problem = read_include(path)
        gid = "other_%d" % (included + 1)
        included += 1
        if found is None:
            label = MACHINES.get(other_machine, "Other Mac")
            groups.append({"id": gid, "label": "%s (from --include)" % label})
            other_rows.append(row(gid, "included run", NOT_CHECKED, problem))
            continue
        inc_machine, inc_host, run_at, inc_rows = found
        groups.append({"id": gid, "label": "%s (%s, run %s)" % (MACHINES.get(inc_machine, "Other Mac"), inc_host, run_at)})
        other_rows += [row(gid, r.get("item"), r["state"], r.get("reason")) for r in inc_rows] or \
            [row(gid, "included run", NOT_CHECKED, "the included run has no rows for its own Mac")]
        if inc_machine == other_machine:
            other_machine = None
    if included == 0 or other_machine:
        label = MACHINES.get(other_machine, "Other Mac (MacBook or Mac mini)")
        groups.append({"id": "other", "label": label})
        other_rows.append(row("other", "support table", NOT_CHECKED,
                              "not run on that Mac (pass its --json output with --include)"))
    groups.append({"id": "iphone", "label": "iPhone"})
    return {"schema": SCHEMA, "host": host, "machine": machine,
            "run_at": datetime.datetime.now().astimezone().isoformat(timespec="seconds"),
            "app": str(args.app), "groups": groups, "rows": rows + other_rows + results["iphone"]}


def cells(text):
    """Terminal columns: Hangul and other wide characters take two."""
    return sum(2 if unicodedata.east_asian_width(ch) in "WF" else 1 for ch in text)


def render(table):
    lines = ["Darvis support table — %s, %s" % (table["host"], table["run_at"]), ""]
    width = max([cells(r["item"]) for r in table["rows"]] + [10])
    for group in table["groups"]:
        lines.append(group["label"])
        for r in (r for r in table["rows"] if r["group"] == group["id"]):
            pad = " " * (width - cells(r["item"]))
            lines.append(("  %-12s %s%s  %s" % (r["state"], r["item"], pad, r["reason"] or "")).rstrip())
        lines.append("")
    counts = {state: sum(r["state"] == state for r in table["rows"]) for state in STATES}
    lines.append("%d works, %d limited, %d not checked" % (counts[WORKS], counts[LIMITED], counts[NOT_CHECKED]))
    return "\n".join(lines)


def json_target_problem(path):
    """Why `--json` may not write here (None when it may). Only a missing file or an earlier table is replaced."""
    if path.is_symlink():
        return "%s is a symlink" % path
    if not path.parent.is_dir():
        return "no folder %s" % path.parent
    if path.exists():
        if not path.is_file():
            return "%s is not a file" % path
        try:
            if json.loads(path.read_text(encoding="utf-8")).get("schema") != SCHEMA:
                raise ValueError
        except (OSError, ValueError, AttributeError):
            return "%s exists and is not an earlier support table; left as it was" % path
    return None


def write_json(path, table):
    problem = json_target_problem(path)
    if problem:
        return problem
    fd, temp = tempfile.mkstemp(prefix=".support-table-", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as stream:
            json.dump(table, stream, ensure_ascii=False, indent=2)
            stream.write("\n")
        os.replace(temp, path)
    except OSError as error:
        try:
            os.unlink(temp)
        except OSError:
            pass
        return "could not write %s (%s)" % (path, type(error).__name__)
    return None


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--app", type=Path, default=Path("/Applications/Darvis.app"),
                        help="Darvis build for the health check and install identity (default /Applications/Darvis.app)")
    parser.add_argument("--iphone", action="store_true", help="also list the phone app on reachable iPhones (devicectl)")
    parser.add_argument("--json", type=Path, help="also write the rows as JSON here (for --include on the other Mac)")
    parser.add_argument("--include", type=Path, action="append", default=[],
                        help="a --json file from a run on the other Mac, shown as its own group (repeatable)")
    parser.add_argument("--last", help="voice latency log window, passed to voice-latency.py (its default: 24h)")
    parser.add_argument("--machine", choices=sorted(MACHINES), help="which Mac this is (default: from its name)")
    parser.add_argument("--timeout", type=float,
                        help="upper limit in seconds for each child tool (defaults: %s)"
                        % ", ".join("%s %d" % kv for kv in TIMEOUTS.items()))
    args = parser.parse_args(argv)
    if args.timeout is not None and args.timeout <= 0:
        parser.error("--timeout must be positive")
    args.limit = lambda name: min(TIMEOUTS[name], args.timeout) if args.timeout else TIMEOUTS[name]
    if args.json and (problem := json_target_problem(args.json)):
        parser.error("--json: " + problem)
    table = build(args)
    print(render(table))
    if args.json and (problem := write_json(args.json, table)):
        print("v2-support-table: --json: " + problem, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
