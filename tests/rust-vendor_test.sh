#!/usr/bin/env bash
# Examples and tests for the steps of scripts/rust-vendor.sh that run without
# an Ubuntu container: the helpers in scripts/lib/rust_vendor.py, which it
# calls as `python3 -I rust_vendor.py COMMAND ...`, and reuse_published_orig
# in scripts/lib/common.sh (with a fake curl standing in for Launchpad).
# The vendoring itself needs cargo and network; build.yml runs it.
set -euo pipefail
repo_root=$(cd "$(dirname "$0")/.." && pwd)
command -v uv >/dev/null || {
	echo "uv is not on PATH; run: mise run test:scripts" >&2
	exit 1
}

# --- Examples: what happens to a package with RUST_VENDOR=1 -----------------

example_adds_the_reviewed_notices_to_debian_copyright() {
	new_scratch
	write_crate rust-vendor/tiny 1.0.0 1.75 --license=MIT
	write_crate rust-vendor/windows-only 1.0.0 1.75 --stub
	printf 'MIT notice for Tiny contributors\n' >rust-vendor/tiny/LICENSE
	cat >notices <<'EOF'
Files: rust-vendor/tiny/*
Copyright: Tiny contributors
License: Expat
 MIT notice for Tiny contributors
EOF
	printf 'Files: *\nCopyright: Upstream contributors\nLicense: Apache-2.0\n' >copyright
	cp copyright original
	helper copyright-inventory rust-vendor >inventory
	assert_eq 1 "$(awk 'END { print NR }' inventory)"
	helper add-copyright rust-vendor inventory notices copyright
	{ cat original; printf '\n'; cat notices; } >expected
	cmp expected copyright

	# The smoke test finds the notices by comparing the file's bytes with the
	# end of the installed copyright file, so they must be appended unchanged.
	{ cat notices; printf '\n'; } >padded
	assert_fails 'padded: must start with a stanza and end with one newline' helper add-copyright rust-vendor inventory padded copyright
	cmp expected copyright

	sed 's|rust-vendor/tiny/|rust-vendor/other/|' notices >incomplete
	assert_fails 'notices do not cover rust-vendor/tiny/*' helper add-copyright rust-vendor inventory incomplete copyright
	cmp expected copyright

	mv rust-vendor/tiny rust-vendor/other
	assert_fails 'review vendored notices for tiny@1.0.0' helper add-copyright rust-vendor inventory incomplete copyright
	mv rust-vendor/other rust-vendor/tiny

	printf 'Updated upstream notice\n' >rust-vendor/tiny/LICENSE
	assert_fails 'review vendored notices for tiny@1.0.0' helper add-copyright rust-vendor inventory notices copyright
	cmp expected copyright
}

example_debcargo_packaging_is_rewritten_to_build_from_vendored_crates() {
	new_scratch
	write_debcargo_control control
	write_debcargo_rules rules

	helper rewrite-control control 1.97 'clap@4.6.7, serde@1.0.228'
	helper rewrite-rules rules 1.97

	# The archive's crates go; the vendored list, cargo-auditable and the
	# versioned toolchain come in. The binary paragraph is untouched.
	assert_eq "$(
		cat <<'EOF'
Source: rust-foo
Section: utils
Priority: optional
Build-Depends:
 debhelper-compat (= 13),
 dh-sequence-cargo,
 cargo-auditable
Build-Depends-Arch:
 cargo:native,
 rustc:native,
 libstd-rust-dev,
 rustc-1.97:native,
 cargo-1.97:native,
 rust-1.97-src
Maintainer: Debian Rust Maintainers <pkg-rust-maintainers@alioth-lists.debian.net>
X-Cargo-Crate: foo
XS-Vendored-Sources-Rust: clap@4.6.7, serde@1.0.228

Package: foo
Architecture: any
Depends:
 ${misc:Depends},
 ${shlibs:Depends},
 ${cargo:Depends}
Static-Built-Using: ${cargo:Static-Built-Using}
Description: example tool
 Longer description.
EOF
	)" "$(cat control)"
	assert_eq "$(
		cat <<'EOF'
#!/usr/bin/make -f
# ubuntu-backports: vendored Rust build
# Crates come from rust-vendor/ (the orig-rust-vendor tarball, vendored
# from upstream's Cargo.lock), not from the archive's librust-*-dev packages.
export CARGO_VENDOR_DIR = rust-vendor
export CARGO_NET_OFFLINE = true
# Keep dh_clean out of the crates: their checksums cover Cargo.toml.orig.
export DH_ALWAYS_EXCLUDE = rust-vendor/
export UBUNTU_ENABLE_CARGO_AUDITABLE = 1
# Each binary package ships the Rust standard library's notices.
include debian/rust-std-license.mk
# Compile with rustc-1.97: dh-cargo's cargo runs the first rustc on PATH.
export PATH := /usr/lib/rust-1.97/bin:$(PATH)

%:
	dh $@ --buildsystem cargo
EOF
	)" "$(cat rules)"
}

example_this_repositorys_own_packaging_gets_the_vendored_crates_too() {
	new_scratch
	# SOURCE=crates-io: packaging written for a vendored build, so there are
	# no archive crates to drop.
	printf '%s\n' 'Source: lolcrab' \
		'Build-Depends: debhelper-compat (= 13), dh-sequence-cargo, cargo:native, rustc:native, libstd-rust-dev' \
		'' 'Package: lolcrab' 'Architecture: any' >control

	helper rewrite-own-control control 1.97 'clap@4.6.7'

	assert_eq "$(
		cat <<'EOF2'
Source: lolcrab
Build-Depends:
 debhelper-compat (= 13),
 dh-sequence-cargo,
 cargo:native,
 rustc:native,
 libstd-rust-dev,
 cargo-auditable,
 rustc-1.97:native,
 cargo-1.97:native,
 rust-1.97-src
XS-Vendored-Sources-Rust: clap@4.6.7

Package: lolcrab
Architecture: any
EOF2
	)" "$(cat control)"
}

example_without_a_toolchain_the_series_default_rustc_builds_it() {
	new_scratch
	write_debcargo_control control
	write_debcargo_rules rules

	helper rewrite-control control '' 'clap@4.6.7'
	helper rewrite-rules rules ''

	assert_not_contains 'rustc-1.' "$(cat control)"
	# Upstream Rust's notices come from the default toolchain's source.
	assert_contains $' libstd-rust-dev,\n rust-src\n' "$(cat control)"$'\n'
	assert_not_contains 'PATH' "$(cat rules)"
	assert_contains 'export CARGO_VENDOR_DIR = rust-vendor' "$(cat rules)"
}

example_system_libraries_that_vendored_sys_crates_link_are_added() {
	new_scratch
	write_debcargo_control control

	# ripgrep's manifest: pcre2-sys finds the system PCRE2 through pkg-config,
	# as Debian's archive crate does. Without them it would build the copy it
	# bundles and link it statically.
	helper rewrite-control control 1.97 'pcre2-sys@0.2.10' 'libpcre2-dev pkgconf'

	assert_contains $'Build-Depends-Arch:\n cargo:native,\n rustc:native,\n libstd-rust-dev,\n rustc-1.97:native,\n cargo-1.97:native,\n rust-1.97-src,\n libpcre2-dev,\n pkgconf\nMaintainer:' "$(cat control)"
}

example_vendoring_may_drop_locked_crates_but_never_add_one() {
	new_scratch
	write_lock upstream.lock clap@4.6.7 winapi-util@0.1.9
	# Debian dropped the Windows-only dependency, so cargo pruned it.
	write_lock pruned.lock clap@4.6.7
	write_lock resolved.lock clap@4.6.7 clap@4.6.8

	assert_eq '' "$(helper lock-subset upstream.lock pruned.lock 2>/dev/null)"
	assert_contains 'not needed after Debian'"'"'s patches: winapi-util@0.1.9' \
		"$(helper lock-subset upstream.lock pruned.lock 2>&1)"
	assert_fails 'added: clap@4.6.8' helper lock-subset upstream.lock resolved.lock
}

example_msrv_names_the_crate_that_needs_the_newest_rustc() {
	new_scratch
	write_crate vendor/clap 4.6.7 1.85
	write_crate vendor/sysinfo 0.39.6 1.95
	write_crate vendor/windows-sys 0.61.0 1.99 --stub # another platform's crate
	write_root_manifest Cargo.toml du-dust 1.2.7 ''

	assert_eq '1.95 sysinfo@0.39.6' "$(helper msrv vendor Cargo.toml)"
}

example_every_vendored_crate_must_be_under_allowlisted_licences() {
	new_scratch
	write_crate vendor/clap 4.6.7 1.85 --license='MIT OR Apache-2.0'
	write_crate vendor/unicode-ident 1.0.22 1.31 --license='(MIT OR Apache-2.0) AND Unicode-3.0'
	write_crate vendor/memchr 2.7.6 1.61 --license='Unlicense/MIT' # crates.io's legacy "/" means OR
	write_crate vendor/option-ext 0.2.0 1.31 --license='MPL-2.0' # copyleft for its own files only
	# Another platform's stub ships no code, so its licence does not matter.
	write_crate vendor/windows-only 1.0.0 1.70 --stub --license='GPL-3.0-only'
	helper licenses vendor

	write_crate vendor/readline-ish 1.0.0 1.70 --license='GPL-3.0-or-later'
	assert_fails 'readline-ish@1.0.0: GPL-3.0-or-later' helper licenses vendor
}

example_a_vendor_tarball_already_in_the_ppa_is_reused_byte_for_byte() {
	new_scratch
	new_fake_launchpad
	write_crate rust-vendor/clap 4.6.7 1.85
	tar -cJf built.tar.xz rust-vendor
	cp built.tar.xz foo_1.0.orig-rust-vendor.tar.xz

	# First upload of this upstream version: nothing in the PPA, keep ours.
	reuse foo_1.0.orig-rust-vendor.tar.xz
	cmp -s built.tar.xz foo_1.0.orig-rust-vendor.tar.xz

	# A later Debian revision: the PPA has the name, so ship its bytes.
	mkdir published && cp -R rust-vendor published/ && touch published/rust-vendor/clap/Cargo.toml
	tar -C published -cf - rust-vendor | xz -1 >published.tar.xz
	ppa_publishes published.tar.xz foo_1.0.orig-rust-vendor.tar.xz
	reuse foo_1.0.orig-rust-vendor.tar.xz
	cmp -s fake/files/foo_1.0.orig-rust-vendor.tar.xz foo_1.0.orig-rust-vendor.tar.xz
	assert_eq 'https://launchpad.net/~sosheskaz/+archive/ubuntu/backports/+files/foo_1.0.orig-rust-vendor.tar.xz' \
		"$(tail -n1 fake/calls)"
}

example_a_rebuild_of_the_ppa_tarball_is_matched_by_checksum_without_downloading_it() {
	new_scratch
	new_fake_launchpad
	write_crate rust-vendor/clap 4.6.7 1.85
	tar -cJf foo_1.0.orig-rust-vendor.tar.xz rust-vendor
	cp foo_1.0.orig-rust-vendor.tar.xz built.tar.xz

	# The API has the accepted tarball's checksum, so a rebuild needs nothing
	# from Launchpad's file server, here failing as it can for a while.
	ppa_accepts built.tar.xz foo_1.0.orig-rust-vendor.tar.xz
	echo 503 >fake/files_status
	reuse foo_1.0.orig-rust-vendor.tar.xz
	cmp -s built.tar.xz foo_1.0.orig-rust-vendor.tar.xz
	assert_eq 0 "$(grep -c '/+files/' fake/calls || true)"
}

example_an_orig_tarball_ubuntu_already_has_is_reused_from_its_archive() {
	new_scratch
	new_fake_launchpad
	write_crate rust-vendor/clap 4.6.7 1.85
	tar -czf foo_1.0.orig.tar.gz rust-vendor
	# Ubuntu has foo 1.0 too, in a tarball made by other tools: other bytes
	# and another top-level directory, but the same files.
	mkdir elsewhere && cp -R rust-vendor elsewhere/upstream-foo-1a2b3c4
	tar -C elsewhere -czf ubuntu.tar.gz upstream-foo-1a2b3c4
	ubuntu_publishes ubuntu.tar.gz foo_1.0.orig.tar.gz

	reuse foo_1.0.orig.tar.gz

	# Launchpad looks in the PPA, then in Ubuntu, and would refuse other bytes.
	cmp -s ubuntu.tar.gz foo_1.0.orig.tar.gz
	assert_eq 'https://launchpad.net/~sosheskaz/+archive/ubuntu/backports/+files/foo_1.0.orig.tar.gz
https://launchpad.net/ubuntu/+archive/primary/+files/foo_1.0.orig.tar.gz' "$(grep '/+files/' fake/calls)"
}

# --- Refusals ------------------------------------------------------------------

test_our_own_packaging_takes_the_system_libraries_its_crates_link() {
	new_scratch
	printf '%s\n' 'Source: lolcrab' \
		'Build-Depends: debhelper-compat (= 13), dh-sequence-cargo, cargo:native, rustc:native, libstd-rust-dev' \
		'' 'Package: lolcrab' 'Architecture: any' >control
	# RUST_VENDOR_BUILD_DEPENDS, as for a Debian backport.
	helper rewrite-own-control control '' 'clap@4.6.7' 'libpcre2-dev pkgconf'
	assert_contains $' libstd-rust-dev,\n cargo-auditable,\n rust-src,\n libpcre2-dev,\n pkgconf\n' "$(cat control)"$'\n'
}

test_an_orig_tarball_ubuntu_has_with_other_files_fails_before_upload() {
	new_scratch
	new_fake_launchpad
	write_crate rust-vendor/clap 4.6.7 1.85
	tar -czf foo_1.0.orig.tar.gz rust-vendor
	mkdir elsewhere && write_crate elsewhere/rust-vendor/clap 4.6.8 1.85
	tar -C elsewhere -czf ubuntu.tar.gz rust-vendor
	ubuntu_publishes ubuntu.tar.gz foo_1.0.orig.tar.gz

	assert_fails "Ubuntu's primary archive already has foo_1.0.orig.tar.gz with different contents" \
		reuse foo_1.0.orig.tar.gz
}

test_the_ppas_tarball_decides_even_when_ubuntu_has_another() {
	new_scratch
	new_fake_launchpad
	write_crate rust-vendor/clap 4.6.7 1.85
	tar -czf foo_1.0.orig.tar.gz rust-vendor
	mkdir published && cp -R rust-vendor published/ && touch published/rust-vendor/clap/Cargo.toml
	tar -C published -cf - rust-vendor | gzip -1 >published.tar.gz
	ppa_publishes published.tar.gz foo_1.0.orig.tar.gz
	mkdir elsewhere && write_crate elsewhere/rust-vendor/clap 4.6.8 1.85
	tar -C elsewhere -czf ubuntu.tar.gz rust-vendor
	ubuntu_publishes ubuntu.tar.gz foo_1.0.orig.tar.gz

	reuse foo_1.0.orig.tar.gz
	cmp -s published.tar.gz foo_1.0.orig.tar.gz
	assert_eq 0 "$(grep -c '/ubuntu/+archive/primary/' fake/calls || true)"
}

test_ubuntu_archive_errors_are_not_treated_as_absence() {
	new_scratch
	new_fake_launchpad
	write_crate rust-vendor/clap 4.6.7 1.85
	tar -czf foo_1.0.orig.tar.gz rust-vendor
	echo 500 >fake/primary_status

	assert_fails "checking Ubuntu's primary archive for foo_1.0.orig.tar.gz: HTTP 500" reuse foo_1.0.orig.tar.gz
}

test_ppa_tarball_with_other_crates_fails_before_upload() {
	new_scratch
	new_fake_launchpad
	write_crate rust-vendor/clap 4.6.7 1.85
	tar -cJf foo_1.0.orig-rust-vendor.tar.xz rust-vendor
	mkdir published && write_crate published/rust-vendor/clap 4.6.8 1.85
	tar -C published -cJf published.tar.xz rust-vendor
	ppa_publishes published.tar.xz foo_1.0.orig-rust-vendor.tar.xz

	assert_fails 'already has foo_1.0.orig-rust-vendor.tar.xz with different contents' \
		reuse foo_1.0.orig-rust-vendor.tar.xz
}

test_a_tarball_with_other_bytes_fails_while_launchpad_cannot_serve_it() {
	new_scratch
	new_fake_launchpad
	write_crate rust-vendor/clap 4.6.7 1.85
	tar -cJf foo_1.0.orig-rust-vendor.tar.xz rust-vendor
	mkdir published && write_crate published/rust-vendor/clap 4.6.8 1.85
	tar -C published -cJf published.tar.xz rust-vendor
	ppa_accepts published.tar.xz foo_1.0.orig-rust-vendor.tar.xz

	# The API says the name is taken, so neither answer means it is free.
	assert_fails 'did not serve it (HTTP 404)' reuse foo_1.0.orig-rust-vendor.tar.xz
	echo 503 >fake/files_status
	assert_fails 'HTTP 503 (Launchpad has it with other bytes' reuse foo_1.0.orig-rust-vendor.tar.xz
}

test_an_upload_accepted_since_the_last_check_is_seen_past_the_api_cache() {
	new_scratch
	new_fake_launchpad
	write_crate rust-vendor/clap 4.6.7 1.85
	tar -cJf foo_1.0.orig-rust-vendor.tar.xz rust-vendor
	reuse foo_1.0.orig-rust-vendor.tar.xz

	mkdir published && write_crate published/rust-vendor/clap 4.6.8 1.85
	tar -C published -cJf published.tar.xz rust-vendor
	ppa_accepts published.tar.xz foo_1.0.orig-rust-vendor.tar.xz
	assert_fails 'did not serve it (HTTP 404)' reuse foo_1.0.orig-rust-vendor.tar.xz
}

test_without_an_api_answer_the_published_contents_are_compared() {
	new_scratch
	new_fake_launchpad
	write_crate rust-vendor/clap 4.6.7 1.85
	tar -cJf foo_1.0.orig-rust-vendor.tar.xz rust-vendor
	mkdir published && write_crate published/rust-vendor/clap 4.6.8 1.85
	tar -C published -cJf published.tar.xz rust-vendor
	ppa_publishes published.tar.xz foo_1.0.orig-rust-vendor.tar.xz
	echo 503 >fake/api_status

	assert_fails 'with different contents' reuse foo_1.0.orig-rust-vendor.tar.xz
}

test_executable_bits_that_differ_from_the_ppa_are_reported_not_fatal() {
	new_scratch
	new_fake_launchpad
	write_crate rust-vendor/cc 1.2.0 1.63
	printf '#!/bin/sh\n' >rust-vendor/cc/build.sh && chmod 755 rust-vendor/cc/build.sh
	tar -cJf foo_1.0.orig-rust-vendor.tar.xz rust-vendor
	mkdir published && cp -R rust-vendor published/ && chmod 644 published/rust-vendor/cc/build.sh
	tar -C published -cJf published.tar.xz rust-vendor
	ppa_publishes published.tar.xz foo_1.0.orig-rust-vendor.tar.xz

	# Launchpad has these bytes, so they ship either way; the log names the
	# file in case the build then fails with "Permission denied".
	local out
	out=$(reuse foo_1.0.orig-rust-vendor.tar.xz 2>&1)
	cmp -s fake/files/foo_1.0.orig-rust-vendor.tar.xz foo_1.0.orig-rust-vendor.tar.xz
	assert_contains 'executable bits differ' "$out"
	assert_contains 'executable here only: ./cc/build.sh' "$out"
}

test_ppa_errors_are_not_treated_as_absence() {
	new_scratch
	new_fake_launchpad
	write_crate rust-vendor/clap 4.6.7 1.85
	tar -cJf foo_1.0.orig-rust-vendor.tar.xz rust-vendor
	echo 500 >fake/files_status

	assert_fails 'HTTP 500' reuse foo_1.0.orig-rust-vendor.tar.xz
}

test_changed_checksum_for_a_locked_crate_fails() {
	new_scratch
	write_lock upstream.lock clap@4.6.7
	write_lock tampered.lock clap@4.6.7
	sed -i.bak 's/^checksum = .*/checksum = "0000"/' tampered.lock

	assert_fails 'checksum changed: clap@4.6.7' helper lock-subset upstream.lock tampered.lock
}

