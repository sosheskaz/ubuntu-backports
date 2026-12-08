#!/usr/bin/env bash
# Report known advisories (OSV) for the crates that vendored Rust packages
# ship. Report-only: findings become warnings and a job summary, because the
# fix comes from upstream releasing new versions (see README "Rust packages").
# The scan itself fails only if osv-scanner could not scan.
#
# Usage: scan-advisories.sh DIR
#
# DIR holds PACKAGE/BINARY_PACKAGE/Cargo.lock files as smoke-test.sh writes
# them, possibly under per-artifact directories. packages/PACKAGE.osv-scanner.toml,
# if present, is passed as osv-scanner's config ([[IgnoredVulns]] entries,
# each with a reason).
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
. "$(dirname "$0")/lib/common.sh"

# download-artifact may not create DIR when no package uploaded a lockfile.
dir=$(abs_dir "${1:?usage: scan-advisories.sh DIR}" --create)
cd "$(dirname "$0")/.."
summary=${GITHUB_STEP_SUMMARY:-/dev/null}

mapfile -t locks < <(find "$dir" -type f -name Cargo.lock | sort)
if ((${#locks[@]} == 0)); then
	log "no vendored Rust packages were built; nothing to scan"
	exit 0
fi

work=$(mktemp -d)
for lock in "${locks[@]}"; do
	bin=$(basename "$(dirname "$lock")")
	package=$(basename "$(dirname "$(dirname "$lock")")")
	[[ $package =~ $PACKAGE_NAME_RE && $bin =~ $PACKAGE_NAME_RE ]] ||
		die "$lock is not at PACKAGE/BINARY_PACKAGE/Cargo.lock"
	args=(scan source --lockfile "$lock" --format markdown)
	config=packages/$package.osv-scanner.toml
	[[ ! -f $config ]] || args+=(--config "$config")

	# 0: nothing known; 1: advisories found; anything else: no scan happened
	# (127 for unreadable input or config, 128 for a lockfile with no packages).
	status=0
	osv-scanner "${args[@]}" >"$work/report.md" 2>"$work/stderr" || status=$?
	case $status in
	0)
		log "$package ($bin): no known advisories"
		printf '### %s (%s): no known advisories\n\n' "$package" "$bin" >>"$summary"
		;;
	1)
		total=$(grep -m1 '^Total ' "$work/report.md" || echo 'known advisories found')
		log "$package ($bin): $total"
		cat "$work/report.md" >&2
		printf '::warning title=Advisories in %s::%s (%s): %s See the job summary; the fix is a new upstream release.\n' \
			"$package" "$package" "$bin" "$total"
		{
			printf '### %s (%s)\n\n' "$package" "$bin"
			cat "$work/report.md"
			printf '\n'
		} >>"$summary"
		;;
	*)
		cat "$work/stderr" >&2
		die "osv-scanner could not scan $lock (exit $status)"
		;;
	esac
done
