#!/bin/bash
set -euo pipefail
darvis_root="$(cd "$(dirname "$0")/.." && pwd)"
darvis_check="$(mktemp -d "${TMPDIR:-/tmp}/darvis-widget-check.XXXXXX")"
trap 'rm -rf "$darvis_check"' EXIT
swiftc "$darvis_root/src/Sources/DarvisCore/TaskStatus.swift" \
  "$darvis_root/src/Sources/DarvisCore/UsageGauge.swift" \
  "$darvis_root/src/iOS/WidgetShared/WidgetSnapshot.swift" \
  "$darvis_root/src/iOS/Tests/WidgetContractChecks.swift" -o "$darvis_check/check"
"$darvis_check/check"
