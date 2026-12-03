#!/usr/bin/env python3
"""Voice latency from this Mac's unified log: p50 / p90 / max per stage.

Reads the `command-timing` lines (CommandTiming: firstToken, firstSound, answerSound and the older stages) and the
`CallLatency` lines (speech-text, speech-sound, decision-card) that Darvis writes. Only succeeded spans are counted;
other outcomes are counted per stage. No spoken words are in either log.

    python3 scripts/voice-latency.py            # last 24 hours
    python3 scripts/voice-latency.py --last 2h
"""
import argparse
import json
import re
import subprocess
from collections import defaultdict

TIMING = re.compile(r"stage=(\w+) outcome=(\w+) ms=([\d.]+)")
CALL = re.compile(r"(speech-text|speech-sound|decision-card) (\d+)ms")
ORDER = ["speechPreparation", "speechFinalization", "interpretation", "submission", "hostAcceptance",
         "firstToken", "firstSound", "answerSound", "resultObservation",
         "speech-text", "speech-sound", "decision-card"]


def percentile(values, p):
    values = sorted(values)
    return values[min(len(values) - 1, int(round(p / 100 * (len(values) - 1))))]


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--last", default="24h", help="log window, as `log show --last` takes it (default 24h)")
    args = parser.parse_args()
    predicate = 'subsystem == "app.darvis" AND (category == "command-timing" OR category == "CallLatency")'
    output = subprocess.run(["log", "show", "--last", args.last, "--style", "ndjson", "--predicate", predicate],
                            capture_output=True, text=True, check=True).stdout
    samples, others = defaultdict(list), defaultdict(lambda: defaultdict(int))
    for line in output.splitlines():
        try:
            message = json.loads(line).get("eventMessage", "")
        except json.JSONDecodeError:
            continue
        if match := TIMING.search(message):
            stage, outcome, ms = match.group(1), match.group(2), float(match.group(3))
            if outcome == "succeeded":
                samples[stage].append(ms)
            else:
                others[stage][outcome] += 1
        else:
            for name, ms in CALL.findall(message)[-1:]:
                samples[name].append(float(ms))
    stages = [s for s in ORDER if s in samples or s in others] + sorted(set(samples) - set(ORDER))
    if not stages:
        print(f"No Darvis timing lines in the last {args.last}.")
        return
    print(f"{'stage':<20}{'n':>5}{'p50 ms':>10}{'p90 ms':>10}{'max ms':>10}  other outcomes")
    for stage in stages:
        values = samples.get(stage, [])
        rest = ", ".join(f"{k} {v}" for k, v in sorted(others[stage].items()))
        if values:
            print(f"{stage:<20}{len(values):>5}{percentile(values, 50):>10.0f}{percentile(values, 90):>10.0f}"
                  f"{max(values):>10.0f}  {rest}")
        else:
            print(f"{stage:<20}{0:>5}{'-':>10}{'-':>10}{'-':>10}  {rest}")


if __name__ == "__main__":
    main()
