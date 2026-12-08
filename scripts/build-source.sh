#!/usr/bin/env bash
# Build an unsigned Ubuntu source package for PACKAGE: a backport from Debian
# (SOURCE=debian-backport, here) or a Go program's release
# (SOURCE=go-release, build-source-go.sh).
#
# Usage: build-source.sh PACKAGE SERIES OUTDIR
#
# Runs as root inside a disposable ubuntu:SERIES container prepared with
# `setup-builder.sh build`. Writes the package's .dsc, tarballs, .buildinfo
# and _source.changes to OUTDIR, and installs its build dependencies.
#
# Environment: DEBFULLNAME/DEBEMAIL name the changelog entry's author
# (defaults to a CI placeholder unless REQUIRE_IDENTITY=1). LP_USER owns the
# PPAs; needed when the package's PPA depends on another (ppa_dependencies).
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
. "$(dirname "$0")/lib/common.sh"

package=${1:?usage: build-source.sh PACKAGE SERIES OUTDIR}
series=${2:?usage: build-source.sh PACKAGE SERIES OUTDIR}
outdir=$(abs_dir "${3:?usage: build-source.sh PACKAGE SERIES OUTDIR}" --create)
cd "$(dirname "$0")/.."

manifest_load "packages/$package.env"
manifest_targets "$series"
if [[ $MANIFEST_SOURCE == go-release ]]; then
	exec scripts/build-source-go.sh "$package" "$series" "$outdir"
fi
require_series_container "$series"
changelog_identity

src=$MANIFEST_SOURCE_PACKAGE
ver=$MANIFEST_DEBIAN_VERSION
suite=$MANIFEST_SUITE
# Separate assignments: a failure nested in $(...) arguments would be ignored.
series_ver=$(series_version "$series")
expected=$(backport_version "$ver" "$series_ver")
log "backporting $src $ver from Debian $suite to $series as $expected"

# Fetch the source through apt with only a Debian deb-src entry: apt checks the
# suite's InRelease signature against Debian's archive key, then the Sources
# index and every file's hash. backportpackage's own download uses plain http
# and does not verify the .dsc signature, so it only ever sees a local .dsc.
keyring=$(dpkg -L debian-archive-keyring | grep -E '/debian-archive-keyring\.(pgp|gpg)$' | sort | head -n1)
[[ -n $keyring ]] || die "debian-archive-keyring is not installed"
cat >/etc/apt/sources.list.d/debian-src.sources <<SOURCES
Types: deb-src
URIs: https://deb.debian.org/debian
Suites: $suite
Components: main
Signed-By: $keyring
SOURCES
apt-get update --error-on=any
add_ppa_dependency_sources "$MANIFEST_PPA" "$series"

work=$(mktemp -d)
chmod 755 "$work" # lets apt's sandbox user write the downloads
cd "$work"
if ! apt-get source --download-only "$src=$ver"; then
	available=$(apt-cache showsrc --only-source "$src" 2>/dev/null | sed -n 's/^Version: //p' | paste -sd, -)
	die "Debian $suite does not have $src $ver (it has: ${available:-nothing}). The manifest is stale: wait for Renovate's PR or update DEBIAN_VERSION."
fi
dsc="$work/${src}_$(version_without_epoch "$ver").dsc"
[[ -f $dsc ]] || die "apt-get source did not produce $(basename "$dsc")"
dsc_version=$(grep -m1 '^Version: ' "$dsc" | cut -d' ' -f2)
[[ $dsc_version == "$ver" ]] || die "$dsc has Version $dsc_version, expected $ver"

# debuild -S checks build dependencies, so they must be installable here; this
# is also the first sign of whether the package can build on $series at all.
DEBIAN_FRONTEND=noninteractive apt-get build-dep -y "$dsc"

# --release-pocket targets "$series" rather than "$series-backports" (PPAs
# accept only the release pocket); --suffix keeps PR and upload builds
# identical (see PPA_SUFFIX). stdin is closed so an unexpected prompt fails
# instead of hanging.
backportpackage --dont-sign --release-pocket --suffix "$PPA_SUFFIX" \
	--destination "$series" --workdir "$work" "$dsc" </dev/null

changes="$work/${src}_$(version_without_epoch "$expected")_source.changes"
[[ -f $changes ]] ||
	die "backportpackage did not produce $(basename "$changes"); has its version scheme changed? Files: $(ls "$work")"

require_sorts_above_archive "$dsc" "$expected"
collect_source_package "$changes" "$outdir"
gh_output version "$expected"
gh_output changes "$(basename "$changes")"
