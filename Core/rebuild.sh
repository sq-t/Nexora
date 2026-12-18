#!/bin/bash
# Use the host for tests, then build one independently verified macOS binary.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
mkdir -p build
source Core/env.sh
go version | grep -E 'go1\.26\.12 darwin/(arm64|amd64)$'
case "${1:-arm64}" in
  arm64) goarch=arm64; manifest=core.sha256; binary=mihomo-nexora ;;
  x86_64) goarch=amd64; manifest=core-x86_64.sha256; binary=mihomo-nexora-x86_64 ;;
  *) echo 'Usage: bash Core/rebuild.sh [arm64|x86_64]' >&2; exit 2 ;;
esac
echo 'e12ba99db5c0d551c32d1701e86e06827942c2e87e675570cdcffacc08fa5647  Core/mihomo-v1.19.35.tar.gz' | shasum -a 256 -c -
src=$(mktemp -d "$root/build/core.XXXXXXXX")
tar -xzf Core/mihomo-v1.19.35.tar.gz -C "$src" --strip-components 1
cd "$src"
patch -s -p1 < "$root/Core/auto-dns.patch"
patch -s -p1 < "$root/Core/keepalive.patch"
patch -s -p1 < "$root/Core/session-ipv4.patch"
patch -s -p1 < "$root/Core/nodes.patch"
patch -s -p1 < "$root/Core/warm-delay.patch"
patch -s -p1 < "$root/Core/probe-phase.patch"
patch -s -p1 < "$root/Core/probe-stream.patch"
patch -s -p1 < "$root/Core/probe-dial.patch"
cp "$root/Core/probe_pair.go" "$root/Core/probe_pair_test.go" "$root/Core/probe_dial.go" "$root/Core/probe_dial_test.go" component/dialer/
cp "$root/Core/nodes.go" "$root/Core/nodes_test.go" .
cp "$root/Core/auto_dns_test.go" "$root/Core/probe_stream_test.go" adapter/outbound/
go test -p 4 -trimpath -mod=readonly -tags with_gvisor nodes.go nodes_test.go -run TestNexora -count=1 -v
go test -p 4 -trimpath -mod=readonly -tags with_gvisor ./adapter/outbound ./component/dialer -run TestNexora -count=1 -v
GOOS=darwin GOARCH="$goarch" GOAMD64=v1 go build -buildvcs=false -p 5 -mod=readonly -trimpath -tags with_gvisor -ldflags '-s -w -X github.com/metacubex/mihomo/constant.Version=v1.19.35-nexora.11' -o "$src/$binary" .
echo "$(cut -d' ' -f1 "$root/Core/$manifest")  $binary" | shasum -a 256 -c -
mv "$src/$binary" "$root/Vendor/"
