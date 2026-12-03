#!/usr/bin/env python3
"""Run on the simulator's Mac. Uses a four-minute, loopback-only test host.

With --thoughts-base DIR the host serves DIR/thoughts (a scratch 생각 녹음 store, e.g. from
`darvis-selftest --thought-words-live DIR/thoughts`) and the run is unattended: the installed phone app is launched with
the pairing code in its environment (DARVIS_PHONE_PAIR) and DARVIS_PHONE_SCRIPT=thoughts, opens 생각 녹음 and the newest
playable memo, plays it and writes Documents/thought-run/play.jsonl. This script takes the screenshot while it plays,
copies the log to --out and checks it: the highlighted index never goes back, changes at least 3 times, equals the
timeline's index(at:) at every sample, and the tap on a later word moves playback to that word's start (±0.2 s).
"""
import argparse
import base64
import json
import os
import secrets
import select
import shutil
import subprocess
import sys
import threading
import time
import uuid


def check_play_log(rows):
    """Problems in the phone's play log (empty = pass) and a one-line summary."""
    problems = []
    samples = [r for r in rows if r.get("event") == "sample"]
    taps = [r for r in rows if r.get("event") == "tap"]
    failed = [r for r in rows if r.get("event") == "failed"]
    if failed:
        problems.append("the phone failed: " + failed[0].get("reason", "?"))
    if len(samples) < 50:
        problems.append(f"only {len(samples)} samples (5 s every 100 ms = 51)")
    previous, changes, highlighted = None, 0, 0
    for row in samples:
        index = row.get("index")
        if index != row.get("expected"):
            problems.append(f"at {row.get('t')} s the screen's index {index} != timeline index(at:) {row.get('expected')}")
        if index is None:
            continue
        highlighted += 1
        if previous is not None:
            if index < previous:
                problems.append(f"the index went back at {row.get('t')} s ({previous} -> {index})")
            elif index != previous:
                changes += 1
        previous = index
    if changes < 3:
        problems.append(f"the highlighted index changed {changes} times (need 3)")
    times = [r.get("t", 0) for r in samples]
    if times and times[-1] - times[0] < 4:
        problems.append(f"the player time moved {times[-1] - times[0]:.2f} s in 5 s")
    if len(taps) != 1:
        problems.append(f"{len(taps)} tap rows (need 1)")
    else:
        tap = taps[0]
        if abs(tap["after"] - tap["start"]) > 0.2:
            problems.append(f"the tap moved playback to {tap['after']} s, the word starts at {tap['start']} s")
        if tap["start"] <= tap["before"]:
            problems.append("the tapped word is not later than the playback time")
        if not tap.get("playing"):
            problems.append("playback stopped after the tap")
    summary = (f"{len(samples)} samples, {highlighted} highlighted, {changes} index changes"
               + (f", tap word {taps[0]['index']} start {taps[0]['start']:.2f} s -> {taps[0]['after']:.2f} s" if len(taps) == 1 else ""))
    return problems, summary


