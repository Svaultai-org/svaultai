#!/bin/sh
set -eu

# In a clean iOS release checkout, apply scripts/ios-release-cocoapods.patch
# with git apply before flutter pub get. The SwiftPM picker links DKCamera.
binary="${1:-build/ios/archive/Runner.xcarchive/Products/Applications/Runner.app/Runner}"
sh "$(dirname "$0")/verify-ios-auth-symbols.sh" "$binary"
imports=$(nm -u "$binary")
if printf '%s\n' "$imports" | grep -q 'CLLocation'; then
  echo "Unexpected location dependency in Runner. Check the iOS picker configuration before uploading." >&2
  exit 1
fi
