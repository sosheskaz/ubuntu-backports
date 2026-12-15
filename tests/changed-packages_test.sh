#!/usr/bin/env bash
# Examples and tests for scripts/changed-packages.sh, the build-matrix planner
# that build.yml and upload.yml call. Each test runs it in a scratch git repo
# holding a copy of scripts/ and its own packages/.
set -euo pipefail
repo_root=$(cd "$(dirname "$0")/.." && pwd)

# --- Examples: how the workflows use the planner -----------------------------

example_pr_bumping_one_manifest_builds_that_package() {
	new_repo
	add_manifest htop resolute
	add_manifest btop resolute
	commit "initial"
	git switch -q -c renovate/htop
	bump_version htop 3.5.4-1
	commit "deps: update htop"

	assert_eq '{"include":[{"package":"htop","series":"resolute","ppa":"backports"}]}' \
		"$(scripts/changed-packages.sh --base main)"
}

example_pr_touching_no_manifest_builds_nothing() {
	new_repo
	add_manifest htop resolute
	commit "initial"
	git switch -q -c docs
	echo "docs" >README.md
	commit "docs: readme"

	assert_eq '{"include":[]}' "$(scripts/changed-packages.sh --base main)"
}

example_manual_run_selects_one_or_all_packages() {
	new_repo
	add_manifest htop resolute
	add_manifest btop "resolute questing"
	commit "initial"

	assert_eq '{"include":[{"package":"htop","series":"resolute","ppa":"backports"}]}' \
		"$(scripts/changed-packages.sh --package htop)"
	assert_eq '{"include":[{"package":"btop","series":"resolute","ppa":"backports"},{"package":"btop","series":"questing","ppa":"backports"},{"package":"htop","series":"resolute","ppa":"backports"}]}' \
		"$(scripts/changed-packages.sh --all)"
}

example_each_target_names_the_ppa_it_uploads_to() {
	new_repo
	add_manifest htop resolute
	add_go_manifest swys "resolute stonking"
	commit "initial"

	assert_eq '{"include":[{"package":"htop","series":"resolute","ppa":"backports"},{"package":"swys","series":"resolute","ppa":"ppa"},{"package":"swys","series":"stonking","ppa":"ppa"}]}' \
		"$(scripts/changed-packages.sh --all)"
}

example_dual_target_package_has_distinct_build_and_upload_plans() {
	new_repo
	add_manifest htop "resolute trixie"
	commit "initial"

	assert_eq '[["htop","resolute"],["htop","trixie"]]' \
		"$(scripts/changed-packages.sh --package htop | jq -c '[.include[] | [.package,.series]]')"
	assert_eq '["resolute"]' "$(scripts/changed-packages.sh --all --ubuntu-only | jq -c '[.include[].series]')"
	assert_eq '["trixie"]' "$(scripts/changed-packages.sh --all --trixie-only | jq -c '[.include[].series]')"
}

example_build_matrix_uses_the_image_for_each_series() {
	new_repo
	add_manifest htop "resolute trixie questing"
	commit "initial"

	matrix=$(scripts/changed-packages.sh --package htop --with-image)
	assert_eq '["ubuntu:resolute","debian:trixie","ubuntu:questing"]' \
		"$(jq -c '[.include[].image | split("@")[0]]' <<<"$matrix")"
	jq -e '[.include[0:2][].image] | all(test("@sha256:[a-f0-9]{64}$"))' <<<"$matrix" >/dev/null
}

# --- Diff edge cases ---------------------------------------------------------

test_two_changed_manifests_build_both() {
	new_repo
	add_manifest htop resolute
	add_manifest btop resolute
	commit "initial"
	git switch -q -c two
	bump_version htop 3.5.4-1
	bump_version btop 1.4.0-1
	commit "two bumps"

	assert_eq '{"include":[{"package":"btop","series":"resolute","ppa":"backports"},{"package":"htop","series":"resolute","ppa":"backports"}]}' \
		"$(scripts/changed-packages.sh --base main)"
}

test_deleted_manifest_is_skipped() {
	new_repo
	add_manifest htop resolute
	add_manifest btop resolute
	commit "initial"
	git switch -q -c drop
	git rm -q packages/btop.env packages/btop.smoke.sh
	commit "drop btop"

	assert_eq '{"include":[]}' "$(scripts/changed-packages.sh --base main)"
}

