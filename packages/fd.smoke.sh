#!/usr/bin/env bash
# fd smoke test: the installed fdfind (Debian's name for fd, which it also
# prints as its own name) reports the upstream version we built, and finds
# files by extension while honouring an .ignore file.
# Environment (from scripts/smoke-test.sh): UPSTREAM_VERSION.
set -euo pipefail
fail() {
	printf '%s\n' "$*" >&2
	exit 1
}

reported=$(fdfind --version)
expected="fdfind ${UPSTREAM_VERSION:?}"
[[ $reported == "$expected" ]] || fail "fdfind --version reported '$reported', expected '$expected'"
printf '%s\n' "$reported"

dir=$(mktemp -d)
trap 'rm -rf -- "$dir"' EXIT
mkdir "$dir/sub"
touch "$dir/a.txt" "$dir/sub/b.txt" "$dir/c.log" "$dir/ignored.txt"
printf 'ignored.txt\n' >"$dir/.ignore"
found=$(fdfind --extension txt . "$dir" | sort)
expected_found=$(printf '%s\n' "$dir/a.txt" "$dir/sub/b.txt")
[[ $found == "$expected_found" ]] || fail "fdfind --extension txt found '$found', expected '$expected_found'"
printf 'fdfind found %s\n' "$(paste -sd' ' - <<<"$found")"
