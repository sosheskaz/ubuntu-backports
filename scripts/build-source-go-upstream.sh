#!/usr/bin/env bash
# Build an unsigned Ubuntu source package for a Go program from an upstream
# project's release tag (SOURCE=go-upstream). build-source.sh runs this, with
# the same usage, environment and outputs.
#
# Usage: build-source-go-upstream.sh PACKAGE SERIES OUTDIR
#
# The tag must point to the manifest's UPSTREAM_COMMIT. That commit's tree
# becomes the .orig tarball, and its Go modules, vendored here with the
# manifest's GO_TOOLCHAIN, the .orig-vendor tarball. Both are made
# deterministically, and an upload reuses the bytes the PPA, or else Ubuntu's
# primary archive, already has under the same name (see reuse_published_orig),
# so every series and every later upload of the release share them, as
# Launchpad requires.
#
# Environment: as build-source.sh. LP_USER, if set, also lets it check the
# package's PPA and Ubuntu's archive for orig tarballs they already have.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
. "$(dirname "$0")/lib/common.sh"
# shellcheck source=scripts/lib/go.sh
. "$(dirname "$0")/lib/go.sh"
# shellcheck source=scripts/lib/go_upstream.sh
. "$(dirname "$0")/lib/go_upstream.sh"

usage='usage: build-source-go-upstream.sh PACKAGE SERIES OUTDIR'
package=${1:?$usage}
series=${2:?$usage}
outdir=$(abs_dir "${3:?$usage}" --create)
cd "$(dirname "$0")/.."

manifest_load "packages/$package.env"
[[ $MANIFEST_SOURCE == go-upstream ]] || die "$package is SOURCE=$MANIFEST_SOURCE; use build-source.sh"
manifest_targets "$series"
require_series_container "$series"
changelog_identity
if [[ $series != trixie && -n ${LP_USER:-} ]]; then
	[[ $LP_USER =~ $PACKAGE_NAME_RE ]] || die "LP_USER is invalid (repository variable, see README)"
fi

# Separate assignments: a failure nested in $(...) arguments would be ignored.
series_ver=$(build_series_version "$series")
version=$(manifest_version "$series_ver")
upstream=$MANIFEST_UPSTREAM_VERSION
log "packaging $MANIFEST_DEP_NAME $MANIFEST_UPSTREAM_TAG ($MANIFEST_UPSTREAM_COMMIT) for $series as $package $version"

DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends git xz-utils

work=$(mktemp -d)
url="https://github.com/$MANIFEST_DEP_NAME"
log "fetching $MANIFEST_UPSTREAM_TAG from $url"
go_upstream_fetch "$url" "$work/repo"
orig="$work/${package}_$upstream.orig.tar.gz"
go_upstream_orig "$work/repo" "$orig"

# The tree as the tarball holds it, for checks and as reuse_published_orig's
# reference.
pristine="$work/pristine"
unpack_tarball "$orig" "$pristine"
go_upstream_check_tree "$pristine"

# Before the slow part: the PPA, or Ubuntu itself, may already have an orig
# tarball by this name, which this upload must then use.
if [[ $series != trixie && -n ${LP_USER:-} ]]; then
	reuse_published_orig "$LP_USER" "$MANIFEST_PPA" "$orig" "$pristine"
elif [[ $series != trixie ]]; then
	log "LP_USER not set; not checking Launchpad for orig tarballs it already has"
fi

go_toolchain_pin "$pristine/go.mod"
# The toolchain comes from the archive and the PPAs this one depends on, or
# from this PPA itself (such as golang-1.27-go in backports): Launchpad's
# builders see all of them.
add_ppa_dependency_sources "$MANIFEST_PPA" "$series"
if [[ $series != trixie && ${LP_USER:-} =~ $PACKAGE_NAME_RE ]] &&
	! apt-cache show "$GO_TOOLCHAIN_PACKAGE" >/dev/null 2>&1; then
	# Only while installing it: later steps (the version check below, and the
	# smoke test installing the built .debs) must not see this PPA's earlier
	# uploads of the package being built.
	add_ppa_source "$MANIFEST_PPA" "$series"
	apt-get update --error-on=any
	if apt-cache show "$GO_TOOLCHAIN_PACKAGE" >/dev/null 2>&1; then
		log "installing $GO_TOOLCHAIN_PACKAGE from the $MANIFEST_PPA PPA itself"
		DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "$GO_TOOLCHAIN_PACKAGE"
	fi
	remove_ppa_source "$MANIFEST_PPA"
	apt-get update --error-on=any
fi
# An installed toolchain stays visible to apt-cache through dpkg's status.
if ! apt-cache show "$GO_TOOLCHAIN_PACKAGE" >/dev/null 2>&1; then
	[[ -n ${LP_USER:-} ]] ||
		die "GO_TOOLCHAIN=$MANIFEST_GO_TOOLCHAIN needs $GO_TOOLCHAIN_PACKAGE, which $series does not have; set LP_USER to look in the $MANIFEST_PPA PPA too"
	die "GO_TOOLCHAIN=$MANIFEST_GO_TOOLCHAIN needs $GO_TOOLCHAIN_PACKAGE, which $series, the $MANIFEST_PPA PPA and the PPAs it depends on do not have"
fi
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "$GO_TOOLCHAIN_PACKAGE"

mkdir "$work/vendored"
go_upstream_vendor "$pristine" "$work/vendored/vendor"
vendor_tar="$work/${package}_$upstream.orig-vendor.tar.xz"
go_upstream_vendor_tarball "$work/vendored/vendor" "$vendor_tar"
if [[ $series != trixie && -n ${LP_USER:-} ]]; then
	reuse_published_orig "$LP_USER" "$MANIFEST_PPA" "$vendor_tar" "$work/vendored/vendor"
fi

# Unpack the tarballs that ship, not the directories they came from, as
# dpkg-source will.
tree="$work/$package-$upstream"
unpack_tarball "$orig" "$tree"
unpack_tarball "$vendor_tar" "$tree/vendor"

go_upstream_debian_tree "$tree" "$version" "$series"
DEBIAN_FRONTEND=noninteractive apt-get build-dep -y "$tree"

# -sa: always include the .orig tarballs. Launchpad needs them with the first
# upload of a release and accepts the identical files again later.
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
