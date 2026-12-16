#!/bin/sh
# Run inside the FreeBSD catalog VM. Keep the private key outside the workspace.
set -eu

[ "$#" -eq 2 ] || { echo 'usage: sign-pkg-site.sh PLAN SITE' >&2; exit 1; }
plan=$1
site=$2
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
umask 077
key=$scratch/key.pem

[ -s "$site/pkg-receipt.json" ] || { echo 'missing staged pkg receipt' >&2; exit 1; }
if [ "${PKG_REHEARSAL:-}" = true ]; then
	openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:3072 -out "$key" 2>"$scratch/keygen.log" ||
		{ cat "$scratch/keygen.log" >&2; exit 1; }
else
	printf '%s\n' "${PKG_SIGNING_KEY:?missing pkg signing key}" > "$key"
	unset PKG_SIGNING_KEY
fi
openssl rsa -in "$key" -passin pass: -pubout -out "$scratch/pub.pem"
if [ "${PKG_REHEARSAL:-}" != true ]; then
	actual=$(sha256 -q "$scratch/pub.pem")
	[ "$actual" = "${PKG_SIGNING_SHA256:?missing public key checksum}" ] ||
		{ echo 'pkg signing key differs from the configured public key' >&2; exit 1; }
fi

umask 022
install -m 0644 "$scratch/pub.pem" "$site/pkg-receipt.pub"
openssl dgst -sha256 -sign "$key" -out "$site/pkg-receipt.sig" "$site/pkg-receipt.json"
for channel in freebsd opnsense; do
	"$(dirname "$0")/pkg-catalog.sh" "$channel" "$plan" "$site" "$key"
done