test_licence_expressions_are_read_as_spdx() {
	new_scratch
	local expr
	for expr in 'MIT' 'mit or apache-2.0' 'Apache-2.0 WITH LLVM-exception OR Apache-2.0 OR MIT' \
		'MIT/Apache-2.0' '(MIT OR Apache-2.0) AND BSD-3-Clause' 'GPL-3.0-only OR MIT' \
		'((Zlib))' 'MIT OR (Apache-2.0 AND GPL-2.0-only)'; do
		rm -rf vendor && write_crate vendor/c 1.0.0 1.70 --license="$expr"
		helper licenses vendor 2>/dev/null || {
			echo "rejected allowed expression: $expr" >&2
			return 1
		}
	done
	for expr in 'GPL-3.0-only' 'MIT AND GPL-2.0-only' 'Apache-2.0 WITH Classpath-exception-2.0' \
		'(MIT AND LGPL-2.1-or-later) OR GPL-3.0-only' 'MIT+'; do
		rm -rf vendor && write_crate vendor/c 1.0.0 1.70 --license="$expr"
		assert_fails "c@1.0.0: $expr" helper licenses vendor
	done
	for expr in 'MIT OR' '(MIT' 'MIT)' 'MIT Apache-2.0' 'MIT WITH' 'OR MIT' 'MIT AND ()'; do
		rm -rf vendor && write_crate vendor/c 1.0.0 1.70 --license="$expr"
		assert_fails "c@1.0.0: cannot read" helper licenses vendor
	done
}

