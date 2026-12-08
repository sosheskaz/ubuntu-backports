#!/usr/bin/env bash
# Import the upload signing key into a new, private GNUPGHOME.
#
# Environment: LP_SIGNING_KEY (ASCII-armored secret key), SIGNING_KEY_ID
# (its fingerprint), optional LP_SIGNING_KEY_PASSPHRASE.
# Prints the GNUPGHOME path and, in GitHub Actions, exports it to later steps.
# Never prints key material; remove the directory with cleanup-signing-key.sh.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
. "$(dirname "$0")/lib/common.sh"

[[ -n ${LP_SIGNING_KEY:-} ]] || die "LP_SIGNING_KEY is empty (environment secret, see README)"
[[ ${SIGNING_KEY_ID:-} =~ ^[0-9A-Fa-f]{40}$ ]] ||
	die "SIGNING_KEY_ID must be the key's 40-hex-digit fingerprint (environment variable, see README)"

GNUPGHOME=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/gnupg.XXXXXX")
export GNUPGHOME
chmod 700 "$GNUPGHOME"
# Batch mode with loopback pinentry: a missing or wrong passphrase fails fast
# instead of waiting for a pinentry that cannot appear in CI.
printf '%s\n' batch no-tty 'pinentry-mode loopback' >"$GNUPGHOME/gpg.conf"
echo allow-preset-passphrase >"$GNUPGHOME/gpg-agent.conf"

printf '%s\n' "$LP_SIGNING_KEY" | gpg --import 2>&1 | sed 's/^/import: /' >&2
gpg --list-secret-keys "$SIGNING_KEY_ID" >/dev/null 2>&1 ||
	die "the imported key does not include a secret key for $SIGNING_KEY_ID"

if [[ -n ${LP_SIGNING_KEY_PASSPHRASE:-} ]]; then
	gpg-connect-agent /bye >/dev/null 2>&1
	preset="$(gpgconf --list-dirs libexecdir)/gpg-preset-passphrase"
	gpg --with-colons --with-keygrip --list-secret-keys "$SIGNING_KEY_ID" |
		awk -F: '$1 == "grp" { print $10 }' |
		while read -r grip; do
			printf '%s' "$LP_SIGNING_KEY_PASSPHRASE" | "$preset" --preset "$grip"
		done
fi

if [[ -n ${GITHUB_ENV:-} ]]; then printf 'GNUPGHOME=%s\n' "$GNUPGHOME" >>"$GITHUB_ENV"; fi
printf '%s\n' "$GNUPGHOME"
