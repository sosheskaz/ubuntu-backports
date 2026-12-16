#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

# shellcheck source=scripts/lib/pkg-build-ports.sh
. scripts/lib/pkg-build-ports.sh

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
jail="$work/jail"
packages_all="$work/packages/All"
seed_dir="$work/aux"
version=1.99.1_4
mkdir -p "$jail/usr/include/sys" "$packages_all" "$seed_dir/repos" "$seed_dir/db" "$seed_dir/All"
echo '#define __FreeBSD_version 1501000' > "$jail/usr/include/sys/param.h"

# The real pkg command verifies the signed catalog and payload. This double
# exercises the handoff from its isolated output directory into Poudriere.
pkg-static() {
	[[ $* == "-R $seed_dir/repos -o PKG_DBDIR=$seed_dir/db fetch -y -r OPNsense-aux -o $seed_dir rust-$version" ]] || return 2
	return "$fetch_status"
}

make_candidate() {
	jq -n --arg version "$version" --arg abi "$1" --arg osversion "$2" '{
		name:"rust", origin:"lang/rust", version:$version, abi:$abi, prefix:"/usr/local",
		annotations:{FreeBSD_version:$osversion}
	}' > "$seed_dir/+COMPACT_MANIFEST"
	tar -cf "$seed_dir/All/rust-$version.pkg" -C "$seed_dir" +COMPACT_MANIFEST
}

fetch_status=0
make_candidate FreeBSD:15:amd64 1501000
cp "$seed_dir/All/rust-$version.pkg" "$seed_dir/All/uncurated.pkg"
seed_opnsense_rust "$seed_dir" "$version"
cmp "$seed_dir/All/rust-$version.pkg" "$packages_all/rust-$version.pkg"
[[ ! -e $packages_all/uncurated.pkg ]]

rm "$packages_all/rust-$version.pkg"
make_candidate FreeBSD:15:amd64 1502000
seed_opnsense_rust "$seed_dir" "$version"
[[ ! -e $packages_all/rust-$version.pkg ]]

make_candidate FreeBSD:15:amd64 1501000
fetch_status=1
seed_opnsense_rust "$seed_dir" "$version"
[[ ! -e $packages_all/rust-$version.pkg ]]