test_crates_with_code_outside_src_root_are_still_checked() {
	local dir
	for dir in nested custom-path; do
		new_scratch
		write_crate "vendor/$dir" 1.0.0 1.99 --license='GPL-3.0-only'
		rm "vendor/$dir/src/lib.rs"
		case $dir in
		nested) # [lib] path = "src/nested/lib.rs"
			mkdir "vendor/$dir/src/nested" && echo 'pub fn f() {}' >"vendor/$dir/src/nested/lib.rs" ;;
		custom-path) # [lib] path = "lib/mod.rs", with an empty src/
			mkdir "vendor/$dir/lib" && echo 'pub fn f() {}' >"vendor/$dir/lib/mod.rs" ;;
		esac
		write_root_manifest Cargo.toml du-dust 1.2.7 ''
		assert_fails "$dir@1.0.0: GPL-3.0-only" helper licenses vendor
		assert_eq "1.99 $dir@1.0.0" "$(helper msrv vendor Cargo.toml)"
	done
}

test_crate_without_a_licence_expression_fails() {
	new_scratch
	write_crate vendor/ring-ish 0.17.0 1.66 --no-license
	assert_fails 'ring-ish@0.17.0: no SPDX license expression (license-file: LICENSE)' helper licenses vendor
	rm -rf vendor && write_crate vendor/c 1.0.0 1.70 --license='  '
	assert_fails 'c@1.0.0: no SPDX license expression' helper licenses vendor
}

