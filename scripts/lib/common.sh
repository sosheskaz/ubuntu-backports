# shellcheck shell=bash
# Shared helpers for scripts/*.sh. Source this file; do not execute it.
#
# Manifests (packages/<name>.env) are parsed as data, never sourced: in pull
# requests they come from untrusted branches, and a strict parser also keeps
# the Renovate comment and the lines after it in the shape Renovate's regex
# managers expect.

# scripts/, absolute: callers may cd before running a script from it.
SCRIPTS_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
readonly SCRIPTS_DIR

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
# An Ubuntu versioned Rust toolchain: rustc-1.97 and cargo-1.97 install into
# /usr/lib/rust-1.97/bin.
readonly RUST_TOOLCHAIN_RE='^[0-9]+\.[0-9]+$'

# A GitHub owner/repository, a release tag, and a SHA-256 digest.
readonly GITHUB_REPO_RE='^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$'
readonly RELEASE_TAG_RE='^v?[0-9][0-9A-Za-z.+-]*$'
readonly SHA256_RE='^[0-9a-f]{64}$'
# A full git commit id (SHA-1), and an Ubuntu versioned Go toolchain:
# golang-1.26-go installs into /usr/lib/go-1.26/bin.
readonly GIT_COMMIT_RE='^[0-9a-f]{40}$'
readonly GO_TOOLCHAIN_RE='^1\.[1-9][0-9]*$'
# A crates.io crate name, and the crate versions SOURCE=crates-io takes: stable
# semver releases. No pre-releases, because dpkg cannot order every one as
# semver does (1.0.0-rc-fix follows 1.0.0-rc; no '~' mapping keeps that and
# rc.10 after rc.9 and a.1 before ab.1). No build metadata, which Renovate
# drops and crates_io_fetch finds in the index.
readonly CRATE_NAME_RE='^[A-Za-z][A-Za-z0-9_-]{0,63}$'
readonly CRATE_VERSION_RE='^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'

# The PPAs a manifest's PPA= can name, all owned by LP_USER.
#   backports: other people's software, newer than Ubuntu ships it or not in
#              Ubuntu at all: Debian packages backported to Ubuntu series,
#              and programs built from their upstream releases
#              (SOURCE=go-upstream or crates-io).
#   ppa:       software sosheskaz writes, built from its releases.
readonly PPAS='backports ppa'

# ppa_dependencies PPA -> the PPAs it depends on, one per line. Launchpad
# builds a PPA's packages with its dependencies' packages available (set by
# hand on Launchpad, see README "Launchpad setup"); CI adds the same apt
# sources, so its builds see what Launchpad's builders see. Launchpad's
# builders also see the PPA's own packages, which CI adds only to install a
# Go toolchain from it (build-source-go-upstream.sh).
ppa_dependencies() {
	case $1 in
	backports) ;;
	ppa) echo backports ;; # Go toolchains (packages/golang-*.env)
	*) die "unknown PPA '$1' (known: $PPAS)" ;;
	esac
}

# manifest_load PATH
# Sets, for every manifest: MANIFEST_PACKAGE (the file's name),
# MANIFEST_SOURCE, MANIFEST_PPA, the array MANIFEST_SERIES,
# MANIFEST_SOURCE_PACKAGE, MANIFEST_DEP_NAME (what Renovate tracks) and
# MANIFEST_UPSTREAM_VERSION;
# for SOURCE=debian-backport also MANIFEST_SUITE, MANIFEST_DEBIAN_VERSION,
# MANIFEST_DEBIAN_SNAPSHOT, MANIFEST_RUST_VENDOR (0 or 1; 0 for go-release and go-upstream) and
# MANIFEST_RUST_TOOLCHAIN (empty for the series' default rustc),
# MANIFEST_RUST_VENDOR_BUILD_DEPENDS (space-separated package names, usually
# empty) and MANIFEST_PPA_SUFFIX;
# for SOURCE=go-release also MANIFEST_UPSTREAM_TAG, MANIFEST_RELEASE_VERSION
# (the tag without its v), MANIFEST_SOURCE_SHA256 and MANIFEST_REVISION;
# for SOURCE=go-upstream the same, but MANIFEST_UPSTREAM_COMMIT (the commit
# the tag points to) and MANIFEST_GO_TOOLCHAIN (e.g. 1.26) instead of
# MANIFEST_SOURCE_SHA256;
# for SOURCE=crates-io MANIFEST_DEP_NAME is the crate, MANIFEST_RELEASE_VERSION
# its CRATE_VERSION, MANIFEST_REVISION as above, MANIFEST_RUST_VENDOR 1 and
# MANIFEST_RUST_TOOLCHAIN as for debian-backport.
# Exits non-zero with a message on any malformed input.
rust_toolchain_check() {
	[[ $MANIFEST_RUST_TOOLCHAIN =~ $RUST_TOOLCHAIN_RE ]] ||
		die "$1: invalid RUST_TOOLCHAIN '$MANIFEST_RUST_TOOLCHAIN' (expected e.g. 1.97, for rustc-1.97)"
}

