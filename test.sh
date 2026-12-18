#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
python3 Tools/Localize.py build
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=TestCA -keyout /dev/null -out build/demo.pem 2>/dev/null
swiftc Sources/Localization.swift Sources/Rules.swift Sources/Destinations.swift Sources/Plan.swift Sources/Engine.swift Sources/Nodes.swift Sources/Gateways.swift Tests/main.swift -module-cache-path build/ModuleCache -o build/PlanTests
build/PlanTests
(cd Vendor/Geo && shasum -a 256 -c sha256)
cp Vendor/Geo/{Country.mmdb,geosite.dat} build/
for name in five complete manual expanded global; do
    Vendor/mihomo-nexora -t -d "$PWD/build" -f /dev/stdin < "build/$name.json"
done
clang -Wall -Werror Tests/status.c -o build/StatusTests
build/StatusTests
clang -Wall -Werror Tests/routes.c -framework CoreFoundation -o build/RouteTests
build/RouteTests
swiftc Sources/Localization.swift Sources/Rules.swift Sources/Destinations.swift Sources/Plan.swift Sources/Engine.swift Sources/Nodes.swift Sources/Gateways.swift Tests/Nodes/main.swift -module-cache-path build/ModuleCache -o build/NodeTests
build/NodeTests
swiftc -target arm64-apple-macos14 -module-cache-path build/ModuleCache Sources/{Localization,Rules,Destinations,Plan,Engine,Nodes,Gateways,Model,Startup}.swift Tests/Preferences/main.swift -o build/PreferenceTests
build/PreferenceTests
