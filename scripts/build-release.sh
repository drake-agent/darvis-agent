#!/bin/bash
set -euo pipefail

identity_default="Developer ID Application: Your Name (TEAMID0000)"
team="TEAMID0000"
profile_name="darvis-notary"
bundle_id="app.darvis"
version_default="1.0.0"
script_dir="$(cd "$(dirname "$0")" && pwd)"
submit_ok_file="NOTARIZE_SUBMIT_OK"

usage() {
  sed -n '2,24p' "$0" >&2
  exit 2
}

plist_get() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist" 2>/dev/null || true; }

check_plist() {
  local app="$1" id profile version
  id="$(plist_get "$app" CFBundleIdentifier)"
  profile="$(plist_get "$app" DarvisProfile)"
  version="$(plist_get "$app" CFBundleShortVersionString)"
  if [[ "$id" != "$bundle_id" || -n "$profile" ]]; then
    printf 'Not the production build: CFBundleIdentifier=%s DarvisProfile=%s\n' "$id" "$profile" >&2
    exit 1
  fi
  printf 'Info.plist: CFBundleIdentifier=%s CFBundleShortVersionString=%s CFBundleVersion=%s\n' \
    "$id" "$version" "$(plist_get "$app" CFBundleVersion)" >&2
  printf '%s' "$version"
}

entitlements_file() {
  if [[ -f "$PWD/Darvis.entitlements" ]]; then printf '%s' "$PWD/Darvis.entitlements"; else printf '%s' "$script_dir/release/Darvis.entitlements"; fi
}

prepare() {
  local out="${1:-}" version="$version_default"
  [[ -n "$out" ]] || usage
  shift
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --version) version="$2"; shift 2 ;;
      *) usage ;;
    esac
  done
  local root
  root="$(cd "$script_dir/.." && pwd)"
  mkdir -p "$out"
  out="$(cd "$out" && pwd)"
  if [[ -e "$out/unsigned/Darvis.app" ]]; then printf 'Already exists: %s/unsigned/Darvis.app\n' "$out" >&2; exit 1; fi
  DARVIS_RELEASE_VERSION="$version" DARVIS_RELEASE_CHANNEL=stable DARVIS_ALLOW_ADHOC_SIGNING=1 DARVIS_SIGNING_IDENTITY=- \
    DARVIS_APP_OUTPUT="$out/unsigned/Darvis.app" bash "$root/scripts/build-mac.sh"
  local built
  built="$(check_plist "$out/unsigned/Darvis.app")"
  [[ "$built" == "$version" ]] || { printf 'Built version %s, expected %s\n' "$built" "$version" >&2; exit 1; }
  tar -czf "$out/unsigned-app.tar.gz" -C "$out/unsigned" Darvis.app
  (cd "$out" && shasum -a 256 unsigned-app.tar.gz > unsigned-sha256.txt)
  cp "$script_dir/build-release.sh" "$out/build-release.sh"
  cp "$script_dir/release/Darvis.entitlements" "$out/Darvis.entitlements"
  printf 'RELEASE_PREPARED version=%s dir=%s\nNext (Studio GUI Terminal): bash build-release.sh sign %s\n' "$version" "$out" "$out"
}

sign_one() {
  local identity="$1" target="$2" entitlements="${3:-}"
  local args=(--force --sign "$identity" --options runtime)
  if [[ "$identity" == "-" ]]; then args+=(--timestamp=none); else args+=(--timestamp); fi
  if [[ -n "$entitlements" ]]; then args+=(--entitlements "$entitlements"); fi
  codesign "${args[@]}" "$target"
}

nested_machos() {
  local file
  while IFS= read -r -d '' file; do
    [[ "$file" == "Darvis.app/Contents/MacOS/darvis" ]] && continue
    if file -b "$file" | grep -q 'Mach-O'; then printf '%s\0' "$file"; fi
  done < <(find Darvis.app/Contents -type f -not -path '*/_CodeSignature/*' -print0)
}

