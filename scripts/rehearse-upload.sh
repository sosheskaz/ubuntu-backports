#!/usr/bin/env bash
# Exercise the upload path without real credentials: sign DIR's source
# package with a throwaway passphrase-protected key through the same scripts
# upload.yml uses, then run dput-ng at simulation level 2. That runs its
# pre-upload checks (signature, release pocket) and logs in to Launchpad's
# FTP upload server anonymously, but transfers no files.
# Usage: rehearse-upload.sh DIR
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
. "$(dirname "$0")/lib/common.sh"

dir=$(abs_dir "${1:?usage: rehearse-upload.sh DIR}")
cd "$(dirname "$0")/.."
rehearsal=$(mktemp -d)
cp -- "$dir"/* "$rehearsal/"

keygen_home=$(mktemp -d)
chmod 700 "$keygen_home"
passphrase=$(head -c 24 /dev/urandom | base64)
GNUPGHOME=$keygen_home gpg --batch --pinentry-mode loopback --passphrase "$passphrase" \
	--quick-generate-key 'ubuntu-backports rehearsal <rehearsal@ubuntu-backports.invalid>' ed25519 sign 1d 2>/dev/null
fingerprint=$(GNUPGHOME=$keygen_home gpg --batch --with-colons --list-secret-keys | awk -F: '$1 == "fpr" { print $10; exit }')
armored=$(GNUPGHOME=$keygen_home gpg --batch --pinentry-mode loopback --passphrase "$passphrase" --armor --export-secret-keys "$fingerprint")
gpgconf --homedir "$keygen_home" --kill all || true
rm -rf -- "$keygen_home"

GNUPGHOME=$(env -u GITHUB_ENV LP_SIGNING_KEY="$armored" LP_SIGNING_KEY_PASSPHRASE="$passphrase" \
	SIGNING_KEY_ID="$fingerprint" scripts/import-signing-key.sh)
export GNUPGHOME
trap scripts/cleanup-signing-key.sh EXIT

SIGNING_KEY_ID=$fingerprint scripts/sign-source.sh "$rehearsal"
dput --simulate --simulate ppa:rehearsal/rehearsal "$rehearsal"/*_source.changes
log "upload rehearsal passed (signed with throwaway key $fingerprint)"
