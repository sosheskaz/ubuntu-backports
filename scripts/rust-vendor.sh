#!/usr/bin/env bash
# Turn a Debian Rust source package into one that builds from vendored crates
# (manifests with RUST_VENDOR=1; see README "Rust packages").
#
# Usage: rust-vendor.sh PACKAGE DSC OUTDIR
#
# Runs as root in the ubuntu:<series> build container, after build-source.sh
# has fetched and verified DSC. Writes a source package with DSC's file name
# and version to OUTDIR: Debian's orig tarball, an orig-rust-vendor component
# with the crates pinned by upstream's Cargo.lock (only those for Linux have
# code), and Debian's packaging changed to build from them (with RUST_TOOLCHAIN's
# rustc, if set).
#
# Environment: LP_USER and PPA_NAME, if set, let it reuse a vendor tarball the
# PPA already has for this upstream version (see reuse_published_orig).
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
. "$(dirname "$0")/lib/common.sh"

usage='usage: rust-vendor.sh PACKAGE DSC OUTDIR'
package=${1:?$usage}
dsc=$(abs_dir "$(dirname "${2:?$usage}")")/$(basename "$2")
outdir=$(abs_dir "${3:?$usage}" --create)
cd "$(dirname "$0")/.."
helper="$PWD/scripts/lib/rust_vendor.py"

manifest_load "packages/$package.env"
((MANIFEST_RUST_VENDOR)) || die "$package does not set RUST_VENDOR=1"
toolchain=$MANIFEST_RUST_TOOLCHAIN

# Tools for vendoring; the build itself gets its own via the rewritten
# Build-Depends. dh-cargo-tools: dh-cargo-vendored-sources.
tools=(cargo-vendor-filterer dh-cargo-tools xz-utils)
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
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${tools[@]}"
log "vendoring with $(cargo --version) and $(rustc --version)"

work=$(mktemp -d)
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
	die "$needed_by needs rustc >= $needed, but the build would use $have. Set RUST_TOOLCHAIN in packages/$package.env to a versioned toolchain this series has: ${available:-none}"
fi
log "crates need rustc >= $needed ($needed_by); building with $have"

# Deterministic tarball, so a rebuild of the same crates gives the same bytes.
vendor_tar="${src}_${upstream}.orig-rust-vendor.tar.xz"
tar -C "$work" --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner --format=pax \
	--pax-option=exthdr.name=%d/PaxHeaders/%f,delete=atime,delete=ctime \
	-cf - rust-vendor | xz -6 -T1 -c >"$work/$vendor_tar"
if [[ -n ${LP_USER:-}${PPA_NAME:-} ]]; then
	[[ ${LP_USER:-} =~ $PACKAGE_NAME_RE && ${PPA_NAME:-} =~ $PACKAGE_NAME_RE ]] ||
		die "LP_USER and PPA_NAME must both be set and valid (repository variables, see README)"
	reuse_published_orig "$LP_USER" "$PPA_NAME" "$work/$vendor_tar" "$work/rust-vendor"
else
	log "LP_USER/PPA_NAME not set; not checking the PPA for an earlier $vendor_tar"
fi
# Unpack the tarball that ships, not the directory it came from.
tar -C "$tree" -xJf "$work/$vendor_tar"
[[ -s $notices && -s $inventory ]] || die "$package: add the reviewed vendored copyright notices and inventory under packages/"
python3 -I "$helper" add-copyright "$tree/rust-vendor" "$inventory" "$notices" "$tree/debian/copyright"

(
	cd "$tree"
	vendored=$(CARGO_VENDOR_DIR=rust-vendor /usr/share/cargo/bin/dh-cargo-vendored-sources --output-expected)
	[[ -n $vendored ]] || die "no vendored crate has code; vendoring failed"
	python3 -I "$helper" rewrite-control debian/control "$toolchain" "$vendored"
	python3 -I "$helper" rewrite-rules debian/rules "$toolchain"
)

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
