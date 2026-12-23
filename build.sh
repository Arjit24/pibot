#!/bin/bash
# Builds build/Pibot.ipa. Needs a Mac with Xcode 26; GitHub runs this for us.
# With "test" it builds for the simulator instead, for test.sh.
set -euo pipefail
cd "$(dirname "$0")"

if [ "${1:-}" = test ]; then
  sdk=iphonesimulator; target="$(uname -m)-apple-ios16.0-simulator"; slice=ios-arm64_x86_64-simulator; extra="-D SELFTEST"
else
  sdk=iphoneos; target=arm64-apple-ios16.0; slice=ios-arm64; extra=""
fi
app=build/Payload/Pibot.app
rm -rf build
mkdir -p "$app/ear" "$app/voice/espeak-ng-data/lang"
./parts.sh

library=parts/library/build-ios; [ -d "$library" ] || library=parts/library
sherpa=$library/sherpa-onnx.xcframework/$slice
onnx=$(ls -d "$library"/ios-onnxruntime/[0-9]*/onnxruntime.xcframework/$slice/onnxruntime.framework)
path=$(xcrun --sdk $sdk --show-sdk-path)

xcrun --sdk $sdk clang -c App/Speech.c -o build/Speech.o -O2 -Wall -Wextra -target "$target" -isysroot "$path" -I "$sherpa/Headers"

xcrun --sdk $sdk swiftc App/*.swift build/Speech.o \
  -import-objc-header App/Speech.h \
  -parse-as-library -swift-version 5 -module-name Pibot \
  -O -whole-module-optimization $extra \
  -target "$target" -sdk "$path" \
  -Xlinker "$sherpa/libsherpa-onnx.a" -Xlinker "$onnx/onnxruntime" -Xlinker -dead_strip \
  -lc++ -framework Foundation -framework CoreML -framework Accelerate \
  -o "$app/Pibot" 2>&1 | tee build/log.txt

# Swift only warns when a web view callback has the wrong shape, and then iOS never calls it.
if grep -q "nearly matches" build/log.txt; then
  echo "A callback above would never be called. Fix it first."
  exit 1
fi
[ -n "$extra" ] || xcrun --sdk $sdk strip -x "$app/Pibot"

cp App/Info.plist App/bridge.js App/Icons/*.png App/Sounds/*.wav "$app/"
cp parts/ear/*.onnx parts/ear/tokens.txt "$app/ear/"
cp parts/voice/en_US-hfc_female-medium.onnx "$app/voice/voice.onnx"
cp parts/voice/tokens.txt parts/voice/MODEL_CARD "$app/voice/"
# The voice only needs English.
for f in en_dict phondata phonindex phontab intonations; do cp "parts/voice/espeak-ng-data/$f" "$app/voice/espeak-ng-data/"; done
cp -R parts/voice/espeak-ng-data/lang/gmw "$app/voice/espeak-ng-data/lang/"

plutil -lint "$app/Info.plist"
[ $sdk = iphoneos ] || plutil -replace CFBundleSupportedPlatforms -json '["iPhoneSimulator"]' "$app/Info.plist"
plutil -convert binary1 "$app/Info.plist"

# No Apple account: this signature belongs to nobody. A jailbroken phone accepts it.
codesign --force --sign - "$app"
codesign --verify --verbose "$app"
du -sh "$app" "$app/Pibot"

if [ $sdk = iphoneos ]; then
  (cd build && zip -qry Pibot.ipa Payload)
  ls -lh build/Pibot.ipa
fi
