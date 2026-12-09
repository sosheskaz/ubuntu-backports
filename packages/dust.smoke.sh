#!/usr/bin/env bash
# dust smoke test: the installed binary reports the upstream version we built
# and finds the large file in a directory it measures.
# Environment (from scripts/smoke-test.sh): UPSTREAM_VERSION.
set -euo pipefail
reported=$(dust --version)
expected="Dust ${UPSTREAM_VERSION:?}"
if [[ $reported != "$expected" ]]; then
	printf 'dust --version reported %q, expected %q\n' "$reported" "$expected" >&2
	exit 1
fi
printf '%s\n' "$reported"

dir=$(mktemp -d)
head -c 1048576 /dev/urandom >"$dir/large.bin"
printf 'small\n' >"$dir/small.txt"
json=$(dust --output-json --apparent-size --no-progress "$dir")
if ! jq -e '[.. | objects | select((.name? // "") | endswith("large.bin"))] | length == 1' <<<"$json" >/dev/null; then
	printf 'dust --output-json did not report large.bin: %s\n' "$json" >&2
	exit 1
fi
printf 'dust measured %s\n' "$dir"
