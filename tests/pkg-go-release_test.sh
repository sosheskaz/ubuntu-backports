#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

die() { printf '%s\n' "$*" >&2; exit 1; }

# shellcheck source=scripts/lib/pkg-build-ports.sh
. scripts/lib/pkg-build-ports.sh

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
packaging="$PWD/packaging/pkg"
overlay="$packaging/ports"
cache="$work/distfiles"
mkdir "$cache"

printf 'vendored release archive bytes\n' > "$work/release"
digest=$(shasum -a 256 "$work/release" | cut -d' ' -f1)
read -r size < <(wc -c < "$work/release")
plan=$(scripts/plan-pkg.sh)

fetch_https() {
	test "$1" = "https://github.com/sosheskaz/$id/releases/download/v$version/$archive" || return 1
	cp "$work/release" "$2"
}

# FreeBSD's sha256 -q interface on the other hosts that run the script suite.
sha256() {
	test "$1" = -q || return 1
	shasum -a 256 "$2" | cut -d' ' -f1
}

for channel in freebsd opnsense; do
	ports="$work/$channel"
	for id in healthchecksio-cli swys; do
		# Model the two fields Renovate changes in an upstream release update.
		version=1.5.2
		archive="${id}_${version}_source.tar.gz"
		entry=$(jq -ce --arg id "$id" --arg channel "$channel" --arg version "$version" --arg digest "$digest" '
			.channels[] | select(.id == $channel) | .packages[] | select(.id == $id) |
			.upstream = $version | .tag = ("v" + $version) | .sha256 = $digest
		' <<<"$plan")

		stage_port "$entry"
		port="$ports/sysutils/$id"
		grep -Fxq $'DISTVERSION=\t1.5.2' "$port/Makefile"
		grep -Fxq "SHA256 ($archive) = $digest" "$port/distinfo"
		grep -Fxq "SIZE ($archive) = $size" "$port/distinfo"
		cmp "$work/release" "$cache/$archive"
	done
done

rm "$cache/$archive"
printf 'different bytes\n' > "$work/release"
status=0
(stage_port "$entry") > "$work/error" 2>&1 || status=$?
[[ $status == 1 && ! -e $cache/$archive ]]
grep -Fq "SHA-256 mismatch for $archive" "$work/error"
