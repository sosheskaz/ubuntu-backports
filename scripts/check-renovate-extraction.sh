#!/usr/bin/env bash
# Assert that Renovate, using only this checkout's config, tracks every
# package manifest: one dependency per packages/<name>.env, with a lookup
# without warnings, that matches the manifest:
#   debian-backport: deb datasource, depName, DEBIAN_VERSION and suite;
#   go-release: github-release-attachments datasource, depName (the
#     repository), UPSTREAM_TAG and SOURCE_SHA256 as the digest.
#   go-upstream: github-releases datasource, depName (the repository),
#     UPSTREAM_TAG and UPSTREAM_COMMIT as the digest.
#   crates-io: crate datasource, depName (the crate) and CRATE_VERSION; the
#     build checks the crate against the crates.io index instead of a digest.
#
# Runs Renovate's local platform (lookup dry run, no writes). go-release and
# go-upstream lookups query GitHub, which Renovate skips without GITHUB_COM_TOKEN (any
# token that can read public releases).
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

# One line per extracted dependency: file, depName, currentValue,
# currentDigest, datasource, registryUrl, number of warnings, skipReason.
mapfile -t actual < <(jq -r '
	select(.msg == "packageFiles with updates") | .config.regex // [] | .[] |
	.packageFile as $f | .deps[] |
	[$f, .depName, .currentValue, (.currentDigest // ""), .datasource,
	 (.registryUrls // [] | first // ""), (.warnings // [] | length), (.skipReason // "")] | @tsv' "$log_file" | sort)
log "renovate extracted ${#actual[@]} dependencies:"
printf '  %s\n' "${actual[@]}" >&2

failures=0
for manifest in packages/*.env; do
	manifest_load "$manifest"
	match=$(printf '%s\n' "${actual[@]}" | awk -F'\t' -v f="$manifest" '$1 == f')
	# Not IFS=$'\t': tab is IFS whitespace, so read would merge empty fields.
	IFS=$'\x1f' read -r _ dep value digest datasource registry warnings skip <<<"${match//$'\t'/$'\x1f'}"
	case $MANIFEST_SOURCE in
	debian-backport) want="$MANIFEST_DEP_NAME=$MANIFEST_DEBIAN_VERSION@ (deb)" ;;
	go-release) want="$MANIFEST_DEP_NAME=$MANIFEST_UPSTREAM_TAG@$MANIFEST_SOURCE_SHA256 (github-release-attachments)" ;;
	go-upstream) want="$MANIFEST_DEP_NAME=$MANIFEST_UPSTREAM_TAG@$MANIFEST_UPSTREAM_COMMIT (github-releases)" ;;
	crates-io) want="$MANIFEST_DEP_NAME=$MANIFEST_RELEASE_VERSION@ (crate)" ;;
	esac
	got="$dep=$value@$digest ($datasource)"
	problem=''
	if [[ -z $match ]]; then
		problem="not extracted"
	elif [[ $(wc -l <<<"$match") -ne 1 ]]; then
		problem="extracted more than once"
	elif [[ $got != "$want" ]]; then
		problem="extracted as $got, expected $want"
	elif [[ $MANIFEST_SOURCE == debian-backport && $registry != *"suite=$MANIFEST_SUITE&"* ]]; then
		problem="registry URL '$registry' does not select suite $MANIFEST_SUITE"
	elif [[ $skip == github-token-required ]]; then
		problem="the lookup needs a GitHub token: set GITHUB_COM_TOKEN (locally: GITHUB_COM_TOKEN=\$(gh auth token) mise run test:renovate)"
	elif [[ -n $skip || $warnings != 0 ]]; then
		problem="lookup skipped ($skip) or warned ($warnings warnings)"
	fi
	if [[ -n $problem ]]; then
		log "FAIL $manifest: $problem"
		failures=$((failures + 1))
	else
		log "ok   $manifest: $got"
	fi
done
((failures == 0)) || die "$failures manifest(s) not tracked correctly by Renovate"