test_renamed_manifest_builds_new_name() {
	new_repo
	add_manifest htop resolute
	commit "initial"
	git switch -q -c rename
	git mv packages/htop.env packages/htop-renamed.env
	commit "rename"

	assert_eq '{"include":[{"package":"htop-renamed","series":"resolute","ppa":"backports"}]}' \
		"$(scripts/changed-packages.sh --base main)"
}

test_smoke_script_change_rebuilds_its_package() {
	new_repo
	add_manifest htop resolute
	commit "initial"
	git switch -q -c smoke
	echo "# tweak" >>packages/htop.smoke.sh
	commit "smoke"

	assert_eq '{"include":[{"package":"htop","series":"resolute","ppa":"backports"}]}' \
		"$(scripts/changed-packages.sh --base main)"
}

test_packaging_change_rebuilds_its_package() {
	new_repo
	add_manifest htop resolute
	add_go_manifest swys resolute
	commit "initial"
	git switch -q -c packaging
	printf 'README.md\n' >packages/swys/debian/docs
	commit "packaging"

	assert_eq '{"include":[{"package":"swys","series":"resolute","ppa":"ppa"}]}' \
		"$(scripts/changed-packages.sh --base main)"
}

# The manifest stays, so the build must run and fail on the missing file
# rather than pass by building nothing.
test_deleted_packaging_file_rebuilds_its_package() {
	new_repo
	add_manifest htop resolute
	add_go_manifest swys resolute
	commit "initial"
	git switch -q -c drop-control
	git rm -q packages/swys/debian/control
	commit "drop control"

	assert_eq '{"include":[{"package":"swys","series":"resolute","ppa":"ppa"}]}' \
		"$(scripts/changed-packages.sh --base main)"
}

test_vendored_notice_deletion_still_rebuilds_its_package() {
	new_repo
	add_manifest dust resolute
	printf 'notice\n' >packages/dust.vendor-copyright
	commit "initial"
	git switch -q -c notices
	git rm -q packages/dust.vendor-copyright
	commit "remove notices"
	assert_eq '{"include":[{"package":"dust","series":"resolute","ppa":"backports"}]}' \
		"$(scripts/changed-packages.sh --base main)"
}

test_pipeline_change_rebuilds_everything_only_when_requested() {
	new_repo
	add_manifest htop resolute
	add_manifest btop resolute
	commit "initial"
	git switch -q -c pipeline
	echo "# tweak" >>scripts/build-source.sh
	commit "pipeline"

	assert_eq '{"include":[]}' "$(scripts/changed-packages.sh --base main)"
	assert_eq '{"include":[{"package":"btop","series":"resolute","ppa":"backports"},{"package":"htop","series":"resolute","ppa":"backports"}]}' \
		"$(scripts/changed-packages.sh --base main --rebuild-all-on scripts/)"
}

test_first_push_of_a_branch_selects_everything() {
	new_repo
	add_manifest htop resolute
	commit "initial"

	assert_eq '{"include":[{"package":"htop","series":"resolute","ppa":"backports"}]}' \
		"$(scripts/changed-packages.sh --base 0000000000000000000000000000000000000000)"
}

test_unknown_package_is_an_error() {
	new_repo
	add_manifest htop resolute
	commit "initial"

	assert_fails "no manifest packages/nope.env" scripts/changed-packages.sh --package nope
	assert_fails "invalid package name" scripts/changed-packages.sh --package '../etc'
}

# --- Manifest parser ---------------------------------------------------------