def run_thoughts(args, endpoint, send):
    """The unattended 생각 녹음 run on the simulator; returns the process exit code."""
    simctl = ["xcrun", "simctl"]
    out = os.path.abspath(args.out)
    os.makedirs(out, exist_ok=True)
    code = "DARVIS1:" + base64.b64encode(json.dumps(endpoint).encode()).decode()
    subprocess.run(simctl + ["terminate", args.device, args.bundle], capture_output=True)
    container = subprocess.run(simctl + ["get_app_container", args.device, args.bundle, "data"],
                               capture_output=True, text=True, check=True).stdout.strip()
    log = os.path.join(container, "Documents", "thought-run", "play.jsonl")
    if os.path.exists(log):
        os.remove(log)
    environment = dict(os.environ, SIMCTL_CHILD_DARVIS_PHONE_SCRIPT="thoughts", SIMCTL_CHILD_DARVIS_PHONE_PAIR=code)
    subprocess.run(simctl + ["launch", args.device, args.bundle], env=environment, check=True, capture_output=True)
    print("SIMULATOR_THOUGHTS_LAUNCHED", flush=True)
    rows, shot, deadline = [], False, time.time() + 150
    while time.time() < deadline:
        time.sleep(0.1)
        try:
            with open(log, encoding="utf-8") as handle:
                rows = [json.loads(line) for line in handle if line.strip()]
        except (OSError, ValueError):
            continue
        events = [r.get("event") for r in rows]
        if "shot" in events and not shot:
            subprocess.run(simctl + ["io", args.device, "screenshot", os.path.join(out, "phone-thought-playing.png")],
                           check=True, capture_output=True)
            shot = True
            print("SIMULATOR_THOUGHTS_SCREENSHOT", flush=True)
        if "done" in events or "failed" in events:
            break
    if os.path.exists(log):
        shutil.copyfile(log, os.path.join(out, "play.jsonl"))
    problems, summary = check_play_log(rows)
    if not shot:
        problems.append("no screenshot while playing")
    for problem in problems:
        print("FAIL: " + problem, flush=True)
    send("finish")
    if problems:
        print("PHONE_THOUGHTS_RUN_FAILED: " + summary, flush=True)
        return 1
    print("PHONE_THOUGHTS_RUN_OK: " + summary, flush=True)
    return 0


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--server", required=True)
    parser.add_argument("--device", required=True)
    parser.add_argument("--port", type=int, default=28775)
    parser.add_argument("--thoughts-base", help="serve DIR/thoughts and run the unattended 생각 녹음 check")
    parser.add_argument("--bundle", default="app.darvis.phone")
    parser.add_argument("--out", default="phone-thoughts-run")
    args = parser.parse_args()
    clipboard = ["xcrun", "simctl"]
    previous = b"" if args.thoughts_base else subprocess.run(clipboard + ["pbpaste", args.device], capture_output=True, check=True).stdout
    server = [args.server, "--network-server"] + (["--thoughts-base", os.path.abspath(args.thoughts_base)] if args.thoughts_base else [])
    endpoint = dict(version=1, host="127.0.0.1", port=args.port,
                    name="Darvis Simulator Check", identity=str(uuid.uuid4()),
                    secret=base64.b64encode(secrets.token_bytes(32)).decode())
    with subprocess.Popen(server, stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True) as process:
        ready = threading.Event()

        def observe():
            for line in process.stdout:
                if line.strip() in {"NETWORK_READY", "NETWORK_OFFLINE"}:
                    print(line.strip(), flush=True)
                if line.strip() == "NETWORK_READY":
                    ready.set()

        threading.Thread(target=observe, daemon=True).start()

        def send(command):
            process.stdin.write(command + "\n")
            process.stdin.flush()

        try:
            send(json.dumps(endpoint))
            if not ready.wait(15):
                raise RuntimeError("Test listener did not start")
            if args.thoughts_base:
                result = run_thoughts(args, endpoint, send)
                if process.wait(timeout=10) != 0:
                    raise RuntimeError("Test listener failed")
                sys.exit(result)
            code = "DARVIS1:" + base64.b64encode(json.dumps(endpoint).encode()).decode()
            subprocess.run(clipboard + ["pbcopy", args.device], input=code.encode(), check=True)
            print("SIMULATOR_CODE_READY: use the app's Paste button; expires after 240 seconds", flush=True)
            print("Commands: stop, start, finish", flush=True)
            while process.poll() is None:
                if not select.select([sys.stdin], [], [], 0.5)[0]:
                    continue
                line = sys.stdin.readline()
                if not line or process.poll() is not None:
                    break
                command = line.strip()
                if command in {"stop", "start", "finish"}:
                    send(command)
                    if command == "finish":
                        break
        except BrokenPipeError:
            if process.wait(timeout=5) not in (0, 124):
                raise RuntimeError("Test listener exited unexpectedly") from None
        finally:
            if process.poll() is None:
                try:
                    send("finish")
                    process.wait(timeout=5)
                except (BrokenPipeError, subprocess.TimeoutExpired):
                    process.terminate()
                    process.wait(timeout=5)
            if not args.thoughts_base:
                subprocess.run(clipboard + ["pbcopy", args.device], input=previous, check=True)
            print("SIMULATOR_CHECK_CLOSED: listener stopped" + ("" if args.thoughts_base else "; clipboard restored"), flush=True)
        if process.returncode == 124:
            print("SIMULATOR_CHECK_EXPIRED: four-minute test limit reached", flush=True)
        elif process.returncode != 0:
            raise RuntimeError("Test listener failed")


if __name__ == "__main__":
    main()