test_archive_crates_leave_every_build_depends_field() {
	new_scratch
	# apt-get build-dep installs all three fields, so each must lose its crates.
	cat >control <<'EOF'
Source: rust-foo
Build-Depends: debhelper-compat (= 13),
 dh-sequence-cargo
Build-Depends-Arch: cargo:native,
 rustc:native,
 librust-clap-4+default-dev
Build-Depends-Indep: librust-serde-1+default-dev
Standards-Version: 4.7.2
EOF
	helper rewrite-control control '' 'clap@4.6.7'

	# A field left empty is not valid, so it goes.
	assert_eq "$(
		cat <<'EOF'
Source: rust-foo
Build-Depends:
 debhelper-compat (= 13),
 dh-sequence-cargo,
 cargo-auditable
Build-Depends-Arch:
 cargo:native,
 rustc:native,
 rust-src
Standards-Version: 4.7.2
XS-Vendored-Sources-Rust: clap@4.6.7
EOF
	)" "$(cat control)"
}

test_a_selected_toolchain_replaces_the_default_rustc_version_requirement() {
	new_scratch
	write_debcargo_control control
	# What debcargo writes for a crate with rust-version = "1.95".
	sed -i.orig 's/^ rustc:native,$/ rustc:native (>= 1.95),/; s/^ libstd-rust-dev,$/ libstd-rust-dev (>= 1.95),/' control
	cp control unversioned-toolchain

	# rustc-1.97 brings its own compiler and std; vendoring already checked it
	# against every crate's rust-version. cargo stays: the default one runs.
	helper rewrite-control control 1.97 'clap@4.6.7'
	assert_contains $'Build-Depends-Arch:\n cargo:native,\n rustc:native,\n libstd-rust-dev,\n rustc-1.97:native,\n cargo-1.97:native,\n rust-1.97-src\n' "$(cat control)"$'\n'

	# Without one, the series' default rustc must meet Debian's requirement.
	helper rewrite-control unversioned-toolchain '' 'clap@4.6.7'
	assert_contains ' rustc:native (>= 1.95),' "$(cat unversioned-toolchain)"
	assert_contains ' libstd-rust-dev (>= 1.95)' "$(cat unversioned-toolchain)"
}