test_manifest_errors_name_the_problem() {
	new_repo
	add_manifest htop resolute
	commit "initial"

	write_manifest htop $'# renovate: suite=forky depName=htop\n\nDEBIAN_VERSION=3.5.3-1\nSOURCE=debian-backport\nPPA=backports\nSERIES=resolute'
	assert_fails "must be the line right after" scripts/changed-packages.sh --package htop

	write_manifest htop $'# renovate: suite=forky depName=htop\nDEBIAN_VERSION="3.5.3-1"\nSOURCE=debian-backport\nPPA=backports\nSERIES=resolute'
	assert_fails "invalid DEBIAN_VERSION" scripts/changed-packages.sh --package htop

	write_manifest htop $'# renovate: suite=forky depName=htop\nDEBIAN_VERSION=3.5.3-1\nSOURCE=upstream-tarball\nPPA=backports\nSERIES=resolute'
	assert_fails "unsupported SOURCE" scripts/changed-packages.sh --package htop

	write_manifest htop $'# renovate: suite=forky depName=htop\nDEBIAN_VERSION=3.5.3-1\nSOURCE=debian-backport\nPPA=backports\nSERIES=resolute\nPATCHES=yes'
	assert_fails "unknown key PATCHES" scripts/changed-packages.sh --package htop

	write_manifest htop $'DEBIAN_VERSION=3.5.3-1\nSOURCE=debian-backport\nPPA=backports\nSERIES=resolute'
	assert_fails "missing '# renovate:" scripts/changed-packages.sh --package htop

	write_manifest htop $'# renovate: suite=forky depName=htop\nDEBIAN_VERSION=3.5.3-1\nSOURCE=debian-backport\nPPA=backports\nSERIES='
	assert_fails "SERIES is empty" scripts/changed-packages.sh --package htop

	write_manifest htop $'# renovate: suite=forky depName=htop\nDEBIAN_VERSION=3.5.3-1\nSOURCE=debian-backport\nPPA=backports\nSERIES=$(touch /tmp/pwned)'
	assert_fails "invalid series" scripts/changed-packages.sh --package htop

	write_manifest htop $'# renovate: suite=forky depName=htop\nDEBIAN_VERSION=3.5.3-1\nSOURCE=debian-backport\nSERIES=resolute'
	assert_fails "PPA must name one of this repository's PPAs" scripts/changed-packages.sh --package htop

	write_manifest htop $'# renovate: suite=forky depName=htop\nDEBIAN_VERSION=3.5.3-1\nSOURCE=debian-backport\nPPA=sosheskaz/backports\nSERIES=resolute'
	assert_fails "PPA must name one of this repository's PPAs" scripts/changed-packages.sh --package htop

	write_manifest htop $'# renovate: suite=forky depName=htop\nDEBIAN_VERSION=3.5.3-1\nSOURCE=debian-backport\nPPA=backports\nREVISION=2\nSERIES=resolute'
	assert_fails "REVISION is not for SOURCE=debian-backport; PPA_REVISION republishes one" scripts/changed-packages.sh --package htop

	write_manifest htop $'# renovate: suite=forky depName=htop\nDEBIAN_VERSION=3.5.3-1\nSOURCE=debian-backport\nPPA=backports\nSERIES=resolute\nRUST_VENDOR=yes'
	assert_fails "RUST_VENDOR must be 0 or 1" scripts/changed-packages.sh --package htop

	write_manifest htop $'# renovate: suite=forky depName=htop\nDEBIAN_VERSION=3.5.3-1\nSOURCE=debian-backport\nPPA=backports\nSERIES=resolute\nRUST_TOOLCHAIN=1.97'
	assert_fails "RUST_TOOLCHAIN requires RUST_VENDOR=1" scripts/changed-packages.sh --package htop

	local revision
	for revision in '' 0 01 -1 1.5; do
		write_manifest htop $'# renovate: suite=forky depName=htop\nDEBIAN_VERSION=3.5.3-1\nSOURCE=debian-backport\nPPA=backports\nSERIES=resolute\nPPA_REVISION='"$revision"
		assert_fails "PPA_REVISION must be a positive integer" scripts/changed-packages.sh --package htop
	done
	write_manifest htop $'# renovate: suite=forky depName=htop\nDEBIAN_VERSION=3.5.3-1\nSOURCE=debian-backport\nSERIES=resolute\nDEBIAN_SNAPSHOT=latest'
	assert_fails "DEBIAN_SNAPSHOT must be a UTC timestamp" scripts/changed-packages.sh --package htop

	write_manifest htop $'# renovate: suite=forky depName=htop\nDEBIAN_VERSION=3.5.3-1\nSOURCE=debian-backport\nPPA=backports\nSERIES=resolute\nRUST_VENDOR=1\nRUST_TOOLCHAIN=latest'
	assert_fails "invalid RUST_TOOLCHAIN" scripts/changed-packages.sh --package htop

	write_manifest htop $'# renovate: suite=forky depName=htop\nDEBIAN_VERSION=3.5.3-1\nSOURCE=debian-backport\nPPA=backports\nSERIES=resolute\nRUST_VENDOR_BUILD_DEPENDS=libpcre2-dev'
	assert_fails "RUST_VENDOR_BUILD_DEPENDS requires RUST_VENDOR=1" scripts/changed-packages.sh --package htop

	write_manifest htop $'# renovate: suite=forky depName=htop\nDEBIAN_VERSION=3.5.3-1\nSOURCE=debian-backport\nPPA=backports\nSERIES=resolute\nRUST_VENDOR=1\nRUST_VENDOR_BUILD_DEPENDS="libpcre2-dev, pkgconf"'
	assert_fails "invalid package name 'libpcre2-dev,' in RUST_VENDOR_BUILD_DEPENDS" scripts/changed-packages.sh --package htop
}

