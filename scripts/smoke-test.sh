#!/usr/bin/env bash
# Install built binaries and check them.
#
# Usage: smoke-test.sh PACKAGE DEBS_DIR
#
# Default check: every .deb has this series' package version, installs, and
# dpkg reports it installed at that version. Vendored Rust packages
# (RUST_VENDOR=1) must also embed their crate list in every executable and
# ship the Cargo.lock they were built from and the Rust standard library's
# license. The recorded compiler must match the Trixie build's rustc or the
# manifest's versioned Ubuntu toolchain. Go packages (SOURCE=go-release or go-upstream) must ship
# the Go runtime's license. If packages/PACKAGE.smoke.sh exists, it runs
# afterwards with PACKAGE, UPSTREAM_VERSION (the upstream release's own
# version string) and PACKAGE_VERSION set, and for SOURCE=debian-backport
# also DEBIAN_VERSION and BACKPORT_VERSION.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
. "$(dirname "$0")/lib/common.sh"

usage='usage: smoke-test.sh PACKAGE DEBS_DIR'
package=${1:?$usage}
debsdir=$(abs_dir "${2:?$usage}")
cd "$(dirname "$0")/.."
manifest_load "packages/$package.env"
# shellcheck source=/dev/null
series=$(. /etc/os-release && printf '%s' "${VERSION_CODENAME:-}")
manifest_targets "$series"
require_series_container "$series"
# shellcheck source=/dev/null
series_ver=$(. /etc/os-release && printf '%s' "${VERSION_ID:-}")
version=$(manifest_version "$series_ver")

