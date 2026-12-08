#!/usr/bin/env bash
# Install built binaries and check them.
#
# Usage: smoke-test.sh PACKAGE DEBS_DIR [REPORTDIR]
#
# Default check: every .deb installs and dpkg reports it installed at the
# backport version. Vendored Rust packages (RUST_VENDOR=1) must also embed
# their crate list in every executable and ship the Cargo.lock they were built
# from, and RUST_TOOLCHAIN must be the rustc that built them; each shipped
# Cargo.lock is copied to REPORTDIR/PACKAGE/<binary package>/Cargo.lock for
# scan-advisories.sh. If packages/PACKAGE.smoke.sh exists, it runs afterwards
# with PACKAGE, DEBIAN_VERSION, UPSTREAM_VERSION and BACKPORT_VERSION set.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
. "$(dirname "$0")/lib/common.sh"

usage='usage: smoke-test.sh PACKAGE DEBS_DIR [REPORTDIR]'
package=${1:?$usage}
debsdir=$(abs_dir "${2:?$usage}")
reportdir=${3:+$(abs_dir "$3" --create)}
cd "$(dirname "$0")/.."
manifest_load "packages/$package.env"

debs=("$debsdir"/*.deb)
[[ -f ${debs[0]} ]] || die "no .deb files in $debsdir"

backport=''
for deb in "${debs[@]}"; do
	v=$(dpkg-deb --field "$deb" Version)
	[[ $v == "$MANIFEST_DEBIAN_VERSION~bpo"* ]] || die "$(basename "$deb") has version $v, not a backport of $MANIFEST_DEBIAN_VERSION"
	[[ -z $backport || $backport == "$v" ]] || die "built packages disagree on version ($backport vs $v)"
	backport=$v
done

DEBIAN_FRONTEND=noninteractive apt-get install -y "${debs[@]}"
for deb in "${debs[@]}"; do
	name=$(dpkg-deb --field "$deb" Package)
	status=$(dpkg-query --show --showformat='${db:Status-Abbrev}${Version}' "$name")
	[[ $status == "ii $backport" ]] || die "$name: dpkg reports '$status', expected 'ii $backport'"
	log "$name $backport installed"
done

# What vendored mode promises the people installing these packages.
if ((MANIFEST_RUST_VENDOR)); then
	executables=0 lockfiles=0 toolchain_recorded=0
	for deb in "${debs[@]}"; do
		name=$(dpkg-deb --field "$deb" Package)
		while read -r f; do
			[[ -f $f && -x $f && ! -L $f ]] || continue
			readelf --file-header -- "$f" >/dev/null 2>&1 || continue # not ELF
			# cargo-auditable's crate list; unlike .comment it survives dh_strip.
			[[ $(readelf --section-headers --wide -- "$f") == *' .dep-v0 '* ]] ||
				die "$f ($name) has no .dep-v0 section: cargo-auditable did not embed its crate list"
			log "$f: crate list embedded (cargo-auditable)"
			executables=$((executables + 1))
		done < <(dpkg -L "$name")
		# dh-cargo installs the lockfile of a vendored build; dh_compress may gzip
		# it. Read the .deb, not the filesystem: Ubuntu's container images can
		# tell dpkg to skip /usr/share/doc when installing.
		contents=$(mktemp -d)
		dpkg-deb --extract "$deb" "$contents"
		for f in "usr/share/doc/$name/Cargo.lock" "usr/share/doc/$name/Cargo.lock.gz"; do
			if [[ -f $contents/$f ]]; then
				lockfiles=$((lockfiles + 1))
				log "$(basename "$deb") ships /$f$([[ -e /$f ]] || echo ' (dpkg skipped it when installing here)')"
				# What ships, not the vendoring step's copy, is what gets scanned.
				if [[ -n $reportdir ]]; then
					mkdir -p "$reportdir/$package/$name"
					zcat -f -- "$contents/$f" >"$reportdir/$package/$name/Cargo.lock"
				fi
			fi
		done
		# dh-cargo-built-using records the rustc it found on PATH.
		if [[ -n $MANIFEST_RUST_TOOLCHAIN && $(dpkg-deb --field "$deb" Static-Built-Using) == *"rustc-$MANIFEST_RUST_TOOLCHAIN (="* ]]; then
			toolchain_recorded=1
		fi
	done
	((executables)) || die "no package installed an ELF executable to check"
	if ((!lockfiles)); then
		[[ ! -e /etc/dpkg/dpkg.cfg.d/excludes ]] || log "(this container's dpkg path excludes: $(grep -h '^path-' /etc/dpkg/dpkg.cfg.d/excludes | paste -sd' ' -))"
		die "no package ships /usr/share/doc/<package>/Cargo.lock"
	fi
	[[ -z $MANIFEST_RUST_TOOLCHAIN ]] || ((toolchain_recorded)) ||
		die "no package records rustc-$MANIFEST_RUST_TOOLCHAIN in Static-Built-Using; the build used another rustc"
fi

hook="packages/$package.smoke.sh"
if [[ -f $hook ]]; then
	log "running $hook"
	PACKAGE=$package \
		DEBIAN_VERSION=$MANIFEST_DEBIAN_VERSION \
		UPSTREAM_VERSION=$(upstream_version "$MANIFEST_DEBIAN_VERSION") \
		BACKPORT_VERSION=$backport \
		"$hook"
fi