test_added_build_dependencies_are_package_names_listed_once() {
	new_scratch
	write_debcargo_control control
	cp control original

	# Each word must be a package name: a comma or a version would let the
	# manifest write arbitrary relations.
	assert_fails "invalid package name in BUILD_DEPENDS: 'libpcre2-dev,'" \
		helper rewrite-control control '' 'clap@4.6.7' 'libpcre2-dev, pkgconf'
	assert_fails "invalid package name in BUILD_DEPENDS: '(>='" \
		helper rewrite-control control '' 'clap@4.6.7' 'libpcre2-dev (>= 10.46)'
	assert_eq "$(cat original)" "$(cat control)"

	# One already in any build dependency field is not added again.
	helper rewrite-control control '' 'clap@4.6.7' 'pkgconf dh-sequence-cargo pkgconf'
	assert_contains $' libstd-rust-dev,\n rust-src,\n pkgconf\nMaintainer:' "$(cat control)"
	assert_eq 1 "$(grep -c 'dh-sequence-cargo' control)"
}

test_trixie_uses_backports_compiler_and_auditable_vendored_crates() {
	new_scratch
	write_debcargo_control control
	write_crate rust-vendor/clap 4.6.7 1.85
	write_crate rust-vendor/serde 1.0.228 1.85
	write_crate rust-vendor/windows-only 1.0.0 1.85 --stub

	helper rewrite-control-trixie control rust-vendor 1.85
	actual=$(cat control)
	assert_contains 'rustc:native (>= 1.97)' "$actual"
	assert_contains 'cargo:native (>= 1.97)' "$actual"
	# Trixie's own rust-src is 1.85: rust-std-license.mk needs the backport's.
	assert_contains 'rust-src (>= 1.97)' "$actual"
	assert_contains 'cargo-auditable' "$actual"
	assert_contains 'XS-Vendored-Sources-Rust: clap@4.6.7, serde@1.0.228' "$actual"
	assert_contains "Static-Built-Using: \${cargo:Static-Built-Using}" "$actual"
	assert_not_contains dh-sequence-cargo "$actual"
	assert_not_contains libstd-rust-dev "$actual"
	assert_not_contains librust- "$actual"
}

