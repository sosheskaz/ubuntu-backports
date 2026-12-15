#!/usr/bin/env bash
# Examples and tests for SOURCE=crates-io: how a manifest becomes package
# versions, how the crate is fetched and checked against the crates.io index,
# and the debian/ directory build-source-crates-io.sh adds before
# rust-vendor.sh vendors the crates. Each test runs in a scratch copy of
# scripts/, packaging/ and packages/; crates.io is a local directory.
set -euo pipefail
repo_root=$(cd "$(dirname "$0")/.." && pwd)

# --- Examples ----------------------------------------------------------------

example_a_crate_version_gets_one_version_per_series() {
	new_checkout
	write_crate_manifest lolcrab 0.4.1
	load lolcrab

	assert_eq "0.4.1-0ppa1~ubuntu26.04.1" "$(manifest_version 26.04)"
	assert_eq "0.4.1-0ppa1~ubuntu26.10.1" "$(manifest_version 26.10)"
	assert_eq "0.4.1" "$MANIFEST_RELEASE_VERSION"
	assert_eq "lolcrab" "$MANIFEST_SOURCE_PACKAGE"
	assert_eq "lolcrab" "$MANIFEST_DEP_NAME"
	# The crates in its Cargo.lock are always vendored, with the series'
	# default rustc unless RUST_TOOLCHAIN says otherwise.
	assert_eq 1 "$MANIFEST_RUST_VENDOR"
	assert_eq "" "$MANIFEST_RUST_TOOLCHAIN"
}

example_the_crate_checked_against_the_index_is_the_orig_tarball() {
	new_checkout
	write_crate_manifest lolcrab 0.4.1
	load lolcrab
	publish_crate lolcrab 0.4.1

	crates_io_fetch lolcrab_0.4.1.orig.tar.gz

	# The index entry first, for the checksum, then the crate it describes.
	assert_eq "https://index.crates.io/lo/lc/lolcrab
https://static.crates.io/crates/lolcrab/lolcrab-0.4.1.crate" "$(<requests)"
	# The .crate's bytes, unchanged: the index's checksum is the orig's.
	cmp registry/static.crates.io/crates/lolcrab/lolcrab-0.4.1.crate lolcrab_0.4.1.orig.tar.gz
	assert_eq "$(sha256sum lolcrab_0.4.1.orig.tar.gz | cut -d' ' -f1)" "$CRATE_SHA256"
}

example_a_release_with_build_metadata_is_found_by_the_version_renovate_writes() {
	new_checkout
	# Renovate drops build metadata, so it proposes 0.4.2 for this release.
	write_crate_manifest lolcrab 0.4.2
	load lolcrab
	publish_crate lolcrab 0.4.2+release.1

	crates_io_fetch lolcrab_0.4.2.orig.tar.gz

	assert_eq "https://index.crates.io/lo/lc/lolcrab
https://static.crates.io/crates/lolcrab/lolcrab-0.4.2+release.1.crate" "$(<requests)"
	assert_eq "0.4.2+release.1" "$CRATE_PUBLISHED_VERSION"
	# Build metadata does not order versions; Debian's leaves it out.
	assert_eq "0.4.2-0ppa1~ubuntu26.04.1" "$(manifest_version 26.04)"
	unpack_tarball lolcrab_0.4.2.orig.tar.gz tree
	DEBFULLNAME='Pat Packager' DEBEMAIL=pat@example.invalid
	crates_io_debian_tree tree 0.4.2-0ppa1~ubuntu26.04.1 resolute
	assert_eq "  * lolcrab 0.4.2+release.1 from crates.io for resolute, with the crates its Cargo.lock
    pins vendored. lolcrab-0.4.2+release.1.crate has sha256" "$(sed -n 3,4p tree/debian/changelog)"
}

