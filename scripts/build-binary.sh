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
(cd "$work/src" && dpkg-buildpackage -b -uc -us)

cp -- "$work"/*.deb "$outdir/"
ls -l "$outdir" >&2
