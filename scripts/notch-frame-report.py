#!/usr/bin/env python3
"""Recompute the notch frame-time numbers from a frames.csv written by `darvis --check-notch-frame-time`.

usage: python3 scripts/notch-frame-report.py <frames.csv> [--refresh HZ]

Prints the same p50/p95/p99, hitch count and worst frame as the check (frames not in `rest`, nearest-rank
percentiles, hitch = frame_ms > 1.5 x the refresh period), plus dropped frames (each hitch counts
round(frame_ms / period) - 1, halves rounded up) and size jumps (a frame whose width or height changes by more than
25 % of its move's total travel, travel = max - min over the move's frames and the frame before its first). The
refresh rate comes from the CSV's `# refresh_hz=` header line unless --refresh is given. Standard library only.
"""
import argparse
import csv
import math
import sys


def read(path):
    refresh = None
    rows = []
    with open(path, newline="") as handle:
        lines = []
        for line in handle:
            if line.startswith("#"):
                for field in line[1:].split():
                    key, _, value = field.partition("=")
                    if key == "refresh_hz":
                        refresh = float(value)
                continue
            lines.append(line)
    for row in csv.DictReader(lines):
        rows.append({
            "t": float(row["t_ms"]), "frame": float(row["frame_ms"]), "width": float(row["width"]),
            "height": float(row["height"]), "phase": row["phase"], "move": int(row["move"]),
        })
    return refresh, rows


def rank(values, p):
    if not values:
        return 0.0
    return values[max(0, min(len(values) - 1, math.ceil(p * len(values)) - 1))]


def size_jumps(rows):
    """Jumps in non-rest frames. A move's travel and steps include the frame just before its first one (where it
    starts from), so a jump on a move's first frame counts too."""
    moves = {}
    for index, row in enumerate(rows):
        if row["phase"] != "rest":
            moves.setdefault(row["move"], []).append(index)
    jumps = 0
    for indexes in moves.values():
        series = ([indexes[0] - 1] if indexes[0] > 0 else []) + indexes
        travel_w = max(rows[i]["width"] for i in series) - min(rows[i]["width"] for i in series)
        travel_h = max(rows[i]["height"] for i in series) - min(rows[i]["height"] for i in series)
        for a, b in zip(series, series[1:]):
            dw = abs(rows[b]["width"] - rows[a]["width"])
            dh = abs(rows[b]["height"] - rows[a]["height"])
            if (travel_w > 0 and dw > 0.25 * travel_w) or (travel_h > 0 and dh > 0.25 * travel_h):
                jumps += 1
    return jumps


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("csv")
    parser.add_argument("--refresh", type=float, help="display refresh rate in Hz (default: the CSV header)")
    args = parser.parse_args()
    header_refresh, rows = read(args.csv)
    refresh = args.refresh or header_refresh
    if not refresh or refresh <= 0:
        sys.exit("no refresh rate: pass --refresh HZ (the CSV has no # refresh_hz= line)")
    period = 1000.0 / refresh
    limit = 1.5 * period
    moving = [row for row in rows if row["phase"] != "rest"]
    values = sorted(row["frame"] for row in moving)
    hitches = [v for v in values if v > limit]
    dropped = sum(math.floor(v / period + 0.5) - 1 for v in hitches)
    print("NOTCH_FRAME_TIME refresh=%.0f frames=%d p50=%.2f p95=%.2f p99=%.2f hitches=%d worst=%.2f" % (
        refresh, len(values), rank(values, 0.5), rank(values, 0.95), rank(values, 0.99), len(hitches),
        values[-1] if values else 0.0))
    print("dropped=%d size_jumps=%d hitch_limit_ms=%.2f" % (dropped, size_jumps(rows), limit))
    for phase in ["expand", "collapse", "peek", "breath", "spam", "rest"]:
        frames = [row["frame"] for row in rows if row["phase"] == phase]
        print("%-9s frames=%d hitches=%d worst=%.2f" % (
            phase, len(frames), sum(1 for v in frames if v > limit), max(frames) if frames else 0.0))


if __name__ == "__main__":
    main()