example_the_debian_tree_names_the_crate_and_its_checksum() {
	new_checkout
	write_crate_manifest lolcrab 0.4.1
	load lolcrab
	publish_crate lolcrab 0.4.1
	crates_io_fetch lolcrab_0.4.1.orig.tar.gz
	unpack_tarball lolcrab_0.4.1.orig.tar.gz tree
	DEBFULLNAME='Pat Packager' DEBEMAIL=pat@example.invalid

	crates_io_debian_tree tree 0.4.1-0ppa1~ubuntu26.04.1 resolute

	# lolcrab's own packaging, with the shared source format.
	cmp packages/lolcrab/debian/rules tree/debian/rules
	cmp packages/lolcrab/debian/copyright tree/debian/copyright
	grep -qx 'Maintainer: Pat Packager <pat@example.invalid>' tree/debian/control
	assert_eq "3.0 (quilt)" "$(<tree/debian/source/format)"
	# dh-cargo's configure step copies it into the crate.
	assert_eq "{\"package\":\"$CRATE_SHA256\",\"files\":{}}" "$(<tree/debian/cargo-checksum.json)"
	assert_eq "lolcrab (0.4.1-0ppa1~ubuntu26.04.1) resolute; urgency=medium

  * lolcrab 0.4.1 from crates.io for resolute, with the crates its Cargo.lock
    pins vendored. lolcrab-0.4.1.crate has sha256
    $CRATE_SHA256." "$(head -n 5 tree/debian/changelog)"
	grep -q '^ -- Pat Packager <pat@example.invalid>  [A-Z][a-z][a-z], [0-9][0-9] ' tree/debian/changelog
}

# --- Manifests ---------------------------------------------------------------

test_revision_and_toolchain() {
	new_checkout
	write_crate_manifest lolcrab 1.0.0 $'\nREVISION=2\nRUST_TOOLCHAIN=1.97'
	load lolcrab
	assert_eq "1.0.0-0ppa2~ubuntu26.04.1" "$(manifest_version 26.04)"
	assert_eq "1.97" "$MANIFEST_RUST_TOOLCHAIN"
}

test_manifest_errors() {
	new_checkout
	write_crate_manifest lolcrab 0.4
	assert_fails "invalid CRATE_VERSION '0.4'" load lolcrab
	# dpkg cannot order every semver pre-release as semver does: after
	# 1.0.0-rc, Renovate would offer 1.0.0-rc-fix, which would sort lower.
	write_crate_manifest lolcrab 1.0.0-rc
	assert_fails "CRATE_VERSION 1.0.0-rc is a pre-release" load lolcrab
	write_crate_manifest lolcrab 1.0.0-rc-fix
	assert_fails "CRATE_VERSION 1.0.0-rc-fix is a pre-release" load lolcrab
	# Renovate writes versions without build metadata; the index has it.
	write_crate_manifest lolcrab 0.4.2+release.1
	assert_fails "CRATE_VERSION 0.4.2+release.1 has build metadata; write 0.4.2" load lolcrab
	# Renovate's \S+ would capture quotes, so the version is read as written.
	write_crate_manifest lolcrab '"0.4.1"'
	assert_fails "invalid CRATE_VERSION '\"0.4.1\"'" load lolcrab
	write_crate_manifest 'lol.crab' 0.4.1
	assert_fails "invalid depName 'lol.crab'" load lol.crab
	write_crate_manifest lolcrab 0.4.1 $'\nRUST_TOOLCHAIN=1.97.0'
	assert_fails "invalid RUST_TOOLCHAIN '1.97.0'" load lolcrab
	write_crate_manifest lolcrab 0.4.1 $'\nREVISION=0'
	assert_fails "invalid REVISION '0'" load lolcrab
	# Always vendored, so the key would only mislead.
	write_crate_manifest lolcrab 0.4.1 $'\nRUST_VENDOR=1'
	assert_fails "RUST_VENDOR is for SOURCE=debian-backport" load lolcrab
	write_crate_manifest lolcrab 0.4.1 $'\nDEBIAN_VERSION=0.4.1-1'
	assert_fails "are for SOURCE=debian-backport" load lolcrab
	write_crate_manifest lolcrab 0.4.1 $'\nPPA_REVISION=2'
	assert_fails "PPA_REVISION and DEBIAN_SNAPSHOT are for SOURCE=debian-backport" load lolcrab
	write_crate_manifest lolcrab 0.4.1 $'\nUPSTREAM_TAG=v0.4.1'
	assert_fails "UPSTREAM_TAG and SOURCE_SHA256 are for SOURCE=go-release or go-upstream" load lolcrab
	write_crate_manifest lolcrab 0.4.1 $'\nGO_TOOLCHAIN=1.26'
	assert_fails "UPSTREAM_COMMIT and GO_TOOLCHAIN are for SOURCE=go-upstream" load lolcrab
	printf '%s\n' '# renovate: datasource=crate depName=lolcrab' 'CRATE_VERSION=0.4.1' 'SOURCE=crates-io' \
		'PPA=backports' 'SERIES="resolute trixie"' >packages/lolcrab.env
	assert_fails "SOURCE=crates-io builds for Ubuntu series only, not trixie" load lolcrab

	# Renovate's matcher needs the version right after the comment.
	printf '%s\n' '# renovate: datasource=crate depName=lolcrab' 'SOURCE=crates-io' 'CRATE_VERSION=0.4.1' \
		'PPA=backports' 'SERIES=resolute' >packages/lolcrab.env
	assert_fails "CRATE_VERSION= must be the line right after the '# renovate:' comment" load lolcrab
	printf '%s\n' 'CRATE_VERSION=0.4.1' 'SOURCE=crates-io' 'PPA=backports' 'SERIES=resolute' >packages/lolcrab.env
	assert_fails "missing '# renovate: datasource=crate depName=<crate>' comment" load lolcrab
}

