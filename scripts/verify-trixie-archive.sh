#!/usr/bin/env bash
# Verify the staged snapshot through the live APT endpoint in a fresh Trixie container.
set -euo pipefail
site=${1%/}/apt
signer=${2^^}
dist=$3/dists/sosheskaz-trixie

export DEBIAN_FRONTEND=noninteractive
apt-get update --error-on=any
apt-get install -y --no-install-recommends ca-certificates curl gpg

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
chmod 755 "$work"
cd "$work"

packages=$(awk '
	/^Package: / { package=$2 }
	/^Version: / && package !~ /-dbgsym$/ { print package "=" $2 }
' "$dist/main/binary-amd64/Packages")
sources=$(awk '
	/^Package: / { package=$2 }
	/^Version: / && result == "" { result=package "=" $2 }
	END { print result }
' "$dist/main/source/Sources")

# Exercise the stock-to-archive upgrade when htop is in the staged archive.
if grep -q '^htop=' <<<"$packages"; then
	apt-get install -y --no-install-recommends htop
	old_htop=$(dpkg-query -W -f='${Version}' htop)
fi

# Wait for the exact newly signed Release to reach the public site. Only a
# missing or older snapshot is a propagation delay. Transport and other HTTP
# failures should fail the check.
for attempt in {1..12}; do
	status=$(curl --silent --show-error --connect-timeout 10 --max-time 20 \
		--output InRelease --write-out '%{http_code}' "$site/dists/sosheskaz-trixie/InRelease")
	case $status in
	200) if cmp -s InRelease "$dist/InRelease"; then break; fi ;;
	404) ;;
	*) echo "archive InRelease returned HTTP $status" >&2; exit 1 ;;
	esac
	if ((attempt == 12)); then
		echo "public archive still does not serve the staged InRelease" >&2
		exit 1
	fi
	sleep 5
done

install -d /etc/apt/keyrings
curl --fail --silent --show-error "$site/archive-key.asc" >/etc/apt/keyrings/sosheskaz.asc
fingerprint=$(gpg --batch --with-colons --show-keys /etc/apt/keyrings/sosheskaz.asc |
	awk -F: '$1 == "pub" {n++} $1 == "fpr" && !f {f=$10} END {print n, f}')
[[ $fingerprint == "1 $signer" ]]
cat >/etc/apt/sources.list.d/sosheskaz.sources <<SOURCES
Types: deb deb-src
URIs: $site
Suites: sosheskaz-trixie
Components: main
Signed-By: /etc/apt/keyrings/sosheskaz.asc
SOURCES
apt-get update --error-on=any
# Verify the signed index that APT actually fetched, in case it reached a
# different edge than the propagation check.
indexes=(/var/lib/apt/lists/*_dists_sosheskaz-trixie_InRelease)
(("${#indexes[@]}" == 1))
cmp "${indexes[0]}" "$dist/InRelease"

install_packages=()
if [[ -n $packages ]]; then
	while IFS='=' read -r package version; do
		candidate=$(LC_ALL=C apt-cache policy "$package" | awk '$1 == "Candidate:" {print $2}')
		[[ $candidate == "$version" ]] || {
			echo "$package: candidate $candidate does not match staged version $version" >&2
			exit 1
		}
		install_packages+=("$package")
	done <<<"$packages"
	apt-get install -y --no-install-recommends "${install_packages[@]}"
	while IFS='=' read -r package version; do
		installed=$(dpkg-query -W -f='${Version}' "$package")
		[[ $installed == "$version" ]] || {
			echo "$package: installed version $installed does not match staged version $version" >&2
			exit 1
		}
	done <<<"$packages"
fi
if [[ -n ${old_htop:-} ]]; then
	dpkg --compare-versions "$(dpkg-query -W -f='${Version}' htop)" gt "$old_htop"
fi
if [[ -n $sources ]]; then
	apt-get source --download-only "$sources"
	files=("${sources%%=*}"_*.dsc)
	[[ -f ${files[0]} ]]
fi
