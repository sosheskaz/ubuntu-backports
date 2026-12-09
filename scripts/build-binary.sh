#!/usr/bin/env bash
# Build binary packages from a source package, as a pre-upload check.
# Launchpad builds the real binaries; CI never ships these.
#
# Usage: build-binary.sh SOURCE_DIR OUTDIR
# Runs as root in the container where build-source.sh installed the build
# dependencies.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
. "$(dirname "$0")/lib/common.sh"

srcdir=$(abs_dir "${1:?usage: build-binary.sh SOURCE_DIR OUTDIR}")
outdir=$(abs_dir "${2:?usage: build-binary.sh SOURCE_DIR OUTDIR}" --create)

dscs=("$srcdir"/*.dsc)
((${#dscs[@]} == 1)) && [[ -f ${dscs[0]} ]] || die "expected exactly one .dsc in $srcdir"

work=$(mktemp -d)
dpkg-source -x "${dscs[0]}" "$work/src"
# Normally already satisfied; repeated so this script also works on its own.
DEBIAN_FRONTEND=noninteractive apt-get build-dep -y "$work/src"
# Launchpad's builders have no network. To catch a build that needs it before
# upload, cargo is told to stay offline, and HTTP clients that honour proxy
# variables get one that refuses every connection (loopback stays direct for
# test suites). Other connections still work, so Launchpad's build remains the
# final check.
dead_proxy=http://127.0.0.1:9
(cd "$work/src" && env CARGO_NET_OFFLINE=true \
	http_proxy=$dead_proxy https_proxy=$dead_proxy HTTP_PROXY=$dead_proxy HTTPS_PROXY=$dead_proxy \
	ALL_PROXY=$dead_proxy no_proxy=localhost,127.0.0.1,::1 NO_PROXY=localhost,127.0.0.1,::1 \
	dpkg-buildpackage -b -uc -us)

cp -- "$work"/*.deb "$outdir/"
ls -l "$outdir" >&2
