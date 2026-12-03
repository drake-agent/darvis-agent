#!/bin/bash
set -euo pipefail
{ set +x; } 2>/dev/null

root="$(cd "$(dirname "$0")/.." && pwd)"
team=TEAMID0000
version=1.0
args=("$@")

keydir=""
child=""
wrapped=""
cleanup() { [[ -n "$keydir" ]] && rm -rf "$keydir"; keydir=""; return 0; }
descendants() { local p; for p in $(pgrep -P "$1" 2>/dev/null); do echo "$p"; descendants "$p"; done; }
stop_tree() {
  local pids i
  pids=("$1" $(descendants "$1"))
  kill -TERM "${pids[@]}" 2>/dev/null
  for ((i = 0; i < 40; i++)); do
    ps -o stat= -p "$(IFS=,; echo "${pids[*]}")" 2>/dev/null | awk '$1 !~ /^Z/ { up = 1 } END { exit !up }' || return 0
    sleep 0.1
  done
  kill -KILL "${pids[@]}" 2>/dev/null
  return 0
}
on_signal() {
  [[ -n "$wrapped" ]] && stop_tree "$wrapped"
  [[ -n "$child" ]] && kill -TERM "$child" 2>/dev/null
  cleanup
  trap - EXIT
  exit "$1"
}
trap cleanup EXIT
trap 'on_signal 129' HUP
trap 'on_signal 130' INT
trap 'on_signal 143' TERM

refuse() { printf 'REFUSED: %s. Nothing built.\n' "$1" >&2; exit 2; }
stop() { printf 'STOP before upload: %s. Nothing uploaded.\n' "$1"; exit 3; }

build_number=""; have_build=0; unsigned=0; export_ipa=0; upload=0; provisioning=0
auto_internal=0; [[ "${DARVIS_TESTFLIGHT_AUTO:-}" == 1 ]] && auto_internal=1
while (($#)); do
  case "$1" in
    --build-number) [[ $# -ge 2 ]] || refuse "--build-number needs a value"; build_number="$2"; have_build=1; shift 2 ;;
    --build-number=*) build_number="${1#*=}"; have_build=1; shift ;;
    --unsigned) unsigned=1; shift ;;
    --export) export_ipa=1; shift ;;
    --upload) upload=1; shift ;;
    --allow-provisioning-updates) provisioning=1; shift ;;
    --auto-internal) auto_internal=1; shift ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) refuse "unknown argument '$1'" ;;
  esac
done
((have_build)) || refuse "--build-number N is required"
[[ "$build_number" =~ ^[1-9][0-9]{0,8}$ ]] || refuse "--build-number must be a positive integer, got '$build_number'"
if ((upload && unsigned)); then
  printf 'STOP before upload: --unsigned cannot upload (needs a signed, exported run). Nothing built.\n'; exit 2
fi
if ((upload && !export_ipa)); then printf 'STOP before upload: --upload needs --export. Nothing built.\n'; exit 2; fi
if ((auto_internal && !upload)); then refuse "--auto-internal (or DARVIS_TESTFLIGHT_AUTO=1) needs --export --upload"; fi
if ((export_ipa && unsigned)); then refuse "--export needs a signed archive; drop --unsigned"; fi

base="${DARVIS_TESTFLIGHT_OUT:-$root/build/testflight-ios}"
out="$base/$build_number"
archive="$out/Darvis.xcarchive"
ipa="$out/export/Darvis.ipa"
evidence="$out/evidence.json"
xcodebuild_cmd="${DARVIS_XCODEBUILD:-/usr/bin/xcodebuild}"
checker=(python3 "$root/scripts/ios-ipa-evidence.py")
[[ -n "${DARVIS_TESTFLIGHT_CHECKER:-}" ]] && checker=("$DARVIS_TESTFLIGHT_CHECKER")
noasc=(env -u ASC_API_KEY_P8 -u ASC_API_KEY_ID -u ASC_API_ISSUER_ID)
ipa_sha() { shasum -a 256 "$1" | cut -d' ' -f1; }
recorded_sha() {
  python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
ok = d.get("passed") is True and d.get("version") == sys.argv[2] and str(d.get("build")) == sys.argv[3]
print(d["ipa_sha256"] if ok and isinstance(d.get("ipa_sha256"), str) else "")' "$1" "$version" "$build_number"
}
kind() { if ((unsigned)); then echo unsigned; else echo signed; fi; }

