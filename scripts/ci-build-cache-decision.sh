#!/usr/bin/env bash
set -uo pipefail

if [ "$#" -ne 3 ]; then
  echo "usage: $0 <clean_build> <cache_root> <toolchain line>" >&2
  exit 2
fi
clean_build="$1"
cache_root="$2"
want="$3"
scratch="$cache_root/build"
limit_mb=8192

if [ "$clean_build" = "true" ]; then echo "clean_build input: cold build"; exit 1; fi
if [ "$(cat "$cache_root/toolchain" 2>/dev/null || true)" != "$want" ]; then echo "toolchain changed: cold build"; exit 1; fi
if [ -e "$scratch" ]; then
  if ! du_out="$(du -sm "$scratch" 2>/dev/null)"; then echo "build folder size check failed (du): cold build"; exit 1; fi
  size_mb="${du_out%%[[:space:]]*}"
  case "$size_mb" in
    '' | *[!0-9]*) echo "build folder size check failed (no number from du): cold build"; exit 1 ;;
  esac
else
  size_mb=0
fi
if [ "$size_mb" -gt "$limit_mb" ]; then echo "build folder is ${size_mb} MB (> 8 GB): cold build"; exit 1; fi
echo "reusing build folder (${size_mb} MB)"
exit 0