test_crate_keys_are_refused_elsewhere() {
	new_checkout
	printf '%s\n' '# renovate: suite=forky depName=htop' 'DEBIAN_VERSION=3.5.3-1' 'SOURCE=debian-backport' \
		'PPA=backports' 'SERIES=resolute' 'CRATE_VERSION=0.4.1' >packages/htop.env
	assert_fails "CRATE_VERSION is for SOURCE=crates-io" load htop

	printf '%s\n' '# renovate: datasource=crate depName=lolcrab' 'CRATE_VERSION=0.4.1' 'SOURCE=go-upstream' \
		'PPA=backports' 'SERIES=resolute' >packages/lolcrab.env
	assert_fails "missing '# renovate: datasource=github-releases" load lolcrab
}

# --- The crates.io index -----------------------------------------------------

test_index_paths_follow_cargos_layout() {
	new_checkout
	assert_eq "1/a" "$(crates_io_index_path a)"
	assert_eq "2/ab" "$(crates_io_index_path ab)"
	assert_eq "3/a/abc" "$(crates_io_index_path abc)"
	assert_eq "se/rd/serde_json" "$(crates_io_index_path serde_json)"
	# The index is lowercase; the name in its entry keeps the crate's case.
	assert_eq "in/fl/inflector" "$(crates_io_index_path Inflector)"
}

test_a_yanked_missing_or_altered_crate_is_refused() {
	new_checkout
	write_crate_manifest lolcrab 0.4.1
	load lolcrab
	publish_crate lolcrab 0.4.0
	assert_fails "crates.io has no lolcrab 0.4.1" crates_io_fetch orig.tar.gz

	publish_crate lolcrab 0.4.1 true
	assert_fails "crates.io has yanked lolcrab 0.4.1" crates_io_fetch orig.tar.gz

	# crates.io refuses a second release that differs only in build metadata.
	rm -r registry
	publish_crate lolcrab 0.4.1
	publish_crate lolcrab 0.4.1+other
	assert_fails "the crates.io index lists lolcrab 0.4.1 more than once (0.4.1, 0.4.1+other)" crates_io_fetch orig.tar.gz

	rm -r registry
	publish_crate lolcrab 0.4.1
	printf 'x' >>registry/static.crates.io/crates/lolcrab/lolcrab-0.4.1.crate
	assert_fails "but the crates.io index lists" crates_io_fetch orig.tar.gz

	printf '%s\n' '# renovate: datasource=crate depName=LolCrab' 'CRATE_VERSION=0.4.1' 'SOURCE=crates-io' \
		'PPA=backports' 'SERIES=resolute' >packages/lolcrab.env
	load lolcrab
	assert_fails "crates.io names the crate lolcrab, not LolCrab" crates_io_fetch orig.tar.gz
}

test_an_unreachable_index_is_an_error() {
	new_checkout
	write_crate_manifest lolcrab 0.4.1
	load lolcrab
	assert_fails "could not read lolcrab's entry in the crates.io index" crates_io_fetch orig.tar.gz
}

# --- The crate's tree --------------------------------------------------------

