#!/usr/bin/env bash
# Install tooling with apt.
# Usage: setup-builder.sh build|upload
#   build:  in a disposable ubuntu:<series> container, as root.
#   upload: on the GitHub-hosted runner (via sudo), so the signing key is only
#           ever handled by GitHub's runner image, not a pulled container.
set -euo pipefail

common=(ca-certificates curl jq)
case ${1:?usage: setup-builder.sh build|upload} in
# ubuntu-dev-tools: backportpackage. debian-archive-keyring: verifies Debian's
# signed Sources index so the fetched source is authenticated end to end.
# gnupg + dput-ng: the CI signing rehearsal (scripts/rehearse-upload.sh).
# dput-ng, not classic dput: ubuntu-dev-tools depends on it and it conflicts
# with dput, so the upload job uses it too and the rehearsal matches.
build) pkgs=("${common[@]}" ubuntu-dev-tools devscripts dpkg-dev build-essential fakeroot debian-archive-keyring gnupg dput-ng) ;;
upload) pkgs=("${common[@]}" devscripts gnupg dput-ng) ;;
*) echo "unknown profile: $1" >&2 && exit 2 ;;
esac

sudo=()
((EUID == 0)) || sudo=(sudo)
"${sudo[@]}" env DEBIAN_FRONTEND=noninteractive apt-get update --error-on=any
"${sudo[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${pkgs[@]}"
