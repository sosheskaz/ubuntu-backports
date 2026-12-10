#!/usr/bin/env bash
# Examples and tests for SOURCE=go-upstream: how a manifest becomes package
# versions, how the toolchain pin relates to go.mod, how the tag is fetched
# and bound to its commit, and the debian/ directory
# build-source-go-upstream.sh adds. Each test runs in a scratch copy of
# scripts/, packaging/ and packages/; git fixtures are local file:// repos.
set -euo pipefail
repo_root=$(cd "$(dirname "$0")/.." && pwd)

# --- Examples ----------------------------------------------------------------

example_a_tag_gets_one_version_per_series() {
	new_checkout
	write_upstream_manifest fzf v0.75.0 "$(printf 'c7%.0s' {1..20})"
	load fzf

	assert_eq "0.75.0-0ppa1~ubuntu26.04.1" "$(manifest_version 26.04)"
	assert_eq "0.75.0-0ppa1~ubuntu26.10.1" "$(manifest_version 26.10)"
	assert_eq "0.75.0" "$MANIFEST_RELEASE_VERSION"
	assert_eq "0.75.0" "$MANIFEST_UPSTREAM_VERSION"
	assert_eq "fzf" "$MANIFEST_SOURCE_PACKAGE"
	assert_eq "junegunn/fzf" "$MANIFEST_DEP_NAME"
	assert_eq "1.26" "$MANIFEST_GO_TOOLCHAIN"
}

example_the_pinned_toolchain_builds_a_module_needing_an_older_go() {
	new_checkout
	write_upstream_manifest fzf v0.75.0 "$(printf 'c7%.0s' {1..20})"
	load fzf
	printf 'module github.com/junegunn/fzf\n\ngo 1.23.0\n' >go.mod

	go_toolchain_pin go.mod

	# Any golang-1.26-go satisfies go 1.23.0, so no version constraint.
	assert_eq "golang-1.26-go" "$GO_TOOLCHAIN_DEPENDS"
	assert_eq "golang-1.26-go" "$GO_TOOLCHAIN_PACKAGE"
	assert_eq "/usr/lib/go-1.26/bin/go" "$GO_TOOLCHAIN_BIN"
}

example_the_tag_is_fetched_and_archived_as_the_orig_tarball() {
	new_checkout
	upstream_repo upstream v0.75.0
	write_upstream_manifest fzf v0.75.0 "$(tag_commit upstream v0.75.0)"
	load fzf

	go_upstream_fetch "file://$PWD/upstream" repo
	go_upstream_orig repo fzf_0.75.0.orig.tar.gz

	# One top-level directory, PACKAGE-VERSION, holding the tagged tree.
	assert_eq "fzf-0.75.0/
fzf-0.75.0/go.mod
fzf-0.75.0/main.go" "$(tar -tzf fzf_0.75.0.orig.tar.gz | sort)"
	# The same commit always gives the same bytes.
	go_upstream_orig repo again.tar.gz
	cmp fzf_0.75.0.orig.tar.gz again.tar.gz
}

example_the_debian_tree_names_the_tag_and_commit() {
	new_checkout
	local commit
	commit=$(printf 'c7%.0s' {1..20})
	write_upstream_manifest fzf v0.75.0 "$commit"
	load fzf
	mkdir tree
	printf 'module github.com/junegunn/fzf\n\ngo 1.23.0\n' >tree/go.mod
	go_toolchain_pin tree/go.mod
	DEBFULLNAME='Pat Packager' DEBEMAIL=pat@example.invalid

	go_upstream_debian_tree tree 0.75.0-0ppa1~ubuntu26.04.1 resolute

	# fzf's own rules replace the shared ones.
	cmp packages/fzf/debian/rules tree/debian/rules
	grep -qx 'Build-Depends: debhelper-compat (= 13), golang-1.26-go' tree/debian/control
	assert_eq "GO := /usr/lib/go-1.26/bin/go
GO_TOOLCHAIN_PACKAGE := golang-1.26-go
GO_MODULE := github.com/junegunn/fzf
GO_RELEASE_VERSION := 0.75.0
GO_UPSTREAM_COMMIT := $commit" "$(grep -v '^#' tree/debian/go.mk)"
	assert_eq "fzf (0.75.0-0ppa1~ubuntu26.04.1) resolute; urgency=medium

  * junegunn/fzf v0.75.0 for resolute, built from the tag's commit
    $commit with its Go modules vendored." "$(head -n 4 tree/debian/changelog)"
	grep -q '^ -- Pat Packager <pat@example.invalid>  [A-Z][a-z][a-z], [0-9][0-9] ' tree/debian/changelog
	[[ $(<tree/debian/changelog) != *sha256* ]]
}

