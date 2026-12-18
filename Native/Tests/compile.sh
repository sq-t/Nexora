#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
swiftc -target arm64-apple-macos14 -module-cache-path build/ModuleCache Native/Shared/*.swift Native/Extension/{Policy,Transport}.swift Native/Tests/Flow.swift -o build/native/flow-tests
