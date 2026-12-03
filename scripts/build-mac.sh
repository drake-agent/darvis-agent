#!/bin/bash
set -euo pipefail
darvis_root="$(cd "$(dirname "$0")/.." && pwd)"
darvis_profile="${DARVIS_PROFILE:-}"
if [[ -n "$darvis_profile" && "$darvis_profile" != "guest" ]]; then
  printf 'Unknown DARVIS_PROFILE: %s (only "guest" is supported)\n' "$darvis_profile" >&2
  exit 1
fi
darvis_identity="${DARVIS_SIGNING_IDENTITY:-}"
if [[ -z "$darvis_identity" ]]; then
  darvis_identities="$(security find-identity -v -p codesigning | sed -nE 's/^[[:space:]]*[0-9]+\) ([A-F0-9]{40}) .*/\1/p')"
  if [[ -n "$darvis_identities" && "$darvis_identities" != *$'\n'* ]]; then
    darvis_identity="$darvis_identities"
  elif [[ "${DARVIS_ALLOW_ADHOC_SIGNING:-0}" == "1" ]]; then
    darvis_identity="-"
  else
    printf '%s\n' 'Set DARVIS_SIGNING_IDENTITY to a valid code signing identity. Ad-hoc preview builds require DARVIS_ALLOW_ADHOC_SIGNING=1.' >&2
    exit 1
  fi
fi
if [[ "$darvis_identity" == "-" && "${DARVIS_ALLOW_ADHOC_SIGNING:-0}" != "1" ]]; then
  printf '%s\n' 'Ad-hoc signatures change app identity on update. Use a stable identity, or explicitly opt in for a preview build.' >&2
  exit 1
fi
python3 "$darvis_root/scripts/bundle-ocr.py" --which
darvis_src="$darvis_root/src"
darvis_swift_flags=()
if [[ "$darvis_profile" == "guest" ]]; then
  darvis_guest_build="$(mktemp -d "${TMPDIR:-/tmp}/darvis-guest-build.XXXXXX")"
  trap 'rm -rf "$darvis_guest_build"' EXIT
  rsync -a --exclude .build --exclude .swiftpm --exclude "*.estate-base" "$darvis_root/src/" "$darvis_guest_build/src/"
  darvis_src="$darvis_guest_build/src"
  darvis_swift_flags=(-Xswiftc -DDARVIS_GUEST)
fi
darvis_build=(swift build)
darvis_swift_build() {
  "${darvis_build[@]}" --package-path "$darvis_src" ${darvis_swift_flags[@]+"${darvis_swift_flags[@]}"} "$@"
}
darvis_clt=/Library/Developer/CommandLineTools
darvis_clt_swift_build="$darvis_clt/usr/bin/swift-build"
darvis_clt_sdk="$darvis_clt/SDKs/MacOSX26.5.sdk"
if ! darvis_swift_build --product darvis; then
  if [[ "$(xcode-select -p 2>/dev/null)" != "$darvis_clt" || ! -x "$darvis_clt_swift_build" || ! -d "$darvis_clt_sdk" ]]; then
    exit 1
  fi
  printf '%s\n' "swift build failed with the Command Line Tools only; retrying with $darvis_clt_swift_build and $darvis_clt_sdk" >&2
  darvis_build=(env SDKROOT="$darvis_clt_sdk" "$darvis_clt_swift_build")
  darvis_swift_build --product darvis
fi
darvis_swift_build --product darvis-chrome-bridge
darvis_swift_build --product darvis-agent-hook
darvis_swift_build --product darvis-ask
darvis_bin="$(darvis_swift_build --show-bin-path)"
darvis_app="${DARVIS_APP_OUTPUT:-$darvis_root/build/Darvis.app}"
mkdir -p "$darvis_app/Contents/MacOS"
cp "$darvis_bin/darvis" "$darvis_app/Contents/MacOS/darvis"
cp "$darvis_bin/darvis-chrome-bridge" "$darvis_app/Contents/MacOS/darvis-chrome-bridge"
cp "$darvis_bin/darvis-agent-hook" "$darvis_app/Contents/MacOS/darvis-agent-hook"
cp "$darvis_bin/darvis-ask" "$darvis_app/Contents/MacOS/darvis-ask"
rm -rf "$darvis_app/Contents/Frameworks/Sparkle.framework"
mkdir -p "$darvis_app/Contents/Frameworks"
ditto "$darvis_bin/Sparkle.framework" "$darvis_app/Contents/Frameworks/Sparkle.framework"
if ! otool -l "$darvis_app/Contents/MacOS/darvis" | grep -q '@executable_path/../Frameworks'; then
  install_name_tool -add_rpath @executable_path/../Frameworks "$darvis_app/Contents/MacOS/darvis"
fi
mkdir -p "$darvis_app/Contents/Resources/ChromeExtension"
if [[ "$darvis_profile" == "guest" ]]; then
  rm -rf "$darvis_app/Contents/Resources/Voice"
else
  mkdir -p "$darvis_app/Contents/Resources/Voice"
  cp "$darvis_root/scripts/qwen-speech.py" "$darvis_app/Contents/Resources/Voice/"
  if [[ -f "$darvis_root/assets/voice/clear-midhigh.wav" ]]; then
    cp "$darvis_root/assets/voice/clear-midhigh.wav" "$darvis_app/Contents/Resources/Voice/"
  fi