sign() {
  local dir="${1:-}"
  [[ -n "$dir" ]] || usage
  shift
  local identity="$identity_default"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --identity) identity="$2"; shift 2 ;;
      *) usage ;;
    esac
  done
  cd "$dir"
  local entitlements
  entitlements="$(entitlements_file)"
  test ! -e Darvis.app || { printf 'Darvis.app already exists in %s; use a fresh folder.\n' "$PWD" >&2; exit 1; }
  shasum -a 256 -c unsigned-sha256.txt
  tar -xzf unsigned-app.tar.gz
  check_plist Darvis.app >/dev/null
  if [[ "$identity" != "-" ]] && ! security find-identity -v -p codesigning | grep -qF "\"$identity\""; then
    printf 'Signing identity not found in this keychain: %s\n' "$identity" >&2
    exit 1
  fi
  local nested=() file
  while IFS= read -r -d '' file; do nested+=("$file"); done < <(nested_machos)
  for file in "${nested[@]}"; do sign_one "$identity" "$file"; done
  sign_one "$identity" Darvis.app "$entitlements"
  codesign --verify --deep --strict --verbose=2 Darvis.app
  codesign -dv --verbose=2 Darvis.app 2>&1 | grep -E 'Identifier|TeamIdentifier|flags|Timestamp|Authority' || true
  local entitled
  entitled="$(codesign -d --entitlements :- Darvis.app 2>/dev/null || true)"
  [[ "$entitled" == *com.apple.security.device.audio-input* ]] || { printf 'Microphone entitlement missing after signing.\n' >&2; exit 1; }
  [[ "$entitled" == *com.apple.security.personal-information.calendars* ]] || { printf 'Calendars entitlement missing after signing.\n' >&2; exit 1; }
  local details
  details="$(codesign -dv Darvis.app 2>&1 || true)"
  [[ "$details" == *runtime* ]] || { printf 'Hardened runtime missing on Darvis.app\n' >&2; exit 1; }
  for file in "${nested[@]}"; do
    details="$(codesign -dv "$file" 2>&1 || true)"
    [[ "$details" == *runtime* ]] || { printf 'Hardened runtime missing on %s\n' "$file" >&2; exit 1; }
    if [[ "$identity" != "-" && "$details" != *"TeamIdentifier=$team"* ]]; then printf 'Wrong team on %s\n' "$file" >&2; exit 1; fi
  done
  rm -rf dmg-stage Darvis.dmg
  mkdir dmg-stage
  ditto Darvis.app dmg-stage/Darvis.app
  ln -s /Applications dmg-stage/Applications
  hdiutil create -volname Darvis -srcfolder dmg-stage -ov -format UDZO Darvis.dmg
  rm -rf dmg-stage
  if [[ "$identity" == "-" ]]; then codesign --force --sign - Darvis.dmg; else codesign --force --sign "$identity" --timestamp Darvis.dmg; fi
  codesign --verify --strict --verbose=2 Darvis.dmg
  tar -czf signed-app.tar.gz Darvis.app
  shasum -a 256 signed-app.tar.gz Darvis.dmg > signed-sha256.txt
  shasum -a 256 Darvis.app/Contents/MacOS/darvis >> signed-sha256.txt
  printf 'RELEASE_SIGN_COMPLETE team=%s identity=%s nested=%s\n' "$team" "$identity" "${#nested[@]}"
}

verify() {
  local dir="${1:-}"
  [[ -n "$dir" ]] || usage
  cd "$dir"
  [[ -d Darvis.app && -f Darvis.dmg ]] || { printf 'Run sign first: no Darvis.app / Darvis.dmg in %s\n' "$PWD" >&2; exit 1; }
  local app=Darvis.app details entitled spctl_app spctl_dmg staple codesign_ok=fail runtime=no ents=() stapled=no
  [[ -d notarized/Darvis.app ]] && app=notarized/Darvis.app
  codesign --verify --deep --strict "$app" 2>/dev/null && codesign_ok=ok
  details="$(codesign -dv --verbose=2 "$app" 2>&1 || true)"
  [[ "$details" == *runtime* ]] && runtime=yes
  entitled="$(codesign -d --entitlements :- "$app" 2>/dev/null || true)"
  [[ "$entitled" == *audio-input* ]] && ents+=(audio-input)
  [[ "$entitled" == *personal-information.calendars* ]] && ents+=(calendars)
  spctl_app="$(spctl -a -vv "$app" 2>&1 || true)"
  spctl_dmg="$(spctl -a -t open --context context:primary-signature -vv Darvis.dmg 2>&1 || true)"
  staple="$(xcrun stapler validate Darvis.dmg 2>&1 || true)"
  [[ "$staple" == *"worked"* ]] && stapled=yes
  field() { printf '%s' "$details" | sed -n "s/^$1=//p" | head -1; }
  verdict() { printf '%s' "$1" | head -1 | sed -E 's/^[^:]*: //'; }
  source_of() { printf '%s' "$1" | sed -n 's/^source=//p' | head -1; }
  {
    printf 'DARVIS_RELEASE_EVIDENCE v1\n'
    printf 'bundle_id=%s\n' "$(plist_get "$app" CFBundleIdentifier)"
    printf 'version=%s\n' "$(plist_get "$app" CFBundleShortVersionString)"
    printf 'build=%s\n' "$(plist_get "$app" CFBundleVersion)"
    printf 'app_path=%s\n' "$app"
    printf 'team=%s\n' "$(field TeamIdentifier)"
    printf 'authority=%s\n' "$(field Authority)"
    printf 'timestamp=%s\n' "$(field Timestamp)"
    printf 'hardened_runtime=%s\n' "$runtime"
    printf 'entitlements=%s\n' "$(IFS=,; printf '%s' "${ents[*]:-}")"
    printf 'codesign_verify=%s\n' "$codesign_ok"
    printf 'spctl_app=%s\n' "$(verdict "$spctl_app")"
    printf 'spctl_app_source=%s\n' "$(source_of "$spctl_app")"
    printf 'spctl_dmg=%s\n' "$(verdict "$spctl_dmg")"
    printf 'spctl_dmg_source=%s\n' "$(source_of "$spctl_dmg")"
    printf 'stapled=%s\n' "$stapled"
    printf 'app_sha256=%s\n' "$(shasum -a 256 "$app/Contents/MacOS/darvis" | cut -d' ' -f1)"
    printf 'dmg_sha256=%s\n' "$(shasum -a 256 Darvis.dmg | cut -d' ' -f1)"
  } > release-evidence.txt
  cat release-evidence.txt
}

