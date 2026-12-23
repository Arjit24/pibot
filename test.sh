#!/bin/bash
# Runs the app in an iPhone simulator, where it checks itself against Test/index.html.
set -euo pipefail
cd "$(dirname "$0")"
# A simulator takes minutes to start, so it does that while the app is being built.
xcrun simctl list runtimes | grep iOS
phone=$(xcrun simctl list devices available -j | python3 -c '
import json,sys
found=[(k,d["name"],d["udid"]) for k,v in json.load(sys.stdin)["devices"].items() if "iOS" in k for d in v if "iPhone" in d["name"]]
found.sort(key=lambda x:("SE" not in x[1], x[1])); print(found[0][2]); print(found[0][:2],len(found),file=sys.stderr)')
xcrun simctl boot "$phone"
xcrun simctl bootstatus "$phone" 2>&1 | while read -r line; do echo "$(date +%T) $line"; done > boot.txt &
booting=$!

./build.sh test
mkdir -p build/page
cp Test/index.html build/page/
cp App/Sounds/alarm.wav build/page/tone.wav
(cd build/page && exec python3 -m http.server 8095 --bind 127.0.0.1 >/dev/null 2>&1) &
server=$!
trap 'kill $server' EXIT

echo "$(date +%T) built"
wait $booting || true
tail -5 boot.txt
echo "$(date +%T) simulator is ready"
xcrun simctl install "$phone" build/Payload/Pibot.app
xcrun simctl launch --console-pty "$phone" io.github.arjit24.pibot 2>&1 | tee build/test.txt | grep --line-buffered TEST || true
if ! grep -q "ALL OK" build/test.txt; then
  grep -v TEST build/test.txt | tail -40
  exit 1
fi
