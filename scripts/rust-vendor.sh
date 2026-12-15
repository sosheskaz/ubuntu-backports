#!/usr/bin/env bash
# Turn a Debian Rust source package (manifests with RUST_VENDOR=1), or the
# source package build-source-crates-io.sh makes from a crate
# (SOURCE=crates-io), into one that builds from vendored crates; see README
# "Rust packages".
#
# Usage: rust-vendor.sh PACKAGE DSC OUTDIR [SERIES]
#
# Runs as root in the target build container, after build-source.sh
# has fetched and verified DSC. Writes a source package with DSC's file name
# and version to OUTDIR: Debian's orig tarball, an orig-rust-vendor component
# with the crates pinned by upstream's Cargo.lock (only those for Linux have
# code), and the packaging changed to build from them (with RUST_TOOLCHAIN's
# rustc, if set).
#
# Environment: LP_USER, if set, lets it reuse a vendor tarball the package's
# PPA (the manifest's PPA=) already has for this upstream version (see
# reuse_published_orig).
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
. "$(dirname "$0")/lib/common.sh"

usage='usage: rust-vendor.sh PACKAGE DSC OUTDIR [SERIES]'
package=${1:?$usage}
dsc=$(abs_dir "$(dirname "${2:?$usage}")")/$(basename "$2")
outdir=$(abs_dir "${3:?$usage}" --create)
series=${4:-}
(($# <= 4)) || die "$usage"
cd "$(dirname "$0")/.."
helper="$PWD/scripts/lib/rust_vendor.py"
std_license_mk="$PWD/packaging/rust/rust-std-license.mk"

manifest_load "packages/$package.env"
((MANIFEST_RUST_VENDOR)) || die "$package does not set RUST_VENDOR=1 or SOURCE=crates-io"
series=${series:-${MANIFEST_SERIES[0]}}
manifest_targets "$series"
toolchain=$MANIFEST_RUST_TOOLCHAIN
work=$(mktemp -d)

# Tools for vendoring; the build itself gets its own via the rewritten
# Build-Depends. dh-cargo-tools: dh-cargo-vendored-sources.
tools=(xz-utils)
if [[ $series == trixie ]]; then
	# Also the rust-src that rust-std-license.mk ships COPYRIGHT from: apt-get
	# build-dep keeps Trixie's own 1.85 rather than choose the backport that
	# meets the control's rust-src (>= MSRV), as it would for rustc.
	tools+=(rustc/trixie-backports cargo/trixie-backports rust-src/trixie-backports)
else
	tools+=(cargo-vendor-filterer dh-cargo-tools)
	if [[ -n $toolchain ]]; then
		if ! apt-cache show "rustc-$toolchain" >/dev/null 2>&1; then
			available=$(apt-cache pkgnames rustc-1. | sort -V | paste -sd' ' -)
			die "this series has no rustc-$toolchain for RUST_TOOLCHAIN=$toolchain (available: ${available:-none})"
		fi
		tools+=("rustc-$toolchain" "cargo-$toolchain")
		export PATH="/usr/lib/rust-$toolchain/bin:$PATH"
	else
		tools+=(rustc cargo)
	fi
fi
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${tools[@]}"
log "vendoring with $(cargo --version) and $(rustc --version)"
if [[ $series == trixie ]]; then
	# Trixie has no package for the filterer. Use its published lockfile
	# while building the tool, and keep the tool out of the source package.
	CARGO_HOME="$work/cargo-home" cargo install --locked --root "$work/tools" \
		--version '=0.5.18' cargo-vendor-filterer
	export PATH="$work/tools/bin:$PATH"
fi
src=$(sed -n 's/^Source: //p' "$dsc")
version=$(sed -n 's/^Version: //p' "$dsc")
upstream=$(upstream_version "$version")
tree=$work/$src-$upstream
notices="$PWD/packages/$package.vendor-copyright"
inventory="$PWD/packages/$package.vendor-inventory"
# Applies Debian's patches: vendoring must see the Cargo.toml that is built.
dpkg-source -x "$dsc" "$tree"
# Upstream's Cargo.lock as released is the baseline the vendored crates are
# checked against, so a Debian patch to it cannot add a crate or change a
# checksum unnoticed.
dpkg-source --skip-patches -x "$dsc" "$work/upstream"
[[ -f $work/upstream/Cargo.lock ]] || die "$src $version ships no Cargo.lock; vendored mode pins upstream's locked crates"
[[ -f $tree/Cargo.lock ]] || die "$src $version: Debian's patches remove Cargo.lock; vendored mode pins upstream's locked crates"
[[ ! -e $tree/rust-vendor ]] || die "$src $version already has a rust-vendor directory"

# Vendor in a copy: cargo prunes Cargo.lock entries that Debian's patches made
# unused (e.g. Windows-only dependencies), and the tree must keep matching the
# orig tarball. Crates for other platforms become empty stubs.
cp -a "$tree" "$work/vendoring"
(
	cd "$work/vendoring"
	CARGO_HOME="$work/cargo-home" cargo vendor-filterer \
		--platform='*-unknown-linux-gnu' --platform='*-unknown-linux-gnueabihf' \
		--all-features "$work/rust-vendor"
)
python3 -I "$helper" lock-subset "$work/upstream/Cargo.lock" "$work/vendoring/Cargo.lock"
# Every crate whose code ships must be under a permissive licence.
python3 -I "$helper" licenses "$work/rust-vendor"

# cargo would refuse a crate whose rust-version is newer than rustc; checking
# here names the crate and the toolchains that would work.
read -r needed needed_by < <(python3 -I "$helper" msrv "$work/rust-vendor" "$tree/Cargo.toml")
have=$(rustc --version | cut -d' ' -f2)
if ! dpkg --compare-versions "$have" ge "$needed"; then
	available=$(apt-cache pkgnames rustc-1. | sort -V | paste -sd' ' -)
	[[ $series != trixie ]] ||
		die "$needed_by needs rustc >= $needed, but trixie-backports has $have"
	die "$needed_by needs rustc >= $needed, but the build would use $have. Set RUST_TOOLCHAIN in packages/$package.env to a versioned toolchain this series has: ${available:-none}"
fi
log "crates need rustc >= $needed ($needed_by); building with $have"

# Deterministic tarball, so a rebuild of the same crates gives the same bytes.
vendor_tar="${src}_${upstream}.orig-rust-vendor.tar.xz"
tar -C "$work" --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner --format=pax \
	--pax-option=exthdr.name=%d/PaxHeaders/%f,delete=atime,delete=ctime \
	-cf - rust-vendor | xz -6 -T1 -c >"$work/$vendor_tar"
if [[ $series != trixie && -n ${LP_USER:-} ]]; then
	[[ $LP_USER =~ $PACKAGE_NAME_RE ]] || die "LP_USER is invalid (repository variable, see README)"
	reuse_published_orig "$LP_USER" "$MANIFEST_PPA" "$work/$vendor_tar" "$work/rust-vendor"
elif [[ $series != trixie ]]; then
	log "LP_USER not set; not checking the $MANIFEST_PPA PPA for an earlier $vendor_tar"
fi
# Unpack the tarball that ships, not the directory it came from.
tar -C "$tree" -xJf "$work/$vendor_tar"
# Left in OUTDIR before the notice checks, which fail whenever the crates
# change: the review needs exactly these crates (README "Rust packages").
cp -- "$work/$vendor_tar" "$outdir/"
review="the crates to review are in $vendor_tar, which the build leaves with the source package"
[[ -s $notices && -s $inventory ]] ||
	die "$package: add the reviewed vendored copyright notices and inventory under packages/; $review"
python3 -I "$helper" add-copyright "$tree/rust-vendor" "$inventory" "$notices" "$tree/debian/copyright" ||
	die "$package: the vendored crates do not match the reviewed notices; $review"

[[ ! -e $tree/debian/rust-std-license.mk ]] || die "$src $version already has debian/rust-std-license.mk"
cp -- "$std_license_mk" "$tree/debian/"
if [[ $series == trixie ]]; then
	# Build in a copy using exactly the lockfile verified against upstream.
	python3 -I "$helper" rewrite-control-trixie "$tree/debian/control" "$tree/rust-vendor" "$needed"
	install -m 0755 "packages/$package/debian/trixie.rules" "$tree/debian/rules"
	python3 -I "$helper" add-std-license "$tree/debian/rules"
	install -m 0644 "$work/vendoring/Cargo.lock" "$tree/debian/Cargo.lock.vendored"
else
	(
		cd "$tree"
		vendored=$(CARGO_VENDOR_DIR=rust-vendor /usr/share/cargo/bin/dh-cargo-vendored-sources --output-expected)
		[[ -n $vendored ]] || die "no vendored crate has code; vendoring failed"
		# This repository's own packaging names no archive crates to drop.
		control_command=rewrite-control
		[[ $MANIFEST_SOURCE != crates-io ]] || control_command=rewrite-own-control
		python3 -I "$helper" "$control_command" debian/control "$toolchain" "$vendored" "$MANIFEST_RUST_VENDOR_BUILD_DEPENDS"
		python3 -I "$helper" rewrite-rules debian/rules "$toolchain"
	)
fi

# Same version as Debian's: backportpackage adds the backport's changelog
# entry. The orig tarballs sit next to the tree, as dpkg-source expects.
mapfile -t origs < <(awk '/^Files:/ { f = 1; next } /^[^ ]/ { f = 0 } f { print $3 }' "$dsc" | grep -F '.orig')
((${#origs[@]})) || die "$(basename "$dsc") lists no orig tarball"
for f in "${origs[@]}"; do cp -- "$(dirname "$dsc")/$f" "$work/"; done
(cd "$work" && dpkg-source -b "$(basename "$tree")")
new_dsc="$work/$(basename "$dsc")"
[[ -f $new_dsc ]] || die "dpkg-source did not produce $(basename "$dsc")"
awk '/^Files:/ { f = 1; next } /^[^ ]/ { f = 0 } f { print $3 }' "$new_dsc" |
	while read -r f; do cp -- "$work/$f" "$outdir/"; done
cp -- "$new_dsc" "$outdir/"
log "vendored source package: $(awk '/^Files:/ { f = 1; next } /^[^ ]/ { f = 0 } f { print $3 " (" $2 " bytes)" }' "$new_dsc" | paste -sd, -)"
