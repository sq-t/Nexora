#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
mkdir -p build/native
swiftc -target arm64-apple-macos14 -module-cache-path build/ModuleCache -D NATIVE_NETWORK -import-objc-header Sources/Status.h Sources/*.swift Native/Shared/*.swift Native/App/*.swift -o build/native/Nexora
