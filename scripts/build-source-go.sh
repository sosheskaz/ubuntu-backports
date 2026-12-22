#!/usr/bin/env bash
# Build an unsigned Ubuntu source package for a Go program from its upstream
# release's vendored source archive (SOURCE=go-release). build-source.sh
# runs this, with the same usage, environment and outputs.
#
# Usage: build-source-go.sh PACKAGE SERIES OUTDIR
#
# The release's source archive, checked against the manifest's SHA-256,
# becomes the .orig tarball unchanged: every series and every later upload of
# the release then share one .orig tarball, as Launchpad requires. Its
# vendor/ directory lets Launchpad's offline builders compile it.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
. "$(dirname "$0")/lib/common.sh"
# shellcheck source=scripts/lib/go.sh
. "$(dirname "$0")/lib/go.sh"

usage='usage: build-source-go.sh PACKAGE SERIES OUTDIR'
package=${1:?$usage}
series=${2:?$usage}
outdir=$(abs_dir "${3:?$usage}" --create)
cd "$(dirname "$0")/.."

manifest_load "packages/$package.env"
[[ $MANIFEST_SOURCE == go-release ]] || die "$package is SOURCE=$MANIFEST_SOURCE; use build-source.sh"
manifest_targets "$series"
require_series_container "$series"
changelog_identity

# Separate assignments: a failure nested in $(...) arguments would be ignored.
series_ver=$(build_series_version "$series")
version=$(manifest_version "$series_ver")
upstream=$MANIFEST_UPSTREAM_VERSION
log "packaging $MANIFEST_DEP_NAME $MANIFEST_UPSTREAM_TAG for $series as $package $version"

work=$(mktemp -d)
orig="$work/${package}_$upstream.orig.tar.gz"
url=$(go_release_url)
log "fetching $url"
curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
	--retry 3 --connect-timeout 10 --max-time 600 --output "$orig" "$url" ||
	die "could not download $url; was the release published with its source archive?"
actual=$(sha256sum "$orig" | cut -d' ' -f1)
[[ $actual == "$MANIFEST_SOURCE_SHA256" ]] ||
	die "$(basename "$url") has SHA-256 $actual, but the manifest pins $MANIFEST_SOURCE_SHA256"

mkdir "$work/unpacked"
tar -xzf "$orig" -C "$work/unpacked" --no-same-owner
mapfile -t roots < <(find "$work/unpacked" -mindepth 1 -maxdepth 1)
((${#roots[@]} == 1)) && [[ -f ${roots[0]}/go.mod && -f ${roots[0]}/vendor/modules.txt ]] ||
	die "$(basename "$url") is not a vendored Go source tree (one top-level directory holding go.mod and vendor/modules.txt)"
tree="$work/$package-$upstream"
mv -- "${roots[0]}" "$tree"

go_toolchain "$tree/go.mod"
go_debian_tree "$tree" "$version" "$series"

# Build dependencies come from the archive and the PPAs this one depends on,
# exactly as on Launchpad; this also proves they are installable there.
add_ppa_dependency_sources "$MANIFEST_PPA" "$series"
apt-cache show "$GO_TOOLCHAIN_PACKAGE" >/dev/null 2>&1 ||
	die "go.mod needs $GO_TOOLCHAIN_DEPENDS, which $series and the PPAs the $MANIFEST_PPA PPA depends on do not have. Backport it first (packages/${GO_TOOLCHAIN_PACKAGE%-go}.env)."
DEBIAN_FRONTEND=noninteractive apt-get build-dep -y "$tree"

# -sa: always include the .orig tarball. Launchpad needs it with the first
# upload of a release and accepts the identical file again later.
(cd "$tree" && dpkg-buildpackage --build=source --no-sign -sa) </dev/null

base="${package}_$(version_without_epoch "$version")"
dsc="$work/$base.dsc"
changes="$work/${base}_source.changes"
[[ -f $dsc && -f $changes ]] || die "dpkg-buildpackage did not produce $base.dsc and ${base}_source.changes"
dsc_version=$(grep -m1 '^Version: ' "$dsc" | cut -d' ' -f2)
[[ $dsc_version == "$version" ]] || die "$dsc has Version $dsc_version, expected $version"

warn_unless_sorts_above_archive "$dsc" "$version"
collect_source_package "$changes" "$outdir"
gh_output version "$version"
gh_output changes "$(basename "$changes")"