test_a_crate_without_cargo_lock_or_with_its_own_debian_is_refused() {
	new_checkout
	write_crate_manifest lolcrab 0.4.1
	load lolcrab
	CRATE_SHA256=$(printf 'ab%.0s' {1..32}) DEBFULLNAME='Pat Packager' DEBEMAIL=pat@example.invalid
	mkdir tree
	assert_fails "lolcrab 0.4.1 has no Cargo.lock" crates_io_debian_tree tree 0.4.1-0ppa1~ubuntu26.04.1 resolute
	touch tree/Cargo.lock
	# Even a dangling symlink would be in the way.
	ln -s nowhere tree/debian
	assert_fails "lolcrab 0.4.1 ships its own debian/" crates_io_debian_tree tree 0.4.1-0ppa1~ubuntu26.04.1 resolute
	rm tree/debian
	rm -r packages/lolcrab
	assert_fails "packages/lolcrab/debian/control is missing" crates_io_debian_tree tree 0.4.1-0ppa1~ubuntu26.04.1 resolute
}

# --- Fixtures ----------------------------------------------------------------

new_checkout() {
	scratch=$(mktemp -d)
	cd "$scratch"
	cp -R "$repo_root/scripts" "$repo_root/packaging" "$repo_root/packages" .
	rm -f packages/*.env
	# shellcheck source=scripts/lib/common.sh
	. scripts/lib/common.sh
	# shellcheck source=scripts/lib/crates_io.sh
	. scripts/lib/crates_io.sh
	# crates.io, as a directory: registry/<host>/<path>.
	crates_io_get() {
		printf '%s\n' "$1" >>requests
		cp -- "registry/${1#https://}" "$2" 2>/dev/null
	}
}

# write_crate_manifest NAME VERSION [EXTRA_LINES]
write_crate_manifest() {
	printf '%s\n' "# renovate: datasource=crate depName=$1" "CRATE_VERSION=$2" 'SOURCE=crates-io' \
		'PPA=backports' "SERIES=\"resolute stonking\"${3:-}" >"packages/$1.env"
}

load() { manifest_load "packages/$1.env"; }

# publish_crate NAME VERSION [YANKED]: a .crate under registry/ and its line in
# the index, as crates.io serves them.
publish_crate() {
	local name=$1 version=$2 yanked=${3:-false} src crate cksum index
	src=$(mktemp -d)
	mkdir -p "$src/$name-$version/src"
	printf '[package]\nname = "%s"\nversion = "%s"\n' "$name" "$version" >"$src/$name-$version/Cargo.toml"
	printf 'version = 4\n' >"$src/$name-$version/Cargo.lock"
	printf 'fn main() {}\n' >"$src/$name-$version/src/main.rs"
	crate="registry/static.crates.io/crates/$name/$name-$version.crate"
	mkdir -p "$(dirname "$crate")"
	tar -C "$src" -czf "$crate" "$name-$version"
	cksum=$(sha256sum "$crate" | cut -d' ' -f1)
	index="registry/index.crates.io/$(crates_io_index_path "$name")"
	mkdir -p "$(dirname "$index")"
	jq -cn --arg n "$name" --arg v "$version" --arg c "$cksum" --argjson y "$yanked" \
		'{name: $n, vers: $v, deps: [], cksum: $c, features: {}, yanked: $y}' >>"$index"
}

assert_eq() {
	if [[ $1 != "$2" ]]; then
		printf '  expected: %s\n  actual:   %s\n' "$1" "$2" >&2
		return 1
	fi
}

assert_fails() {
	local want=$1 out
	shift
	if out=$( ("$@") 2>&1); then
		printf '  expected failure mentioning %q, but it succeeded: %s\n' "$want" "$out" >&2
		return 1
	fi
	if [[ $out != *"$want"* ]]; then
		printf '  expected error mentioning %q, got: %s\n' "$want" "$out" >&2
		return 1
	fi
}

# --- Runner ------------------------------------------------------------------

failures=0
err=$(mktemp)
# Run tests in file order (examples first); declare -F would sort them.
mapfile -t tests < <(grep -oE '^(example|test)_[a-z0-9_]+\(\)' "$0" | tr -d '()')
for t in "${tests[@]}"; do
	# Not in an `if`: set -e must stay active inside the test function.
	set +e
	(
		set -e
		"$t"
	) >/dev/null 2>"$err"
	status=$?
	set -e
	if ((status == 0)); then
		printf 'ok   %s\n' "$t"
	else
		printf 'FAIL %s\n' "$t"
		sed 's/^/     /' "$err"
		failures=$((failures + 1))
	fi
done
((failures == 0)) || {
	printf '%d failing\n' "$failures"
	exit 1
}
printf 'all %d passed\n' "${#tests[@]}"
