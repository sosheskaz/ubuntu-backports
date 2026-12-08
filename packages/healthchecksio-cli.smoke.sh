#!/usr/bin/env bash
# healthchecksio-cli smoke test: the packaged binary reports the release it
# was built from and its shell completions are installed. (Pinging a check
# needs the network and a real check, so the smoke test stops there.)
# Environment (from scripts/smoke-test.sh): UPSTREAM_VERSION.
set -euo pipefail
reported=$(healthchecksio-cli --version)
expected="healthchecksio-cli version ${UPSTREAM_VERSION:?}"
if [[ $reported != "$expected" ]]; then
	printf 'healthchecksio-cli --version reported %q, expected %q\n' "$reported" "$expected" >&2
	exit 1
fi
for f in /usr/share/bash-completion/completions/healthchecksio-cli \
	/usr/share/zsh/vendor-completions/_healthchecksio-cli \
	/usr/share/fish/vendor_completions.d/healthchecksio-cli.fish; do
	[[ -s $f ]] || { printf 'missing completion file %s\n' "$f" >&2 && exit 1; }
done
help=$(healthchecksio-cli exec --help)
[[ $help == *Usage:* ]] || { printf 'exec --help printed no usage:\n%s\n' "$help" >&2 && exit 1; }
printf '%s; completions installed\n' "$reported"
