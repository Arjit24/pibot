#!/bin/bash
# Gets the offline speech library and its two models from their makers' release page,
# and checks that each download is exactly the one that was tested.
set -euo pipefail
cd "$(dirname "$0")"
from=https://github.com/k2-fsa/sherpa-onnx/releases/download
mkdir -p parts

get() { # name, address, fingerprint
  [ -e "parts/$1/done" ] && return
  curl -sSfL --retry 3 -o "parts/$1.tar.bz2" "$from/$2"
  echo "$3  parts/$1.tar.bz2" | shasum -a 256 -c -
  rm -rf "parts/$1" && mkdir "parts/$1"
  tar xjf "parts/$1.tar.bz2" -C "parts/$1" --strip-components=1
  rm "parts/$1.tar.bz2"
  touch "parts/$1/done"
}

get library v1.13.4/sherpa-onnx-v1.13.4-ios.tar.bz2 596f33bff80046a52144745745fe54d55e8b23659d92209f5ab7d94c1259fe6d
get ear asr-models/sherpa-onnx-moonshine-tiny-en-int8.tar.bz2 d5fe6ec4334fef36255b2a4010412cad4c007e33103fec62fb5d17cad88086f2
get voice tts-models/vits-piper-en_US-hfc_female-medium-int8.tar.bz2 7c467d19054ddf84056a4887a8be75f5f3b2a5d426637b526953a5e488fec5ce
