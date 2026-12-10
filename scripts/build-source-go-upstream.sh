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
# deterministically, and an upload reuses the PPA's published bytes (see
# reuse_published_orig), so every series and every later upload of the
# release share them, as Launchpad requires.
#
# Environment: as build-source.sh. LP_USER, if set, also lets it check the
# package's PPA for orig tarballs it already has.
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
if [[ -n ${LP_USER:-} ]]; then
	[[ $LP_USER =~ $PACKAGE_NAME_RE ]] || die "LP_USER is invalid (repository variable, see README)"
fi

# Separate assignments: a failure nested in $(...) arguments would be ignored.
series_ver=$(series_version "$series")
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
mkdir "$work/pristine"
tar -xzf "$orig" -C "$work/pristine" --no-same-owner
pristine="$work/pristine/$package-$upstream"
[[ -f $pristine/go.mod ]] || die "$MANIFEST_UPSTREAM_TAG has no go.mod at its top level"
for f in vendor debian; do
	[[ ! -e $pristine/$f ]] || die "$MANIFEST_UPSTREAM_TAG ships its own $f/, which would mix with what this repository adds"
done

go_toolchain_pin "$pristine/go.mod"
# The toolchain comes from the archive and the PPAs this one depends on,
# exactly as on Launchpad.
add_ppa_dependency_sources "$MANIFEST_PPA" "$series"
apt-cache show "$GO_TOOLCHAIN_PACKAGE" >/dev/null 2>&1 ||
	die "GO_TOOLCHAIN=$MANIFEST_GO_TOOLCHAIN needs $GO_TOOLCHAIN_PACKAGE, which $series and the PPAs the $MANIFEST_PPA PPA depends on do not have"
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "$GO_TOOLCHAIN_PACKAGE"

# Vendor in a copy, so the build tree keeps matching the orig tarball. The
# modules are checked against go.sum, which must not change.
cp -a "$pristine" "$work/vendoring"
(
	cd "$work/vendoring"
	env GOTOOLCHAIN=local GOFLAGS=-mod=mod GOPROXY=https://proxy.golang.org GOENV=off GOWORK=off \
		GOPATH="$work/gopath" GOMODCACHE="$work/gopath/pkg/mod" GOCACHE="$work/gocache" \
		"$GO_TOOLCHAIN_BIN" mod vendor
)
for f in go.mod go.sum; do
	if [[ -e $pristine/$f || -e $work/vendoring/$f ]]; then
		cmp -s -- "$pristine/$f" "$work/vendoring/$f" ||
			die "go mod vendor changed $f; $MANIFEST_UPSTREAM_TAG's module files are not tidy"
	fi
done
[[ -f $work/vendoring/vendor/modules.txt ]] || die "go mod vendor wrote no vendor/modules.txt"
mkdir "$work/vendored"
mv -- "$work/vendoring/vendor" "$work/vendored/vendor"

# Deterministic tarball, so vendoring the same modules gives the same bytes
# (the recipe in rust-vendor.sh).
vendor_tar="$work/${package}_$upstream.orig-vendor.tar.xz"
tar -C "$work/vendored" --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner --format=pax \
	--pax-option=exthdr.name=%d/PaxHeaders/%f,delete=atime,delete=ctime \
	-cf - vendor | xz -6 -T1 -c >"$vendor_tar"

if [[ -n ${LP_USER:-} ]]; then
	reuse_published_orig "$LP_USER" "$MANIFEST_PPA" "$orig" "$pristine"
	reuse_published_orig "$LP_USER" "$MANIFEST_PPA" "$vendor_tar" "$work/vendored/vendor"
else
	log "LP_USER not set; not checking the $MANIFEST_PPA PPA for earlier orig tarballs"
fi

# Unpack the tarballs that ship, not the directories they came from.
mkdir "$work/unpacked"
tar -xzf "$orig" -C "$work/unpacked" --no-same-owner
tree="$work/$package-$upstream"
mv -- "$work/unpacked/$package-$upstream" "$tree"
tar -xJf "$vendor_tar" -C "$tree" --no-same-owner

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

require_sorts_above_archive "$dsc" "$version"
collect_source_package "$changes" "$outdir"
gh_output version "$version"
gh_output changes "$(basename "$changes")"
