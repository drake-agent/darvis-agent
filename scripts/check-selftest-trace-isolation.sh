#!/bin/bash
set -uo pipefail

if [ $# -ne 2 ]; then echo "FAIL: usage: $0 <darvis-selftest binary> <new output folder>"; exit 2; fi
bin="$1"; out="$2"
if [ ! -f "$bin" ] || [ ! -x "$bin" ]; then echo "FAIL: not an executable: $bin"; exit 2; fi
if [ -e "$out" ] || [ -L "$out" ]; then echo "FAIL: output folder already exists: $out"; exit 2; fi
fixture="$(cd "$(dirname "$0")/.." && pwd)/src/Tests/TraceFixtures/codex-command.jsonl"
if [ ! -f "$fixture" ]; then echo "FAIL: fixture missing: $fixture"; exit 2; fi
mkdir -p "$out" || { echo "FAIL: cannot create $out"; exit 2; }

tmp="$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null || true)"; tmp="${tmp:-${TMPDIR:-/tmp}}"; tmp="${tmp%/}"
root="$(mktemp -d "$tmp/darvis-trace-iso.XXXXXX")" || { echo "FAIL: mktemp"; exit 2; }
lane_pids=()
real="$bin"
while [ -L "$real" ]; do
  link="$(readlink "$real")"
  case "$link" in /*) real="$link" ;; *) real="$(dirname "$real")/$link" ;; esac
done
real="$(cd "$(dirname "$real")" && pwd -P)/$(basename "$real")" || { echo "FAIL: cannot resolve $bin"; rm -rf "$root"; exit 2; }
bin_b="$(dirname "$real")/darvis-selftest-lane-b"
bin_c="$(dirname "$real")/darvis-selftest-lane-c"
for lane_link in "$bin_b" "$bin_c"; do
  lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
  if [ "$(lower "$(basename "$real")")" = "$(lower "$(basename "$lane_link")")" ] \
     || [ "$(lower "$(basename "$bin")")" = "$(lower "$(basename "$lane_link")")" ]; then
    echo "FAIL: the binary may not be named $(basename "$lane_link")"; rm -rf "$root"; exit 2
  fi
done
cleanup() {
  local pid
  for pid in ${lane_pids[@]+"${lane_pids[@]}"}; do kill "$pid" 2>/dev/null; done
  chmod -R u+rwX "$root" 2>/dev/null; rm -rf "$root"
  rm -f "$bin_b" "$bin_c"
}
trap cleanup EXIT
for lane_link in "$bin_b" "$bin_c"; do
  rm -f "$lane_link"
  ln "$real" "$lane_link" 2>/dev/null || cp -p "$real" "$lane_link" || { echo "FAIL: cannot make $lane_link"; exit 2; }
done
seeded=320
old="$(date -v-2H +%Y%m%d%H%M.%S)"

template="$root/template-traces"
mkdir -p "$template" || { echo "FAIL: cannot create $template"; exit 2; }
for ((i = 0; i < seeded; i++)); do
  cp "$fixture" "$template/$(uuidgen).jsonl" || { echo "FAIL: cannot seed $template"; exit 2; }
done
touch -t "$old" "$template"/*.jsonl || { echo "FAIL: cannot age $template"; exit 2; }
if [ "$(find "$template" -type f -name '*.jsonl' | grep -c .)" -ne "$seeded" ]; then
  echo "FAIL: template holds the wrong number of files"; exit 2
fi

traces_of() { printf '%s/Library/Application Support/Darvis/traces' "$1"; }

seed() {
  local traces; traces="$(traces_of "$1")"
  rm -rf "$traces" &&
  mkdir -p "$(dirname "$traces")" &&
  cp -Rp "$template" "$traces" &&
  [ "$(find "$traces" -type f -name '*.jsonl' | grep -c .)" -eq "$seeded" ] ||
  { echo "FAIL: cannot seed $traces"; return 1; }
}

snapshot() {
  (cd "$(traces_of "$1")" 2>/dev/null || exit 0
   { find . -type f -exec shasum -a 256 {} + | sed 's/^/S /'
     find . -exec stat -f 'T %Lp %z %m %N' {} +; } |
   awk '
     $1 == "S" { sum[substr($0, 69)] = $2; next }   # "S <64 hex>  <path>": the path starts at column 69
     $1 == "T" { p = $0; sub(/^T [^ ]+ [^ ]+ [^ ]+ /, "", p); meta[p] = $2 " " $3 " " $4 }
     END { for (p in meta) print p " " meta[p] " " ((p in sum) ? sum[p] : "-") }' |
   LC_ALL=C sort)
}

names() { sed -n 's/^\.\/\([^ ]*\) .*/\1/p' | LC_ALL=C sort; }

run() {
  local home="$1"; shift
  env -u DARVIS_TRACE -u DARVIS_MEMORY_DIRECTORY -u DARVIS_PHONE_SETTINGS \
      -u DARVIS_ECHO_TRACE -u DARVIS_INTENT_DUMP HOME="$home" CFFIXED_USER_HOME="$home" TMPDIR="$tmp/" "$@"
}

guard() {
  local home="$1" guard_bin="$2" lane="$3" log="$out/guard-trace-check-$3.log" before rc listed traces
  traces="$(traces_of "$home")"
  before="$(snapshot "$home")"
  run "$home" "$guard_bin" --trace-check > "$log" 2>&1; rc=$?
  listed="$( (cd "$traces" && ls -1 | grep '\.jsonl$') | grep -oFf /dev/stdin "$log" | LC_ALL=C sort -u | grep -c . || true)"
  echo "guard $lane: --trace-check rc=$rc listed=$listed/$seeded"
  [ "$rc" -eq 0 ] && [ "$listed" -eq "$seeded" ] && [ "$(snapshot "$home")" = "$before" ]
}

lane() {
  local lane_id="$1" home="$2" lane_bin="$3"; shift 3
  local before after mode name log rc ok created deleted failed changed swarm result t0 took
  local -a args
  before="$(snapshot "$home")"
  for mode in "$@"; do
    case "$mode" in
      default) args=() ;;
      --swarm-child) swarm="$(mktemp -d "$root/swarm.XXXXXX")"; args=(--swarm-child complete "$swarm") ;;
      *) args=("$mode") ;;
    esac
    name="${mode#--}"
    log="$out/mode-$name.log"
    result="$out/result-$name.txt"
    failed=0; changed=0
    t0="$(date +%s)"
    run "$home" DARVIS_TRACE=1 "$lane_bin" ${args[@]+"${args[@]}"} > "$log" 2>&1; rc=$?
    took=$(($(date +%s) - t0))
    echo "lane $lane_id: $name rc=$rc took=${took}s"
    after="$(snapshot "$home")"
    {
      if [ "$after" = "$before" ]; then
        echo "MODE $name rc=$rc traces=unchanged"
      else
        created="$(comm -13 <(names <<< "$before") <(names <<< "$after") | grep -c . || true)"
        deleted="$(comm -23 <(names <<< "$before") <(names <<< "$after") | grep -c . || true)"
        echo "MODE $name rc=$rc traces=CHANGED created=$created deleted=$deleted"
        changed=1
      fi
      ok=0; grep -q "DARVIS_SELFTEST_OK" "$log" && ok=1
      if [ "$rc" -ne 0 ]; then
        echo "FAIL: $name exited $rc (see $log)"
        tail -n 40 "$log" | sed 's/^/  | /'
        failed=1
      fi
      case "$mode" in
        default|--spec-unknown-flag)
          if [ "$ok" -ne 1 ]; then echo "FAIL: $name did not print DARVIS_SELFTEST_OK"; failed=1; fi ;;
        *)
          if [ "$ok" -eq 1 ]; then echo "FAIL: $name fell through to the default suite"; failed=1; fi ;;
      esac
    } > "$result"
    echo "failed=$failed changed=$changed" > "$out/state-$name"
    if [ "$changed" -eq 1 ]; then
      seed "$home" || return 1
      before="$(snapshot "$home")"
    fi
  done
}

