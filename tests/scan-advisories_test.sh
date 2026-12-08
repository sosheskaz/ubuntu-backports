#!/usr/bin/env bash
# Examples and tests for scripts/scan-advisories.sh, which build.yml runs on
# the Cargo.lock files smoke-test.sh exports. A fake osv-scanner stands in
# for the real one (and its network lookups).
set -euo pipefail
repo_root=$(cd "$(dirname "$0")/.." && pwd)

# --- Examples: what a PR shows for a vendored Rust package ------------------

example_advisories_are_reported_without_failing_the_build() {
	new_repo
	# As download-artifact lays out one artifact per package.
	write_lock out/rust-dust-resolute/dust/du-dust/Cargo.lock
	fake_scan 1 '| https://osv.dev/RUSTSEC-2026-0649 |  | crates.io | serde_json | 1.0.154 | 1.0.157 |'

	out=$(scripts/scan-advisories.sh out)

	assert_contains '::warning title=Advisories in dust::dust (du-dust): Total 1 package affected by 1 known vulnerability' "$out"
	assert_contains '### dust (du-dust)' "$(cat summary.md)"
	assert_contains 'RUSTSEC-2026-0649' "$(cat summary.md)"
}

example_an_ignore_file_records_why_an_advisory_does_not_apply() {
	new_repo
	write_lock out/dust/du-dust/Cargo.lock
	printf '[[IgnoredVulns]]\nid = "RUSTSEC-2026-0543"\nreason = "unmaintained, not a flaw; no fix upstream"\n' >packages/dust.osv-scanner.toml
	fake_scan 0

	scripts/scan-advisories.sh out >/dev/null

	assert_contains '--config packages/dust.osv-scanner.toml' "$(cat fake/calls)"
	assert_contains '### dust (du-dust): no known advisories' "$(cat summary.md)"
}

# --- Edge cases ----------------------------------------------------------------

test_a_failed_scan_fails_the_build() {
	new_repo
	write_lock out/dust/du-dust/Cargo.lock
	fake_scan 127

	assert_fails 'osv-scanner could not scan' scripts/scan-advisories.sh out
	fake_scan 128 # a lockfile with no packages is not a clean result either
	assert_fails '(exit 128)' scripts/scan-advisories.sh out
}

test_builds_without_vendored_packages_scan_nothing() {
	new_repo
	mkdir out
	fake_scan 127

	assert_contains 'nothing to scan' "$(scripts/scan-advisories.sh out 2>&1)"
	# download-artifact leaves no directory when no artifact matched.
	assert_contains 'nothing to scan' "$(scripts/scan-advisories.sh missing 2>&1)"
	[[ ! -s fake/calls ]]
}

test_each_binary_package_is_scanned_with_its_own_package_config() {
	new_repo
	write_lock out/rust-dust-resolute/dust/du-dust/Cargo.lock
	write_lock out/rust-other-resolute/other/other-bin/Cargo.lock
	: >packages/other.osv-scanner.toml
	fake_scan 0

	scripts/scan-advisories.sh out >/dev/null

	assert_eq "scan source --lockfile $scratch/out/rust-dust-resolute/dust/du-dust/Cargo.lock --format markdown
scan source --lockfile $scratch/out/rust-other-resolute/other/other-bin/Cargo.lock --format markdown --config packages/other.osv-scanner.toml" \
		"$(cat fake/calls)"
}

test_a_lockfile_outside_the_expected_layout_fails() {
	new_repo
	write_lock 'out/Not A Package/du-dust/Cargo.lock'
	fake_scan 0

	assert_fails 'is not at PACKAGE/BINARY_PACKAGE/Cargo.lock' scripts/scan-advisories.sh out
}

# --- Fixtures ----------------------------------------------------------------

new_repo() {
	scratch=$(mktemp -d)
	cd "$scratch"
	cp -R "$repo_root/scripts" scripts
	mkdir -p packages bin fake
	: >fake/calls
	export GITHUB_STEP_SUMMARY=$scratch/summary.md PATH="$scratch/bin:$PATH"
	cat >bin/osv-scanner <<EOF
#!/usr/bin/env bash
echo "\$*" >>"$scratch/fake/calls"
cat "$scratch/fake/report" 2>/dev/null
exit "\$(cat "$scratch/fake/status")"
EOF
	chmod +x bin/osv-scanner
}

write_lock() {
	mkdir -p "$(dirname "$1")"
	printf 'version = 4\n\n[[package]]\nname = "serde_json"\nversion = "1.0.154"\n' >"$1"
}

# fake_scan STATUS [TABLE_ROW]: the next scans exit STATUS, printing osv-scanner's
# markdown report with TABLE_ROW when given.
fake_scan() {
	echo "$1" >fake/status
	if [[ -n ${2:-} ]]; then
		printf 'Total 1 package affected by 1 known vulnerability (0 Critical, 0 High, 0 Medium, 0 Low, 1 Unknown) from 1 ecosystem.\n\n| OSV URL | CVSS | Ecosystem | Package | Version | Fixed Version | Source |\n| --- | --- | --- | --- | --- | --- | --- |\n%s\n' "$2" >fake/report
	else
		rm -f fake/report
	fi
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
