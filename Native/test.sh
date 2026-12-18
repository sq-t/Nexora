#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export PYTHONDONTWRITEBYTECODE=1
python3 Native/Tests/bundle.py
python3 Native/Tests/distribution.py
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=TestCA -keyout /dev/null -out build/demo.pem 2>/dev/null
swiftc -target arm64-apple-macos14 -module-cache-path build/ModuleCache -D NATIVE_NETWORK -import-objc-header Sources/Status.h \
    Sources/{Engine,Rules,Plan,Gateways,Model,Nodes,Destinations,Localization}.swift Native/Shared/*.swift \
    Native/App/{Access,Connection}.swift Native/Extension/Policy.swift Native/Tests/NativePlanTests.swift -o build/native/plan-tests
build/native/plan-tests
cp Vendor/Geo/{Country.mmdb,geosite.dat} build/native/
for mode in smart global direct; do
    build/native/mihomo -t -d "$PWD/build/native" -f - < "build/native/$mode.json"
done
bash Native/Tests/compile.sh
