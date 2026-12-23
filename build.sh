#!/bin/bash
# Builds build/Nori.ipa. Needs a Mac with Xcode 26; GitHub runs this for us.
set -euo pipefail
cd "$(dirname "$0")"

app=build/Payload/Nori.app
rm -rf build
mkdir -p "$app"

xcrun --sdk iphoneos swiftc App/*.swift \
  -parse-as-library -swift-version 5 -module-name Nori \
  -O -whole-module-optimization \
  -target arm64-apple-ios16.0 -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" \
  -o "$app/Nori" 2>&1 | tee build/log.txt

# Swift only warns when a web view callback has the wrong shape, and then iOS never calls it.
if grep -q "nearly matches" build/log.txt; then
  echo "A callback above would never be called. Fix it first."
  exit 1
fi

cp App/Info.plist App/bridge.js App/Icons/*.png "$app/"
plutil -lint "$app/Info.plist"
plutil -convert binary1 "$app/Info.plist"

# No Apple account: this signature belongs to nobody. A jailbroken phone accepts it.
codesign --force --sign - "$app"
codesign --verify --verbose "$app"

(cd build && zip -qry Nori.ipa Payload)
ls -lh build/Nori.ipa
