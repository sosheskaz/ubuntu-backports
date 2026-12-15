#!/usr/bin/env bash
# lolcrab smoke test: the installed binary reports the upstream version we
# built and colors its input without changing the text.
# Environment (from scripts/smoke-test.sh): UPSTREAM_VERSION.
set -euo pipefail
fail() {
	printf '%s\n' "$*" >&2
	exit 1
}
# lolcrab colors every character, even when writing to a pipe.
strip_colors() { sed 's/\x1b\[[0-9;]*m//g'; }

reported=$(lolcrab --version | strip_colors)
expected="lolcrab ${UPSTREAM_VERSION:?}"
[[ $reported == "$expected" ]] || fail "lolcrab --version reported $(printf %q "$reported"), expected $(printf %q "$expected")"
printf '%s\n' "$reported"

colored=$(printf 'hello, world\n' | lolcrab)
[[ $colored == *$'\e['* ]] || fail "lolcrab printed no color codes: $(printf %q "$colored")"
[[ $(strip_colors <<<"$colored") == 'hello, world' ]] || fail "lolcrab changed its input: $(printf %q "$colored")"
printf 'lolcrab colored its input\n'