# --- Manifests ---------------------------------------------------------------

test_revision_and_pre_release_versions() {
	new_checkout
	write_upstream_manifest fzf v1.0.0-rc.1 "$(printf 'ab%.0s' {1..20})" $'\nREVISION=2'
	load fzf
	assert_eq "1.0.0-rc.1" "$MANIFEST_RELEASE_VERSION"
	assert_eq "1.0.0~rc.1-0ppa2~ubuntu26.04.1" "$(manifest_version 26.04)"
}

test_manifest_errors() {
	new_checkout
	local commit
	commit=$(printf 'ab%.0s' {1..20})

	write_upstream_manifest fzf v0.75.0 "${commit^^}"
	assert_fails "invalid UPSTREAM_COMMIT" load fzf
	write_upstream_manifest fzf v0.75.0 "${commit:0:39}"
	assert_fails "invalid UPSTREAM_COMMIT" load fzf
	write_upstream_manifest fzf v0.75.0 "$commit" '' 1.26.1
	assert_fails "invalid GO_TOOLCHAIN '1.26.1'" load fzf
	write_upstream_manifest fzf v0.75.0 "$commit" '' ''
	assert_fails "invalid GO_TOOLCHAIN ''" load fzf
	write_upstream_manifest fzf v0.75.0 "$commit" $'\nSOURCE_SHA256='"$(printf 'cd%.0s' {1..32})"
	assert_fails "SOURCE_SHA256 is for SOURCE=go-release" load fzf
	write_upstream_manifest fzf v0.75.0 "$commit" $'\nDEBIAN_VERSION=0.75.0-1'
	assert_fails "are for SOURCE=debian-backport" load fzf

	# Renovate's matcher needs the commit right after the tag, unquoted.
	printf '%s\n' '# renovate: datasource=github-releases depName=junegunn/fzf' 'UPSTREAM_TAG=v0.75.0' \
		'SOURCE=go-upstream' "UPSTREAM_COMMIT=$commit" 'PPA=backports' 'SERIES=resolute' \
		'GO_TOOLCHAIN=1.26' >packages/fzf.env
	assert_fails "UPSTREAM_COMMIT= must be the line right after UPSTREAM_TAG=" load fzf

	# The comment names the datasource that matches SOURCE.
	printf '%s\n' '# renovate: datasource=github-release-attachments depName=junegunn/fzf' 'UPSTREAM_TAG=v0.75.0' \
		"SOURCE_SHA256=$(printf 'cd%.0s' {1..32})" 'SOURCE=go-upstream' 'PPA=backports' 'SERIES=resolute' \
		"UPSTREAM_COMMIT=$commit" 'GO_TOOLCHAIN=1.26' >packages/fzf.env
	assert_fails "missing '# renovate: datasource=github-releases" load fzf
}

test_go_upstream_keys_are_refused_elsewhere() {
	new_checkout
	printf '%s\n' '# renovate: suite=forky depName=htop' 'DEBIAN_VERSION=3.5.3-1' 'SOURCE=debian-backport' \
		'PPA=backports' 'SERIES=resolute' 'GO_TOOLCHAIN=1.26' >packages/htop.env
	assert_fails "UPSTREAM_COMMIT and GO_TOOLCHAIN are for SOURCE=go-upstream" load htop

	printf '%s\n' '# renovate: datasource=github-release-attachments depName=sosheskaz/swys' 'UPSTREAM_TAG=v0.5.1' \
		"SOURCE_SHA256=$(printf 'cd%.0s' {1..32})" 'SOURCE=go-release' 'PPA=ppa' 'SERIES=resolute' \
		"UPSTREAM_COMMIT=$(printf 'ab%.0s' {1..20})" >packages/swys.env
	assert_fails "UPSTREAM_COMMIT and GO_TOOLCHAIN are for SOURCE=go-upstream" load swys
}

# --- Toolchain pin -----------------------------------------------------------

test_a_pin_equal_to_the_directive_keeps_its_minimum() {
	new_checkout
	write_upstream_manifest fzf v0.75.0 "$(printf 'ab%.0s' {1..20})" '' 1.26
	load fzf
	printf 'module example.com/tool\n\ngo 1.26.2\n' >go.mod
	go_toolchain_pin go.mod
	assert_eq "golang-1.26-go (>= 1.26.2)" "$GO_TOOLCHAIN_DEPENDS"
	assert_eq "/usr/lib/go-1.26/bin/go" "$GO_TOOLCHAIN_BIN"
}

