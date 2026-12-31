#!/bin/bash
# macOS only. Signs the app without any identity, inside out, so the IPA itself carries its entitlements. A build
# with CODE_SIGNING_ALLOWED=NO has none. WatchBridge replaces these signatures when it installs.
# Usage: adhoc-sign.sh <LiftLog.app>, after xcodegen (which writes the .entitlements files)
set -euo pipefail
app=$1
watch="$app/Watch/LiftLogWatch.app"
sign() { codesign --force --sign - --timestamp=none "$@"; }
[ ! -d "$watch/PlugIns" ] || sign --entitlements ios/Complication/Complication.entitlements "$watch/PlugIns/LiftLogComplication.appex"
sign --entitlements ios/Watch/Watch.entitlements "$watch"
sign "$app/PlugIns/LiftLogWidget.appex"
sign --entitlements ios/App/LiftLog.entitlements "$app"
codesign --verify --deep --strict "$app"
for bundle in "$app" "$watch"; do codesign -d --entitlements - --xml "$bundle" 2>/dev/null | plutil -p -; done
