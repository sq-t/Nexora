#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build/Nexora.iconset
bundle=$(mktemp -d "$PWD/build/bundle.XXXXXXXX")/Nexora.app
app="$bundle/Contents"
res="$app/Resources"
mkdir -p "$res" "$app/MacOS"
python3 Tools/Localize.py "$res"
shasum -a 256 -c Core/core.sha256
cp Vendor/mihomo-nexora "$res/mihomo"
cp Core/LICENSE "$res/Mihomo-LICENSE.txt"
(cd Vendor/Geo && shasum -a 256 -c sha256)
cp Vendor/Geo/{Country.mmdb,geosite.dat} "$res/"
swift -module-cache-path build/ModuleCache Tools/Icon.swift
for edge in 16 32 128 256 512; do
    sips -z "$edge" "$edge" build/Mark.png --out "build/Nexora.iconset/icon_${edge}x${edge}.png" >/dev/null
    sips -z "$((edge*2))" "$((edge*2))" build/Mark.png --out "build/Nexora.iconset/icon_${edge}x${edge}@2x.png" >/dev/null
done
python3 Tools/PackIcon.py "$res/Nexora.icns"
cp build/Nexora.iconset/icon_128x128.png "$res/Mark.png"
clang -O2 -Wall -Werror Sources/Network.c -o "$res/Network" -framework SystemConfiguration -framework CoreFoundation
codesign --force --sign - "$res/Network"
hash=$(shasum -a 256 "$res/Network" | cut -d' ' -f1)
cat > "$app/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.Nexora.desktop</string>
<key>CFBundleName</key><string>Nexora</string>
<key>CFBundleExecutable</key><string>Nexora</string>
<key>CFBundleIconFile</key><string>Nexora.icns</string>
<key>CFBundleShortVersionString</key><string>0.4.1</string>
<key>CFBundleVersion</key><string>28</string>
<key>CFBundleDevelopmentRegion</key><string>zh-Hans</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>NSHighResolutionCapable</key><true/>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>HelperSHA256</key><string>$hash</string>
</dict></plist>
PLIST
swiftc -target arm64-apple-macos14 -module-cache-path build/ModuleCache Sources/*.swift -o "$app/MacOS/Nexora"
codesign --force --sign - "$bundle"
codesign --verify --deep --strict --verbose=2 "$bundle"
python3 Tools/Install.py "$bundle" "$PWD/Nexora.app"