test_go_release_manifest_errors_name_the_problem() {
	new_repo
	local comment='# renovate: datasource=github-release-attachments depName=sosheskaz/swys'
	local rest=$'SOURCE=go-release\nPPA=ppa\nSERIES=resolute'

	# Renovate matches the tag and the digest as one block.
	write_manifest swys "$comment"$'\nUPSTREAM_TAG=v0.5.1\n\nSOURCE_SHA256='"$SHA"$'\n'"$rest"
	assert_fails "SOURCE_SHA256= must be the line right after UPSTREAM_TAG=" scripts/changed-packages.sh --package swys

	write_manifest swys "$comment"$'\nUPSTREAM_TAG=v0.5.1'
	assert_fails "SOURCE_SHA256= must be the line right after UPSTREAM_TAG=" scripts/changed-packages.sh --package swys

	write_manifest swys "$comment"$'\nUPSTREAM_TAG="v0.5.1"\nSOURCE_SHA256='"$SHA"$'\n'"$rest"
	assert_fails "invalid UPSTREAM_TAG" scripts/changed-packages.sh --package swys

	write_manifest swys "$comment"$'\nUPSTREAM_TAG=v0.5.1\nSOURCE_SHA256='"${SHA:0:40}"$'\n'"$rest"
	assert_fails "invalid SOURCE_SHA256" scripts/changed-packages.sh --package swys

	write_manifest swys $'# renovate: datasource=github-release-attachments depName=swys\nUPSTREAM_TAG=v0.5.1\nSOURCE_SHA256='"$SHA"$'\n'"$rest"
	assert_fails "invalid depName 'swys' (expected <owner>/<repo>)" scripts/changed-packages.sh --package swys

	write_manifest swys $'# renovate: suite=forky depName=swys\nDEBIAN_VERSION=0.5.1-1\n'"$rest"
	assert_fails "missing '# renovate: datasource=github-release-attachments" scripts/changed-packages.sh --package swys

	write_manifest swys "$comment"$'\nUPSTREAM_TAG=v0.5.1\nSOURCE_SHA256='"$SHA"$'\n'"$rest"$'\nSOURCE_PACKAGE=swys-src'
	assert_fails "are for SOURCE=debian-backport" scripts/changed-packages.sh --package swys

	write_manifest swys "$comment"$'\nUPSTREAM_TAG=v0.5.1\nSOURCE_SHA256='"$SHA"$'\n'"$rest"$'\nREVISION=0'
	assert_fails "invalid REVISION" scripts/changed-packages.sh --package swys

	write_manifest swys "$comment"$'\nUPSTREAM_TAG=v0.5.1\nSOURCE_SHA256='"$SHA"$'\n'"$rest"$'\nRUST_VENDOR=1'
	assert_fails "SOURCE_PACKAGE and RUST_VENDOR are for SOURCE=debian-backport" scripts/changed-packages.sh --package swys

	write_manifest swys "$comment"$'\nUPSTREAM_TAG=v0.5.1\nSOURCE_SHA256='"$SHA"$'\n'"$rest"$'\nRUST_TOOLCHAIN=1.97'
	assert_fails "RUST_TOOLCHAIN is for SOURCE=debian-backport or crates-io" scripts/changed-packages.sh --package swys
}

test_manifest_accepts_epochs_and_source_package_override() {
	new_repo
	write_manifest libfoo-bin $'# renovate: suite=sid depName=libfoo-bin\nDEBIAN_VERSION=1:2.0~rc1-3\nSOURCE=debian-backport\nPPA=backports\nSERIES="resolute"\nSOURCE_PACKAGE=libfoo'
	commit "initial"

	(
		# shellcheck source=scripts/lib/common.sh
		. scripts/lib/common.sh
		manifest_load packages/libfoo-bin.env
		assert_eq "sid libfoo-bin libfoo 1:2.0~rc1-3 resolute" \
			"$MANIFEST_SUITE $MANIFEST_DEP_NAME $MANIFEST_SOURCE_PACKAGE $MANIFEST_DEBIAN_VERSION ${MANIFEST_SERIES[*]}"
		assert_eq "2.0~rc1" "$(upstream_version "$MANIFEST_DEBIAN_VERSION")"
		assert_eq "2.0~rc1-3" "$(version_without_epoch "$MANIFEST_DEBIAN_VERSION")"
		assert_eq "1:2.0~rc1-3~bpo26.04.1~ppa1" "$(manifest_version 26.04)"
		# Not a vendored Rust package unless the manifest says so.
		assert_eq "0 ''" "$MANIFEST_RUST_VENDOR '$MANIFEST_RUST_TOOLCHAIN'"
	)
}

