#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
mkdir -p build/native
swiftc -import-objc-header Native/Extension/Identity.h -lbsm -target arm64-apple-macos14 -module-cache-path build/ModuleCache Native/Shared/*.swift Native/Extension/*.swift -o build/native/NexoraExtension
