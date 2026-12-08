#!/usr/bin/env bash
# golang-1.27 smoke test: the toolchain reports the upstream version we built
# and compiles a static binary the way a Launchpad build would: offline, with
# no home directory and no toolchain download.
# Environment (from scripts/smoke-test.sh): UPSTREAM_VERSION.
set -euo pipefail
go=/usr/lib/go-1.27/bin/go

# dpkg's amd64 and arm64 are also GOARCH names.
reported=$("$go" version)
expected="go version go${UPSTREAM_VERSION:?} linux/$(dpkg --print-architecture)"
if [[ $reported != "$expected" ]]; then
	printf 'go version reported %q, expected %q\n' "$reported" "$expected" >&2
	exit 1
fi
printf '%s\n' "$reported"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
printf 'module smoke\n\ngo 1.27\n' >"$work/go.mod"
cat >"$work/main.go" <<'GO'
package main

import (
	"fmt"
	"runtime"
)

func main() { fmt.Println(runtime.Version()) }
GO
(
	cd "$work"
	env HOME=/nonexistent GOTOOLCHAIN=local GOPROXY=off CGO_ENABLED=0 \
		GOCACHE="$work/cache" GOPATH="$work/gopath" "$go" build -o smoke .
)
ran=$("$work/smoke")
if [[ $ran != "go$UPSTREAM_VERSION" ]]; then
	printf 'compiled program reported %q, expected %q\n' "$ran" "go$UPSTREAM_VERSION" >&2
	exit 1
fi
printf 'built and ran a static binary with %s\n' "$ran"
