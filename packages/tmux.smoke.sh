#!/usr/bin/env bash
# tmux smoke test: the installed binary reports the upstream version we built,
# and a detached server runs a session, a pane command and a format.
# Environment (from scripts/smoke-test.sh): UPSTREAM_VERSION.
set -euo pipefail
fail() {
	printf '%s\n' "$*" >&2
	exit 1
}

reported=$(tmux -V)
expected="tmux ${UPSTREAM_VERSION:?}"
[[ $reported == "$expected" ]] || fail "tmux -V reported '$reported', expected '$expected'"
printf '%s\n' "$reported"

# A private socket and no config file, so nothing outside this test is used.
dir=$(mktemp -d)
socket="$dir/tmux.sock"
trap 'tmux -S "$socket" kill-server 2>/dev/null || true; rm -rf -- "$dir"' EXIT
tmux -S "$socket" -f /dev/null new-session -d -s smoke -x 80 -y 24 "printf 'smoke ok\n'; sleep 60"
version=$(tmux -S "$socket" display-message -p -t smoke '#{version}')
[[ $version == "$UPSTREAM_VERSION" ]] || fail "the tmux server reported version '$version'"
for _ in $(seq 50); do
	if grep -qx 'smoke ok' <<<"$(tmux -S "$socket" capture-pane -p -t smoke)"; then
		printf 'tmux server %s ran a session\n' "$version"
		exit 0
	fi
	sleep 0.1
done
fail "the pane never printed 'smoke ok': $(tmux -S "$socket" capture-pane -p -t smoke)"
