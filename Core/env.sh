# Source from the project root.
export GOPATH="$PWD/build/modules" GOCACHE="$PWD/build/gocache"
export GOTOOLCHAIN=local GOENV=off GOPROXY="${GOPROXY:-off}" CGO_ENABLED=0
export PATH="$PWD/build/go/bin:$PATH"