test_a_pin_below_the_directive_is_an_error() {
	new_checkout
	write_upstream_manifest fzf v0.75.0 "$(printf 'ab%.0s' {1..20})" '' 1.26
	load fzf
	printf 'module example.com/tool\n\ngo 1.27.1\n' >go.mod
	assert_fails "GO_TOOLCHAIN=1.26 is older than the go directive" go_toolchain_pin go.mod
}

test_pins_compare_as_numbers() {
	new_checkout
	write_upstream_manifest fzf v0.75.0 "$(printf 'ab%.0s' {1..20})" '' 1.10
	load fzf
	printf 'module example.com/tool\n\ngo 1.9\n' >go.mod
	go_toolchain_pin go.mod
	assert_eq "golang-1.10-go" "$GO_TOOLCHAIN_DEPENDS"
}

test_the_directive_is_still_checked() {
	new_checkout
	write_upstream_manifest fzf v0.75.0 "$(printf 'ab%.0s' {1..20})"
	load fzf
	printf 'module example.com/tool\n\ngo 1.28rc1\n' >go.mod
	assert_fails "unsupported go directive '1.28rc1'" go_toolchain_pin go.mod
}

# --- Fetching the tag --------------------------------------------------------

test_a_commit_other_than_the_tags_is_refused() {
	new_checkout
	upstream_repo upstream v0.75.0
	write_upstream_manifest fzf v0.75.0 "$(printf 'ab%.0s' {1..20})"
	load fzf
	assert_fails "tag v0.75.0 at file://$PWD/upstream points to $(tag_commit upstream v0.75.0), but the manifest pins UPSTREAM_COMMIT=abab" \
		go_upstream_fetch "file://$PWD/upstream" repo
}

test_a_moved_tag_is_refused() {
	new_checkout
	upstream_repo upstream v0.75.0
	local pinned
	pinned=$(tag_commit upstream v0.75.0)
	write_upstream_manifest fzf v0.75.0 "$pinned"
	load fzf
	# Upstream re-tags another commit with the same name.
	printf 'package main // changed\n' >upstream/main.go
	fixture_git -C upstream commit --quiet -am 'after the release'
	fixture_git -C upstream tag --force --annotate --message 'v0.75.0 again' v0.75.0
	assert_fails "but the manifest pins UPSTREAM_COMMIT=$pinned" go_upstream_fetch "file://$PWD/upstream" repo
}

test_a_missing_tag_is_an_error() {
	new_checkout
	upstream_repo upstream v0.75.0
	write_upstream_manifest fzf v0.76.0 "$(tag_commit upstream v0.75.0)"
	load fzf
	assert_fails "could not fetch tag v0.76.0" go_upstream_fetch "file://$PWD/upstream" repo
}

# --- Fixtures ----------------------------------------------------------------

new_checkout() {
	scratch=$(mktemp -d)
	cd "$scratch"
	cp -R "$repo_root/scripts" "$repo_root/packaging" "$repo_root/packages" .
	rm -f packages/*.env
	# shellcheck source=scripts/lib/common.sh
	. scripts/lib/common.sh
	# shellcheck source=scripts/lib/go.sh
	. scripts/lib/go.sh
	# shellcheck source=scripts/lib/go_upstream.sh
	. scripts/lib/go_upstream.sh
}

# write_upstream_manifest NAME TAG COMMIT [EXTRA_LINES [GO_TOOLCHAIN]]
write_upstream_manifest() {
	printf '%s\n' "# renovate: datasource=github-releases depName=junegunn/$1" \
		"UPSTREAM_TAG=$2" "UPSTREAM_COMMIT=$3" 'SOURCE=go-upstream' 'PPA=backports' \
		"SERIES=\"resolute stonking\"${4:-}" "GO_TOOLCHAIN=${5-1.26}" >"packages/$1.env"
}

load() { manifest_load "packages/$1.env"; }

# git isolated from the host's configuration, with a fixed identity.
fixture_git() {
	GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
		GIT_AUTHOR_NAME=Upstream GIT_AUTHOR_EMAIL=upstream@example.invalid \
		GIT_COMMITTER_NAME=Upstream GIT_COMMITTER_EMAIL=upstream@example.invalid \
		git "$@"
}

# upstream_repo DIR TAG: a Go module with one commit and an annotated TAG,
# like upstream's releases.
upstream_repo() {
	fixture_git init --quiet "$1"
	printf 'module github.com/junegunn/fzf\n\ngo 1.23.0\n' >"$1/go.mod"
	printf 'package main\n' >"$1/main.go"
	fixture_git -C "$1" add go.mod main.go
	fixture_git -C "$1" commit --quiet -m release
	fixture_git -C "$1" tag --annotate --message "$2" "$2"
}

tag_commit() { fixture_git -C "$1" rev-parse "refs/tags/$2^{commit}"; }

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
