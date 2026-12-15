#!/usr/bin/env bash
# ripgrep smoke test: the installed rg reports the upstream version we built,
# honours an .ignore file, and runs a look-ahead pattern, which only the PCRE2
# engine supports (Debian builds with --features=pcre2), from the series'
# libpcre2-8 rather than a copy compiled in.
# Environment (from scripts/smoke-test.sh): UPSTREAM_VERSION.
set -euo pipefail
fail() {
	printf '%s\n' "$*" >&2
	exit 1
}

reported=$(rg --version | head -n1)
expected="ripgrep ${UPSTREAM_VERSION:?}"
[[ $reported == "$expected" ]] || fail "rg --version reported '$reported', expected '$expected'"
printf '%s\n' "$reported"

dir=$(mktemp -d)
trap 'rm -rf -- "$dir"' EXIT
printf 'foobar\nfoobaz\n' >"$dir/a.txt"
printf 'foobar\n' >"$dir/skip.log"
printf '*.log\n' >"$dir/.ignore"

listed=$(rg --no-config --files-with-matches foo "$dir")
[[ $listed == "$dir/a.txt" ]] || fail "rg -l foo listed '$listed', expected only $dir/a.txt"
printf 'rg skipped the ignored file\n'

matched=$(rg --no-config --pcre2 --no-filename 'foo(?=baz)' "$dir/a.txt")
[[ $matched == foobaz ]] || fail "rg --pcre2 'foo(?=baz)' printed '$matched', expected foobaz"
# The version it prints is a constant in pcre2-sys's bindings, not the
# linked library's; ldd below shows which library rg uses.
pcre2=$(rg --pcre2-version | head -n1)
[[ $pcre2 == "PCRE2 "*" is available"* ]] || fail "rg --pcre2-version printed '$pcre2'"
printf '%s\n' "$pcre2"
# RUST_VENDOR_BUILD_DEPENDS: PCRE2's security updates must reach rg.
linked=$(ldd "$(command -v rg)")
grep -q '^[[:space:]]*libpcre2-8\.so\.0 => /' <<<"$linked" || fail "rg does not link the system's libpcre2-8:"$'\n'"$linked"
printf 'rg links the system libpcre2-8\n'