test_control_comments_between_continuation_lines_are_read_as_dpkg_does() {
	new_scratch
	# Policy 5.2: comment lines may appear even between continuation lines.
	cat >control <<'EOF'
# Maintained by hand
Source: rust-foo
Build-Depends: debhelper-compat (= 13),
# librust-old-dev,
 librust-clap-4+default-dev (>= 4.6),
 dh-sequence-cargo
# about the next field
Standards-Version: 4.7.2
Rules-Requires-Root: no
EOF
	helper rewrite-control control '' 'clap@4.6.7'

	assert_eq "$(
		cat <<'EOF'
# Maintained by hand
Source: rust-foo
Build-Depends:
 debhelper-compat (= 13),
 dh-sequence-cargo,
 cargo-auditable,
 rust-src
# about the next field
Standards-Version: 4.7.2
Rules-Requires-Root: no
XS-Vendored-Sources-Rust: clap@4.6.7
EOF
	)" "$(cat control)"
}

test_only_debcargo_packages_are_rewritten() {
	new_scratch
	write_debcargo_control control
	helper rewrite-control control 1.97 'clap@4.6.7'
	assert_fails 'already has XS-Vendored-Sources-Rust' helper rewrite-control control 1.97 'clap@4.6.7'

	printf 'Source: rust-foo\nBuild-Depends: debhelper-compat (= 13), cargo\n\nPackage: foo\n' >plain
	assert_fails 'no librust-*-dev build dependencies' helper rewrite-control plain 1.97 'clap@4.6.7'
	# Our own packaging must not name archive crates: they would not be used.
	write_debcargo_control control
	assert_fails 'names archive crates' helper rewrite-own-control control 1.97 'clap@4.6.7'

	printf '#!/usr/bin/make -f\n%%:\n\tdh $@\n' >rules
	assert_fails "does not use dh's cargo buildsystem" helper rewrite-rules rules 1.97
	write_debcargo_rules rules
	helper rewrite-rules rules 1.97
	assert_fails 'already configures vendoring' helper rewrite-rules rules 1.97
	# Ours would be overridden or would override Debian's: needs a person.
	printf '#!/usr/bin/make -f\nexport DH_ALWAYS_EXCLUDE = CVS\n%%:\n\tdh $@ --buildsystem cargo\n' >rules
	assert_fails 'already sets DH_ALWAYS_EXCLUDE' helper rewrite-rules rules 1.97
	printf '#!/usr/bin/make -f\n%%:\n\tdh $@ --buildsystem cargo\nexecute_after_dh_installdocs:\n\ttrue\n' >rules
	assert_fails 'already defines execute_after_dh_installdocs' helper rewrite-rules rules 1.97
	# GNU Make reads a target after leading spaces, and among several targets.
	printf '#!/usr/bin/make -f\n%%:\n\tdh $@ --buildsystem cargo\n  execute_after_dh_installdocs:\n\ttrue\n' >rules
	assert_fails 'already defines execute_after_dh_installdocs' helper rewrite-rules rules 1.97
	printf '#!/usr/bin/make -f\n%%:\n\tdh $@ --buildsystem cargo\nexecute_after_dh_installman execute_after_dh_installdocs::\n\ttrue\n' >rules
	assert_fails 'already defines execute_after_dh_installdocs' helper rewrite-rules rules 1.97
	# Neither the -arch target, a variable of that name, nor a recipe is that rule.
	printf '#!/usr/bin/make -f\n%%:\n\tdh $@ --buildsystem cargo\nexecute_after_dh_installdocs-arch:\n\techo execute_after_dh_installdocs: done\nexecute_after_dh_installdocs := x\n' >rules
	helper rewrite-rules rules 1.97
}

