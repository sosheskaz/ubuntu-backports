#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Exercise the packaged compiler refresh without changing the checkout.
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
tar -cf - scripts packages packaging/pkg | tar -xf - -C "$scratch"
cd "$scratch"
git init -q
scripts/plan-pkg.sh > before.json
printf '\n# Updated compiler distribution pin\n' >> packaging/pkg/ports/lang/rust-bin/distinfo
scripts/plan-pkg.sh > after.json

jq -en --slurpfile before before.json --slurpfile after after.json '
	def packages_by_channel:
		[.channels[] | .id as $channel | .packages[] | {channel:$channel,id,input_digest}];
	($before[0] | packages_by_channel) as $old
	| ($after[0] | packages_by_channel) as $new
	| ($old | length) > 0
	and ([$old[], $new[]] | group_by(.channel,.id) | all(length == 2))
	and ([$old[], $new[]] | group_by(.channel,.id)
		| map(select(.[0].input_digest != .[1].input_digest) | .[0] | [.channel,.id]))
		== [["opnsense","dust"],["opnsense","fd"],["opnsense","lolcrab"],
			["opnsense","ripgrep"],["opnsense","zoxide"]]
' >/dev/null
printf 'A compiler refresh changes build inputs only for OPNsense Rust packages.\n'
