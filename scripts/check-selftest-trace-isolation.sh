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
real_dir="$(dirname "$real")"

# One shard per core (2 to 4), and the three groups below run one after another: the checks' own timeouts assume a free core.
SHARDS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
[ "$SHARDS" -lt 2 ] && SHARDS=2
[ "$SHARDS" -gt 4 ] && SHARDS=4
B_LANES=2
lane_links=()
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
make_link() {
  local suffix="$1" link="$real_dir/darvis-selftest-trace-$1"
  if [ "$(lower "$(basename "$real")")" = "$(lower "$(basename "$link")")" ] \
     || [ "$(lower "$(basename "$bin")")" = "$(lower "$(basename "$link")")" ]; then
    echo "FAIL: the binary may not be named $(basename "$link")"; rm -rf "$root"; exit 2
  fi
  rm -f "$link"
  ln "$real" "$link" 2>/dev/null || cp -p "$real" "$link" || { echo "FAIL: cannot make $link"; exit 2; }
  lane_links+=("$link")
}

cleanup() {
  local pid link
  for pid in ${lane_pids[@]+"${lane_pids[@]}"}; do kill "$pid" 2>/dev/null; done
  chmod -R u+rwX "$root" 2>/dev/null; rm -rf "$root"
  for link in ${lane_links[@]+"${lane_links[@]}"}; do rm -f "$link"; done
}
trap cleanup EXIT

for s in $(seq 1 "$SHARDS"); do
  make_link "a$s"
  make_link "c$s"
done
for b in $(seq 1 "$B_LANES"); do
  make_link "b$b"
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
      -u DARVIS_ECHO_TRACE -u DARVIS_INTENT_DUMP -u DARVIS_SELFTEST_SHARD \
      HOME="$home" CFFIXED_USER_HOME="$home" TMPDIR="$tmp/" "$@"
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

run_shard() {
  local lane_id="$1" home="$2" lane_bin="$3" mode="$4" shard="$5"
  local before after name log rc ok created deleted failed changed result t0 took
  local -a args
  case "$mode" in
    default) args=() ;;
    *) args=("$mode") ;;
  esac
  name="${mode#--}"
  before="$(snapshot "$home")"
  log="$out/mode-$name-$lane_id.log"
  result="$out/result-$name-$lane_id.txt"
  failed=0; changed=0
  t0="$(date +%s)"
  run "$home" DARVIS_TRACE=1 DARVIS_SELFTEST_SHARD="$shard" "$lane_bin" ${args[@]+"${args[@]}"} > "$log" 2>&1; rc=$?
  took=$(($(date +%s) - t0))
  echo "lane $lane_id: $name ($shard) rc=$rc took=${took}s"
  after="$(snapshot "$home")"
  {
    if [ "$after" != "$before" ]; then
      created="$(comm -13 <(names <<< "$before") <(names <<< "$after") | grep -c . || true)"
      deleted="$(comm -23 <(names <<< "$before") <(names <<< "$after") | grep -c . || true)"
      echo "MODE $name ($shard) rc=$rc traces=CHANGED created=$created deleted=$deleted"
      changed=1
    fi
    ok=0; grep -q "DARVIS_SELFTEST_OK" "$log" && ok=1
    if [ "$rc" -ne 0 ]; then
      echo "FAIL: $name ($shard) exited $rc (see $log)"
      tail -n 40 "$log" | sed 's/^/  | /'
      failed=1
    fi
    if [ "$ok" -ne 1 ]; then
      echo "FAIL: $name ($shard) did not print DARVIS_SELFTEST_OK"
      failed=1
    fi
  } > "$result"
  echo "rc=$rc failed=$failed changed=$changed" > "$out/state-$name-$lane_id"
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
lane_b1=()
lane_b2=()
b_idx=0
for mode in "${modes[@]}"; do
  case "$mode" in
    default|--spec-unknown-flag) continue ;;
  esac
  if [ $((b_idx % 2)) -eq 0 ]; then lane_b1+=("$mode"); else lane_b2+=("$mode"); fi
  b_idx=$((b_idx + 1))
