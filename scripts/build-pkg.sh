#!/usr/bin/env bash
# Build one amd64 catalog on a disposable FreeBSD guest using isolated jails.
set -euo pipefail
export LC_ALL=C

die() {
	printf '%s\n' "$*" >&2
	exit 1
}

[[ $# == 3 ]] || die 'usage: build-pkg.sh {freebsd|opnsense} PLAN_JSON OUTPUT'
channel=$1
plan=$2
output=$3
[[ $channel == freebsd || $channel == opnsense ]] || die "unknown pkg channel '$channel'"
[[ $(uname -s)/$(uname -m) == FreeBSD/amd64 && $EUID == 0 ]] ||
	die 'build-pkg.sh requires root on a disposable FreeBSD amd64 VM'
for command in curl git jq make poudriere sha256; do
	command -v "$command" >/dev/null || die "missing build tool: $command"
done

script_dir=$(cd "$(dirname "$0")" && pwd)
packaging="$(dirname "$script_dir")/packaging/pkg"
overlay="$packaging/ports"
# shellcheck source=scripts/lib/pkg-build-ports.sh
. "$script_dir/lib/pkg-build-ports.sh"

# Validate the paths and bmake inputs before allowing them into the ports tree
# or passing them to a privileged builder.
entries=$(jq -cer --arg channel "$channel" '
	.channels[] | select(.id == $channel) | .packages
	| select(length > 0 and (map(.id) | length == (unique | length)))
	| select(all(.[];
		(.id | test("^[a-z0-9][a-z0-9.-]*$")) and
		(.name | test("^[a-z0-9][a-z0-9-]*$")) and
		(.origin | test("^[a-z0-9][a-z0-9-]*/[a-z0-9][a-z0-9-]*$")) and
		(.upstream | test("^[0-9][a-zA-Z0-9.]*$")) and
		(.version | test("^[0-9][a-zA-Z0-9._,]*$")) and
		(.revision | tostring | test("^(0|[1-9][0-9]*)$"))))' "$plan")
[[ $entries != *$'\n'* ]] || die "duplicate '$channel' entries in the plan"

[[ ! -e $output ]] || die "output already exists: $output"
mkdir -p "$(dirname "$output")"
output="$(cd "$(dirname "$output")" && pwd -P)/$(basename "$output")"

# Keep Poudriere's jail/config distinct from other invocations on the host.
# Its scripts require paths without shell metacharacters or whitespace.
work=$(mktemp -d "${PKG_BUILD_ROOT:-/var/tmp}/bsd-backports.XXXXXXXX")
[[ $work =~ ^/[A-Za-z0-9_./-]+$ ]] || die "unsupported builder path: $work"
ports="$work/ports"
etc="$work/etc"
cache="$work/distfiles"
jail="$work/jail"
packages_all="$work/poudriere/data/packages/backports-archive/All"
mkdir -p "$etc/poudriere.d" "$cache"
df -h "$work"
poudriere_cmd=(poudriere -e "$etc")
jail_created=false
cleanup() {
	local result=$? log count=0
	trap - EXIT
	if ((result != 0)); then
		# The hosted guest is discarded on failure. Copy the useful part of
		# each failing port's log into the workflow log before jail cleanup.
		for log in "$work"/poudriere/data/logs/bulk/backports-archive/latest/logs/errors/*.log; do
			[[ -r $log ]] || continue
			printf '\nFailed port %s (last 80 lines)\n' "${log##*/}" >&2
			tail -n 80 "$log" >&2
			((++count < 5)) || break
		done
	fi
	if [[ $jail_created == true ]] && ! "${poudriere_cmd[@]}" jail -d -j backports; then
		printf 'Could not remove build jail. Workspace kept at %s\n' "$work" >&2
		exit 1
	fi
	if ((result == 0)); then
		chflags -R noschg,nouchg "$work"
		rm -rf -- "$work"
	else
		printf 'Build failed. Diagnostic files are at %s\n' "$work" >&2
	fi
	exit "$result"
}
trap cleanup EXIT

published_names=$(jq -r 'map(.name) | join(" ")' <<<"$entries")
cat >"$etc/poudriere.conf" <<CONF
NO_ZFS=yes
NOLINUX=yes
FREEBSD_HOST=https://download.FreeBSD.org
# The archive builds amd64 userspace packages against headers in base.txz.
NO_SRC=yes
NO_LIB32=yes
BASEFS=$work/poudriere
DISTFILES_CACHE=$cache
RESOLV_CONF=/etc/resolv.conf
USE_TMPFS=no
NO_RESTRICTED=no
ALLOW_MAKE_JOBS=yes
PARALLEL_JOBS=2
MUTUALLY_EXCLUSIVE_BUILD_PACKAGES="llvm* rust* gcc*"
# Packages we publish must come from our staged recipes, even if the native
# repository has the same version and build options.
PACKAGE_FETCH_BLACKLIST="$published_names"
CONF

if [[ $channel == opnsense ]]; then
	ports_checkout opnsense/ports "$OPNSENSE_PORTS" "$ports"
	ports_checkout opnsense/tools "$OPNSENSE_TOOLS" "$work/tools"
	# Poudriere prepares /wrkdirs for unprivileged extraction. The appliance
	# tools' stand-alone WRKDIRPREFIX would send extraction to /usr/obj.
	make -s -C "$work/tools" make.conf ROOTDIR="$work" SETTINGS=26.7 SRCDIR=/usr/src |
		sed -E '/^WRKDIRPREFIX[[:space:]]*=/d' >"$etc/poudriere.d/make.conf"
	# The OPNsense base and ports defaults keep the app packages compatible
	# with the appliance's base and native library options.
	fetch_https "https://pkg.opnsense.org/FreeBSD:15:amd64/26.7/sets/base-26.7.11-amd64.txz" "$work/base.txz"
	[[ $(sha256 -q "$work/base.txz") == "$OPNSENSE_BASE_SHA256" ]] ||
		die 'OPNsense 26.7.11 base digest mismatch'
	jail_method="tar=$work/base.txz"
	# Keep the OPNsense Rust port options so its auxiliary package can match.
	printf '%s\n' 'PKG_ORIGIN=opnsense/pkg' >>"$etc/poudriere.d/make.conf"
	package_repository=https://pkg.opnsense.org/FreeBSD:15:amd64/26.7/latest
	repo_fingerprints=/usr/share/keys/pkg-opnsense
else
	ports_checkout freebsd/freebsd-ports "$FREEBSD_PORTS" "$ports"
	jail_method=http
	package_repository=https://pkg.freebsd.org/FreeBSD:15:amd64/quarterly
	repo_fingerprints=/usr/share/keys/pkg
fi

cat >>"$etc/poudriere.d/make.conf" <<'CONF'
# Keep packages usable on the full amd64 target baseline and normalize mtimes.
CPUTYPE=
SOURCE_DATE_EPOCH=1797292800
MAKE_ENV+=SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH}
CONF

cp -R "$overlay/Mk/." "$ports/Mk"
while IFS= read -r entry; do
	stage_port "$entry"
done < <(jq -c '.[]' <<<"$entries")
jq -r '.[].origin' <<<"$entries" >"$work/origins"

# Include the standard pkg port as a transitive dependency only. The curated
# output below never contains pkg itself or any other dependency packages.
"${poudriere_cmd[@]}" ports -c -p archive -m null -M "$ports"
"${poudriere_cmd[@]}" jail -c -j backports -v 15.1-RELEASE -a amd64 -m "$jail_method" -M "$jail"
jail_created=true

if [[ $channel == opnsense ]]; then
	mkdir -p "$jail$repo_fingerprints/trusted" "$jail$repo_fingerprints/revoked"
	install -m 0644 "$packaging/fingerprints/pkg.opnsense.org.20260608" "$jail$repo_fingerprints/trusted/"
fi
[[ -d $jail$repo_fingerprints/trusted && -d $jail$repo_fingerprints/revoked ]] || die 'missing native repository fingerprints'

# Both the base pkg bootstrap and pkg-static read this directory after
# Poudriere's generated /etc/pkg config. Keep the unsigned generated URL local
# and unusable so missing this override can only fall back to source builds.
mkdir -p "$jail/usr/local/etc/pkg/repos"
repo_config="$jail/usr/local/etc/pkg/repos/backports-dependencies.conf"
cat >"$repo_config" <<'CONF'
FreeBSD: { enabled: false }
FreeBSD-kmods: { enabled: false }
FreeBSD-ports: { enabled: false }
FreeBSD-ports-kmods: { enabled: false }
FreeBSD-base: { enabled: false }
pkgbase: { enabled: false }
CONF

write_signed_repo() {
	local name=$1 url=$2 fingerprints=$3 priority=$4
	cat <<-CONF
	$name: {
		url: "$url",
		mirror_type: "none",
		signature_type: "fingerprints",
		fingerprints: "$fingerprints",
		priority: $priority,
		enabled: true
	}
	CONF
}
# Poudriere checks ABI, version, options and dependencies before reusing a
# package. Dependencies missing from the native repository build locally.
# The signing workflow builds the catalog later from only the published packages.
bulk=(env SOURCE_DATE_EPOCH=1797292800 "${poudriere_cmd[@]}" bulk -N -b file:///nonexistent -j backports -p archive)
write_signed_repo Poudriere "$package_repository" "$repo_fingerprints" 10 >>"$repo_config"
printf 'Checking for matching signed dependencies from %s\n' "$package_repository"
if [[ $channel == opnsense ]]; then
	# Leave the main feed first for pkg bootstrap. Aux has no pkg package.
	aux_repository="${package_repository%/latest}/aux"
	write_signed_repo OPNsense-aux "$aux_repository" "$repo_fingerprints" 0 >>"$repo_config"
	printf 'Checking for matching signed dependencies from %s\n' "$aux_repository"
fi

baseline='' baseline_env='' build_entries=$entries
read_build_environment() {
	local host_release jail_release builder client repository archive
	host_release=$(freebsd-version -kru) || return 1
	jail_release=$(chroot "$jail" /bin/freebsd-version -u) || return 1
	builder=$(pkg query '%v' poudriere) || return 1
	client=$(pkg --version) || return 1
	[[ -n $host_release && -n $jail_release && -n $builder && -n $client ]] || return 1
	printf '%s\n' "$channel" "$host_release" "$jail_release" "$builder" "$client"
	for repository in "$package_repository" "${aux_repository:-}"; do
		[[ -n $repository ]] || continue
		archive="$work/native-catalog.pkg"
		curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 10 \
			--max-time 30 --output "$archive" "$repository/data.pkg" || return 1
		sha256 -q "$archive" || return 1
	done
}
if [[ ${PKG_RECORD_BASELINE:-false} == true ||
	(${PKG_REUSE_BASELINE:-false} == true && -f pkg-baseline/baseline-env) ]]; then
	if ! baseline_env=$(read_build_environment); then
		baseline_env=
		printf 'Native build inputs could not be fingerprinted. Building without baseline reuse.\n'
	fi
fi
if [[ ${PKG_REUSE_BASELINE:-false} == true && -n $baseline_env && -f pkg-baseline/baseline-env &&
	$baseline_env == "$(cat pkg-baseline/baseline-env)" && ${PKG_RECORD_BASELINE:-false} != true ]]; then
	baseline=pkg-baseline
	# Match the independent CLI allowlist in scripts/pkg-baseline.py.
	rebuild=$(jq -Rn '[inputs | select(. == "swys" or . == "healthchecksio-cli")]' <"$baseline/rebuild")
	build_entries=$(jq -c --argjson rebuild "$rebuild" '
		map(select(.id as $id | $rebuild | index($id))) | select(length > 0)
	' <<<"$entries")
	[[ -n $build_entries ]] || die 'the verified baseline does not identify a package to rebuild'
	jq -r '.[].origin' <<<"$build_entries" >"$work/origins"
	printf 'Reusing verified %s packages; rebuilding %s.\n' "$channel" "$(jq -r 'map(.id) | join(", ")' <<<"$build_entries")"
elif [[ ${PKG_REUSE_BASELINE:-false} == true && -f pkg-baseline/baseline-env ]]; then
	printf 'Native build inputs differ from the baseline. Building the full channel.\n'
fi

if [[ $channel == opnsense && -z $baseline ]]; then
	# The published curl still references an older zstd. Build the Rust runtime
	# dependencies first so the compiler can pass Poudriere's recursive check.
	"${bulk[@]}" -B rust-runtime ftp/curl security/openssl
	# pkg rquery resolves dependency versions within one catalog. Curl and
	# OpenSSL are in latest, so Poudriere's remote check cannot match aux Rust.
	# Fetch the signed archive directly so Poudriere can check its manifest.
	seed_dir="$work/rust-aux"
	mkdir -p "$seed_dir/repos" "$seed_dir/db"
	write_signed_repo OPNsense-aux "$aux_repository" "$jail$repo_fingerprints" 0 >"$seed_dir/repos/aux.conf"
	seed_opnsense_rust "$seed_dir" "$OPNSENSE_RUST_VERSION"
fi
# Only the final bulk exports packages and source bundles. Clean its entire
# repository, including the private Rust runtime dependencies from above.
"${bulk[@]}" -R -f "$work/origins"

# Use a sibling staging directory so incomplete results cannot be uploaded.
staging=$(mktemp -d "$(dirname "$output")/.pkg-build.XXXXXXXX")
if [[ -n $baseline ]]; then
	cp -R "$baseline/packages" "$staging/packages"
	if [[ -d $baseline/sources ]]; then cp -R "$baseline/sources" "$staging/sources"; fi
fi
while IFS= read -r entry; do
	collect_port "$entry"
done < <(jq -c '.[]' <<<"$build_entries")
if [[ ${PKG_RECORD_BASELINE:-false} == true ]]; then
	graph="$work/poudriere/data/logs/bulk/backports-archive/latest/.poudriere.pkg_deps%"
	if [[ -n $baseline_env && -s $graph ]] &&
		after=$(read_build_environment) && [[ $after == "$baseline_env" ]]; then
		# Poudriere logs parent/dependency package-name pairs for the full graph,
		# which includes build dependencies absent from the package manifests.
		jq -r '.[] | select(.id == "swys" or .id == "healthchecksio-cli")
			| [.id, (.name + "-" + .version)] | @tsv' <<<"$entries" |
			awk 'NR == FNR { has_deps[$1] = 1; used[$2] = 1; next }
				has_deps[$2] && !used[$2] { print $1 }' "$graph" - >"$staging/baseline-leaves"
		cp "$plan" "$staging/baseline-plan.json"
		printf '%s\n' "$baseline_env" >"$staging/baseline-env"
	else
		printf 'Could not verify stable native inputs. This build will not supply a reusable baseline.\n'
	fi
fi
mv "$staging" "$output"
