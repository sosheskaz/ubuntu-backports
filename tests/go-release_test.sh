#!/usr/bin/env bash
# Examples and tests for SOURCE=go-release: how a manifest becomes package
# versions, the release URL, the Go toolchain build dependency, and the
# debian/ directory that build-source-go.sh adds to the release's source.
# Each test runs in a scratch copy of scripts/, packaging/ and packages/.
set -euo pipefail
repo_root=$(cd "$(dirname "$0")/.." && pwd)

# --- Examples ----------------------------------------------------------------

example_a_release_gets_one_version_per_series() {
	new_checkout
	write_go_manifest swys v0.5.1
	load swys

	assert_eq "0.5.1-0ppa1~ubuntu26.04.1" "$(manifest_version 26.04)"
	assert_eq "0.5.1-0ppa1~ubuntu26.10.1" "$(manifest_version 26.10)"
	assert_eq "https://github.com/sosheskaz/swys/releases/download/v0.5.1/swys_0.5.1_source.tar.gz" \
		"$(go_release_url)"
}

example_go_mod_selects_the_toolchain_build_dependency() {
	new_checkout
	printf 'module github.com/sosheskaz/swys\n\ngo 1.27.4\n' >go.mod
	go_toolchain go.mod
	assert_eq "golang-1.27-go (>= 1.27.4)" "$GO_TOOLCHAIN_DEPENDS"
	assert_eq "/usr/lib/go-1.27/bin/go" "$GO_TOOLCHAIN_BIN"

	printf 'module example.com/tool\n\ngo 1.28 // comment\n' >go.mod
	go_toolchain go.mod
	assert_eq "golang-1.28-go" "$GO_TOOLCHAIN_DEPENDS"
}

example_the_release_source_gets_shared_and_package_packaging() {
	new_checkout
	write_go_manifest swys v0.5.1
	load swys
	release_tree tree github.com/sosheskaz/swys 1.27.4
	go_toolchain tree/go.mod
	DEBFULLNAME='Pat Packager' DEBEMAIL=pat@example.invalid

	go_debian_tree tree 0.5.1-0ppa1~ubuntu26.04.1 resolute

	# Shared Go rules, plus the package's own files from packages/swys/debian.
	cmp packaging/go/debian/rules tree/debian/rules
	cmp packages/swys/debian/copyright tree/debian/copyright
	grep -qx 'Maintainer: Pat Packager <pat@example.invalid>' tree/debian/control
	grep -qx 'Build-Depends: debhelper-compat (= 13), golang-1.27-go (>= 1.27.4)' tree/debian/control
	assert_eq "GO := /usr/lib/go-1.27/bin/go
GO_TOOLCHAIN_PACKAGE := golang-1.27-go
GO_MODULE := github.com/sosheskaz/swys
GO_RELEASE_VERSION := 0.5.1" "$(grep -v '^#' tree/debian/go.mk)"
	assert_eq "swys (0.5.1-0ppa1~ubuntu26.04.1) resolute; urgency=medium" "$(head -n1 tree/debian/changelog)"
	grep -q '^ -- Pat Packager <pat@example.invalid>  [A-Z][a-z][a-z], [0-9][0-9] ' tree/debian/changelog
}

# --- Versions ----------------------------------------------------------------

test_revision_and_pre_release_versions() {
	new_checkout
	write_go_manifest swys v1.0.0-rc.1 $'\nREVISION=3'
	load swys

	# The release's own version names its assets and is what the binary
	# reports; the Debian version uses ~ so the pre-release sorts first.
	assert_eq "1.0.0-rc.1" "$MANIFEST_RELEASE_VERSION"
	assert_eq "1.0.0~rc.1-0ppa3~ubuntu26.04.1" "$(manifest_version 26.04)"
	assert_eq "swys_1.0.0-rc.1_source.tar.gz" "$(go_release_asset)"
}

# Needs dpkg (the CI runner has it); skipped elsewhere.
test_versions_sort_as_documented() {
	command -v dpkg >/dev/null || return 0
	new_checkout
	write_go_manifest swys v0.5.1
	load swys
	local ours
	ours=$(manifest_version 26.04)
	dpkg --compare-versions "$ours" lt 0.5.1-1               # Debian's own package wins
	dpkg --compare-versions "$ours" gt 0.5.0-0ppa1~ubuntu26.04.1
	dpkg --compare-versions "$ours" lt "$(manifest_version 26.10)" # release upgrades move up
	dpkg --compare-versions 0.5.1-0ppa1~ubuntu26.04.1 lt 0.5.1-0ppa2~ubuntu26.04.1
}

