# shellcheck shell=bash
# Shared helpers for scripts/*.sh. Source this file; do not execute it.
#
# Manifests (packages/<name>.env) are parsed as data, never sourced: in pull
# requests they come from untrusted branches, and a strict parser also keeps
# the Renovate comment and DEBIAN_VERSION line in the shape Renovate's regex
# manager expects.

log() { printf '%s\n' "$*" >&2; }
die() {
	printf 'error: %s\n' "$*" >&2
	exit 1
}

# Debian policy 5.6.1 (source/binary package names), and the archive's
# version charset with an optional epoch.
readonly PACKAGE_NAME_RE='^[a-z0-9][a-z0-9+.-]+$'
readonly DEBIAN_VERSION_RE='^([0-9]+:)?[0-9][A-Za-z0-9.+~-]*$'
readonly SUITE_RE='^[a-z][a-z0-9-]*$'
readonly SERIES_RE='^[a-z]+$'

# manifest_load PATH
# Sets MANIFEST_PACKAGE, MANIFEST_SUITE, MANIFEST_DEP_NAME,
# MANIFEST_DEBIAN_VERSION, MANIFEST_SOURCE, MANIFEST_SOURCE_PACKAGE and the
# array MANIFEST_SERIES. Exits non-zero with a message on any malformed input.
manifest_load() {
	local path=$1 line key value expect_version=0 series
	[[ -f $path ]] || die "$path: manifest not found"

	MANIFEST_PACKAGE=$(basename "$path" .env)
	[[ $MANIFEST_PACKAGE =~ $PACKAGE_NAME_RE ]] || die "$path: invalid package name '$MANIFEST_PACKAGE'"
	MANIFEST_SUITE='' MANIFEST_DEP_NAME='' MANIFEST_DEBIAN_VERSION=''
	MANIFEST_SOURCE='' MANIFEST_SOURCE_PACKAGE='' MANIFEST_SERIES=()
	local series_raw=''

	while IFS= read -r line || [[ -n $line ]]; do
		if [[ $line =~ ^#[[:space:]]*renovate:[[:space:]]*suite=([^[:space:]]+)[[:space:]]+depName=([^[:space:]]+)[[:space:]]*$ ]]; then
			MANIFEST_SUITE=${BASH_REMATCH[1]}
			MANIFEST_DEP_NAME=${BASH_REMATCH[2]}
			expect_version=1
			continue
		fi
		if ((expect_version)) && [[ ! $line =~ ^DEBIAN_VERSION= ]]; then
			die "$path: DEBIAN_VERSION= must be the line right after the '# renovate:' comment (Renovate's matcher requires it)"
		fi
		expect_version=0
		[[ $line =~ ^[[:space:]]*(#.*)?$ ]] && continue
		[[ $line =~ ^([A-Z_]+)=(.*)$ ]] || die "$path: unparseable line: $line"
		key=${BASH_REMATCH[1]} value=${BASH_REMATCH[2]}
		# DEBIAN_VERSION stays unquoted: Renovate's \S+ would capture quotes.
		if [[ $key != DEBIAN_VERSION && $value =~ ^\"(.*)\"$ ]]; then value=${BASH_REMATCH[1]}; fi
		case $key in
		DEBIAN_VERSION) MANIFEST_DEBIAN_VERSION=$value ;;
		SOURCE) MANIFEST_SOURCE=$value ;;
		SERIES) series_raw=$value ;;
		SOURCE_PACKAGE) MANIFEST_SOURCE_PACKAGE=$value ;;
		*) die "$path: unknown key $key" ;;
		esac
	done <"$path"

	[[ -n $MANIFEST_SUITE ]] || die "$path: missing '# renovate: suite=<suite> depName=<binary>' comment"
	[[ $MANIFEST_SUITE =~ $SUITE_RE ]] || die "$path: invalid suite '$MANIFEST_SUITE'"
	[[ $MANIFEST_DEP_NAME =~ $PACKAGE_NAME_RE ]] || die "$path: invalid depName '$MANIFEST_DEP_NAME'"
	[[ $MANIFEST_DEBIAN_VERSION =~ $DEBIAN_VERSION_RE ]] || die "$path: invalid DEBIAN_VERSION '$MANIFEST_DEBIAN_VERSION'"
	[[ $MANIFEST_SOURCE == debian-backport ]] || die "$path: unsupported SOURCE '$MANIFEST_SOURCE' (supported: debian-backport)"
	: "${MANIFEST_SOURCE_PACKAGE:=$MANIFEST_DEP_NAME}"
	[[ $MANIFEST_SOURCE_PACKAGE =~ $PACKAGE_NAME_RE ]] || die "$path: invalid SOURCE_PACKAGE '$MANIFEST_SOURCE_PACKAGE'"

	read -r -a MANIFEST_SERIES <<<"$series_raw"
	((${#MANIFEST_SERIES[@]} > 0)) || die "$path: SERIES is empty"
	for series in "${MANIFEST_SERIES[@]}"; do
		[[ $series =~ $SERIES_RE ]] || die "$path: invalid series '$series'"
	done
}

# abs_dir DIR [--create]: absolute path of DIR, resolved against the caller's
# working directory. Scripts call this before changing directory, so relative
# arguments keep meaning what the caller meant.
abs_dir() {
	if [[ ${2:-} == --create ]]; then mkdir -p -- "$1"; fi
	(cd -- "$1" && pwd) || die "no such directory: $1"
}

# Version helpers. Debian file names drop the epoch; the upstream version is
# what remains before the last '-' (native packages have no revision).
version_without_epoch() { printf '%s\n' "${1#*:}"; }
upstream_version() {
	local v=${1#*:}
	[[ $v == *-* ]] && v=${v%-*}
	printf '%s\n' "$v"
}

# The suffix the PPA appends. backportpackage adds "~ppa1" only when it
# uploads; we build and upload separately, so pass it explicitly to keep PR
# and upload builds identical. A future official Ubuntu backport of the same
# version (without ~ppa1) sorts above ours, which is what consumers want.
readonly PPA_SUFFIX='~ppa1'

# backport_version DEBIAN_VERSION SERIES_VERSION -> e.g. 3.5.3-1~bpo26.04.1~ppa1
# Mirrors get_backport_version() in ubuntu-dev-tools 0.210 backportpackage;
# build-source.sh fails if backportpackage ever produces something else.
backport_version() { printf '%s~bpo%s.1%s\n' "$1" "$2" "$PPA_SUFFIX"; }

# series_version SERIES -> e.g. 26.04. Asks Launchpad, as backportpackage
# does, so any series works without a matching distro-info-data on the host.
series_version() {
	local v
	[[ $1 =~ $SERIES_RE ]] || die "invalid series '$1'"
	v=$(curl --fail --silent --show-error "https://api.launchpad.net/devel/ubuntu/$1" | jq -r '.version // empty') ||
		die "could not look up Ubuntu series '$1' on Launchpad"
	[[ $v =~ ^[0-9]+\.[0-9]+$ ]] || die "Launchpad returned unexpected version '$v' for series '$1'"
	printf '%s\n' "$v"
}

# manifest_targets SERIES: fail unless the loaded manifest lists SERIES.
manifest_targets() {
	local s
	for s in "${MANIFEST_SERIES[@]}"; do [[ $s == "$1" ]] && return 0; done
	die "$MANIFEST_PACKAGE does not target series '$1' (SERIES=${MANIFEST_SERIES[*]})"
}

# gh_output KEY VALUE: record a step output when running in GitHub Actions.
gh_output() {
	if [[ -n ${GITHUB_OUTPUT:-} ]]; then printf '%s=%s\n' "$1" "$2" >>"$GITHUB_OUTPUT"; fi
}

# ppa_has_source LP_USER PPA_NAME SOURCE VERSION SERIES -> prints true|false.
# Any publication status counts: Launchpad never accepts a version twice,
# even after deletion, and an accepted upload appears as Pending before it
# is published.
ppa_has_source() {
	local lp_user=$1 ppa=$2 source=$3 version=$4 series=$5 body http_status
	body=$(mktemp)
	http_status=$(curl --silent --show-error --output "$body" --write-out '%{http_code}' --get \
		"https://api.launchpad.net/devel/~$lp_user/+archive/ubuntu/$ppa" \
		--data-urlencode ws.op=getPublishedSources \
		--data-urlencode "source_name=$source" \
		--data-urlencode exact_match=true \
		--data-urlencode "version=$version" \
		--data-urlencode "distro_series=https://api.launchpad.net/devel/ubuntu/$series") ||
		die "could not reach the Launchpad API"
	case $http_status in
	200) ;;
	404) die "PPA ppa:$lp_user/$ppa does not exist yet (README: Launchpad setup)" ;;
	*) die "Launchpad API returned HTTP $http_status" ;;
	esac
	if (($(jq '.entries | length' "$body") > 0)); then echo true; else echo false; fi
	rm -f -- "$body"
}
