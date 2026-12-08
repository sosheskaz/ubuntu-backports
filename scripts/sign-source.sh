#!/usr/bin/env bash
# Sign the source package in DIR with SIGNING_KEY_ID, then verify the result.
# Usage: sign-source.sh DIR   (GNUPGHOME from import-signing-key.sh)
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
. "$(dirname "$0")/lib/common.sh"

dir=${1:?usage: sign-source.sh DIR}
[[ -n ${GNUPGHOME:-} && -n ${SIGNING_KEY_ID:-} ]] || die "run import-signing-key.sh first"
changes=("$dir"/*_source.changes)
((${#changes[@]} == 1)) && [[ -f ${changes[0]} ]] || die "expected exactly one _source.changes in $dir"

# debsign signs the .dsc and .buildinfo, updates their checksums in the
# .changes, then signs the .changes.
debsign --no-conf -k"$SIGNING_KEY_ID" "${changes[0]}"
for f in "$dir"/*.dsc "${changes[0]}"; do
	gpg --verify "$f" 2>&1 | sed "s|^|$(basename "$f"): |" >&2
done
