#!/usr/bin/env bash
# Generate the complete desired pkg catalog from the existing release pins.
set -euo pipefail

cd "$(dirname "$0")/.."
# shellcheck source=scripts/lib/common.sh
. scripts/lib/common.sh

# Each receipt binds the package to its upstream inputs, shared builder, and
# the port overlay used for this origin. An unrelated port update can reuse
# the canonical bytes already published for this one.
build_inputs() {
	local id=$1 origin=$2 file dir
	local overlays=()
	for dir in packaging/pkg/ports/Mk packaging/pkg/ports/lang/rust-bin "packaging/pkg/ports/$origin"; do
		[[ ! -d $dir ]] || overlays+=("$dir")
	done
	git ls-files --cached --others --exclude-standard -- \
		scripts/build-pkg.sh 'scripts/lib/pkg-build*.sh' 'packaging/pkg/*' \
		":(exclude)packaging/pkg/packages.tsv" \
		":(exclude)packaging/pkg/port-overrides.tsv" \
		":(exclude)packaging/pkg/ports/*" |
		LC_ALL=C sort -u |
		while IFS= read -r file; do
			[[ -f $file ]] || continue
			shasum -a 256 "$file"
		done
	if [[ -f packaging/pkg/port-overrides.tsv ]]; then
		awk -v id="$id" '$1 !~ /^#/ && $2 == id' packaging/pkg/port-overrides.tsv
	fi
	(("${#overlays[@]}" > 0)) || return 0
	find "${overlays[@]}" -type f -print |
		LC_ALL=C sort -u |
		while IFS= read -r file; do
			shasum -a 256 "$file"
		done
}

packages() {
	local id origin name revision sources_required extra upstream version path row inputs digest
	local ids=() have=' '
	local native_name='^[a-z0-9][a-z0-9.-]+$' native_origin='^[a-z0-9-]+/[a-z0-9][a-z0-9.-]+$'
	while read -r id origin name revision sources_required extra; do
		[[ -n $id && $id != \#* ]] || continue
		[[ $id =~ $native_name && $name =~ $native_name && $origin =~ $native_origin &&
			$revision =~ ^(0|[1-9][0-9]*)$ && $sources_required =~ ^(true|false)$ &&
			-z $extra && $have != *" $id "* ]] ||
			die "invalid or repeated BSD package row for '$id'"
		have+="$id "
		ids+=("$id")
		manifest_load "packages/$id.env"
		upstream=${MANIFEST_RELEASE_VERSION:-$MANIFEST_UPSTREAM_VERSION}
		[[ $upstream =~ ^[0-9]+(\.[0-9]+)*[a-z0-9]*$ ]] ||
			die "$id upstream version '$upstream' needs an explicit native version mapping"
		version=$upstream
		[[ $revision == 0 ]] || version+="_$revision"
		row=$(jq -cSn --arg id "$id" --arg name "$name" --arg origin "$origin" \
			--arg upstream "$upstream" --arg version "$version" --argjson revision "$revision" \
			--arg source "$MANIFEST_SOURCE" --arg repo "$MANIFEST_DEP_NAME" \
			--arg tag "$MANIFEST_UPSTREAM_TAG" --arg commit "$MANIFEST_UPSTREAM_COMMIT" \
			--arg sha256 "$MANIFEST_SOURCE_SHA256" \
			--argjson sources_required "$sources_required" \
			'{id:$id,name:$name,origin:$origin,upstream:$upstream,version:$version,
			 revision:$revision,source:$source,repo:$repo,tag:$tag,commit:$commit,sha256:$sha256,
			 sources_required:$sources_required}')
		inputs=$(build_inputs "$id" "$origin")
		digest=$(printf '%s\n' "$row" "$inputs" | shasum -a 256)
		jq -c --arg digest "${digest%% *}" '. + {input_digest:$digest}' <<<"$row"
	done < packaging/pkg/packages.tsv

	(("${#ids[@]}" > 0)) || die 'the BSD package plan is empty'
	for path in packages/*.env; do
		id=${path##*/}
		id=${id%.env}
		[[ $have == *" $id "* ]] || die "$path needs a BSD package row"
	done
}

packages | jq -es '
	if length == 0 or (map(.name) | length != (unique | length))
	then error("the BSD plan requires unique package names") else . end
	| . as $packages
	| {channels: [
		{id:"freebsd", path:"pkg/freebsd/FreeBSD:15:amd64", prefix:"pkg-freebsd-amd64"},
		{id:"opnsense", path:"pkg/opnsense/26.7/FreeBSD:15:amd64", prefix:"pkg-opnsense26.7-amd64"}
	] | map(.prefix as $prefix
		| .packages = ($packages | map(. + {release_tag: ([$prefix,.name,.version] | join("-"))}))
		| del(.prefix))}
'
