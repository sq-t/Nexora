#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export PYTHONDONTWRITEBYTECODE=1
targets=(arm64 x86_64)
case "${1:-}" in
  arm64|x86_64) targets=("$1"); shift ;;
esac
if [[ $# -gt 1 || ( $# -eq 1 && "$1" != --stage-only ) ]]; then
    echo 'Usage: bash Bundled/build.sh [arm64|x86_64] [--stage-only]' >&2
    exit 2
fi
mkdir -p build/bundled build/Nexora.iconset
(cd Vendor/Geo && shasum -a 256 -c sha256)
swift -module-cache-path build/ModuleCache Tools/Icon.swift
for edge in 16 32 128 256 512; do
    sips -z "$edge" "$edge" build/Mark.png --out "build/Nexora.iconset/icon_${edge}x${edge}.png" >/dev/null
    sips -z "$((edge*2))" "$((edge*2))" build/Mark.png --out "build/Nexora.iconset/icon_${edge}x${edge}@2x.png" >/dev/null
done
for arch in "${targets[@]}"; do
    out="build/bundled/$arch"
    mkdir -p "$out"
    if [[ "$arch" == x86_64 ]]; then
        if [[ ! -f Vendor/mihomo-nexora-x86_64 ]]; then bash Core/rebuild.sh x86_64; fi
        shasum -a 256 -c Core/core-x86_64.sha256
    else
        shasum -a 256 -c Core/core.sha256
    fi
    swiftc -target "$arch-apple-macos13" -module-cache-path build/ModuleCache -D NX_BUNDLED Sources/*.swift -o "$out/Nexora"
    clang -target "$arch-apple-macos13" -DNX_CLIENT -O2 -Wall -Werror Sources/Network.c -o "$out/Network" -framework CoreFoundation
    NX_ARCH="$arch" python3 Bundled/package.py "$@"
done