debs=("$debsdir"/*.deb)
[[ -f ${debs[0]} ]] || die "no .deb files in $debsdir"

for deb in "${debs[@]}"; do
	v=$(dpkg-deb --field "$deb" Version)
	[[ $v == "$version" ]] || die "$(basename "$deb") has version $v, expected $version"
done

DEBIAN_FRONTEND=noninteractive apt-get install -y "${debs[@]}"
for deb in "${debs[@]}"; do
	name=$(dpkg-deb --field "$deb" Package)
	status=$(dpkg-query --show --showformat='${db:Status-Abbrev}${Version}' "$name")
	[[ $status == "ii $version" ]] || die "$name: dpkg reports '$status', expected 'ii $version'"
	log "$name $version installed"
done

# What vendored mode promises the people installing these packages.
if ((MANIFEST_RUST_VENDOR)); then
	executables=0 lockfiles=0 toolchain_recorded=0 notices_shipped=0
	rust_source=''
	if [[ $series == trixie ]]; then
		rust_source=$(dpkg-query -W -f='${source:Package} (= ${source:Version})' rustc)
	elif [[ -n $MANIFEST_RUST_TOOLCHAIN ]]; then
		rust_source="rustc-$MANIFEST_RUST_TOOLCHAIN (="
	fi
	notices="packages/$package.vendor-copyright"
	notice_bytes=$(wc -c <"$notices")
	for deb in "${debs[@]}"; do
		name=$(dpkg-deb --field "$deb" Package)
		deb_executables=0
		while read -r f; do
			[[ -f $f && -x $f && ! -L $f ]] || continue
			readelf --file-header -- "$f" >/dev/null 2>&1 || continue # not ELF
			# cargo-auditable's crate list; unlike .comment it survives dh_strip.
			[[ $(readelf --section-headers --wide -- "$f") == *' .dep-v0 '* ]] ||
				die "$f ($name) has no .dep-v0 section: cargo-auditable did not embed its crate list"
			log "$f: crate list embedded (cargo-auditable)"
			executables=$((executables + 1)) deb_executables=$((deb_executables + 1))
		done < <(dpkg -L "$name")
		# dh-cargo installs the lockfile of a vendored build; dh_compress may gzip
		# it. Read the .deb, not the filesystem: Ubuntu's container images can
		# tell dpkg to skip /usr/share/doc when installing.
		contents=$(mktemp -d)
		dpkg-deb --extract "$deb" "$contents"
		copyright="$contents/usr/share/doc/$name/copyright"
		if [[ -f $copyright ]] && tail -c "$((notice_bytes))" "$copyright" | cmp -s "$notices" -; then
			notices_shipped=1
		fi
		# Rust links its standard library into each executable; its MIT terms
		# ask copies to carry its notices (packaging/rust/rust-std-license.mk).
		if ((deb_executables)); then
			f=usr/share/doc/$name/rust/copyright
			[[ -f $contents/$f ]] || die "$(basename "$deb") does not ship /$f, the Rust standard library's license"
			if ! grep -q 'The Rust Project Developers' "$contents/$f" ||
				! grep -q 'Permission is hereby granted' "$contents/$f"; then
				die "/$f in $(basename "$deb") lacks the Rust standard library's notice or MIT terms"
			fi
			log "$(basename "$deb") ships the Rust standard library's license at /$f"
		fi
		for f in "usr/share/doc/$name/Cargo.lock" "usr/share/doc/$name/Cargo.lock.gz"; do
			if [[ -f $contents/$f ]]; then
				lockfiles=$((lockfiles + 1))
				log "$(basename "$deb") ships /$f$([[ -e /$f ]] || echo ' (dpkg skipped it when installing here)')"
			fi
		done
		# The Rust build records the compiler statically linked into the binary.
		if [[ -n $rust_source && $(dpkg-deb --field "$deb" Static-Built-Using) == *"$rust_source"* ]]; then
			toolchain_recorded=1
		fi
	done
	((executables)) || die "no package installed an ELF executable to check"
	((notices_shipped)) || die "no package ships the vendored copyright notices in /usr/share/doc/<package>/copyright"
	if ((!lockfiles)); then
		[[ ! -e /etc/dpkg/dpkg.cfg.d/excludes ]] || log "(this container's dpkg path excludes: $(grep -h '^path-' /etc/dpkg/dpkg.cfg.d/excludes | paste -sd' ' -))"
		die "no package ships /usr/share/doc/<package>/Cargo.lock"
	fi
	[[ -z $rust_source ]] || ((toolchain_recorded)) ||
		die "no package records $rust_source in Static-Built-Using"
fi

# A Go package's binary links the Go runtime statically, and Go's license asks
# binary redistributions to carry its notice and terms. Read the .deb, as
# above: the container may skip /usr/share/doc when installing.
if [[ $MANIFEST_SOURCE == go-release || $MANIFEST_SOURCE == go-upstream ]]; then
	for deb in "${debs[@]}"; do
		# The DBGSYM companion carries debug data, while the binary is in
		# the main package. Both already passed the install check above.
		[[ $(dpkg-deb --field "$deb" Auto-Built-Package) != debug-symbols ]] || continue
		name=$(dpkg-deb --field "$deb" Package)
		contents=$(mktemp -d)
		dpkg-deb --extract "$deb" "$contents"
		f=usr/share/doc/$name/go/copyright
		[[ -f $contents/$f ]] || die "$(basename "$deb") does not ship /$f, the Go runtime's license"
		if ! grep -q 'Copyright.*The Go Authors' "$contents/$f" ||
			! grep -q 'Redistribution and use in source and binary forms' "$contents/$f"; then
			die "/$f in $(basename "$deb") lacks the Go license's notice or terms"
		fi
		log "$(basename "$deb") ships the Go runtime's license at /$f"
	done
fi

hook="packages/$package.smoke.sh"
if [[ -f $hook ]]; then
	log "running $hook"
	hook_env=(PACKAGE="$package" PACKAGE_VERSION="$version"
		UPSTREAM_VERSION="${MANIFEST_RELEASE_VERSION:-$MANIFEST_UPSTREAM_VERSION}")
	if [[ $MANIFEST_SOURCE == debian-backport ]]; then
		hook_env+=(DEBIAN_VERSION="$MANIFEST_DEBIAN_VERSION" BACKPORT_VERSION="$version")
	fi
	if [[ $MANIFEST_SOURCE == go-upstream ]]; then
		hook_env+=(GO_TOOLCHAIN="$MANIFEST_GO_TOOLCHAIN")
	fi
	env "${hook_env[@]}" "$hook"
fi
