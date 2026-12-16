#!/usr/bin/env bash
# Install tooling with apt.
# Usage: setup-builder.sh build|upload [--cache-key]
#   build:  in a disposable ubuntu:<series> container, as root.
#   upload: on the GitHub-hosted runner (via sudo), so the signing key is only
#           ever handled by GitHub's runner image, not a pulled container.
#
# APT_CACHE_DIR, when set, keeps the downloaded packages there, where
# build.yml caches them between runs; the default archives directory won't do,
# because the ubuntu image's docker-clean empties it after every install.
# upload.yml must not set it: its job holds the signing key, so it installs
# only what it downloads itself. --cache-key prints that cache's key (and the
# prefix of older keys to start from) for $GITHUB_OUTPUT, and installs nothing.
set -euo pipefail

common=(ca-certificates curl jq)
case ${1:?usage: setup-builder.sh build|upload} in
# ubuntu-dev-tools: backportpackage. debian-archive-keyring: verifies Debian's
# signed Sources index so the fetched source is authenticated end to end.
# gnupg + dput-ng: the CI signing rehearsal (scripts/rehearse-upload.sh).
# dput-ng, not classic dput: ubuntu-dev-tools depends on it and it conflicts
# with dput, so the upload job uses it too and the rehearsal matches.
build)
	pkgs=("${common[@]}" devscripts dpkg-dev build-essential fakeroot debian-archive-keyring python3-debian gnupg)
	if [[ $(sed -n 's/^VERSION_CODENAME=//p' /etc/os-release) == trixie ]]; then
		pkgs+=(xz-utils)
	else
		pkgs+=(ubuntu-dev-tools dput-ng)
	fi
	;;
upload) pkgs=("${common[@]}" devscripts gnupg dput-ng) ;;
*) echo "unknown profile: $1" >&2 && exit 2 ;;
esac

if [[ ${2:-} == --cache-key ]]; then
	# The key changes weekly so updated packages get saved; a restored older
	# cache still saves most of the download.
	codename=$(sed -n 's/^VERSION_CODENAME=//p' /etc/os-release)
	prefix="apt-$codename-$(dpkg --print-architecture)-$1-$(printf '%s\n' "${pkgs[@]}" | sha256sum | cut -c1-12)-"
	printf 'prefix=%s\nkey=%s%s\n' "$prefix" "$prefix" "$(date -u +%G-%V)"
	exit 0
fi
[[ $# -eq 1 ]] || { echo "usage: setup-builder.sh build|upload [--cache-key]" >&2 && exit 2; }

apt_opts=()
if [[ -n ${APT_CACHE_DIR:-} ]]; then
	mkdir -p "$APT_CACHE_DIR/partial"
	apt_opts=(-o "Dir::Cache::Archives=$(cd "$APT_CACHE_DIR" && pwd)/")
fi

sudo=()
((EUID == 0)) || sudo=(sudo)

update_build_indexes() {
	local output status delay
	local -a refresh=()
	for delay in 5 15 30; do
		if output=$("${sudo[@]}" env LC_ALL=C DEBIAN_FRONTEND=noninteractive \
			apt-get update "${refresh[@]}" 2>&1); then
			printf '%s\n' "$output"
			return
		else
			status=$?
		fi
		printf '%s\n' "$output" >&2
		[[ $output == *'Mirror sync in progress?'* ]] || return "$status"
		printf 'Retrying the APT index refresh in %s seconds.\n' "$delay" >&2
		# Ask HTTP caches for fresh metadata and indexes. APT still verifies both.
		refresh=(-o Acquire::http::No-Cache=true)
		sleep "$delay"
	done
	"${sudo[@]}" env LC_ALL=C DEBIAN_FRONTEND=noninteractive apt-get update "${refresh[@]}"
}

# No --error-on=any here: hosted runners carry third-party apt sources whose
# transient failures don't matter. build-source.sh applies it to the update
# that authenticates the Debian source.
if [[ $1 == build ]]; then
	update_build_indexes
else
	"${sudo[@]}" env DEBIAN_FRONTEND=noninteractive apt-get update
fi
"${sudo[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install "${apt_opts[@]}" -y --no-install-recommends "${pkgs[@]}"
if [[ $1 == build && $(sed -n 's/^VERSION_CODENAME=//p' /etc/os-release) == trixie ]]; then
	"${sudo[@]}" tee /etc/apt/sources.list.d/trixie-backports.sources >/dev/null <<'SOURCES'
Types: deb
URIs: https://deb.debian.org/debian
Suites: trixie-backports
Components: main
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
SOURCES
	"${sudo[@]}" apt-get update --error-on=any
fi
if ((${#apt_opts[@]})); then
	# Drop packages the archive no longer has, so the cache doesn't grow with
	# every update.
	"${sudo[@]}" apt-get "${apt_opts[@]}" autoclean
fi
