#!/usr/bin/env bash
# Check an exact PPA release for one architecture. --install also exercises
# the public APT repository in a disposable Ubuntu container.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=scripts/lib/common.sh
. scripts/lib/common.sh

usage='usage: ppa-release.sh PACKAGE SERIES ARCH [--install]'
package=${1:?$usage}
series=${2:?$usage}
arch=${3:?$usage}
mode=${4:-}
[[ $# -le 4 && ( -z $mode || $mode == --install ) ]] || die "$usage"
[[ $arch == amd64 || $arch == arm64 ]] || die "$usage"
[[ $package =~ $PACKAGE_NAME_RE ]] || die "invalid package name '$package'"
[[ ${LP_USER:-} =~ $PACKAGE_NAME_RE ]] || die 'LP_USER must name the Launchpad PPA owner'
manifest_load "packages/$package.env"
manifest_targets "$series"
[[ $MANIFEST_SOURCE == debian-backport && $MANIFEST_PPA == backports ]] ||
	die "$package is not a Debian backport in ppa:$LP_USER/backports"
ppa=$MANIFEST_PPA

# Reuse the upload's exact-version calculation. Suppress its step outputs:
# historical source acceptance and binary availability are separate results.
lookup=$(env -u GITHUB_OUTPUT scripts/ppa-published.sh "$package" "$series")
version=$(sed -n 's/^version=//p' <<<"$lookup")
[[ $version =~ $DEBIAN_VERSION_RE ]] || die "upload lookup returned an invalid version"
archive="$LP_API/~$LP_USER/+archive/ubuntu/$ppa"
page="https://launchpad.net/~$LP_USER/+archive/ubuntu/$ppa/+packages"
target="$MANIFEST_DEP_NAME $version / $series / $arch"
gh_output version "$version"

report() {
	printf '%s: %s (%s)\n' "$target" "$2" "$page"
	if [[ -n ${GITHUB_STEP_SUMMARY:-} ]]; then
		printf '%s: %s (%s)\n' "$target" "$2" "$page" >>"$GITHUB_STEP_SUMMARY"
	fi
	gh_output release_status "$1"
}

pending() {
	# A new version can spend hours in the build queue or publisher. Keep
	# the evidence visible without holding a runner or retrying an upload.
	if (($(date +%s) - started >= 48 * 60 * 60)); then
		die "$target: publication overdue ($1). See $page"
	fi
	report pending "pending ($1)"
	exit 0
}

if [[ $lookup == *$'\npublished=false' ]]; then
	started=$(git log -1 --format=%ct -- "packages/$package.env")
	[[ $started =~ ^[0-9]+$ ]] || die "$target: missing manifest history"
	pending 'no accepted source yet'
fi
[[ $lookup == *$'\npublished=true' ]] || die 'upload lookup did not return an acceptance state'

source_json=$(lp_get "$archive" --data-urlencode ws.op=getPublishedSources \
	--data-urlencode "source_name=$MANIFEST_SOURCE_PACKAGE" --data-urlencode exact_match=true \
	--data-urlencode "version=$version" --data-urlencode "distro_series=$LP_API/ubuntu/$series") ||
	die "$target: Launchpad source lookup failed. See $page"
record=$(jq -ce --arg s "$MANIFEST_SOURCE_PACKAGE" --arg v "$version" --arg d "$LP_API/ubuntu/$series" '
	if (.entries | type) != "array" or .next_collection_link != null then error("invalid collection") else
	[.entries[] | select(.source_package_name == $s and .source_package_version == $v and .distro_series_link == $d)]
	| if length != 1 then error("expected one exact source record") else .[0] end
	| select(all(.self_link, .status, .date_created; type == "string")) end' <<<"$source_json") ||
	die "$target: unexpected Launchpad response for the source. See $page"
source_link=$(jq -r '.self_link' <<<"$record")
[[ ${source_link##*/} =~ ^[0-9]+$ && $source_link == "$archive/+sourcepub/${source_link##*/}" ]] ||
	die "$target: invalid Launchpad source URL"
source_state=$(jq -r '.status' <<<"$record")
case $source_state in
Pending | Published) ;;
Superseded | Deleted | Obsolete) die "$target: Launchpad source is $source_state. See $page" ;;
*) die "$target: unknown Launchpad source state. See $page" ;;
esac
started=$(jq -er '.date_created | sub("\\.[0-9]+"; "") | sub("\\+00:00$"; "Z") | fromdateiso8601' <<<"$record") ||
	die "$target: invalid Launchpad acceptance time"

builds=$(lp_get "$source_link" --data-urlencode ws.op=getBuilds) || die "$target: Launchpad build lookup failed. See $page"
build_state=$(jq -er --arg arch "$arch" '
	if (.entries | type) != "array" or .next_collection_link != null or
		any(.entries[]; any(.arch_tag, .buildstate; type != "string")) then error("invalid builds")
	else [.entries[] | select(.arch_tag == $arch)] |
		if length == 0 then "No build yet" elif length == 1 then .[0].buildstate else error("ambiguous build") end
	end' <<<"$builds") || die "$target: unexpected Launchpad response for builds. See $page"
case $build_state in
'Successfully built') ;;
'No build yet' | 'Needs building' | 'Currently building' | 'Gathering build output' | 'Uploading build' | 'Cancelling build') pending "$build_state" ;;
'Failed to build' | 'Dependency wait' | 'Chroot problem' | 'Build for superseded Source' | 'Failed to upload' | 'Cancelled build')
	die "$target: $build_state. See $page" ;;
*) die "$target: unknown Launchpad build state. See $page" ;;
esac

