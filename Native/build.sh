#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode=${1:-preview}
case "$mode" in
  preview) ;;
  release) python3 Native/bundle.py preflight ;;
  *) echo 'Usage: bash Native/build.sh [preview|release]' >&2; exit 2 ;;
esac
mkdir -p build/native
(cd Vendor/Geo && shasum -a 256 -c sha256)
mkdir -p build/Nexora.iconset
swift -module-cache-path build/ModuleCache Tools/Icon.swift
for edge in 16 32 128 256 512; do
    sips -z "$edge" "$edge" build/Mark.png --out "build/Nexora.iconset/icon_${edge}x${edge}.png" >/dev/null
    sips -z "$((edge*2))" "$((edge*2))" build/Mark.png --out "build/Nexora.iconset/icon_${edge}x${edge}@2x.png" >/dev/null
done
bash Native/core.sh
shasum -a 256 -c Native/core.sha256
bash Native/compile-extension.sh
bash Native/compile-app.sh
python3 Native/bundle.py "$mode"
if [[ $mode == release ]]; then
    python3 Native/distribution.py prepare
fi
