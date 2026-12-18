#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
source Core/env.sh
mkdir -p build/native
go version | grep 'go1.26.12 darwin/arm64'
echo 'e12ba99db5c0d551c32d1701e86e06827942c2e87e675570cdcffacc08fa5647  Core/mihomo-v1.19.35.tar.gz' | shasum -a 256 -c -
src=$(mktemp -d "$root/build/native/core.XXXXXXXX")
tar -xzf Core/mihomo-v1.19.35.tar.gz -C "$src" --strip-components 1
cd "$src"
for feature in auto-dns keepalive session-ipv4 nodes warm-delay probe-phase probe-stream probe-dial native; do
    patch -s -p1 < "$root/Core/$feature.patch"
done
cp "$root/Core/probe_pair.go" "$root/Core/probe_dial.go" component/dialer/
cp "$root/Core/nodes.go" "$root/Core/native.go" .
go build -buildvcs=false -p 4 -mod=readonly -trimpath -tags with_gvisor -ldflags '-s -w -X github.com/metacubex/mihomo/constant.Version=v1.19.35-nexora.native1' -o "$root/build/native/mihomo" .
