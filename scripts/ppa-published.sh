#!/usr/bin/env bash
# Report whether PACKAGE's backport for SERIES is in the PPA.
#
# Usage: ppa-published.sh PACKAGE SERIES [--wait SECONDS]
# Environment: LP_USER, PPA_NAME; PPA_POLL_INTERVAL (seconds, default 30).
#
# Prints and records (as step outputs) version=<backport version> and
# published=true|false, but only once Launchpad has given a definite answer.
# A failed or malformed lookup is never reported as an answer: the script
# exits non-zero instead.
#
# --wait polls until the version appears and fails if it has not within
# SECONDS. dput only transfers files; Launchpad accepts or rejects the upload
# later (an unknown signer is dropped without notice), so this is how the
# upload job learns whether the upload actually landed. Transient Launchpad
# API failures are retried until the same deadline, so a brief outage cannot
# end the wait (and free the upload slot) before Launchpad has answered.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=scripts/lib/common.sh
. scripts/lib/common.sh

usage='usage: ppa-published.sh PACKAGE SERIES [--wait SECONDS]'
package=${1:?$usage}
series=${2:?$usage}
wait_seconds=0
if (($# > 2)); then
	[[ $3 == --wait && ${4:-} =~ ^[0-9]+$ && $# -eq 4 ]] || die "$usage"
	wait_seconds=$4
fi
interval=${PPA_POLL_INTERVAL:-30}
[[ $interval =~ ^[1-9][0-9]*$ ]] || die "PPA_POLL_INTERVAL must be a positive number of seconds"
[[ ${LP_USER:-} =~ $PACKAGE_NAME_RE ]] || die "LP_USER is unset or invalid (repository variable, see README)"
[[ ${PPA_NAME:-} =~ $PACKAGE_NAME_RE ]] || die "PPA_NAME is unset or invalid (repository variable, see README)"

manifest_load "packages/$package.env"
manifest_targets "$series"

# One lookup attempt. Sets version and published, or returns the failure
# status: LP_TRANSIENT to retry, anything else to give up.
version=''
published=''
check() {
	local series_ver rc=0
	if [[ -z $version ]]; then
		series_ver=$(series_version "$series") || return $?
		version=$(backport_version "$MANIFEST_DEBIAN_VERSION" "$series_ver") || return $?
	fi
	published=$(ppa_has_source "$LP_USER" "$PPA_NAME" "$MANIFEST_SOURCE_PACKAGE" "$version" "$series") || rc=$?
	return "$rc"
}

deadline=$((SECONDS + wait_seconds))
while :; do
	rc=0
	check || rc=$?
	case $rc in
	0) [[ $published == true ]] && break ;;
	"$LP_TRANSIENT") published='' ;;
	*) exit "$rc" ;; # check already said why
	esac
	remaining=$((deadline - SECONDS))
	((remaining > 0)) || break
	if [[ -n $published ]]; then
		log "$MANIFEST_SOURCE_PACKAGE $version not in ppa:$LP_USER/$PPA_NAME ($series) yet"
	fi
	log "checking again in $((interval < remaining ? interval : remaining))s"
	sleep "$((interval < remaining ? interval : remaining))"
done

if [[ -z $published ]]; then
	die "could not get an answer from the Launchpad API${version:+ for $MANIFEST_SOURCE_PACKAGE $version}"
fi
printf 'version=%s\npublished=%s\n' "$version" "$published"
gh_output version "$version"
gh_output published "$published"
if ((wait_seconds > 0)) && [[ $published != true ]]; then
	die "Launchpad did not accept $MANIFEST_SOURCE_PACKAGE $version for $series within ${wait_seconds}s. Check the rejection email and https://launchpad.net/~$LP_USER/+archive/ubuntu/$PPA_NAME/+packages"
fi
