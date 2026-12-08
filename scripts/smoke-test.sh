#!/usr/bin/env bash
# Install built binaries and check them.
#
# Usage: smoke-test.sh PACKAGE DEBS_DIR
#
# Default check: every .deb installs and dpkg reports it installed at the
# backport version. If packages/PACKAGE.smoke.sh exists, it runs afterwards
# with PACKAGE, DEBIAN_VERSION, UPSTREAM_VERSION and BACKPORT_VERSION set.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
. "$(dirname "$0")/lib/common.sh"

package=${1:?usage: smoke-test.sh PACKAGE DEBS_DIR}
debsdir=$(abs_dir "${2:?usage: smoke-test.sh PACKAGE DEBS_DIR}")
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

hook="packages/$package.smoke.sh"
if [[ -f $hook ]]; then
	log "running $hook"
	PACKAGE=$package \
		DEBIAN_VERSION=$MANIFEST_DEBIAN_VERSION \
		UPSTREAM_VERSION=$(upstream_version "$MANIFEST_DEBIAN_VERSION") \
		BACKPORT_VERSION=$backport \
		"$hook"
fi