reuse=0
if ((upload)) && [[ -f "$ipa" && -f "$evidence" ]]; then reuse=1; fi

if ((reuse)); then
  sha="$(ipa_sha "$ipa")"
  want="$(recorded_sha "$evidence" 2>/dev/null || true)"
  [[ -n "$want" && "$sha" == "$want" ]] ||
    stop "$evidence is not a passed check of $version ($build_number) for the exported IPA $ipa (sha256 $sha)"
  recheck="$out/reuse-check.json"
  "${noasc[@]}" "${checker[@]}" "$ipa" --build "$build_number" > "$recheck" ||
    stop "the exported IPA $ipa fails today's IPA checks, see $recheck"
  [[ "$(recorded_sha "$recheck" 2>/dev/null || true)" == "$sha" ]] ||
    stop "today's IPA checks of $ipa ($recheck) do not match $version ($build_number) with sha256 $sha"
  printf 'Reusing the exported, checked IPA for %s (%s): %s\nIPA sha256: %s\n' "$version" "$build_number" "$ipa" "$sha"
else
  heavy="$HOME/grokbot-build/bin/heavy"
  if [[ "${DARVIS_HEAVY_HELD:-0}" != 1 && -x "$heavy" ]]; then
    "$heavy" env DARVIS_HEAVY_HELD=1 bash "$0" ${args[@]+"${args[@]}"} &
    wrapped=$!
    status=0
    wait "$wrapped" || status=$?
    wrapped=""
    exit "$status"
  fi
  if [[ -e "$ipa" ]]; then
    refuse "build $build_number already has an exported IPA ($ipa); use a new --build-number, or --export --upload to upload that one"
  fi
  rm -rf "$out"
  mkdir -p "$out"
  if ((unsigned)); then
    sign=(CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=)
  else
    sign=(DEVELOPMENT_TEAM="$team" CODE_SIGN_STYLE=Automatic)
  fi
  prov=()
  if ((provisioning)); then prov=(-allowProvisioningUpdates); fi
  printf 'TestFlight lane: %s (%s), %s -> %s\n' "$version" "$build_number" "$(kind)" "$out"

  "${noasc[@]}" "$xcodebuild_cmd" -project "$root/src/iOS/Darvis.xcodeproj" -scheme Darvis -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$out/DerivedData" -archivePath "$archive" \
    ${prov[@]+"${prov[@]}"} "${sign[@]}" CURRENT_PROJECT_VERSION="$build_number" archive
  rm -rf "$out/DerivedData"

  check_flags=(--build "$build_number")
  if ((unsigned)); then check_flags+=(--unsigned); fi
  "${noasc[@]}" "${checker[@]}" "$archive" "${check_flags[@]}" > "$out/archive-check.json" ||
    { printf 'ARCHIVE CHECK FAILED: see %s\n' "$out/archive-check.json" >&2; exit 1; }
  printf 'Archive checks OK: app and widget %s (%s)\n' "$version" "$build_number"

  if ((!export_ipa)); then
    printf 'STOP before upload: %s archive only, no IPA exported (%s).\n' "$(kind)" "$archive"
    exit 0
  fi

  "${noasc[@]}" "$xcodebuild_cmd" -exportArchive -archivePath "$archive" \
    -exportOptionsPlist "$root/scripts/ExportOptions-TestFlight.plist" -exportPath "$out/export" ${prov[@]+"${prov[@]}"}
  [[ -f "$ipa" ]] || { printf 'ARCHIVE CHECK FAILED: export made no %s\n' "$ipa" >&2; exit 1; }
  if ! "${noasc[@]}" "${checker[@]}" "$ipa" --build "$build_number" > "$evidence"; then
    rm -rf "$out/export"
    printf 'ARCHIVE CHECK FAILED: IPA checks failed, see %s (IPA removed)\n' "$evidence" >&2
    exit 1
  fi
  sha="$(ipa_sha "$ipa")"
  printf 'IPA: %s\nIPA sha256: %s\n' "$ipa" "$sha"
