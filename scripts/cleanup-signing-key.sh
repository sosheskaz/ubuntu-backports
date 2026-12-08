#!/usr/bin/env bash
# Stop the agent and delete the GNUPGHOME created by import-signing-key.sh.
set -euo pipefail
if [[ -n ${GNUPGHOME:-} && -d $GNUPGHOME ]]; then
	gpgconf --kill all || true
	rm -rf -- "$GNUPGHOME"
fi
