#!/usr/bin/env bash
# Print the build matrix for package manifests as compact JSON:
#   {"include":[{"package":"htop","series":"resolute"}]}
#
# Usage:
#   changed-packages.sh --base REF [--head REF] [--rebuild-all-on PATHSPEC]...
#       Packages whose manifest, smoke test or vendored notices changed
#       between the merge base of REF and HEAD (default HEAD). Deleted
#       manifests are skipped. If any --rebuild-all-on pathspec changed (the
#       build pipeline itself), every package is included. A REF of all zeros
#       (first push of a branch) or one that is not in the local history also
#       selects every package.
#   changed-packages.sh --all
#   changed-packages.sh --package NAME
set -euo pipefail

repo_root=$(git rev-parse --show-toplevel)
cd "$repo_root"
# shellcheck source=scripts/lib/common.sh
. scripts/lib/common.sh

mode='' base='' head=HEAD package=''
rebuild_all_on=()
while (($#)); do
	case $1 in
	--all) mode='all' ;;
	--package)
		mode='package'
		package=${2:?--package needs a name}
		shift
		;;
	--base)
		mode='diff'
		base=${2:?--base needs a ref}
		shift
		;;
	--head)
		head=${2:?--head needs a ref}
		shift
		;;
	--rebuild-all-on)
		rebuild_all_on+=("${2:?--rebuild-all-on needs a pathspec}")
		shift
		;;
	*) die "unknown argument: $1" ;;
	esac
	shift
done
[[ -n $mode ]] || die "one of --base, --all or --package is required"

all_packages() {
	local f
	for f in packages/*.env; do
		[[ -e $f ]] || continue
		basename "$f" .env
	done
}

names=()
case $mode in
all) mapfile -t names < <(all_packages) ;;
package)
	[[ $package =~ $PACKAGE_NAME_RE ]] || die "invalid package name '$package'"
	[[ -f packages/$package.env ]] || die "no manifest packages/$package.env"
	names=("$package")
	;;
diff)
	if [[ $base =~ ^0+$ ]] || ! git rev-parse --quiet --verify "$base^{commit}" >/dev/null; then
		log "base '$base' is not usable; selecting all packages"
		mapfile -t names < <(all_packages)
	elif ((${#rebuild_all_on[@]})) && ! git diff --quiet "$base...$head" -- "${rebuild_all_on[@]}"; then
		log "build pipeline changed; selecting all packages"
		mapfile -t names < <(all_packages)
	else
		# A deleted notice file still needs a build. The manifest check below
		# filters out packages that were removed or renamed.
		mapfile -t names < <(
			git diff --name-only --no-renames "$base...$head" -- packages/ |
				sed -nE 's#^packages/([^/]+)\.(env|smoke\.sh|vendor-copyright|vendor-inventory)$#\1#p' |
				sort -u
		)
	fi
	;;
esac

entries=()
for name in "${names[@]}"; do
	# A smoke script can change while its manifest is being deleted.
	[[ -f packages/$name.env ]] || continue
	manifest_load "packages/$name.env"
	for series in "${MANIFEST_SERIES[@]}"; do
		entries+=("$name" "$series")
	done
done

jq -cn '$ARGS.positional as $a
	| {include: [range(0; $a | length; 2) | {package: $a[.], series: $a[. + 1]}]}' \
	--args "${entries[@]}"