fi
cp "$darvis_root/assets/macos/Darvis.icns" "$darvis_app/Contents/Resources/Darvis.icns"
cp "$darvis_root/assets/macos/Assets.car" "$darvis_app/Contents/Resources/Assets.car"
cp "$darvis_root/assets/call/CallBackground.png" "$darvis_app/Contents/Resources/CallBackground.png"
rm -rf "$darvis_app/Contents/Resources/Guide"
mkdir -p "$darvis_app/Contents/Resources/Guide"
cp "$darvis_root"/assets/guide/mac-*.png "$darvis_app/Contents/Resources/Guide/" 2>/dev/null || true
rm -rf "$darvis_app/Contents/Resources/DarvisEffects"
rm -rf "$darvis_app/Contents/Resources/CallSky" "$darvis_app/Contents/Resources/CallScenes" \
  "$darvis_app/Contents/Resources/CallThemes" "$darvis_app/Contents/Resources/Avatars" "$darvis_app/Contents/Resources/Rhubarb"
mkdir -p "$darvis_app/Contents/Resources/Character"
cp "$darvis_root"/assets/character/sphere-*.png "$darvis_app/Contents/Resources/Character/"
cp "$darvis_root/THIRD_PARTY_NOTICES.md" "$darvis_app/Contents/Resources/THIRD_PARTY_NOTICES.md"
if [[ -f "$darvis_root/assets/release-notes.txt" ]]; then
  cp "$darvis_root/assets/release-notes.txt" "$darvis_app/Contents/Resources/ReleaseNotes.txt"
else
  rm -f "$darvis_app/Contents/Resources/ReleaseNotes.txt"
fi
rm -rf "$darvis_app/Contents/Resources/OCR"
python3 "$darvis_root/scripts/bundle-ocr.py" "$darvis_app/Contents/Resources/OCR"
cp "$darvis_root/scripts/darvis-ocr-server.py" "$darvis_app/Contents/Resources/OCR/darvis-ocr-server.py"
for darvis_file in manifest.json background.js ambient.js prline.js capture.js interact.js agent.js overlay.js popup.html popup.css popup.js options.html options.css options.js; do
  cp "$darvis_root/chrome-extension/$darvis_file" "$darvis_app/Contents/Resources/ChromeExtension/$darvis_file"
done
mkdir -p "$darvis_app/Contents/Resources/ChromeExtension/icons"
cp "$darvis_root"/chrome-extension/icons/face-*.png "$darvis_app/Contents/Resources/ChromeExtension/icons/"
cp "$darvis_root/src/Sources/DarvisMac/Info.plist" "$darvis_app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(date +%Y%m%d%H%M)" "$darvis_app/Contents/Info.plist"
if [[ -n "${DARVIS_RELEASE_VERSION:-}" ]]; then
  [[ "$DARVIS_RELEASE_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    || { printf 'DARVIS_RELEASE_VERSION must look like 1.0.0, got %s\n' "$DARVIS_RELEASE_VERSION" >&2; exit 1; }
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $DARVIS_RELEASE_VERSION" "$darvis_app/Contents/Info.plist"
fi
if [[ "$darvis_profile" == "guest" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier app.darvis.guest" "$darvis_app/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Add :DarvisProfile string guest" "$darvis_app/Contents/Info.plist"
fi
manifest_profile="${darvis_profile:-alex}"
if [[ -n "${DARVIS_RELEASE_CHANNEL:-}" ]]; then
  [[ "$DARVIS_RELEASE_CHANNEL" == "stable" && -z "$darvis_profile" ]] \
    || { printf 'DARVIS_RELEASE_CHANNEL=%s is only valid as "stable" on the alex build\n' "$DARVIS_RELEASE_CHANNEL" >&2; exit 1; }
  manifest_profile="stable"
fi
python3 "$darvis_root/scripts/release_manifest.py" write "$darvis_app" --profile "$manifest_profile" --repo "$darvis_root"
codesign --force --sign "$darvis_identity" "$darvis_app/Contents/MacOS/darvis-chrome-bridge"
codesign --force --sign "$darvis_identity" "$darvis_app/Contents/MacOS/darvis-agent-hook"
codesign --force --sign "$darvis_identity" "$darvis_app/Contents/MacOS/darvis-ask"
for darvis_ocr_binary in "$darvis_app"/Contents/Resources/OCR/lib/*.dylib "$darvis_app/Contents/Resources/OCR/bin/tesseract"; do
  codesign --force --sign "$darvis_identity" "$darvis_ocr_binary"
done
darvis_sparkle="$darvis_app/Contents/Frameworks/Sparkle.framework/Versions/B"
codesign --force --sign "$darvis_identity" "$darvis_sparkle/XPCServices/Installer.xpc"
codesign --force --sign "$darvis_identity" --preserve-metadata=entitlements "$darvis_sparkle/XPCServices/Downloader.xpc"
codesign --force --sign "$darvis_identity" "$darvis_sparkle/Autoupdate"
codesign --force --sign "$darvis_identity" "$darvis_sparkle/Updater.app"
codesign --force --sign "$darvis_identity" "$darvis_app/Contents/Frameworks/Sparkle.framework"
codesign --force --sign "$darvis_identity" "$darvis_app"
codesign --verify --deep --strict "$darvis_app"
printf 'Local development app: %s\n' "$darvis_app"
