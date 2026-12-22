#!/usr/bin/env bash
# Build an unsigned Ubuntu source package for a Rust program from its
# crates.io release (SOURCE=crates-io). build-source.sh runs this, with the
# same usage, environment and outputs.
#
# Usage: build-source-crates-io.sh PACKAGE SERIES OUTDIR
#
# The .crate, checked against the crates.io index, is the .orig tarball as
# is, and packages/PACKAGE/debian its packaging. That source package then
# goes through rust-vendor.sh, as a vendored Debian backport does: the crates
# its Cargo.lock pins become the .orig-rust-vendor tarball, under the same
# licence, notice and toolchain checks. An upload reuses the bytes the PPA, or
# else Ubuntu's primary archive, already has under the same name (see
# reuse_published_orig), as Launchpad requires.
#
# Environment: as build-source.sh. LP_USER, if set, also lets it check the
# package's PPA and Ubuntu's archive for orig tarballs they already have.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
. "$(dirname "$0")/lib/common.sh"
# shellcheck source=scripts/lib/crates_io.sh
. "$(dirname "$0")/lib/crates_io.sh"

usage='usage: build-source-crates-io.sh PACKAGE SERIES OUTDIR'
package=${1:?$usage}
series=${2:?$usage}
outdir=$(abs_dir "${3:?$usage}" --create)
cd "$(dirname "$0")/.."

manifest_load "packages/$package.env"
[[ $MANIFEST_SOURCE == crates-io ]] || die "$package is SOURCE=$MANIFEST_SOURCE; use build-source.sh"
manifest_targets "$series"
require_series_container "$series"
changelog_identity
if [[ -n ${LP_USER:-} ]]; then
	[[ $LP_USER =~ $PACKAGE_NAME_RE ]] || die "LP_USER is invalid (repository variable, see README)"
fi

# Separate assignments: a failure nested in $(...) arguments would be ignored.
series_ver=$(series_version "$series")
version=$(manifest_version "$series_ver")
upstream=$MANIFEST_UPSTREAM_VERSION
log "packaging crate $MANIFEST_DEP_NAME $MANIFEST_RELEASE_VERSION for $series as $package $version"

work=$(mktemp -d)
mkdir "$work/plain"
orig="$work/plain/${package}_$upstream.orig.tar.gz"
crates_io_fetch "$orig"

# The tree as the tarball holds it, as reuse_published_orig's reference.
unpack_tarball "$orig" "$work/pristine"
if [[ -n ${LP_USER:-} ]]; then
	reuse_published_orig "$LP_USER" "$MANIFEST_PPA" "$orig" "$work/pristine"
else
	log "LP_USER not set; not checking Launchpad for orig tarballs it already has"
fi

# The source package the archive's crates would build, were they there.
tree="$work/plain/$package-$upstream"
unpack_tarball "$orig" "$tree"
crates_io_debian_tree "$tree" "$version" "$series"
(cd "$work/plain" && dpkg-source -b "$(basename "$tree")")
base="${package}_$(version_without_epoch "$version")"
[[ -f $work/plain/$base.dsc ]] || die "dpkg-source did not produce $base.dsc"

# The same source package, building from vendored crates instead.
rust_vendor "$package" "$work/plain/$base.dsc" "$work/vendored" "$outdir" "$series"
dsc="$work/vendored/$base.dsc"
DEBIAN_FRONTEND=noninteractive apt-get build-dep -y "$dsc"

# The .changes Launchpad takes, from the vendored source package. -sa:
# always include the .orig tarballs; Launchpad needs them with the first
# upload of a release and accepts the identical files again later. -nc: the
# tree is freshly unpacked, so there is nothing to clean.
(cd "$work/vendored" && dpkg-source -x "$base.dsc" "$package-$upstream")
(cd "$work/vendored/$package-$upstream" && dpkg-buildpackage --build=source --no-sign -sa --no-pre-clean) </dev/null
changes="$work/vendored/${base}_source.changes"
[[ -f $changes ]] || die "dpkg-buildpackage did not produce $(basename "$changes")"
dsc_version=$(grep -m1 '^Version: ' "$dsc" | cut -d' ' -f2)
[[ $dsc_version == "$version" ]] || die "$dsc has Version $dsc_version, expected $version"

warn_unless_sorts_above_archive "$dsc" "$version"
collect_source_package "$changes" "$outdir"
gh_output version "$version"
gh_output changes "$(basename "$changes")"
