#!/usr/bin/env bash
# Build an unsigned Ubuntu source package backported from Debian.
#
# Usage: build-source.sh PACKAGE SERIES OUTDIR [REPORTDIR]
#
# Runs as root inside a disposable ubuntu:SERIES container prepared with
# `setup-builder.sh build`. Writes the backport's .dsc, tarballs, .buildinfo
# and _source.changes to OUTDIR. For a vendored Rust package (RUST_VENDOR=1)
# it first vendors the crates (scripts/rust-vendor.sh) and writes the
# resolved Cargo.lock to REPORTDIR, for the advisory scan.
#
# Environment: DEBFULLNAME/DEBEMAIL name the changelog entry's author
# (defaults to a CI placeholder unless REQUIRE_IDENTITY=1). LP_USER and
# PPA_NAME are passed on to rust-vendor.sh.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
. "$(dirname "$0")/lib/common.sh"

usage='usage: build-source.sh PACKAGE SERIES OUTDIR [REPORTDIR]'
package=${1:?$usage}
series=${2:?$usage}
outdir=$(abs_dir "${3:?$usage}" --create)
reportdir=${4:+$(abs_dir "$4" --create)}
cd "$(dirname "$0")/.."
repo_root=$PWD

manifest_load "packages/$package.env"
manifest_targets "$series"
# shellcheck source=/dev/null
. /etc/os-release
[[ ${VERSION_CODENAME:-} == "$series" ]] ||
	die "running on '${VERSION_CODENAME:-unknown}'; build $series packages in an ubuntu:$series container"

if [[ ${REQUIRE_IDENTITY:-0} == 1 ]]; then
	[[ -n ${DEBFULLNAME:-} && -n ${DEBEMAIL:-} ]] ||
		die "DEBFULLNAME and DEBEMAIL repository variables must be set for uploads (see README)"
fi
export DEBFULLNAME=${DEBFULLNAME:-ubuntu-backports CI}
export DEBEMAIL=${DEBEMAIL:-ci@ubuntu-backports.invalid}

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

# A vendored Rust package is backported from a rewritten source package with
# the same name and version, so it gets a work directory of its own. The
# changelog entry says it is not a no-change backport.
bpwork=$work
message=No-change
if ((MANIFEST_RUST_VENDOR)); then
	bpwork=$work/vendored
	"$repo_root/scripts/rust-vendor.sh" "$package" "$dsc" "$bpwork" "${reportdir:-$(mktemp -d)}"
	dsc=$bpwork/$(basename "$dsc")
	message=Vendored-crate
fi

# debuild -S checks build dependencies, so they must be installable here; this
# is also the first sign of whether the package can build on $series at all.
DEBIAN_FRONTEND=noninteractive apt-get build-dep -y "$dsc"

# --release-pocket targets "$series" rather than "$series-backports" (PPAs
# accept only the release pocket); --suffix keeps PR and upload builds
# identical (see PPA_SUFFIX). stdin is closed so an unexpected prompt fails
# instead of hanging. The changelog entry reads "$message backport to $series."
backportpackage --dont-sign --release-pocket --suffix "$PPA_SUFFIX" --message "$message" \
	--destination "$series" --workdir "$bpwork" "$dsc" </dev/null

changes="$bpwork/${src}_$(version_without_epoch "$expected")_source.changes"
[[ -f $changes ]] ||
	die "backportpackage did not produce $(basename "$changes"); has its version scheme changed? Files: $(ls "$bpwork")"

# The backport must sort above every version the Ubuntu archive offers for
# the same binaries, or apt would never pick it.
mapfile -t binaries < <(python3 -c '
import sys
from debian.deb822 import Dsc
with open(sys.argv[1]) as f:
    print("\n".join(b.strip() for b in Dsc(f)["Binary"].split(",") if b.strip()))
' "$dsc")
for bin in "${binaries[@]}"; do
	while read -r archive_version; do
		[[ -n $archive_version ]] || continue
		dpkg --compare-versions "$expected" gt "$archive_version" ||
			die "$expected does not sort above $bin $archive_version in the $series archive"
		log "$bin: $expected > archive $archive_version"
	done < <(apt-cache show "$bin" 2>/dev/null | sed -n 's/^Version: //p')
done

awk '/^Files:/ { in_files = 1; next } /^[^ ]/ { in_files = 0 } in_files { print $5 }' "$changes" |
	while read -r f; do cp -- "$bpwork/$f" "$outdir/"; done
cp -- "$changes" "$outdir/"
log "source package for $expected:"
ls -l "$outdir" >&2
gh_output version "$expected"
gh_output changes "$(basename "$changes")"