test_trixie_rules_written_for_vendoring_ship_the_std_notices_too() {
	new_scratch
	mkdir debian
	cp "$repo_root/packages/dust/debian/trixie.rules" debian/rules
	cp "$repo_root/packaging/rust/rust-std-license.mk" debian/
	helper add-std-license debian/rules
	assert_eq "$(sed -n 1p "$repo_root/packages/dust/debian/trixie.rules")" "$(sed -n 1p debian/rules)"
	assert_eq 'include debian/rust-std-license.mk' "$(sed -n 3p debian/rules)"
	assert_eq "$(tail -n +2 "$repo_root/packages/dust/debian/trixie.rules")" "$(tail -n +4 debian/rules)"
	# GNU Make finds the hook that dh runs after dh_installdocs.
	assert_contains 'rust-std-license.mk: missing' "$(make -n -f debian/rules execute_after_dh_installdocs 2>&1)"
	assert_fails 'already includes debian/rust-std-license.mk' helper add-std-license debian/rules
	printf '#!/usr/bin/make -f\n%%:\n\tdh $@ --buildsystem=none\n  execute_after_dh_installdocs:\n\ttrue\n' >debian/rules
	assert_fails 'already defines execute_after_dh_installdocs' helper add-std-license debian/rules
}

test_rusts_license_must_be_the_distributions_file_with_upstreams_notice() {
	new_scratch
	# What packaging/rust/rust-std-license.mk installs.
	mkdir -p rust/upstream
	printf '%s\n' 'Format: https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/' 'Upstream-Name: rust' '' \
		'Files: *' 'Copyright: 2012-2025 The Rust Project Developers (see AUTHORS.txt)' 'License: MIT or Apache-2.0' '' \
		'License: MIT' ' Permission is hereby granted, free of charge, to any person obtaining a copy' >rust/copyright
	printf 'Short version for non-lawyers:\n\nIt is Copyright (c) The Rust Project Contributors.\n' >rust/upstream/COPYRIGHT
	std_license_check rust
	# dh_compress gzips doc files over 4 KiB, except those named copyright.
	gzip -n rust/upstream/COPYRIGHT
	std_license_check rust

	# Ubuntu's file alone credits "Developers", not upstream's notice.
	mv rust/upstream/COPYRIGHT.gz COPYRIGHT.gz
	assert_fails 'rust/upstream/COPYRIGHT: missing' std_license_check rust
	printf 'It is Copyright (c) The Rust Project Developers.\n' >rust/upstream/COPYRIGHT
	assert_fails "rust/upstream/COPYRIGHT: lacks upstream Rust's notice" std_license_check rust
	rm rust/upstream/COPYRIGHT
	mv COPYRIGHT.gz rust/upstream/COPYRIGHT.gz

	# Upstream's notice needs the MIT terms beside it.
	cp rust/copyright ubuntu
	sed -i.orig '/^License: MIT$/,$d' rust/copyright
	assert_fails 'rust/copyright: lacks the MIT terms' std_license_check rust
	# Vendored crates' notices name the Rust Project and carry MIT terms too.
	cp "$repo_root/packages/dust.vendor-copyright" rust/copyright
	assert_fails "rust/copyright: not the distribution's copyright file for Rust" std_license_check rust
}

# --- Fixtures ----------------------------------------------------------------

new_scratch() {
	scratch=$(mktemp -d)
	cd "$scratch"
}

# As rust-vendor.sh runs it (python3 -I), on the Python version pyproject.toml
# pins to the build series' python3, wherever the tests run.
helper() { uv run --project "$repo_root" --locked --quiet python -I "$repo_root/scripts/lib/rust_vendor.py" "$@"; }

write_debcargo_control() {
	cat >"$1" <<'EOF'
Source: rust-foo
Section: utils
Priority: optional
Build-Depends: debhelper-compat (= 13),
 dh-sequence-cargo
Build-Depends-Arch: cargo:native,
 rustc:native,
 libstd-rust-dev,
 librust-clap-4+default-dev (>= 4.4),
 librust-serde-1+derive-dev
Maintainer: Debian Rust Maintainers <pkg-rust-maintainers@alioth-lists.debian.net>
X-Cargo-Crate: foo

Package: foo
Architecture: any
Depends:
 ${misc:Depends},
 ${shlibs:Depends},
 ${cargo:Depends}
Static-Built-Using: ${cargo:Static-Built-Using}
Description: example tool
 Longer description.
EOF
}

write_debcargo_rules() { printf '#!/usr/bin/make -f\n\n%%:\n\tdh $@ --buildsystem cargo\n' >"$1"; }

# write_lock FILE NAME@VERSION... : a Cargo.lock with crates.io packages.
write_lock() {
	local file=$1 spec
	shift
	printf '# This file is automatically @generated by Cargo.\nversion = 4\n' >"$file"
	for spec in "$@"; do
		printf '\n[[package]]\nname = "%s"\nversion = "%s"\nsource = "registry+https://github.com/rust-lang/crates.io-index"\nchecksum = "sha256-of-%s"\n' \
			"${spec%@*}" "${spec#*@}" "$spec" >>"$file"
	done
}

# write_crate DIR VERSION RUST_VERSION [--stub] [--license=EXPR | --no-license]:
# a vendored crate, by default under "MIT OR Apache-2.0". A stub is what
# cargo-vendor-filterer leaves for another platform's crate.
write_crate() {
	local dir=$1 version=$2 rust_version=$3 stub=0 license='license = "MIT OR Apache-2.0"' opt
	shift 3
	for opt; do
		case $opt in
		--stub) stub=1 ;;
		--license=*) license="license = \"${opt#--license=}\"" ;;
		--no-license) license='license-file = "LICENSE"' ;;
		*) return 1 ;;
		esac
	done
	mkdir -p "$dir/src"
	printf '[package]\nname = "%s"\nversion = "%s"\nrust-version = "%s"\n%s\n' \
		"$(basename "$dir")" "$version" "$rust_version" "$license" >"$dir/Cargo.toml"
	if ((stub)); then : >"$dir/src/lib.rs"; else echo 'pub fn f() {}' >"$dir/src/lib.rs"; fi
}

