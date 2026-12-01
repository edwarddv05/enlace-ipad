#!/bin/bash
# WebRTC M158 (stasel/WebRTC), comprobado con la suma de la release.
set -euo pipefail
DEST="$(cd "$(dirname "$0")/.." && pwd)/modules/enlace/ios/Frameworks"
SUM=dd26ba28fb9c8dbc82f4be3085e8d112a4e2a4e654e1786a9977a748c24c4912
[ -d "$DEST/WebRTC.xcframework" ] && exit 0
TMP="$(mktemp -d)"
curl -sfL -o "$TMP/w.zip" https://github.com/stasel/WebRTC/releases/download/158.0.0/WebRTC-M158.xcframework.zip
echo "$SUM  $TMP/w.zip" | shasum -a 256 -c -
mkdir -p "$DEST"
unzip -q "$TMP/w.zip" -d "$DEST"
ls "$DEST"
