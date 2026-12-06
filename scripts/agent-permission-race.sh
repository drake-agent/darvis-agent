#!/bin/bash
set -uo pipefail

if [ $# -lt 1 ] || [ $# -gt 3 ]; then echo "FAIL: usage: $0 <darvis-selftest binary> [rounds] [copies]"; exit 2; fi
bin="$1"; rounds="${2:-10}"; copies="${3:-4}"
if [ ! -f "$bin" ] || [ ! -x "$bin" ]; then echo "FAIL: not an executable: $bin"; exit 2; fi
case "$rounds$copies" in *[!0-9]*|"") echo "FAIL: rounds and copies are whole numbers"; exit 2 ;; esac

logs="$(mktemp -d "${TMPDIR:-/tmp}/agent-permission-race.XXXXXX")" || { echo "FAIL: mktemp"; exit 2; }
failed=0
for round in $(seq 1 "$rounds"); do
    pids=()
    for copy in $(seq 1 "$copies"); do
        "$bin" --agent-permission >"$logs/r$round-c$copy.log" 2>&1 &
        pids+=("$!")
    done
    for copy in $(seq 1 "$copies"); do
        wait "${pids[$((copy - 1))]}"; rc=$?
        log="$logs/r$round-c$copy.log"
        if [ "$rc" != 0 ] || grep -q "Fatal error" "$log"; then
            failed=$((failed + 1))
            echo "FAIL: round $round copy $copy rc=$rc: $(grep -m1 -E "Fatal error|FAIL" "$log" | cut -c1-300)"
        fi
    done
    echo "round $round/$rounds done ($failed failed so far)"
done
echo "logs: $logs"
if [ "$failed" != 0 ]; then echo "FAIL: $failed of $((rounds * copies)) copies failed"; exit 1; fi
echo "PASS: all $((rounds * copies)) copies exited 0 with no Fatal error"
