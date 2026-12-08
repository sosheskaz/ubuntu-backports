#!/usr/bin/env bash
# htop smoke test: the installed binary reports the upstream version we built.
# Environment (from scripts/smoke-test.sh): UPSTREAM_VERSION.
set -euo pipefail
reported=$(htop --version | head -n1)
expected="htop ${UPSTREAM_VERSION:?}"
if [[ $reported != "$expected" ]]; then
	printf 'htop --version reported %q, expected %q\n' "$reported" "$expected" >&2
	exit 1
fi
printf '%s\n' "$reported"