fi

ok_file="$HOME/.darvis-release/testflight-upload-ok"
if ((!upload)); then
  printf 'STOP before upload: --upload not given. To upload %s (%s), Alex writes that line first in %s, then the lane reruns with --export --upload --build-number %s under estate-secret-courier.\n' \
    "$version" "$build_number" "$ok_file" "$build_number"
  exit 0
fi
if ((auto_internal)); then
  printf 'Auto-internal: standing rule replaces %s; upload only (TestFlight internal), no external group.\n' "$ok_file"
else
  [[ -f "$ok_file" ]] || stop "OK file $ok_file is missing"
  first=""; IFS= read -r first < "$ok_file" || true
  [[ "$first" == "$version ($build_number)" ]] || stop "OK file $ok_file is not for $version ($build_number)"
  second="$(sed -n 2p "$ok_file")"
  if [[ -n "$second" && "$second" != "sha256 $sha" ]]; then
    stop "OK file $ok_file line 2 is not exactly 'sha256 $sha' (one space, this IPA's sha256)"
  fi
fi
missing=()
for name in ASC_API_KEY_P8 ASC_API_KEY_ID ASC_API_ISSUER_ID; do [[ -n "${!name:-}" ]] || missing+=("$name"); done
if ((${#missing[@]} == 3)); then
  [[ -z "${second:-}" ]] ||
    stop "OK file $ok_file pins sha256; the Xcode-account upload re-signs the archive, so only the API-key upload keeps that pin"
  [[ -d "$archive" ]] || stop "no archive $archive to upload through the Xcode account"
  printf 'Uploading %s (%s) through the Apple account in Xcode (no ASC_API_KEY_* set).\n' "$version" "$build_number"
  rm -rf "$out/upload"
  status=0
  "${noasc[@]}" "$xcodebuild_cmd" -exportArchive -archivePath "$archive" \
    -exportOptionsPlist "$root/scripts/ExportOptions-TestFlight-Upload.plist" -exportPath "$out/upload" \
    -allowProvisioningUpdates || status=$?
  if ((status)); then
    printf 'Upload through the Xcode account failed (exit %s). Is an Apple account signed in to Xcode on this Mac, and is build %s new?\n' \
      "$status" "$build_number" >&2
    exit "$status"
  fi
  printf 'Uploaded %s (%s) through the Xcode account; it shows in TestFlight after processing.\n' "$version" "$build_number"
  exit 0
fi
((${#missing[@]} == 0)) ||
  stop "missing or empty: ${missing[*]} (set all three with: estate-secret-courier run --labels asc-api-key-p8,asc-api-key-id,asc-api-issuer-id -- ..., or none to upload through the Xcode account)"
[[ "$ASC_API_KEY_ID" =~ ^[A-Za-z0-9]+$ ]] || stop "ASC_API_KEY_ID is not a key id (letters and digits only)"

keydir="$(mktemp -d "${TMPDIR:-/tmp}"/darvis-asc.XXXXXX)"
chmod 700 "$keydir"
keyfile="$keydir/AuthKey_$ASC_API_KEY_ID.p8"
(umask 077; printf '%s\n' "$ASC_API_KEY_P8" > "$keyfile")
chmod 600 "$keyfile"

uploader=(xcrun altool)
[[ -n "${DARVIS_TESTFLIGHT_UPLOADER:-}" ]] && uploader=("$DARVIS_TESTFLIGHT_UPLOADER")
API_PRIVATE_KEYS_DIR="$keydir" "${uploader[@]}" --upload-app -f "$ipa" -t ios \
  --apiKey "$ASC_API_KEY_ID" --apiIssuer "$ASC_API_ISSUER_ID" &
child=$!
status=0
wait "$child" || status=$?
child=""
cleanup
if ((status)); then
  printf 'Upload failed (exit %s). Key removed.\n' "$status" >&2
  exit "$status"
fi
printf 'Uploaded %s (%s), sha256 %s; it shows in TestFlight after processing.\n' "$version" "$build_number" "$sha"
