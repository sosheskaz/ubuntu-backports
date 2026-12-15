# shellcheck shell=bash
# Helpers for SOURCE=crates-io (scripts/build-source-crates-io.sh): a crate
# version from crates.io, checked against the registry's index, becomes the
# orig tarball unchanged, and packages/PACKAGE/debian its debian/ directory.
# Source after common.sh; run from the repository root after manifest_load.

# The sparse index and the download host cargo itself uses for crates.io.
readonly CRATES_IO_INDEX=https://index.crates.io
readonly CRATES_IO_DL=https://static.crates.io/crates

# crates_io_get URL FILE: download URL to FILE over HTTPS.
crates_io_get() {
	curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
		--retry 3 --connect-timeout 10 --max-time 600 --output "$2" "$1"
}

# crates_io_index_path NAME -> NAME's file in the index, laid out as cargo
# expects (https://doc.rust-lang.org/cargo/reference/registry-index.html).
crates_io_index_path() {
	local name=${1,,}
	case ${#name} in
	1 | 2) printf '%s/%s\n' "${#name}" "$name" ;;
	3) printf '3/%s/%s\n' "${name:0:1}" "$name" ;;
	*) printf '%s/%s/%s\n' "${name:0:2}" "${name:2:2}" "$name" ;;
	esac
}

# crates_io_fetch FILE: download the manifest's crate version to FILE. The
# index must list that version, not yanked, with FILE's SHA-256, which is set
# as CRATE_SHA256. crates.io never replaces a published version, so this is
# what a manifest pin would check, without one to keep up to date. A release
# may carry build metadata (0.4.2+release.1) that Renovate drops from the
# manifest's version; CRATE_PUBLISHED_VERSION is the version as published.
# crates.io refuses a second release differing only in build metadata.
crates_io_fetch() {
	local out=$1 name=$MANIFEST_DEP_NAME version=$MANIFEST_RELEASE_VERSION index url entries entry cksum actual published
	index=$(mktemp)
	url="$CRATES_IO_INDEX/$(crates_io_index_path "$name")"
	crates_io_get "$url" "$index" || die "could not read $name's entry in the crates.io index ($url)"
	entries=$(jq -cs --arg v "$version" 'map(select((.vers | sub("\\+.*$"; "")) == $v))' "$index") ||
		die "$url is not a crates.io index file"
	case $(jq length <<<"$entries") in
	0) die "crates.io has no $name $version" ;;
	1) entry=$(jq -c '.[0]' <<<"$entries") ;;
	*) die "the crates.io index lists $name $version more than once ($(jq -r 'map(.vers) | join(", ")' <<<"$entries"))" ;;
	esac
	[[ $(jq -r .name <<<"$entry") == "$name" ]] ||
		die "crates.io names the crate $(jq -r .name <<<"$entry"), not $name; use that as depName"
	jq -e '.yanked == false' <<<"$entry" >/dev/null || die "crates.io has yanked $name $version"
	published=$(jq -r .vers <<<"$entry")
	[[ $published =~ ^$version(\+[0-9A-Za-z.-]+)?$ ]] || die "the crates.io index gives $name $version the invalid version '$published'"
	[[ $published == "$version" ]] || log "crates.io publishes $name $version as $published"
	cksum=$(jq -r .cksum <<<"$entry")
	[[ $cksum =~ $SHA256_RE ]] || die "the crates.io index gives $name $version the invalid checksum '$cksum'"

	url="$CRATES_IO_DL/$name/$name-$published.crate"
	log "fetching $url"
	crates_io_get "$url" "$out" || die "could not download $url"
	actual=$(sha256sum "$out" | cut -d' ' -f1)
	[[ $actual == "$cksum" ]] || die "$(basename "$url") has SHA-256 $actual, but the crates.io index lists $cksum"
	CRATE_SHA256=$cksum
	CRATE_PUBLISHED_VERSION=$published
}

# crates_io_debian_tree TREE VERSION SERIES: give the unpacked crate in TREE
# its debian/ directory: packaging/rust/debian (shared), then
# packages/PACKAGE/debian (its control, rules, copyright, ...), with the
# placeholders in debian/control filled, the crate's checksum in
# debian/cargo-checksum.json (dh-cargo's configure step copies it into the
# crate) and a changelog entry for VERSION on SERIES. Run after
# crates_io_fetch and changelog_identity.
crates_io_debian_tree() {
	local tree=$1 version=$2 series=$3 own="packages/$MANIFEST_PACKAGE/debian" control f
	local crate="$MANIFEST_DEP_NAME $MANIFEST_RELEASE_VERSION"
	[[ -f $tree/Cargo.lock ]] || die "$crate has no Cargo.lock; SOURCE=crates-io builds with the crates upstream locked"
	[[ ! -e $tree/debian && ! -L $tree/debian ]] ||
		die "$crate ships its own debian/ directory, which would mix with this repository's packaging"
	for f in control copyright rules; do
		[[ -f $own/$f ]] || die "$own/$f is missing (README \"Rust programs from crates.io\")"
	done
	[[ $CRATE_SHA256 =~ $SHA256_RE ]] || die "refusing to write '$CRATE_SHA256' to debian/cargo-checksum.json"
	cp -R packaging/rust/debian "$tree/debian"
	cp -R "$own/." "$tree/debian/"

	control=$(<"$tree/debian/control")
	control=${control//@MAINTAINER@/"$DEBFULLNAME <$DEBEMAIL>"}
	[[ ! $control =~ @[[:upper:]_]+@ ]] || die "$own/control: unknown placeholder ${BASH_REMATCH[0]}"
	printf '%s\n' "$control" >"$tree/debian/control"
	printf '{"package":"%s","files":{}}\n' "$CRATE_SHA256" >"$tree/debian/cargo-checksum.json"

	local published=${CRATE_PUBLISHED_VERSION:?crates_io_fetch sets it}
	cat >"$tree/debian/changelog" <<EOF
$MANIFEST_SOURCE_PACKAGE ($version) $series; urgency=medium

  * $MANIFEST_DEP_NAME $published from crates.io for $series, with the crates its Cargo.lock
    pins vendored. $MANIFEST_DEP_NAME-$published.crate has sha256
    $CRATE_SHA256.

 -- $DEBFULLNAME <$DEBEMAIL>  $(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')
EOF
}
