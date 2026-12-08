#!/usr/bin/env bash
# Report whether PACKAGE's backport for SERIES is already in the PPA.
#
# Usage: ppa-published.sh PACKAGE SERIES
# Environment: LP_USER, PPA_NAME.
# Prints and records (as step outputs) version=<backport version> and
# published=true|false. Exits non-zero only on errors.
#
# Any status counts: Launchpad never accepts a version twice, even after
# deletion, so Pending, Superseded and Deleted versions are "published" too.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=scripts/lib/common.sh
. scripts/lib/common.sh

package=${1:?usage: ppa-published.sh PACKAGE SERIES}
series=${2:?usage: ppa-published.sh PACKAGE SERIES}
[[ ${LP_USER:-} =~ $PACKAGE_NAME_RE ]] || die "LP_USER is unset or invalid (repository variable, see README)"
[[ ${PPA_NAME:-} =~ $PACKAGE_NAME_RE ]] || die "PPA_NAME is unset or invalid (repository variable, see README)"

manifest_load "packages/$package.env"
manifest_targets "$series"
version=$(backport_version "$MANIFEST_DEBIAN_VERSION" "$(series_version "$series")")

body=$(mktemp)
http_status=$(curl --silent --show-error --output "$body" --write-out '%{http_code}' --get \
	"https://api.launchpad.net/devel/~$LP_USER/+archive/ubuntu/$PPA_NAME" \
	--data-urlencode ws.op=getPublishedSources \
	--data-urlencode "source_name=$MANIFEST_SOURCE_PACKAGE" \
	--data-urlencode exact_match=true \
	--data-urlencode "version=$version")
case $http_status in
200) ;;
404) die "PPA ppa:$LP_USER/$PPA_NAME does not exist yet (README: Launchpad setup)" ;;
*) die "Launchpad API returned HTTP $http_status" ;;
esac

if (($(jq '.entries | length' "$body") > 0)); then published=true; else published=false; fi
printf 'version=%s\npublished=%s\n' "$version" "$published"
gh_output version "$version"
gh_output published "$published"
