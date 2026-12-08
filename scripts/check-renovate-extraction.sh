#!/usr/bin/env bash
# Assert that Renovate, using only this checkout's config, tracks every
# package manifest: one deb dependency per packages/<name>.env with the
# manifest's depName, DEBIAN_VERSION and suite, and a lookup without warnings.
#
# Runs Renovate's local platform (lookup dry run, no writes, no GitHub token).
# The PR preview in renovate.yml merges the PR's config with the default
# branch's, so a broken matcher in a PR can hide behind the old one; this
# check sees only the checkout.
#
# Usage: check-renovate-extraction.sh   (renovate on PATH)
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=scripts/lib/common.sh
. scripts/lib/common.sh

command -v renovate >/dev/null || die "renovate is not on PATH (mise exec node npm:renovate -- $0)"
log_file=$(mktemp)
if ! RENOVATE_PLATFORM=local RENOVATE_ENABLED_MANAGERS='["custom.regex"]' \
	LOG_LEVEL=debug LOG_FORMAT=json renovate >"$log_file" 2>&1; then
	tail -n 50 "$log_file" >&2
	die "renovate failed"
fi

# One line per extracted dependency: file, depName, currentValue, datasource,
# registryUrl, number of warnings, skipReason.
mapfile -t actual < <(jq -r '
	select(.msg == "packageFiles with updates") | .config.regex // [] | .[] |
	.packageFile as $f | .deps[] |
	[$f, .depName, .currentValue, .datasource, (.registryUrls // [] | first // ""),
	 (.warnings // [] | length), (.skipReason // "")] | @tsv' "$log_file" | sort)
log "renovate extracted ${#actual[@]} dependencies:"
printf '  %s\n' "${actual[@]}" >&2

failures=0
for manifest in packages/*.env; do
	manifest_load "$manifest"
	match=$(printf '%s\n' "${actual[@]}" | awk -F'\t' -v f="$manifest" '$1 == f')
	IFS=$'\t' read -r _ dep value datasource registry warnings skip <<<"$match"
	problem=''
	if [[ -z $match ]]; then
		problem="not extracted"
	elif [[ $(wc -l <<<"$match") -ne 1 ]]; then
		problem="extracted more than once"
	elif [[ $dep != "$MANIFEST_DEP_NAME" || $value != "$MANIFEST_DEBIAN_VERSION" || $datasource != deb ]]; then
		problem="extracted as $dep=$value ($datasource), expected $MANIFEST_DEP_NAME=$MANIFEST_DEBIAN_VERSION (deb)"
	elif [[ $registry != *"suite=$MANIFEST_SUITE&"* ]]; then
		problem="registry URL '$registry' does not select suite $MANIFEST_SUITE"
	elif [[ -n $skip || $warnings != 0 ]]; then
		problem="lookup skipped ($skip) or warned ($warnings warnings)"
	fi
	if [[ -n $problem ]]; then
		log "FAIL $manifest: $problem"
		failures=$((failures + 1))
	else
		log "ok   $manifest: $dep $value from $MANIFEST_SUITE"
	fi
done
((failures == 0)) || die "$failures manifest(s) not tracked correctly by Renovate"
