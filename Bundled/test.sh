#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export PYTHONDONTWRITEBYTECODE=1
export NX_ARCH="${1:-$(uname -m)}"
case "$NX_ARCH" in arm64|x86_64) ;; *) echo 'Usage: bash Bundled/test.sh [arm64|x86_64]' >&2; exit 2 ;; esac
out="build/bundled/$NX_ARCH"
bash Bundled/Tests/compile.sh
python3 Bundled/Tests/session.py
swiftc -target "$NX_ARCH-apple-macos13" -module-cache-path build/ModuleCache -D NX_BUNDLED \
  Sources/{Localization,Rules,Destinations,Plan,Engine,Nodes,Gateways,Model,Startup,RoutingService,Appearance,Hover}.swift \
  Tests/Preferences/main.swift -o "$out/PreferenceTests"
python3 Bundled/Tests/probe.py
python3 Bundled/Tests/verify.py
