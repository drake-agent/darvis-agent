#!/usr/bin/env python3
"""Writes the fixture for `darvis --verify-point-ask`: a busy grid of seven-segment numbers with one big "7",
magenta squares in the four corners, and a sidecar JSON with the layout (same name, .json).

Usage: verify-point-ask-fixture.py OUTDIR [X Y]  -> OUTDIR/darvis-point-ask-fixture.png and .json
X Y move the "7" (default 780 360), e.g. away from a system prompt that covers the middle of the screen.
No third-party packages: the PNG is written with zlib.
"""
import json, os, random, struct, sys, zlib

WIDTH, HEIGHT, MARKER = 1200, 800, 24
TARGET_X, TARGET_Y, TARGET_RADIUS = (int(sys.argv[2]), int(sys.argv[3]), 120) if len(sys.argv) > 3 else (780, 360, 120)
NAME = "darvis-point-ask-fixture"

pixels = bytearray([246, 244, 238] * WIDTH * HEIGHT)

def rect(x, y, w, h, color):
    x0, y0 = max(0, int(x)), max(0, int(y))
    x1, y1 = min(WIDTH, int(x + w)), min(HEIGHT, int(y + h))
    if x1 <= x0 or y1 <= y0:
        return
    row = bytes(color) * (x1 - x0)
    for yy in range(y0, y1):
        start = (yy * WIDTH + x0) * 3
        pixels[start:start + len(row)] = row

SEGMENTS = {"0": "abcdef", "1": "bc", "2": "abged", "3": "abgcd", "4": "fgbc", "5": "afgcd",
            "6": "afgedc", "7": "abc", "8": "abcdefg", "9": "abcfgd"}

def digit(ch, x, y, w, h, t, color):
    """Seven-segment glyph with top-left (x, y), size w x h, stroke t."""
    half = h / 2
    parts = {"a": (x, y, w, t), "g": (x, y + half - t / 2, w, t), "d": (x, y + h - t, w, t),
             "f": (x, y, t, half), "b": (x + w - t, y, t, half),
             "e": (x, y + half, t, half), "c": (x + w - t, y + half, t, half)}
    for segment in SEGMENTS[ch]:
        rect(*parts[segment], color)

random.seed(7)
for _ in range(120):
    rect(random.uniform(0, WIDTH), random.uniform(0, HEIGHT), random.uniform(20, 140), random.uniform(10, 50),
         [random.randint(150, 235) for _ in range(3)])
for row in range(14):
    for column in range(22):
        x, y = 30 + column * 52, 30 + row * 54
        if abs(x + 12 - TARGET_X) < TARGET_RADIUS + 40 and abs(y + 18 - TARGET_Y) < TARGET_RADIUS + 40:
            continue
        digit(random.choice("01234568 9".replace(" ", "")), x, y, 22, 36, 4, (60, 62, 72))
rect(TARGET_X - 80, TARGET_Y - 105, 160, 210, (255, 255, 255))
digit("7", TARGET_X - 55, TARGET_Y - 85, 110, 170, 18, (20, 20, 26))
for x, y in [(0, 0), (WIDTH - MARKER, 0), (0, HEIGHT - MARKER), (WIDTH - MARKER, HEIGHT - MARKER)]:
    rect(x, y, MARKER, MARKER, (255, 0, 255))

def png(path):
    raw = b"".join(b"\x00" + bytes(pixels[y * WIDTH * 3:(y + 1) * WIDTH * 3]) for y in range(HEIGHT))
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    with open(path, "wb") as handle:
        handle.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", WIDTH, HEIGHT, 8, 2, 0, 0, 0))
                     + chunk(b"IDAT", zlib.compress(raw, 6)) + chunk(b"IEND", b""))

outdir = sys.argv[1] if len(sys.argv) > 1 else "."
os.makedirs(outdir, exist_ok=True)
image = os.path.join(outdir, NAME + ".png")
png(image)
with open(os.path.join(outdir, NAME + ".json"), "w") as handle:
    json.dump({"width": WIDTH, "height": HEIGHT, "targetX": TARGET_X, "targetY": TARGET_Y,
               "targetRadius": TARGET_RADIUS, "marker": MARKER, "digit": "7"}, handle)
print(image)