manifest_load() {
	local path=$1 line key value series series_raw='' datasource='' revision='' ppa_revision=''
	local rust_vendor='' crate_version=''
	local expect='' expect_after=''
	[[ -f $path ]] || die "$path: manifest not found"

	MANIFEST_PACKAGE=$(basename "$path" .env)
	[[ $MANIFEST_PACKAGE =~ $PACKAGE_NAME_RE ]] || die "$path: invalid package name '$MANIFEST_PACKAGE'"
	MANIFEST_SUITE='' MANIFEST_DEP_NAME='' MANIFEST_DEBIAN_VERSION=''
	MANIFEST_DEBIAN_SNAPSHOT='' MANIFEST_TRIXIE_REVISION=1
	MANIFEST_SOURCE='' MANIFEST_SOURCE_PACKAGE='' MANIFEST_SERIES=() MANIFEST_PPA=''
	MANIFEST_UPSTREAM_TAG='' MANIFEST_RELEASE_VERSION='' MANIFEST_SOURCE_SHA256=''
	MANIFEST_REVISION='' MANIFEST_UPSTREAM_VERSION='' MANIFEST_PPA_SUFFIX=''
	MANIFEST_RUST_VENDOR=0 MANIFEST_RUST_TOOLCHAIN='' MANIFEST_RUST_VENDOR_BUILD_DEPENDS=''
	MANIFEST_UPSTREAM_COMMIT='' MANIFEST_GO_TOOLCHAIN=''

	while IFS= read -r line || [[ -n $line ]]; do
		if [[ $line =~ ^#[[:space:]]*renovate:[[:space:]]*suite=([^[:space:]]+)[[:space:]]+depName=([^[:space:]]+)[[:space:]]*$ ]]; then
			datasource=deb MANIFEST_SUITE=${BASH_REMATCH[1]} MANIFEST_DEP_NAME=${BASH_REMATCH[2]}
			expect=DEBIAN_VERSION expect_after="the '# renovate:' comment"
			continue
		fi
		if [[ $line =~ ^#[[:space:]]*renovate:[[:space:]]*datasource=github-release-attachments[[:space:]]+depName=([^[:space:]]+)[[:space:]]*$ ]]; then
			datasource=github-release-attachments MANIFEST_DEP_NAME=${BASH_REMATCH[1]}
			expect=UPSTREAM_TAG expect_after="the '# renovate:' comment"
			continue
		fi
		if [[ $line =~ ^#[[:space:]]*renovate:[[:space:]]*datasource=github-releases[[:space:]]+depName=([^[:space:]]+)[[:space:]]*$ ]]; then
			datasource=github-releases MANIFEST_DEP_NAME=${BASH_REMATCH[1]}
			expect=UPSTREAM_TAG expect_after="the '# renovate:' comment"
			continue
		fi
		if [[ $line =~ ^#[[:space:]]*renovate:[[:space:]]*datasource=crate[[:space:]]+depName=([^[:space:]]+)[[:space:]]*$ ]]; then
			datasource=crate MANIFEST_DEP_NAME=${BASH_REMATCH[1]}
			expect=CRATE_VERSION expect_after="the '# renovate:' comment"
			continue
		fi
		if [[ -n $expect && ! $line =~ ^$expect= ]]; then
			die "$path: $expect= must be the line right after $expect_after (Renovate's matcher requires it)"
		fi
		# Renovate matches the release tag and its digest (the source
		# archive's, or the tag's commit) together, so the digest line must
		# follow the tag line.
		if [[ $expect == UPSTREAM_TAG && $datasource == github-releases ]]; then
			expect=UPSTREAM_COMMIT expect_after=UPSTREAM_TAG=
		elif [[ $expect == UPSTREAM_TAG ]]; then
			expect=SOURCE_SHA256 expect_after=UPSTREAM_TAG=
		else
			expect=''
		fi
		[[ $line =~ ^[[:space:]]*(#.*)?$ ]] && continue
		[[ $line =~ ^([A-Z_0-9]+)=(.*)$ ]] || die "$path: unparseable line: $line"
		key=${BASH_REMATCH[1]} value=${BASH_REMATCH[2]}
		# Values Renovate reads stay unquoted: its \S+ would capture quotes.
		case $key in
		DEBIAN_VERSION | UPSTREAM_TAG | SOURCE_SHA256 | UPSTREAM_COMMIT | CRATE_VERSION) ;;
		*) if [[ $value =~ ^\"(.*)\"$ ]]; then value=${BASH_REMATCH[1]}; fi ;;
		esac
		case $key in
		DEBIAN_VERSION) MANIFEST_DEBIAN_VERSION=$value ;;
		DEBIAN_SNAPSHOT) MANIFEST_DEBIAN_SNAPSHOT=$value ;;
		TRIXIE_REVISION)
			[[ $value =~ ^[1-9][0-9]*$ ]] || die "$path: TRIXIE_REVISION must be a positive integer without leading zeroes"
			MANIFEST_TRIXIE_REVISION=$value
			;;
		UPSTREAM_TAG) MANIFEST_UPSTREAM_TAG=$value ;;
		SOURCE_SHA256) MANIFEST_SOURCE_SHA256=$value ;;
		UPSTREAM_COMMIT) MANIFEST_UPSTREAM_COMMIT=$value ;;
		GO_TOOLCHAIN) MANIFEST_GO_TOOLCHAIN=$value ;;
		CRATE_VERSION) crate_version=$value ;;
		SOURCE) MANIFEST_SOURCE=$value ;;
		PPA) MANIFEST_PPA=$value ;;
		SERIES) series_raw=$value ;;
		SOURCE_PACKAGE) MANIFEST_SOURCE_PACKAGE=$value ;;
		REVISION) revision=$value ;;
		PPA_REVISION)
			[[ $value =~ ^[1-9][0-9]*$ ]] || die "$path: PPA_REVISION must be a positive integer without leading zeroes"
			ppa_revision=$value ;;
		RUST_VENDOR) rust_vendor=$value ;;
		RUST_TOOLCHAIN) MANIFEST_RUST_TOOLCHAIN=$value ;;
		RUST_VENDOR_BUILD_DEPENDS) MANIFEST_RUST_VENDOR_BUILD_DEPENDS=$value ;;
		*) die "$path: unknown key $key" ;;
		esac
	done <"$path"
	[[ -z $expect ]] || die "$path: $expect= must be the line right after $expect_after (Renovate's matcher requires it)"

	case $MANIFEST_SOURCE in
	debian-backport)
		[[ $datasource == deb ]] || die "$path: missing '# renovate: suite=<suite> depName=<binary>' comment"
		[[ $MANIFEST_SUITE =~ $SUITE_RE ]] || die "$path: invalid suite '$MANIFEST_SUITE'"
		[[ $MANIFEST_DEP_NAME =~ $PACKAGE_NAME_RE ]] || die "$path: invalid depName '$MANIFEST_DEP_NAME'"
		[[ $MANIFEST_DEBIAN_VERSION =~ $DEBIAN_VERSION_RE ]] || die "$path: invalid DEBIAN_VERSION '$MANIFEST_DEBIAN_VERSION'"
		[[ -z $MANIFEST_DEBIAN_SNAPSHOT || $MANIFEST_DEBIAN_SNAPSHOT =~ ^[0-9]{8}T[0-9]{6}Z$ ]] ||
			die "$path: DEBIAN_SNAPSHOT must be a UTC timestamp (YYYYMMDDTHHMMSSZ)"
		[[ -z $MANIFEST_UPSTREAM_TAG$MANIFEST_SOURCE_SHA256 ]] ||
			die "$path: UPSTREAM_TAG and SOURCE_SHA256 are for SOURCE=go-release or go-upstream"
		[[ -z $revision ]] || die "$path: REVISION is not for SOURCE=debian-backport; PPA_REVISION republishes one"
		: "${MANIFEST_SOURCE_PACKAGE:=$MANIFEST_DEP_NAME}"
		[[ $MANIFEST_SOURCE_PACKAGE =~ $PACKAGE_NAME_RE ]] || die "$path: invalid SOURCE_PACKAGE '$MANIFEST_SOURCE_PACKAGE'"
		MANIFEST_RUST_VENDOR=${rust_vendor:-0}
		[[ $MANIFEST_RUST_VENDOR == [01] ]] || die "$path: RUST_VENDOR must be 0 or 1, not '$MANIFEST_RUST_VENDOR'"
		if [[ -n $MANIFEST_RUST_TOOLCHAIN ]]; then
			rust_toolchain_check "$path"
			# Archive crates are built for the series' default rustc; only a
			# vendored build can use a different one.
			((MANIFEST_RUST_VENDOR)) || die "$path: RUST_TOOLCHAIN requires RUST_VENDOR=1"
		fi
		MANIFEST_PPA_SUFFIX="~ppa${ppa_revision:-1}"
		MANIFEST_UPSTREAM_VERSION=$(upstream_version "$MANIFEST_DEBIAN_VERSION")
		;;
	go-release)
		[[ $datasource == github-release-attachments ]] ||
			die "$path: missing '# renovate: datasource=github-release-attachments depName=<owner>/<repo>' comment"
		[[ $MANIFEST_DEP_NAME =~ $GITHUB_REPO_RE ]] || die "$path: invalid depName '$MANIFEST_DEP_NAME' (expected <owner>/<repo>)"
		[[ $MANIFEST_UPSTREAM_TAG =~ $RELEASE_TAG_RE ]] || die "$path: invalid UPSTREAM_TAG '$MANIFEST_UPSTREAM_TAG'"
		[[ $MANIFEST_SOURCE_SHA256 =~ $SHA256_RE ]] || die "$path: invalid SOURCE_SHA256 '$MANIFEST_SOURCE_SHA256'"
		[[ -z $MANIFEST_DEBIAN_VERSION$MANIFEST_SOURCE_PACKAGE$rust_vendor ]] ||
			die "$path: DEBIAN_VERSION, SOURCE_PACKAGE and RUST_VENDOR are for SOURCE=debian-backport"
		[[ -z $MANIFEST_RUST_TOOLCHAIN ]] || die "$path: RUST_TOOLCHAIN is for SOURCE=debian-backport or crates-io"
		[[ -z $ppa_revision$MANIFEST_DEBIAN_SNAPSHOT ]] ||
			die "$path: PPA_REVISION and DEBIAN_SNAPSHOT are for SOURCE=debian-backport"
		MANIFEST_REVISION=${revision:-1}
		[[ $MANIFEST_REVISION =~ ^[1-9][0-9]*$ ]] || die "$path: invalid REVISION '$MANIFEST_REVISION'"
		MANIFEST_SOURCE_PACKAGE=$MANIFEST_PACKAGE
		MANIFEST_RELEASE_VERSION=${MANIFEST_UPSTREAM_TAG#v}
		# A pre-release (1.0.0-rc.1) sorts before its release only with '~'.
		MANIFEST_UPSTREAM_VERSION=${MANIFEST_RELEASE_VERSION//-/\~}
		;;
	go-upstream)
		[[ $datasource == github-releases ]] ||
			die "$path: missing '# renovate: datasource=github-releases depName=<owner>/<repo>' comment"
		[[ $MANIFEST_DEP_NAME =~ $GITHUB_REPO_RE ]] || die "$path: invalid depName '$MANIFEST_DEP_NAME' (expected <owner>/<repo>)"
		[[ $MANIFEST_UPSTREAM_TAG =~ $RELEASE_TAG_RE ]] || die "$path: invalid UPSTREAM_TAG '$MANIFEST_UPSTREAM_TAG'"
		[[ $MANIFEST_UPSTREAM_COMMIT =~ $GIT_COMMIT_RE ]] ||
			die "$path: invalid UPSTREAM_COMMIT '$MANIFEST_UPSTREAM_COMMIT' (expected the 40-digit commit the tag points to)"
		[[ $MANIFEST_GO_TOOLCHAIN =~ $GO_TOOLCHAIN_RE ]] ||
			die "$path: invalid GO_TOOLCHAIN '$MANIFEST_GO_TOOLCHAIN' (expected e.g. 1.26, for golang-1.26-go)"
		[[ -z $MANIFEST_SOURCE_SHA256 ]] || die "$path: SOURCE_SHA256 is for SOURCE=go-release"
		[[ -z $MANIFEST_DEBIAN_VERSION$MANIFEST_SOURCE_PACKAGE$rust_vendor ]] ||
			die "$path: DEBIAN_VERSION, SOURCE_PACKAGE and RUST_VENDOR are for SOURCE=debian-backport"
		[[ -z $MANIFEST_RUST_TOOLCHAIN ]] || die "$path: RUST_TOOLCHAIN is for SOURCE=debian-backport or crates-io"
		[[ -z $ppa_revision$MANIFEST_DEBIAN_SNAPSHOT ]] ||
			die "$path: PPA_REVISION and DEBIAN_SNAPSHOT are for SOURCE=debian-backport"
		MANIFEST_REVISION=${revision:-1}
		[[ $MANIFEST_REVISION =~ ^[1-9][0-9]*$ ]] || die "$path: invalid REVISION '$MANIFEST_REVISION'"
		MANIFEST_SOURCE_PACKAGE=$MANIFEST_PACKAGE
		MANIFEST_RELEASE_VERSION=${MANIFEST_UPSTREAM_TAG#v}
		MANIFEST_UPSTREAM_VERSION=${MANIFEST_RELEASE_VERSION//-/\~}
		;;
	crates-io)
		[[ $datasource == crate ]] || die "$path: missing '# renovate: datasource=crate depName=<crate>' comment"
		[[ $MANIFEST_DEP_NAME =~ $CRATE_NAME_RE ]] || die "$path: invalid depName '$MANIFEST_DEP_NAME' (expected a crates.io crate name)"
		if [[ ! $crate_version =~ $CRATE_VERSION_RE ]]; then
			[[ ! ${crate_version%%+*} =~ $CRATE_VERSION_RE ]] ||
				die "$path: CRATE_VERSION $crate_version has build metadata; write ${crate_version%%+*}, as Renovate does, and the build finds the release in the crates.io index"
			[[ ! $crate_version =~ ^[0-9]+\.[0-9]+\.[0-9]+- ]] ||
				die "$path: CRATE_VERSION $crate_version is a pre-release; SOURCE=crates-io packages stable releases only, because dpkg cannot order every semver pre-release as semver does"
			die "$path: invalid CRATE_VERSION '$crate_version'"
		fi
		[[ -z $MANIFEST_DEBIAN_VERSION$MANIFEST_SOURCE_PACKAGE ]] ||
			die "$path: DEBIAN_VERSION and SOURCE_PACKAGE are for SOURCE=debian-backport"
		[[ -z $rust_vendor ]] || die "$path: RUST_VENDOR is for SOURCE=debian-backport; SOURCE=crates-io always vendors"
		[[ -z $ppa_revision$MANIFEST_DEBIAN_SNAPSHOT ]] ||
			die "$path: PPA_REVISION and DEBIAN_SNAPSHOT are for SOURCE=debian-backport"
		[[ -z $MANIFEST_UPSTREAM_TAG$MANIFEST_SOURCE_SHA256 ]] ||
			die "$path: UPSTREAM_TAG and SOURCE_SHA256 are for SOURCE=go-release or go-upstream"
		[[ -z $MANIFEST_RUST_TOOLCHAIN ]] || rust_toolchain_check "$path"
		MANIFEST_REVISION=${revision:-1}
		[[ $MANIFEST_REVISION =~ ^[1-9][0-9]*$ ]] || die "$path: invalid REVISION '$MANIFEST_REVISION'"
		MANIFEST_SOURCE_PACKAGE=$MANIFEST_PACKAGE
		MANIFEST_RUST_VENDOR=1
		MANIFEST_RELEASE_VERSION=$crate_version
		MANIFEST_UPSTREAM_VERSION=$crate_version
		;;
	*) die "$path: unsupported SOURCE '$MANIFEST_SOURCE' (supported: debian-backport, go-release, go-upstream, crates-io)" ;;
	esac
	[[ $MANIFEST_SOURCE == go-upstream || -z $MANIFEST_UPSTREAM_COMMIT$MANIFEST_GO_TOOLCHAIN ]] ||
		die "$path: UPSTREAM_COMMIT and GO_TOOLCHAIN are for SOURCE=go-upstream"
	if [[ -n $MANIFEST_RUST_VENDOR_BUILD_DEPENDS ]]; then
		((MANIFEST_RUST_VENDOR)) || die "$path: RUST_VENDOR_BUILD_DEPENDS requires RUST_VENDOR=1"
		local -a build_depends
		read -r -a build_depends <<<"$MANIFEST_RUST_VENDOR_BUILD_DEPENDS"
		for value in "${build_depends[@]}"; do
			[[ $value =~ $PACKAGE_NAME_RE ]] || die "$path: invalid package name '$value' in RUST_VENDOR_BUILD_DEPENDS"
		done
	fi
	[[ $MANIFEST_SOURCE == crates-io || -z $crate_version ]] || die "$path: CRATE_VERSION is for SOURCE=crates-io"

	[[ -n $MANIFEST_PPA && " $PPAS " == *" $MANIFEST_PPA "* ]] ||
		die "$path: PPA must name one of this repository's PPAs ($PPAS), got '$MANIFEST_PPA'"

	read -r -a MANIFEST_SERIES <<<"$series_raw"
	((${#MANIFEST_SERIES[@]} > 0)) || die "$path: SERIES is empty"
	for series in "${MANIFEST_SERIES[@]}"; do
		[[ $series =~ $SERIES_RE ]] || die "$path: invalid series '$series'"
	done
	# Its packaging and versions are for Launchpad; Trixie builds take another
	# rules file and version scheme (see "Using the Debian Trixie archive").
	[[ $MANIFEST_SOURCE != crates-io || " ${MANIFEST_SERIES[*]} " != *' trixie '* ]] ||
		die "$path: SOURCE=crates-io builds for Ubuntu series only, not trixie"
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

# rust_vendor PACKAGE DSC WORKDIR OUTDIR SERIES: scripts/rust-vendor.sh PACKAGE
# DSC WORKDIR SERIES. If it fails once the crates are vendored, the vendor tarball it
# left in WORKDIR is what a notice review needs (README "Rust packages"), so
# it is kept in OUTDIR, which build.yml uploads even after a failure.
rust_vendor() {
	local package=$1 dsc=$2 workdir=$3 outdir=$4 series=$5 f
	"$SCRIPTS_DIR/rust-vendor.sh" "$package" "$dsc" "$workdir" "$series" && return 0
	for f in "$workdir"/*.orig-rust-vendor.tar.xz; do
		[[ -f $f ]] && cp -- "$f" "$outdir/" && log "kept $(basename "$f") in $outdir"
	done
	die "vendoring $(basename "$dsc") failed"
}

# manifest_version SERIES_VERSION -> the loaded manifest's package version on
# the series with that version (26.04):
#   debian-backport: matches backportpackage, e.g. 3.5.3-1~bpo26.04.1~ppa1
#   go-release, go-upstream, crates-io: e.g. 0.5.1-0ppa1~ubuntu26.04.1, as ppa:git-core/ppa
#     versions git. The -0 revision says the packaging is not Debian's, so
#     any package Debian or Ubuntu ships (-1) sorts above it. Launchpad
#     accepts a version once per PPA across all series, hence the series
#     suffix; it also makes a later series' build sort above an earlier one.
#     REVISION publishes a packaging change for the same release.
manifest_version() {
	if [[ $1 == 13 ]]; then
		case $MANIFEST_SOURCE in
		debian-backport) printf '%s~bpo13+0.sosheskaz%s\n' "$MANIFEST_DEBIAN_VERSION" "$MANIFEST_TRIXIE_REVISION" ;;
		go-release | go-upstream) printf '%s-0sosheskaz%s~deb13+1\n' "$MANIFEST_UPSTREAM_VERSION" "$MANIFEST_TRIXIE_REVISION" ;;
		*) die "manifest_version: no manifest loaded" ;;
		esac
		return
	fi
	[[ $1 =~ ^[0-9]+\.[0-9]+$ ]] || die "invalid Ubuntu series version '$1'"
	case $MANIFEST_SOURCE in
	debian-backport) printf '%s~bpo%s.1%s\n' "$MANIFEST_DEBIAN_VERSION" "$1" "$MANIFEST_PPA_SUFFIX" ;;
	go-release | go-upstream | crates-io) printf '%s-0ppa%s~ubuntu%s.1\n' "$MANIFEST_UPSTREAM_VERSION" "$MANIFEST_REVISION" "$1" ;;
	*) die "manifest_version: no manifest loaded" ;;
	esac
}

# Launchpad API calls return 0 on success, LP_TRANSIENT for failures worth
# retrying (network errors and timeouts, HTTP 429/5xx, unparseable or
# wrongly shaped responses) and exit via die for anything else. Callers must
# not treat a failed lookup as an answer: ppa-published.sh retries
# LP_TRANSIENT until its deadline and otherwise fails.
readonly LP_API=https://api.launchpad.net/devel
readonly LP_TRANSIENT=75

# lp_get URL [curl args...] -> response body on stdout. Each request is
# bounded so a hung connection cannot outlast a caller's deadline. Launchpad
# sometimes hangs on a request it answers at once when asked again, so a
# timeout, network error, 429 or 5xx is retried after each delay in
# LP_RETRY_DELAYS (seconds, default "5 15") before giving up. One call can
# so take about two minutes, and ppa-published.sh's wait can end that much
# past its deadline.
# Returns 0, LP_TRANSIENT, or 44 for HTTP 404; other HTTP errors die.
lp_get() {
	local body status attempt=0 delays d
	read -r -a delays <<<"${LP_RETRY_DELAYS-5 15}"
	for d in "${delays[@]}"; do
		[[ $d =~ ^[0-9]+$ ]] || die "LP_RETRY_DELAYS must be whole seconds, not '$d'"
	done
	body=$(mktemp)
	while :; do
		# Anonymous API answers are cached in front of Launchpad; without
		# no-cache a poll can get the answer from before an upload for many
		# minutes.
		if ! status=$(curl --silent --show-error --connect-timeout 10 --max-time 30 \
			--header 'Cache-Control: no-cache' \
			--output "$body" --write-out '%{http_code}' --get "$@"); then
			log "Launchpad API request failed (network error or timeout)"
		else
			case $status in
			200) cat -- "$body" && rm -f -- "$body" && return 0 ;;
			404) rm -f -- "$body" && return 44 ;;
			429 | 5??) log "Launchpad API returned HTTP $status" ;;
			*)
				rm -f -- "$body"
				die "Launchpad API returned HTTP $status"
				;;
			esac
		fi
		if ((attempt == ${#delays[@]})); then
			rm -f -- "$body"
			return "$LP_TRANSIENT"
		fi
		log "asking Launchpad again in ${delays[attempt]}s"
		sleep "${delays[attempt]}"
		attempt=$((attempt + 1))
	done
}

# series_version SERIES -> e.g. 26.04. Asks Launchpad, as backportpackage
# does, so any series works without a matching distro-info-data on the host.
# Assign the result before using it (v=$(series_version ...)); passing
# $(series_version ...) straight into another command would hide a failure.
series_version() {
	local json v rc=0
	[[ $1 =~ $SERIES_RE ]] || die "invalid series '$1'"
	json=$(lp_get "$LP_API/ubuntu/$1") || rc=$?
	case $rc in
	0) ;;
	44) die "unknown Ubuntu series '$1'" ;;
	*) return "$rc" ;;
	esac
	if ! v=$(jq -er '.version | strings' <<<"$json" 2>/dev/null); then
		log "unexpected Launchpad response for series '$1'"
		return "$LP_TRANSIENT"
	fi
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

# ppa_has_source LP_USER PPA SOURCE VERSION SERIES -> prints true|false.
# Any publication status counts: Launchpad never accepts a version twice,
# even after deletion, and an accepted upload appears as Pending before it
# is published. Only entries naming exactly this source, version and series
# count. The response must prove its answer: an "entries" array whose every
# entry has string source, version and series fields, and, for "false", no
# further page. Anything else is a failed lookup, not an answer.
ppa_has_source() {
	local lp_user=$1 ppa=$2 source=$3 version=$4 series=$5 json found rc=0
	json=$(lp_get "$LP_API/~$lp_user/+archive/ubuntu/$ppa" \
		--data-urlencode ws.op=getPublishedSources \
		--data-urlencode "source_name=$source" \
		--data-urlencode exact_match=true \
		--data-urlencode "version=$version" \
		--data-urlencode "distro_series=$LP_API/ubuntu/$series") || rc=$?
	case $rc in
	0) ;;
	44) die "PPA ppa:$lp_user/$ppa does not exist yet (README: Launchpad setup)" ;;
	*) return "$rc" ;;
	esac
	# Not -e: false is a valid answer. A parse error or an error() below
	# exits non-zero.
	if ! found=$(jq --arg s "$source" --arg v "$version" --arg d "$LP_API/ubuntu/$series" '
		def complete: type == "object" and all(
			.source_package_name, .source_package_version, .distro_series_link;
			type == "string");
		if (.entries | type) != "array" then error("entries is not an array")
		elif any(.entries[]; complete | not) then error("incomplete entry")
		elif any(.entries[]; .source_package_name == $s
			and .source_package_version == $v and .distro_series_link == $d) then true
		elif .next_collection_link != null then error("more pages")
		else false
		end' <<<"$json" 2>/dev/null) || [[ $found != true && $found != false ]]; then
		log "unexpected Launchpad response for $source $version"
		return "$LP_TRANSIENT"
	fi
	printf '%s\n' "$found"
}

# --- Building source packages (build-source*.sh) -----------------------------

# The manifest's series is also the changelog distribution and image tag.
target_distro() {
	case $1 in
	trixie) printf 'debian\n' ;;
	*) printf 'ubuntu\n' ;;
	esac
}

build_series_version() {
	if [[ $1 == trixie ]]; then printf '13\n'; else series_version "$1"; fi
}

require_series_container() {
	local distro
	distro=$(target_distro "$1")
	# shellcheck source=/dev/null
	(
		. /etc/os-release
		[[ ${ID:-} == "$distro" && ${VERSION_CODENAME:-} == "$1" ]] ||
			die "running on ${ID:-unknown}:${VERSION_CODENAME:-unknown}; build $1 packages in $distro:$1"
	)
}

# changelog_identity: export DEBFULLNAME and DEBEMAIL, which name the author
# of changelog entries. They default to a CI placeholder unless
# REQUIRE_IDENTITY=1, as for uploads.
changelog_identity() {
	if [[ ${REQUIRE_IDENTITY:-0} == 1 ]]; then
		[[ -n ${DEBFULLNAME:-} && -n ${DEBEMAIL:-} ]] ||
			die "DEBFULLNAME and DEBEMAIL repository variables must be set for uploads (see README)"
	fi
	export DEBFULLNAME=${DEBFULLNAME:-ubuntu-backports CI}
	export DEBEMAIL=${DEBEMAIL:-ci@ubuntu-backports.invalid}
	[[ $DEBFULLNAME$DEBEMAIL != *[$'\n\r']* ]] || die "DEBFULLNAME and DEBEMAIL must be single lines"
}

# add_ppa_dependency_sources PPA SERIES: add the apt sources Launchpad's
# builders have for PPA (see ppa_dependencies), then update. Needs LP_USER
# when PPA has dependencies.
add_ppa_dependency_sources() {
	local ppa=$1 series=$2 dep
	[[ $series != trixie ]] || return 0
	local -a deps
	ppa_dependencies "$ppa" >/dev/null # dies on an unknown PPA
	mapfile -t deps < <(ppa_dependencies "$ppa")
	((${#deps[@]})) || return 0
	[[ ${LP_USER:-} =~ $PACKAGE_NAME_RE ]] ||
		die "LP_USER is unset or invalid; the $ppa PPA builds against ${deps[*]} (repository variable, see README)"
	for dep in "${deps[@]}"; do
		add_ppa_source "$dep" "$series"
		log "the $ppa PPA builds against ppa:$LP_USER/$dep"
	done
	apt-get update --error-on=any
}

# add_ppa_source PPA SERIES: add ppa:$LP_USER/PPA as an apt source, signed by
# the key whose fingerprint Launchpad reports for it; the keyserver only
# supplies the key material. The caller runs apt-get update.
add_ppa_source() {
	local ppa=$1 series=$2 json fingerprint keyring gpg_home rc got
	mkdir -p /etc/apt/keyrings
	rc=0
	json=$(lp_get "$LP_API/~$LP_USER/+archive/ubuntu/$ppa") || rc=$?
	case $rc in
	0) ;;
	44) die "ppa:$LP_USER/$ppa does not exist" ;;
	*) die "could not look up ppa:$LP_USER/$ppa on Launchpad" ;;
	esac
	fingerprint=$(jq -er '.signing_key_fingerprint | strings | select(test("^[0-9A-F]{40}$"))' <<<"$json") ||
		die "ppa:$LP_USER/$ppa has no signing key yet (nothing has been published to it)"
	keyring=/etc/apt/keyrings/ppa-$LP_USER-$ppa.gpg
	curl --fail --silent --show-error --location --retry 3 --connect-timeout 10 --max-time 60 \
		"https://keyserver.ubuntu.com/pks/lookup?op=get&options=mr&search=0x$fingerprint" |
		gpg --dearmor >"$keyring.new" || die "could not fetch key $fingerprint for ppa:$LP_USER/$ppa"
	gpg_home=$(mktemp -d)
	got=$(gpg --homedir "$gpg_home" --batch --with-colons --show-keys "$keyring.new" | awk -F: '$1 == "pub" { n++ } $1 == "fpr" && !f { f = $10 } END { print n + 0, f }')
	rm -rf -- "$gpg_home"
	[[ $got == "1 $fingerprint" ]] ||
		die "keyserver returned something other than exactly key $fingerprint for ppa:$LP_USER/$ppa (got: $got)"
	mv -- "$keyring.new" "$keyring"
	cat >"/etc/apt/sources.list.d/ppa-$LP_USER-$ppa.sources" <<SOURCES
Types: deb
URIs: https://ppa.launchpadcontent.net/$LP_USER/$ppa/ubuntu
Suites: $series
Components: main
Signed-By: $keyring
SOURCES
	log "added ppa:$LP_USER/$ppa (key $fingerprint)"
}

# remove_ppa_source PPA: undo add_ppa_source. The caller runs apt-get update.
remove_ppa_source() {
	rm -f -- "/etc/apt/sources.list.d/ppa-$LP_USER-$1.sources" "/etc/apt/keyrings/ppa-$LP_USER-$1.gpg"
}

# warn_unless_sorts_above_archive DSC VERSION [SERIES]: log a warning for each
# binary the source package builds that doesn't sort above a version apt can
# already see for it (the series' archive and any PPA sources). The build goes
# on: such a package waits in the PPA until a later version overtakes the
# series' own, as a backport of the Debian version the series ships would.
warn_unless_sorts_above_archive() {
	local dsc=$1 version=$2 series=${3:-} bin archive_version
	local -a binaries
	mapfile -t binaries < <(python3 -c '
import sys
from debian.deb822 import Dsc
with open(sys.argv[1]) as f:
    print("\n".join(b.strip() for b in Dsc(f)["Binary"].split(",") if b.strip()))
' "$dsc")
	((${#binaries[@]})) || die "$dsc lists no binary packages"
	for bin in "${binaries[@]}"; do
		while read -r archive_version; do
			[[ -n $archive_version ]] || continue
			# Debian's official Go backport can coexist with our rebuild.
			if [[ $series == trixie && $MANIFEST_PACKAGE == golang-1.27 &&
				$archive_version == *~bpo13+* ]]; then
				continue
			fi
			if dpkg --compare-versions "$version" gt "$archive_version"; then
				log "$bin: $version > $archive_version"
			else
				log "warning: $bin $version does not sort above $archive_version, which apt already offers; apt will keep choosing that one"
			fi
		done < <(apt-cache show "$bin" 2>/dev/null | sed -n 's/^Version: //p')
	done
}

# collect_source_package CHANGES OUTDIR: copy a _source.changes and the files
# it lists (from the same directory) to OUTDIR.
collect_source_package() {
	local changes=$1 outdir=$2 dir f
	dir=$(dirname "$changes")
	awk '/^Files:/ { in_files = 1; next } /^[^ ]/ { in_files = 0 } in_files { print $5 }' "$changes" |
		while read -r f; do cp -- "$dir/$f" "$outdir/"; done
	cp -- "$changes" "$outdir/"
	log "source package:"
	ls -l "$outdir" >&2
}

# ppa_file_sha256 LP_USER PPA FILE: the sha256 Launchpad records for FILE
# (SOURCE_UPSTREAM.orig*), read from the API, which has it as soon as the
# upload is accepted, without downloading the file. Prints nothing
# if no publication of that upstream version has FILE; returns lp_get's status
# if Launchpad cannot be asked.
ppa_file_sha256() {
	local lp_user=$1 ppa=$2 file=$3 source upstream json links link files sha
	source=${file%%_*}
	upstream=${file#*_}
	upstream=${upstream%%.orig*}
	json=$(lp_get "$LP_API/~$lp_user/+archive/ubuntu/$ppa" \
		--data-urlencode ws.op=getPublishedSources \
		--data-urlencode "source_name=$source" \
		--data-urlencode exact_match=true) || return $?
	# Only a publication of this upstream version can hold the file.
	links=$(jq -r --arg u "$upstream" '.entries[]
		| select(.source_package_version | sub("^[0-9]+:"; "") | startswith($u + "-"))
		| .self_link' <<<"$json") || return "$LP_TRANSIENT"
	for link in $links; do
		files=$(lp_get "$link" --data-urlencode ws.op=sourceFileUrls \
			--data-urlencode include_meta=true) || return $?
		sha=$(jq -r --arg f "$file" \
			'first(.[] | select(.url | endswith("/" + $f)) | .sha256) // empty' <<<"$files") ||
			return "$LP_TRANSIENT"
		if [[ -n $sha ]]; then
			printf '%s\n' "$sha"
			return 0
		fi
	done
}

# unpack_tarball TARBALL DIR: extract TARBALL to the new directory DIR, as
# dpkg-source extracts an orig tarball: a lone top-level directory, whatever
# its name, becomes DIR; otherwise DIR holds the top-level entries. Tarballs
# made elsewhere name that directory differently (Debian's fzf origs, from
# GitHub's API, use junegunn-fzf-<commit>/).
unpack_tarball() {
	local tarball=$1 dir=$2 tmp roots
	tmp=$(mktemp -d "$(dirname "$dir")/.unpack.XXXXXX")
	tar -xf "$tarball" -C "$tmp" --no-same-owner || die "could not unpack $(basename "$tarball")"
	mapfile -t roots < <(find "$tmp" -mindepth 1 -maxdepth 1)
	if ((${#roots[@]} == 1)) && [[ -d ${roots[0]} && ! -L ${roots[0]} ]]; then
		mv -- "${roots[0]}" "$dir"
		rmdir -- "$tmp"
	else
		mv -- "$tmp" "$dir"
	fi
}

# archive_file URL OUTPUT: fetch an archive's +files/NAME URL to OUTPUT and
# print the HTTP status. Launchpad serves it from Archive.getFileByName, the
# lookup the upload checks use, and redirects to the librarian for a file
# the archive has; 404 means it has none (lib/lp/services/librarian/
# browser.py, FileNavigationMixin.traverse_files).
archive_file() {
	curl --silent --show-error --location --connect-timeout 10 --max-time 600 \
		--retry 3 --header 'Cache-Control: no-cache' \
		--output "$2" --write-out '%{http_code}' "$1"
}

# rust_std_license_check DIR: DIR, a binary package's usr/share/doc/<package>/rust,
# holds what packaging/rust/rust-std-license.mk installs: the distribution's
# copyright file for Rust, with the MIT terms, and upstream Rust's COPYRIGHT, with its
# notice, in upstream/ (dh_compress may gzip it). Vendored crates' notices
# also name the Rust Project and carry MIT terms, so it checks for what only
# these files contain.
rust_std_license_check() {
	local dir=$1 f=$1/upstream/COPYRIGHT text
	grep -qx 'Upstream-Name: rust' "$dir/copyright" 2>/dev/null ||
		die "$dir/copyright: not the distribution's copyright file for Rust"
	if ! grep -qx 'License: MIT' "$dir/copyright" || ! grep -q 'Permission is hereby granted' "$dir/copyright"; then
		die "$dir/copyright: lacks the MIT terms"
	fi
	[[ -f $f ]] || f=$f.gz
	[[ -f $f ]] || die "$dir/upstream/COPYRIGHT: missing"
	if [[ $f == *.gz ]]; then text=$(gzip -dc -- "$f"); else text=$(<"$f"); fi
	[[ $text == *'Copyright (c) The Rust Project Contributors'* ]] ||
		die "$dir/upstream/COPYRIGHT: lacks upstream Rust's notice (Copyright (c) The Rust Project Contributors)"
}

# reuse_published_orig LP_USER PPA TARBALL TREE
# TARBALL is an orig tarball (or component) generated here, holding the
# directory TREE (e.g. rust-vendor). Launchpad accepts a file name once per
# archive and rejects a later upload whose file of the same name has other
# bytes. For an orig tarball it looks in the PPA, then in Ubuntu's primary
# archive, and the first that has the name decides (lib/lp/archiveuploader/
# dscfile.py, DSCFile._getFileByName). So when the PPA has TARBALL's name
# (an earlier upload of the same upstream version), or else Ubuntu does (a
# package Ubuntu has at this upstream version), replace TARBALL with those
# bytes when they hold the same files, and fail now when they don't, rather
# than at upload.
reuse_published_orig() {
	local lp_user=$1 ppa=$2 tarball=$3 tree=$4 name where published status extracted here there
	local recorded rc=0
	name=$(basename "$tarball")
	# The tarballs are deterministic, so the usual case (a rebuild of what
	# the PPA has) is settled by checksum, without needing Launchpad's file
	# server, which can fail for a while.
	recorded=$(ppa_file_sha256 "$lp_user" "$ppa" "$name") || rc=$?
	if ((rc)); then
		log "could not read $name's checksum from Launchpad; comparing contents instead"
		recorded=''
	elif [[ -n $recorded && $recorded == "$(sha256sum -- "$tarball" | cut -d' ' -f1)" ]]; then
		log "ppa:$lp_user/$ppa already has $name with the same bytes"
		return 0
	fi
	where="ppa:$lp_user/$ppa"
	published=$(mktemp)
	status=$(archive_file "https://launchpad.net/~$lp_user/+archive/ubuntu/$ppa/+files/$name" "$published") ||
		die "could not check $where for $name"
	if [[ $status == 404 && -n $recorded ]]; then
		die "Launchpad has $name with other bytes but did not serve it (HTTP 404), so its contents cannot be compared; run again later"
	fi
	if [[ $status == 404 ]]; then
		where="Ubuntu's primary archive"
		status=$(archive_file "https://launchpad.net/ubuntu/+archive/primary/+files/$name" "$published") ||
			die "could not check $where for $name"
		if [[ $status == 404 ]]; then
			rm -f -- "$published"
			log "neither ppa:$lp_user/$ppa nor $where has $name yet; using the one built here"
			return 0
		fi
	fi
	[[ $status == 200 ]] ||
		die "checking $where for $name: HTTP $status${recorded:+ (Launchpad has it with other bytes, so it must be compared; run again later)}"
	extracted=$(mktemp -d)
	unpack_tarball "$published" "$extracted/tree"
	if ! diff -r -- "$tree" "$extracted/tree" >&2; then
		die "$where already has $name with different contents, and Launchpad would reject this upload: the same file name must hold the same bytes (see the diff above)."
	fi
	# diff -r ignores modes. Launchpad allows only these bytes, so a mode
	# difference cannot be fixed here; name it in case the build then fails
	# with "Permission denied".
	here=$(cd "$tree" && find . -type f -perm -100 | sort)
	there=$(cd "$extracted/tree" && find . -type f -perm -100 | sort)
	if [[ $here != "$there" ]]; then
		log "warning: executable bits differ from $where's $name, which is what builds:"
		diff <(printf '%s\n' "$here") <(printf '%s\n' "$there") |
			sed -n "s|^< |  executable here only: |p; s|^> |  executable in $where only: |p" >&2 || true
	fi
	cp -- "$published" "$tarball"
	rm -rf -- "$published" "$extracted"
	log "reusing $name from $where (same contents)"
}
