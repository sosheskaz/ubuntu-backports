#!/usr/bin/env bash
# swys smoke test: the packaged binary reports the release it was built from,
# its shell completions are installed, and a round trip through its
# cryptography works.
# Environment (from scripts/smoke-test.sh): UPSTREAM_VERSION.
set -euo pipefail
reported=$(swys --version)
expected="swys version ${UPSTREAM_VERSION:?}"
if [[ $reported != "$expected" ]]; then
	printf 'swys --version reported %q, expected %q\n' "$reported" "$expected" >&2
	exit 1
fi
for f in /usr/share/bash-completion/completions/swys /usr/share/zsh/vendor-completions/_swys \
	/usr/share/fish/vendor_completions.d/swys.fish; do
	[[ -s $f ]] || { printf 'missing completion file %s\n' "$f" >&2 && exit 1; }
done

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
printf '0123456789abcdef0123456789abcdef' >"$work/key"
printf 'packaged AES round trip\n\000\377' >"$work/plain"
swys aes encrypt --key "$work/key" --input "$work/plain" --output "$work/sealed"
swys aes decrypt --key "$work/key" --input "$work/sealed" --output "$work/opened"
cmp "$work/plain" "$work/opened"
printf '%s; completions installed; AES round trip ok\n' "$reported"
