#!/usr/bin/env bash
# Build an unsigned source package for PACKAGE: a backport from Debian
# (SOURCE=debian-backport, here), a Go program's release
# (SOURCE=go-release, build-source-go.sh), a Go program's upstream tag
# (SOURCE=go-upstream, build-source-go-upstream.sh), or a Rust program's
# crates.io release (SOURCE=crates-io, build-source-crates-io.sh).
#
# Usage: build-source.sh PACKAGE SERIES OUTDIR
#
# Runs as root inside a disposable target distribution container prepared with
# `setup-builder.sh build`. Writes the package's .dsc, tarballs, .buildinfo
# and _source.changes to OUTDIR, and installs its build dependencies. For a
# vendored Rust package (RUST_VENDOR=1) it first vendors the crates
# (scripts/rust-vendor.sh).
#
# Environment: DEBFULLNAME/DEBEMAIL name the changelog entry's author
# (defaults to a CI placeholder unless REQUIRE_IDENTITY=1). LP_USER owns the
# PPAs; needed when the package's PPA depends on another (ppa_dependencies),
# and passed on to rust-vendor.sh.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
. "$(dirname "$0")/lib/common.sh"

usage='usage: build-source.sh PACKAGE SERIES OUTDIR'
package=${1:?$usage}
series=${2:?$usage}
outdir=$(abs_dir "${3:?$usage}" --create)
cd "$(dirname "$0")/.."
repo=$PWD

manifest_load "packages/$package.env"
manifest_targets "$series"
if [[ $MANIFEST_SOURCE == go-release ]]; then
	exec scripts/build-source-go.sh "$package" "$series" "$outdir"
fi
if [[ $MANIFEST_SOURCE == go-upstream ]]; then
	exec scripts/build-source-go-upstream.sh "$package" "$series" "$outdir"
fi
if [[ $MANIFEST_SOURCE == crates-io ]]; then
	exec scripts/build-source-crates-io.sh "$package" "$series" "$outdir"
fi
require_series_container "$series"
changelog_identity

src=$MANIFEST_SOURCE_PACKAGE
ver=$MANIFEST_DEBIAN_VERSION
suite=$MANIFEST_SUITE
# Separate assignments: a failure nested in $(...) arguments would be ignored.
series_ver=$(build_series_version "$series")
expected=$(manifest_version "$series_ver")
log "backporting $src $ver from Debian $suite to $series as $expected"

# Fetch the source through apt with only a Debian deb-src entry: apt checks the
# suite's InRelease signature against Debian's archive key, then the Sources
# index and every file's hash. backportpackage's own download uses plain http
# and does not verify the .dsc signature, so it only ever sees a local .dsc.
keyring=$(dpkg -L debian-archive-keyring | grep -E '/debian-archive-keyring\.(pgp|gpg)$' | sort | head -n1)
[[ -n $keyring ]] || die "debian-archive-keyring is not installed"
debian_source=/etc/apt/sources.list.d/debian-src.sources
write_debian_source() {
	cat >"$debian_source" <<SOURCES
Types: deb-src
URIs: $1
Suites: $suite
Components: main
Signed-By: $keyring
SOURCES
	if [[ $1 == https://snapshot.debian.org/* ]]; then
		# This timestamp is pinned explicitly. Its signed metadata will age out
		# without ceasing to describe the requested historical source.
		printf 'Check-Valid-Until: no\n' >>"$debian_source"
	fi
}
write_debian_source https://deb.debian.org/debian
apt-get update --error-on=any
add_ppa_dependency_sources "$MANIFEST_PPA" "$series"

source_versions() { apt-cache showsrc --only-source "$src" | sed -n 's/^Version: //p'; }
available=$(source_versions)
if ! grep -Fxq -- "$ver" <<<"$available" && [[ -n $MANIFEST_DEBIAN_SNAPSHOT ]]; then
	log "Debian $suite no longer has $src $ver; checking snapshot $MANIFEST_DEBIAN_SNAPSHOT"
	write_debian_source "https://snapshot.debian.org/archive/debian/$MANIFEST_DEBIAN_SNAPSHOT/"
	apt-get update --error-on=any
	available=$(source_versions)
fi
grep -Fxq -- "$ver" <<<"$available" ||
	die "Debian $suite does not have $src $ver (available: $(paste -sd, - <<<"$available")). Update DEBIAN_VERSION or choose a Debian snapshot containing the source."

work=$(mktemp -d)
chmod 755 "$work" # lets apt's sandbox user write the downloads
cd "$work"
# A binary backport can share the pinned source version's prefix.
apt-get source --only-source --download-only "$src=$ver"
dsc="$work/${src}_$(version_without_epoch "$ver").dsc"
[[ -f $dsc ]] || die "apt-get source did not produce $(basename "$dsc")"
dsc_version=$(grep -m1 '^Version: ' "$dsc" | cut -d' ' -f2)
[[ $dsc_version == "$ver" ]] || die "$dsc has Version $dsc_version, expected $ver"

# A vendored Rust package is backported from a rewritten source package with
# the same name and version, so it gets a work directory of its own. The
# changelog entry says it is not a no-change backport.
bpwork=$work
message=No-change
if ((MANIFEST_RUST_VENDOR)); then
	bpwork=$work/vendored
	rust_vendor "$package" "$dsc" "$bpwork" "$outdir" "$series"
	dsc=$bpwork/$(basename "$dsc")
	message=Vendored-crate
fi

# debuild -S checks build dependencies, so they must be installable here; this
# is also the first sign of whether the package can build on $series at all.
if [[ $series == trixie && $package == golang-1.27 ]]; then
	# Satisfy the source's bootstrap alternative with the prior Go series.
	DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends golang-1.26-go/trixie-backports
fi
DEBIAN_FRONTEND=noninteractive apt-get build-dep -y "$dsc"

if [[ $series == trixie || $package == golang-1.27 ]]; then
	tree="$bpwork/$src-$(upstream_version "$ver")"
	dpkg-source -x "$dsc" "$tree"
	changelog="$message backport to Debian Trixie."
	if [[ $package == golang-1.27 ]]; then
		# Add the test fix to the source package so Launchpad applies it too.
		go_patch=test-issue43124-use-in-memory-packages.patch
		patches="$tree/debian/patches"
		install -m 644 "$repo/packages/golang-1.27/debian/patches/$go_patch" "$patches/$go_patch"
		printf '%s\n' "$go_patch" >>"$patches/series"
		changelog='Isolate the compiler diagnostic test from the Go build cache.'
	fi
	(cd "$tree" &&
		dch --newversion "$expected" --force-bad-version --distribution "$series" --no-auto-nmu "$changelog" &&
		dpkg-buildpackage --build=source --no-sign -sa) </dev/null
else
	# --release-pocket targets "$series" rather than "$series-backports" (PPAs
	# accept only the release pocket); --suffix keeps PR and upload builds
	# identical. stdin is closed so an unexpected prompt fails
	# instead of hanging. The changelog entry reads "$message backport to $series."
	backportpackage --dont-sign --release-pocket --suffix "$MANIFEST_PPA_SUFFIX" --message "$message" \
		--destination "$series" --workdir "$bpwork" "$dsc" </dev/null
fi

changes="$bpwork/${src}_$(version_without_epoch "$expected")_source.changes"
[[ -f $changes ]] ||
	die "source build did not produce $(basename "$changes"); has its version scheme changed? Files: $(ls "$bpwork")"

warn_unless_sorts_above_archive "$dsc" "$expected" "$series"
collect_source_package "$changes" "$outdir"
gh_output version "$expected"
gh_output changes "$(basename "$changes")"