modes=(default --spec-unknown-flag --call-stop --call-visible --call-jobs --call-results --call-speech --call-wrapup
       --call-steer --call-pool --call-work --addressee --front-desk --hands-free --mac-presence
       --trace --approval-rules --trace-replay --swarm-child)
lane_a=(default)
lane_c=(--spec-unknown-flag)
lane_b=()
for mode in "${modes[@]}"; do
  case " ${lane_a[*]} ${lane_c[*]} " in *" $mode "*) ;; *) lane_b+=("$mode") ;; esac
done
home_a="$root/home-a"
home_b="$root/home-b"
home_c="$root/home-c"

seed "$home_a" || exit 2
seed "$home_b" || exit 2
seed "$home_c" || exit 2
guard_ok=1
guard "$home_a" "$bin" a || guard_ok=0
guard "$home_b" "$bin_b" b || guard_ok=0
guard "$home_c" "$bin_c" c || guard_ok=0
if [ "$guard_ok" -ne 1 ]; then
  echo "NEEDS-SPEC: the binary does not read the fake home's traces folder"
  exit 3
fi

lane a "$home_a" "$bin" "${lane_a[@]}" & lane_pids+=($!)
lane b "$home_b" "$bin_b" "${lane_b[@]}" & lane_pids+=($!)
lane c "$home_c" "$bin_c" "${lane_c[@]}" & lane_pids+=($!)
lanes_t0="$(date +%s)"
lanes_ok=1
for pid in "${lane_pids[@]}"; do wait "$pid" || lanes_ok=0; done
lane_pids=()
echo "lanes took $(($(date +%s) - lanes_t0))s"

failed=0
changed=0
if [ "$lanes_ok" -ne 1 ]; then echo "FAIL: a lane stopped early"; failed=1; fi
for mode in "${modes[@]}"; do
  name="${mode#--}"
  state="$(cat "$out/state-$name" 2>/dev/null || true)"
  if [ -z "$state" ] || [ ! -f "$out/result-$name.txt" ]; then
    echo "FAIL: $name has no result (it never ran or its lane stopped)"
    failed=1
    continue
  fi
  cat "$out/result-$name.txt"
  case "$state" in *"failed=1"*) failed=1 ;; esac
  case "$state" in *"changed=1"*) changed=1 ;; esac
done

for home in "$home_a" "$home_b" "$home_c"; do
  if [ -e "$home/Library/Application Support/Darvis Guest" ]; then
    echo "FAIL: a Darvis Guest folder appeared under the fake home ($(basename "$home"))"; failed=1
  fi
done

if [ "$failed" -eq 0 ] && [ "$changed" -eq 0 ]; then
  echo "TRACE-ISOLATION-OK"
  exit 0
fi
echo "TRACE-ISOLATION-FAIL"
exit 1