test_manifest_accepts_vendored_rust_with_a_versioned_toolchain() {
	new_repo
	write_manifest dust $'# renovate: suite=forky depName=du-dust\nDEBIAN_VERSION=1.2.7-1\nDEBIAN_SNAPSHOT=20261211T000000Z\nSOURCE=debian-backport\nPPA=backports\nSOURCE_PACKAGE=rust-du-dust\nSERIES="resolute"\nRUST_VENDOR=1\nRUST_TOOLCHAIN=1.97'
	commit "initial"

	(
		# shellcheck source=scripts/lib/common.sh
		. scripts/lib/common.sh
		manifest_load packages/dust.env
		assert_eq "rust-du-dust 1 1.97" "$MANIFEST_SOURCE_PACKAGE $MANIFEST_RUST_VENDOR $MANIFEST_RUST_TOOLCHAIN"
		assert_eq 20261211T000000Z "$MANIFEST_DEBIAN_SNAPSHOT"
	)
}

test_manifest_reads_the_system_libraries_vendored_crates_link() {
	new_repo
	write_manifest ripgrep $'# renovate: suite=forky depName=ripgrep\nDEBIAN_VERSION=16.0.0-1\nSOURCE=debian-backport\nPPA=backports\nSOURCE_PACKAGE=rust-ripgrep\nSERIES="resolute"\nRUST_VENDOR=1\nRUST_VENDOR_BUILD_DEPENDS="libpcre2-dev pkgconf"'
	commit "initial"

	(
		# shellcheck source=scripts/lib/common.sh
		. scripts/lib/common.sh
		manifest_load packages/ripgrep.env
		assert_eq "libpcre2-dev pkgconf" "$MANIFEST_RUST_VENDOR_BUILD_DEPENDS"
	)
}

# Regression: build-source.sh once wrote a relative OUTDIR after cd'ing into
# its work directory, so the next step found no source package.
test_abs_dir_resolves_against_callers_directory() {
	new_repo
	mkdir -p sub
	(
		cd sub
		# shellcheck source=scripts/lib/common.sh
		. ../scripts/lib/common.sh
		assert_eq "$scratch/sub/out/source" "$(abs_dir out/source --create)"
		[[ -d out/source ]]
		assert_fails "no such directory" abs_dir missing
	)
}

# --- Fixtures ----------------------------------------------------------------

new_repo() {
	scratch=$(mktemp -d)
	cd "$scratch"
	git init -q -b main
	git config user.email test@example.invalid
	git config user.name test
	git config commit.gpgsign false
	cp -R "$repo_root/scripts" scripts
	mkdir packages
}

write_manifest() { printf '%s\n' "$2" >"packages/$1.env"; }

add_manifest() {
	write_manifest "$1" "# renovate: suite=forky depName=$1
DEBIAN_VERSION=1.0-1
SOURCE=debian-backport
PPA=backports
SERIES=\"$2\""
	printf '#!/bin/sh\n%s --version\n' "$1" >"packages/$1.smoke.sh"
}

readonly SHA=5b1d1a9553d82b6ec4c3791aa85c882698c49b662d26ae0d3483d55131644d16

add_go_manifest() {
	write_manifest "$1" "# renovate: datasource=github-release-attachments depName=sosheskaz/$1
UPSTREAM_TAG=v0.5.1
SOURCE_SHA256=$SHA
SOURCE=go-release
PPA=ppa
SERIES=\"$2\""
	mkdir -p "packages/$1/debian"
	printf 'Source: %s\n' "$1" >"packages/$1/debian/control"
}

bump_version() { sed -i.bak "s/^DEBIAN_VERSION=.*/DEBIAN_VERSION=$2/" "packages/$1.env" && rm "packages/$1.env.bak"; }

commit() { git add -A && git commit -q -m "$1"; }

assert_eq() {
	if [[ $1 != "$2" ]]; then
		printf '  expected: %s\n  actual:   %s\n' "$1" "$2" >&2
		return 1
	fi
}

assert_fails() {
	local want=$1 out
	shift
	if out=$("$@" 2>&1); then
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
