#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
arch="${NX_ARCH:-$(uname -m)}"
case "$arch" in arm64|x86_64) ;; *) exit 2 ;; esac
out="build/bundled/$arch"
mkdir -p "$out"
clang -target "$arch-apple-macos13" -O2 -Wall -Werror Bundled/Tests/Peer.c -framework Security -framework CoreFoundation -lbsm -o "$out/TestPeer"
clang -target "$arch-apple-macos13" -O2 -Wall -Werror Bundled/Tests/Client.c -framework CoreFoundation -o "$out/TestClient"
swiftc -target "$arch-apple-macos13" -module-cache-path build/ModuleCache -parse-as-library Bundled/Tests/Connection.swift -o "$out/TestApp"
codesign --force -s - --identifier local.Nexora.test --options runtime "$out/TestApp"