binary_json=$(lp_get "$source_link" --data-urlencode ws.op=getPublishedBinaries) ||
	die "$target: Launchpad binary lookup failed. See $page"
binary_published=$(jq -r --arg p "$MANIFEST_DEP_NAME" --arg v "$version" --arg a "$LP_API/ubuntu/$series/$arch" '
	if (.entries | type) != "array" or .next_collection_link != null or
		any(.entries[]; any(.binary_package_name, .binary_package_version, .distro_arch_series_link, .status; type != "string"))
	then error("invalid binaries")
	else any(.entries[]; .binary_package_name == $p and .binary_package_version == $v and
		.distro_arch_series_link == $a and .status == "Published") end' <<<"$binary_json") ||
	die "$target: unexpected Launchpad response for binaries. See $page"
[[ $binary_published == true ]] || pending 'binary built, waiting for publication'

if [[ $mode != --install ]]; then
	report ready 'exact binary is published'
	exit 0
fi

# The API can mark a binary published before the publisher exposes the
# suite's signed index. APT treats a missing Release as an error, so check
# that transition separately. APT still verifies any metadata it downloads.
uri="https://ppa.launchpadcontent.net/$LP_USER/$ppa/ubuntu"
index_status=$(curl --silent --show-error --head --location --max-time 20 --retry 2 \
	--header 'Cache-Control: no-cache' --output /dev/null --write-out '%{http_code}' "$uri/dists/$series/InRelease") ||
	die "$target: could not check APT InRelease. See $page"
case $index_status in
200) ;;
404) pending 'signed Release metadata is still missing from the APT endpoint' ;;
*) die "$target: APT InRelease returned HTTP $index_status. See $page" ;;
esac

# Run as root in the CI job's fresh target-series container. Only the public
# archive key is installed and it is scoped to the PPA source.
# shellcheck source=/dev/null
. /etc/os-release
[[ ${VERSION_CODENAME:-} == "$series" && $(dpkg --print-architecture) == "$arch" ]] ||
	die "install verification requires an Ubuntu $series $arch container"
fingerprint=$(lp_get "$archive" | jq -er '.signing_key_fingerprint | select(type == "string" and test("^[A-F0-9]{40}$"))') ||
	die "$target: could not obtain the PPA signing fingerprint"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export GNUPGHOME=$work
curl --fail --silent --show-error --location --max-time 30 --retry 2 \
	"https://keyserver.ubuntu.com/pks/lookup?op=get&search=0x$fingerprint" |
	gpg --batch --dearmor >"$work/key.gpg"
key=$(gpg --batch --with-colons --show-keys "$work/key.gpg" |
	awk -F: '$1 == "pub" { n++; primary=1 } $1 == "fpr" && primary { print $10; primary=0 } END { if (n != 1) exit 1 }') ||
	die "$target: keyserver must return exactly one primary key"
[[ $key == "$fingerprint" ]] || die "$target: PPA key fingerprint mismatch"
install -Dm644 "$work/key.gpg" /etc/apt/keyrings/ppa-release-check.gpg
cat >/etc/apt/sources.list.d/ppa-release-check.sources <<SOURCES
Types: deb
URIs: $uri
Suites: $series
Components: main
Signed-By: /etc/apt/keyrings/ppa-release-check.gpg
SOURCES
apt-get update --error-on=any
available=$(apt-cache madison "$MANIFEST_DEP_NAME")
if ! awk -F ' *[|] *' -v version="$version" -v origin="$uri " '
	$2 == version && index($3, origin) == 1 { found=1 } END { exit !found }' <<<"$available"; then
	pending 'published binary is still missing from the APT index'
fi
DEBIAN_FRONTEND=noninteractive apt-get install -y "${MANIFEST_DEP_NAME}=$version"
installed=$(dpkg-query --show --showformat='${db:Status-Abbrev}${Version}' "$MANIFEST_DEP_NAME")
[[ $installed == "ii $version" ]] || die "$target: dpkg reports '$installed'"
hook="packages/$package.smoke.sh"
if [[ -f $hook ]]; then
	PACKAGE=$package PACKAGE_VERSION=$version DEBIAN_VERSION=$MANIFEST_DEBIAN_VERSION \
		UPSTREAM_VERSION=$MANIFEST_UPSTREAM_VERSION BACKPORT_VERSION=$version "$hook"
fi
report verified 'exact binary installed from the signed PPA and passed smoke checks'
