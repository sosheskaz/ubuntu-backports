#!/usr/bin/env bash
# Report whether PACKAGE's backport for SERIES is in the PPA.
#
# Usage: ppa-published.sh PACKAGE SERIES [--wait SECONDS]
# Environment: LP_USER, PPA_NAME.
#
# Prints and records (as step outputs) version=<backport version> and
# published=true|false. Without --wait it exits non-zero only on errors.
#
# --wait polls until the version appears and fails if it has not within
# SECONDS. dput only transfers files; Launchpad accepts or rejects the upload
# later (an unknown signer is dropped without notice), so this is how the
# upload job learns whether the upload actually landed.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=scripts/lib/common.sh
. scripts/lib/common.sh

usage='usage: ppa-published.sh PACKAGE SERIES [--wait SECONDS]'
package=${1:?$usage}
series=${2:?$usage}
wait_seconds=0
if (($# > 2)); then
	[[ $3 == --wait && ${4:-} =~ ^[0-9]+$ ]] || die "$usage"
	wait_seconds=$4
fi
[[ ${LP_USER:-} =~ $PACKAGE_NAME_RE ]] || die "LP_USER is unset or invalid (repository variable, see README)"
[[ ${PPA_NAME:-} =~ $PACKAGE_NAME_RE ]] || die "PPA_NAME is unset or invalid (repository variable, see README)"

manifest_load "packages/$package.env"
manifest_targets "$series"
version=$(backport_version "$MANIFEST_DEBIAN_VERSION" "$(series_version "$series")")

deadline=$((SECONDS + wait_seconds))
interval=${PPA_POLL_INTERVAL:-30}
while :; do
	published=$(ppa_has_source "$LP_USER" "$PPA_NAME" "$MANIFEST_SOURCE_PACKAGE" "$version" "$series")
	if [[ $published == true ]] || ((SECONDS >= deadline)); then break; fi
	log "$MANIFEST_SOURCE_PACKAGE $version not in ppa:$LP_USER/$PPA_NAME ($series) yet; checking again in ${interval}s"
	sleep "$interval"
done

printf 'version=%s\npublished=%s\n' "$version" "$published"
gh_output version "$version"
gh_output published "$published"
if ((wait_seconds > 0)) && [[ $published != true ]]; then
	die "Launchpad did not accept $MANIFEST_SOURCE_PACKAGE $version for $series within ${wait_seconds}s. Check the rejection email and https://launchpad.net/~$LP_USER/+archive/ubuntu/$PPA_NAME/+packages"
fi
