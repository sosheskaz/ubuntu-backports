#!/usr/bin/env bash
# Install built binaries and check them.
#
# Usage: smoke-test.sh PACKAGE DEBS_DIR
#
# Default check: every .deb has this series' package version, installs, and
# dpkg reports it installed at that version. If packages/PACKAGE.smoke.sh
# exists, it runs afterwards with PACKAGE, UPSTREAM_VERSION (the upstream
# release's own version string) and PACKAGE_VERSION set, and for
# SOURCE=debian-backport also DEBIAN_VERSION and BACKPORT_VERSION.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
. "$(dirname "$0")/lib/common.sh"

package=${1:?usage: smoke-test.sh PACKAGE DEBS_DIR}
debsdir=$(abs_dir "${2:?usage: smoke-test.sh PACKAGE DEBS_DIR}")
cd "$(dirname "$0")/.."
manifest_load "packages/$package.env"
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

hook="packages/$package.smoke.sh"
if [[ -f $hook ]]; then
	log "running $hook"
	hook_env=(PACKAGE="$package" PACKAGE_VERSION="$version"
		UPSTREAM_VERSION="${MANIFEST_RELEASE_VERSION:-$MANIFEST_UPSTREAM_VERSION}")
	if [[ $MANIFEST_SOURCE == debian-backport ]]; then
		hook_env+=(DEBIAN_VERSION="$MANIFEST_DEBIAN_VERSION" BACKPORT_VERSION="$version")
	fi
	env "${hook_env[@]}" "$hook"
fi
