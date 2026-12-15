#!/usr/bin/env bash
# zoxide smoke test: the installed binary reports the upstream version we
# built, ranks the directories it has been told about, and renders its bash
# integration.
# Environment (from scripts/smoke-test.sh): UPSTREAM_VERSION.
set -euo pipefail
fail() {
	printf '%s\n' "$*" >&2
	exit 1
}

reported=$(zoxide --version)
expected="zoxide ${UPSTREAM_VERSION:?}"
[[ $reported == "$expected" ]] || fail "zoxide --version reported '$reported', expected '$expected'"
printf '%s\n' "$reported"

dir=$(mktemp -d)
trap 'rm -rf -- "$dir"' EXIT
# Its database goes here, not in a home directory.
export _ZO_DATA_DIR="$dir/data"
mkdir -p "$dir/data" "$dir/projects/alpha" "$dir/projects/alphabet"
# Visited more often, so ranked first among the matches.
zoxide add "$dir/projects/alpha" "$dir/projects/alpha" "$dir/projects/alphabet"
best=$(zoxide query alpha)
[[ $best == "$dir/projects/alpha" ]] || fail "zoxide query alpha printed '$best', expected $dir/projects/alpha"
listed=$(zoxide query --list alpha | wc -l)
((listed == 2)) || fail "zoxide query --list alpha listed $listed directories, expected 2"
printf 'zoxide ranked %s first\n' "$best"

grep -q '^function __zoxide_z()' <<<"$(zoxide init bash)" || fail "zoxide init bash did not define __zoxide_z"
printf 'zoxide init bash defines the z function\n'