notarize() {
  local dir="${1:-}" dry_run=0
  [[ -n "$dir" ]] || usage
  shift
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --dry-run) dry_run=1; shift ;;
      *) usage ;;
    esac
  done
  cd "$dir"
  [[ -f Darvis.dmg && -f signed-app.tar.gz && -f signed-sha256.txt ]] \
    || { printf 'Need signed-app.tar.gz, Darvis.dmg and signed-sha256.txt in %s (run sign first).\n' "$PWD" >&2; exit 1; }
  grep -E ' (signed-app\.tar\.gz|Darvis\.dmg)$' signed-sha256.txt | shasum -a 256 -c -
  rm -rf notarized && mkdir notarized
  tar -xzf signed-app.tar.gz -C notarized
  local version dmg_sha signer team_ok=yes
  version="$(check_plist notarized/Darvis.app)"
  codesign --verify --deep --strict --verbose=2 notarized/Darvis.app
  signer="$(codesign -dv notarized/Darvis.app 2>&1 || true)"
  [[ "$signer" == *"TeamIdentifier=$team"* && "$signer" == *runtime* && "$signer" == *Timestamp=* ]] || team_ok=no
  dmg_sha="$(shasum -a 256 Darvis.dmg | cut -d' ' -f1)"
  local submit_cmd="xcrun notarytool submit Darvis.dmg --keychain-profile $profile_name --wait"
  if [[ "$dry_run" == "1" ]]; then
    printf 'DRY_RUN: nothing is sent to Apple.\n'
    printf '  version=%s dmg_sha256=%s\n' "$version" "$dmg_sha"
    printf '  developer_id_team_runtime_timestamp=%s%s\n' "$team_ok" "$([[ $team_ok == no ]] && printf ' (Apple would refuse this build: ad-hoc or wrong team)')"
    printf '  submit_ok_file=%s\n' "$([[ -f $submit_ok_file ]] && printf present || printf 'absent (a real run would STOP here)')"
    printf '  would run: %s\n  then: xcrun stapler staple Darvis.dmg; xcrun stapler staple notarized/Darvis.app; build-release.sh verify\n' "$submit_cmd"
    printf '  OK file line for this DMG: submit %s %s\n' "$dmg_sha" "$version"
    printf 'DRY_RUN_COMPLETE\n'
    return 0
  fi
  [[ "$team_ok" == "yes" ]] \
    || { printf 'The app is not Developer ID signed by team %s with runtime + timestamp; nothing submitted.\n' "$team" >&2; exit 1; }
  if [[ ! -f "$submit_ok_file" || "$(tr -d '\r' < "$submit_ok_file" | head -1)" != "submit $dmg_sha $version" ]]; then
    printf 'STOP: no matching %s in %s. Nothing was submitted.\nTo submit this DMG, Alex writes exactly: submit %s %s\n' \
      "$submit_ok_file" "$PWD" "$dmg_sha" "$version" >&2
    exit 5
  fi
  if ! xcrun notarytool history --keychain-profile "$profile_name" >/dev/null 2>&1; then
    printf 'STOP: notarytool keychain profile "%s" is missing or unusable on this Mac. Nothing was submitted.\n' "$profile_name" >&2
    exit 3
  fi
  $submit_cmd | tee notarize-dmg.log
  grep -q 'status: Accepted' notarize-dmg.log || { printf 'Notarization was not accepted; see notarize-dmg.log\n' >&2; exit 4; }
  xcrun stapler staple Darvis.dmg
  xcrun stapler validate Darvis.dmg
  xcrun stapler staple notarized/Darvis.app
  verify "$PWD"
  printf 'RELEASE_NOTARIZE_COMPLETE: %s/Darvis.dmg\n' "$PWD"
}

case "${1:-}" in
  prepare) shift; prepare "$@" ;;
  sign) shift; sign "$@" ;;
  notarize) shift; notarize "$@" ;;
  verify) shift; verify "$@" ;;
  *) usage ;;
esac