# --- Toolchain ---------------------------------------------------------------

test_unsupported_go_directives_are_errors() {
	new_checkout
	printf 'module example.com/tool\n\ngo 1.28rc1\n' >go.mod
	assert_fails "unsupported go directive '1.28rc1'" go_toolchain go.mod
	printf 'module example.com/tool\n' >go.mod
	assert_fails "unsupported go directive ''" go_toolchain go.mod
}

# --- Assembling debian/ ------------------------------------------------------

test_packaging_refuses_what_it_should_not_mix_or_paste() {
	new_checkout
	write_go_manifest swys v0.5.1
	load swys
	DEBFULLNAME='Pat Packager' DEBEMAIL=pat@example.invalid

	release_tree tree github.com/sosheskaz/swys 1.27.4
	mkdir tree/debian
	go_toolchain tree/go.mod
	assert_fails "has its own debian/ directory" go_debian_tree tree 0.5.1-0ppa1~ubuntu26.04.1 resolute

	# go.mk is read by make and pasted into shell commands: a module path
	# that either would interpret is refused before it is written.
	rm -rf tree
	# shellcheck disable=SC2016 # the literal $(...) is the attack
	release_tree tree 'github.com/x/$(shell touch pwned)' 1.27.4
	assert_fails "invalid module path" go_debian_tree tree 0.5.1-0ppa1~ubuntu26.04.1 resolute
	[[ ! -e tree/debian/go.mk && ! -e pwned ]]

	rm -rf tree
	release_tree tree "github.com/x/it's" 1.27.4
	assert_fails "invalid module path" go_debian_tree tree 0.5.1-0ppa1~ubuntu26.04.1 resolute
}

test_package_control_must_use_known_placeholders() {
	new_checkout
	write_go_manifest swys v0.5.1
	load swys
	DEBFULLNAME='Pat Packager' DEBEMAIL=pat@example.invalid
	release_tree tree github.com/sosheskaz/swys 1.27.4
	go_toolchain tree/go.mod
	printf 'Uploaders: @UPLOADERS@\n' >>packages/swys/debian/control
	assert_fails "unknown placeholder @UPLOADERS@" go_debian_tree tree 0.5.1-0ppa1~ubuntu26.04.1 resolute
}

test_a_new_program_needs_its_own_control_file() {
	new_checkout
	write_go_manifest newtool v1.0.0
	load newtool
	release_tree tree example.com/newtool 1.27
	go_toolchain tree/go.mod
	assert_fails "packages/newtool/debian/control is missing" go_debian_tree tree 1.0.0-0ppa1~ubuntu26.04.1 resolute
}

# --- Fixtures ----------------------------------------------------------------

# new_checkout: a scratch copy of the repository's scripts and packaging,
# with the helpers loaded into this shell.
new_checkout() {
	scratch=$(mktemp -d)
	cd "$scratch"
	cp -R "$repo_root/scripts" "$repo_root/packaging" "$repo_root/packages" .
	rm -f packages/*.env
	# shellcheck source=scripts/lib/common.sh
	. scripts/lib/common.sh
	# shellcheck source=scripts/lib/go.sh
	. scripts/lib/go.sh
}

# write_go_manifest NAME TAG [EXTRA_LINES]
write_go_manifest() {
	printf '%s\n' "# renovate: datasource=github-release-attachments depName=sosheskaz/$1" \
		"UPSTREAM_TAG=$2" "SOURCE_SHA256=$(printf 'cd%.0s' {1..32})" \
		'SOURCE=go-release' 'PPA=ppa' "SERIES=\"resolute stonking\"${3:-}" >"packages/$1.env"
}

load() { manifest_load "packages/$1.env"; }

# release_tree DIR MODULE GO_VERSION: an unpacked vendored release.
release_tree() {
	mkdir -p "$1/vendor"
	printf 'module %s\n\ngo %s\n' "$2" "$3" >"$1/go.mod"
	printf '# github.com/spf13/cobra v1.10.2\n' >"$1/vendor/modules.txt"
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
