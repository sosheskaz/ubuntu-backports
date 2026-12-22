#!/usr/bin/env bash
# duf smoke test: the installed binary reports the upstream version we built,
# and its JSON report lists the root filesystem with a size. Every container
# mounts /, so this needs no particular mounts.
# Environment (from scripts/smoke-test.sh): UPSTREAM_VERSION.
set -euo pipefail
fail() {
	printf '%s\n' "$*" >&2
	exit 1
}

# A build without VCS stamps prints "duf 0.9.1"; one with them appends
# " (<commit>)" and the build date.
reported=$(duf --version | head -n1)
expected="duf ${UPSTREAM_VERSION:?}"
[[ $reported == "$expected" || $reported == "$expected "* ]] ||
	fail "duf --version reported '$reported', expected '$expected'"
printf '%s\n' "$reported"

report=$(duf --json)
root=$(jq -c 'map(select(.mount_point == "/")) | first // empty' <<<"$report") ||
	fail "duf --json did not print a JSON array: $report"
[[ -n $root ]] || fail "duf --json does not list /: $report"
jq -e '.total > 0 and .used <= .total' <<<"$root" >/dev/null ||
	fail "duf --json reports implausible sizes for /: $root"
printf 'duf lists /: %s\n' "$(jq -r '"\(.fs_type), \(.total) bytes"' <<<"$root")"
