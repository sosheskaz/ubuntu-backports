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
# An Ubuntu versioned Rust toolchain: rustc-1.97 and cargo-1.97 install into
# /usr/lib/rust-1.97/bin.
readonly RUST_TOOLCHAIN_RE='^[0-9]+\.[0-9]+$'

# manifest_load PATH
# Sets MANIFEST_PACKAGE, MANIFEST_SUITE, MANIFEST_DEP_NAME,
# MANIFEST_DEBIAN_VERSION, MANIFEST_SOURCE, MANIFEST_SOURCE_PACKAGE,
# MANIFEST_RUST_VENDOR (0 or 1), MANIFEST_RUST_TOOLCHAIN (empty for the
# series' default rustc) and the array MANIFEST_SERIES. Exits non-zero with a
# message on any malformed input.
manifest_load() {
	local path=$1 line key value expect_version=0 series
	[[ -f $path ]] || die "$path: manifest not found"

	MANIFEST_PACKAGE=$(basename "$path" .env)
	[[ $MANIFEST_PACKAGE =~ $PACKAGE_NAME_RE ]] || die "$path: invalid package name '$MANIFEST_PACKAGE'"
	MANIFEST_SUITE='' MANIFEST_DEP_NAME='' MANIFEST_DEBIAN_VERSION=''
	MANIFEST_SOURCE='' MANIFEST_SOURCE_PACKAGE='' MANIFEST_SERIES=()
	MANIFEST_RUST_VENDOR=0 MANIFEST_RUST_TOOLCHAIN=''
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
		RUST_VENDOR) MANIFEST_RUST_VENDOR=$value ;;
		RUST_TOOLCHAIN) MANIFEST_RUST_TOOLCHAIN=$value ;;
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
	[[ $MANIFEST_RUST_VENDOR == [01] ]] || die "$path: RUST_VENDOR must be 0 or 1, not '$MANIFEST_RUST_VENDOR'"
	if [[ -n $MANIFEST_RUST_TOOLCHAIN ]]; then
		[[ $MANIFEST_RUST_TOOLCHAIN =~ $RUST_TOOLCHAIN_RE ]] ||
			die "$path: invalid RUST_TOOLCHAIN '$MANIFEST_RUST_TOOLCHAIN' (expected e.g. 1.97, for rustc-1.97)"
		# Archive crates are built for the series' default rustc; only a
		# vendored build can use a different one.
		((MANIFEST_RUST_VENDOR)) || die "$path: RUST_TOOLCHAIN requires RUST_VENDOR=1"
	fi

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
backport_version() {
	[[ $2 =~ ^[0-9]+\.[0-9]+$ ]] || die "invalid Ubuntu series version '$2'"
	printf '%s~bpo%s.1%s\n' "$1" "$2" "$PPA_SUFFIX"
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

# series_version SERIES -> e.g. 26.04. On Ubuntu SERIES itself, as in CI's
# ubuntu:SERIES containers, os-release has it and Launchpad needn't be up.
# Elsewhere it asks Launchpad, as backportpackage does, so any series works
# without a matching distro-info-data on the host.
# Assign the result before using it (v=$(series_version ...)); passing
# $(series_version ...) straight into another command would hide a failure.
series_version() {
	local json v rc=0
	[[ $1 =~ $SERIES_RE ]] || die "invalid series '$1'"
	if v=$(os_release_version "$1"); then
		printf '%s\n' "$v"
		return 0
	fi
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

# os_release_version SERIES -> this machine's VERSION_ID, if it runs Ubuntu
# SERIES; fails otherwise. ID must be ubuntu: a derivative can reuse Ubuntu's
# codename with its own version number. OS_RELEASE_FILE overrides the file.
os_release_version() {
	local key value id='' codename='' version=''
	[[ -r ${OS_RELEASE_FILE:-/etc/os-release} ]] || return 1
	while IFS='=' read -r key value; do
		value=${value#\"} value=${value%\"}
		case $key in
		ID) id=$value ;;
		VERSION_CODENAME) codename=$value ;;
		VERSION_ID) version=$value ;;
		esac
	done <"${OS_RELEASE_FILE:-/etc/os-release}"
	[[ $id == ubuntu && $codename == "$1" && $version =~ ^[0-9]+\.[0-9]+$ ]] || return 1
	printf '%s\n' "$version"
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

# ppa_file_sha256 LP_USER PPA_NAME FILE: the sha256 Launchpad records for FILE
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

# reuse_published_orig LP_USER PPA_NAME TARBALL TREE
# TARBALL is an orig component tarball generated here, holding the directory
# TREE (e.g. rust-vendor). Launchpad accepts a file name once per archive and
# rejects a later upload whose file of the same name has other bytes. If the
# PPA already has TARBALL's name (an earlier Debian revision of the same
# upstream version), replace TARBALL with the published bytes when they hold
# the same files, and fail now when they don't, rather than at upload.
reuse_published_orig() {
	local lp_user=$1 ppa=$2 tarball=$3 tree=$4 name url published status extracted here there
	local recorded rc=0
	name=$(basename "$tarball")
	# The vendor tarball is deterministic, so the usual case (a rebuild of what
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
	url="https://launchpad.net/~$lp_user/+archive/ubuntu/$ppa/+files/$name"
	published=$(mktemp)
	# +files/ redirects to the librarian for a file the archive has, else 404.
	if ! status=$(curl --silent --show-error --location --connect-timeout 10 --max-time 600 \
		--retry 3 --header 'Cache-Control: no-cache' \
		--output "$published" --write-out '%{http_code}' "$url"); then
		die "could not check ppa:$lp_user/$ppa for $name"
	fi
	case $status in
	404)
		rm -f -- "$published"
		if [[ -n $recorded ]]; then
			die "Launchpad has $name with other bytes but did not serve it (HTTP 404), so its contents cannot be compared; run again later"
		fi
		log "ppa:$lp_user/$ppa has no $name yet; using the one built here"
		return 0
		;;
	200) ;;
	*) die "checking ppa:$lp_user/$ppa for $name: HTTP $status${recorded:+ (Launchpad has it with other bytes, so it must be compared; run again later)}" ;;
	esac
	extracted=$(mktemp -d)
	tar -xf "$published" -C "$extracted"
	if ! diff -r -- "$tree" "$extracted/$(basename "$tree")" >&2; then
		die "ppa:$lp_user/$ppa already has $name with different contents, and Launchpad would reject this upload: the vendored crates for this upstream version changed (see the diff above)."
	fi
	# diff -r ignores modes. Launchpad allows only these bytes, so a mode
	# difference cannot be fixed here; name it in case the build then fails
	# with "Permission denied".
	here=$(cd "$tree" && find . -type f -perm -100 | sort)
	there=$(cd "$extracted/$(basename "$tree")" && find . -type f -perm -100 | sort)
	if [[ $here != "$there" ]]; then
		log "warning: executable bits differ from ppa:$lp_user/$ppa's $name, which is what builds:"
		diff <(printf '%s\n' "$here") <(printf '%s\n' "$there") |
			sed -n 's/^< /  executable here only: /p; s/^> /  executable in the PPA only: /p' >&2 || true
	fi
	cp -- "$published" "$tarball"
	rm -rf -- "$published" "$extracted"
	log "reusing $name from ppa:$lp_user/$ppa (same contents)"
}