done

all_homes=()
for s in $(seq 1 "$SHARDS"); do
  all_homes+=("$root/home-a$s" "$root/home-c$s")
done
for b in $(seq 1 "$B_LANES"); do
  all_homes+=("$root/home-b$b")
done

seed_pids=()
for h in "${all_homes[@]}"; do
  seed "$h" & seed_pids+=($!)
done
for pid in "${seed_pids[@]}"; do
  wait "$pid" || exit 2
done

guard_pids=()
for s in $(seq 1 "$SHARDS"); do
  guard "$root/home-a$s" "$real_dir/darvis-selftest-trace-a$s" "a$s" & guard_pids+=($!)
  guard "$root/home-c$s" "$real_dir/darvis-selftest-trace-c$s" "c$s" & guard_pids+=($!)
done
for b in $(seq 1 "$B_LANES"); do
  guard "$root/home-b$b" "$real_dir/darvis-selftest-trace-b$b" "b$b" & guard_pids+=($!)
done
guard_ok=1
for pid in "${guard_pids[@]}"; do
  wait "$pid" || guard_ok=0
done
if [ "$guard_ok" -ne 1 ]; then
  echo "NEEDS-SPEC: the binary does not read the fake home's traces folder"
  exit 3
fi

lanes_t0="$(date +%s)"
lanes_ok=1
wait_group() {
  local pid
  for pid in "${lane_pids[@]}"; do wait "$pid" || lanes_ok=0; done
  lane_pids=()
}
for s in $(seq 1 "$SHARDS"); do
  run_shard "a$s" "$root/home-a$s" "$real_dir/darvis-selftest-trace-a$s" default "$s/$SHARDS" & lane_pids+=($!)
done
wait_group
for s in $(seq 1 "$SHARDS"); do
  run_shard "c$s" "$root/home-c$s" "$real_dir/darvis-selftest-trace-c$s" --spec-unknown-flag "$s/$SHARDS" & lane_pids+=($!)
done
wait_group
lane b1 "$root/home-b1" "$real_dir/darvis-selftest-trace-b1" "${lane_b1[@]}" & lane_pids+=($!)
lane b2 "$root/home-b2" "$real_dir/darvis-selftest-trace-b2" "${lane_b2[@]}" & lane_pids+=($!)
wait_group
echo "lanes took $(($(date +%s) - lanes_t0))s"

aggregate_shards() {
  local mode="$1" prefix="$2" name="${1#--}" s st f=0 c=0 first_rc=0 rc_val
  {
    for s in $(seq 1 "$SHARDS"); do
      st="$(cat "$out/state-$name-$prefix$s" 2>/dev/null || true)"
      if [ -z "$st" ]; then
        echo "FAIL: $name ($s/$SHARDS) has no result (it never ran or its shard stopped)"
        f=1
        continue
      fi
      rc_val="$(printf '%s' "$st" | sed -n 's/.*rc=\([0-9]*\).*/\1/p')"
      if [ "${rc_val:-1}" -ne 0 ] && [ "$first_rc" -eq 0 ]; then first_rc="${rc_val:-1}"; fi
      case "$st" in *"failed=1"*) f=1 ;; esac
      case "$st" in *"changed=1"*) c=1 ;; esac
      if [ -s "$out/result-$name-$prefix$s.txt" ]; then
        cat "$out/result-$name-$prefix$s.txt"
      fi
    done
    if [ "$c" -eq 0 ]; then
      echo "MODE $name rc=$first_rc traces=unchanged"
    fi
  } > "$out/result-$name.txt"
  echo "failed=$f changed=$c" > "$out/state-$name"
}
aggregate_shards default a
aggregate_shards --spec-unknown-flag c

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

for home in "${all_homes[@]}"; do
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
