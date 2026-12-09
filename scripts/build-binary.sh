#!/usr/bin/env bash
# Build binary packages from a source package, as a pre-upload check.
# Launchpad builds the real binaries; CI never ships these.
#
# Usage: build-binary.sh SOURCE_DIR OUTDIR
# Runs as root in the container where build-source.sh installed the build
# dependencies. The build itself runs as Launchpad's does: as an unprivileged
# user, with no home directory and a minimal environment, so a package that
# needs root, $HOME or a variable CI happens to set fails here first. (The
# network stays up: a container job cannot drop it; see the proxy below. Go
# packages are offline by construction, see packaging/go/debian/rules.)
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

as_builder=()
if ((EUID == 0)); then
	id -u builder >/dev/null 2>&1 ||
		useradd --system --home-dir /nonexistent --no-create-home --shell /usr/sbin/nologin builder
	chown -R builder: "$work"
	as_builder=(runuser -u builder --)
fi
# Launchpad's builders have no network. To catch a build that needs it before
# upload, cargo is told to stay offline, and HTTP clients that honour proxy
# variables get one that refuses every connection (loopback stays direct for
# test suites). Other connections still work, so Launchpad's build remains the
# final check.
dead_proxy=http://127.0.0.1:9
(cd "$work/src" && "${as_builder[@]}" env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin \
	HOME=/nonexistent LC_ALL=C.UTF-8 ${DEB_BUILD_OPTIONS:+"DEB_BUILD_OPTIONS=$DEB_BUILD_OPTIONS"} \
	CARGO_NET_OFFLINE=true \
	http_proxy=$dead_proxy https_proxy=$dead_proxy HTTP_PROXY=$dead_proxy HTTPS_PROXY=$dead_proxy \
	ALL_PROXY=$dead_proxy no_proxy=localhost,127.0.0.1,::1 NO_PROXY=localhost,127.0.0.1,::1 \
	dpkg-buildpackage -b -uc -us) </dev/null

cp -- "$work"/*.deb "$outdir/"
ls -l "$outdir" >&2