write_root_manifest() {
	printf '[package]\nname = "%s"\nversion = "%s"\n' "$2" "$3" >"$1"
	[[ -z $4 ]] || printf 'rust-version = "%s"\n' "$4" >>"$1"
}

# A fake Launchpad. fake/recorded holds the files of accepted uploads, whose
# checksums the API reports; fake/files the published ones, which +files/
# serves (404 when absent). fake/api_status or fake/files_status, when present,
# is the HTTP status of every API or +files/ request. Like the cache in front
# of the API, a request without Cache-Control: no-cache gets the first
# successful answer to that URL again.
new_fake_launchpad() {
	mkdir -p bin fake/files fake/primary fake/recorded fake/cache
	: >fake/calls
	cat >bin/curl <<'EOF'
#!/usr/bin/env bash
out='' url='' op='' fresh=false
while (($#)); do
	case $1 in
	--output) out=$2 && shift ;;
	--header) [[ $2 == 'Cache-Control: no-cache' ]] && fresh=true; shift ;;
	--data-urlencode) [[ $2 == ws.op=* ]] && op=${2#ws.op=}; shift ;;
	--write-out | --connect-timeout | --max-time | --retry) shift ;;
	-*) ;;
	*) url=$1 ;;
	esac
	shift
done
echo "${op:+$op }$url" >>"$FAKE_DIR/calls"
if [[ -z $op ]]; then
	store=files
	[[ $url == https://launchpad.net/ubuntu/+archive/primary/+files/* ]] && store=primary
	file="$FAKE_DIR/$store/${url##*/}"
	if [[ -f $FAKE_DIR/${store}_status ]]; then
		: >"$out" && cat "$FAKE_DIR/${store}_status"
	elif [[ -f $file ]]; then
		cp "$file" "$out" && printf 200
	else
		: >"$out" && printf 404
	fi
	exit 0
fi
cached="$FAKE_DIR/cache/$(printf '%s' "$op $url" | cksum | cut -d' ' -f1)"
if [[ $fresh != true && -f $cached ]]; then
	cp "$cached" "$out" && printf 200
	exit 0
fi
if [[ -f $FAKE_DIR/api_status ]]; then
	: >"$out" && cat "$FAKE_DIR/api_status"
	exit 0
fi
case $op in
getPublishedSources)
	if compgen -G "$FAKE_DIR/recorded/*" >/dev/null; then
		echo '{"entries": [{"source_package_version": "1.0-1~ppa1", "self_link": "https://api.launchpad.net/devel/~sosheskaz/+archive/ubuntu/backports/+sourcepub/1"}]}'
	else
		echo '{"entries": []}'
	fi
	;;
sourceFileUrls)
	for f in "$FAKE_DIR"/recorded/*; do
		[[ -f $f ]] && printf '%s %s\n' "${f##*/}" "$(sha256sum "$f" | cut -d' ' -f1)"
	done | jq -R -s '[split("\n")[] | select(length > 0) | split(" ")
		| {url: ("https://launchpad.net/~sosheskaz/+archive/ubuntu/backports/+sourcefiles/foo/1.0-1~ppa1/" + .[0]), sha256: .[1]}]'
	;;
*) echo "fake curl: unexpected ws.op $op" >&2 && exit 2 ;;
esac >"$out"
cp "$out" "$cached" && printf 200
EOF
	chmod +x bin/curl
	export PATH="$scratch/bin:$PATH" FAKE_DIR="$scratch/fake" LP_RETRY_DELAYS='0 0'
}

# ppa_accepts TARBALL NAME: Launchpad accepted an upload holding TARBALL as
# NAME; the API has its checksum, but +files/ does not serve it.
ppa_accepts() { cp -- "$1" "fake/recorded/$2"; }

# ppa_publishes TARBALL NAME: as ppa_accepts, and +files/ serves it.
ppa_publishes() { ppa_accepts "$1" "$2" && cp -- "$1" "fake/files/$2"; }

# ubuntu_publishes TARBALL NAME: Ubuntu's primary archive has TARBALL as NAME.
ubuntu_publishes() { cp -- "$1" "fake/primary/$2"; }

std_license_check() {
	(
		# shellcheck source=scripts/lib/common.sh
		. "$repo_root/scripts/lib/common.sh"
		rust_std_license_check "$1"
	)
}

reuse() {
	(
		# shellcheck source=scripts/lib/common.sh
		. "$repo_root/scripts/lib/common.sh"
		reuse_published_orig sosheskaz backports "$1" rust-vendor
	)
}

assert_eq() {
	if [[ $1 != "$2" ]]; then
		diff <(printf '%s\n' "$1") <(printf '%s\n' "$2") >&2 || true
		return 1
	fi
}

assert_contains() {
	[[ $2 == *"$1"* ]] || {
		printf '  expected to contain %q:\n%s\n' "$1" "$2" >&2
		return 1
	}
}

assert_not_contains() {
	[[ $2 != *"$1"* ]] || {
		printf '  expected not to contain %q:\n%s\n' "$1" "$2" >&2
		return 1
	}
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
