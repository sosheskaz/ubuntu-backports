#!/usr/bin/env bash
# Print the build matrix for package manifests as compact JSON:
#   {"include":[{"package":"htop","series":"resolute","ppa":"backports"}]}
#
# Usage:
#   changed-packages.sh --base REF [--head REF] [--rebuild-all-on PATHSPEC]...
#       Packages whose packages/<name>.env, packages/<name>.smoke.sh or
#       vendor notices or packaging in packages/<name>/ changed between the merge base of REF
#       and HEAD (default HEAD), deletions included. Packages whose
#       manifest was deleted are skipped. If any --rebuild-all-on pathspec
#       changed (the build pipeline itself), every package is included. A REF
#       of all zeros (first push of a branch) or one that is not in the local
#       history also selects every package.
#   changed-packages.sh --all
#   changed-packages.sh --package NAME
# Add --ubuntu-only for Launchpad jobs or --trixie-only for Debian builds.
# --with-image also emits the selected build container image.
set -euo pipefail

repo_root=$(git rev-parse --show-toplevel)
cd "$repo_root"
# shellcheck source=scripts/lib/common.sh
. scripts/lib/common.sh

mode='' base='' head=HEAD package='' target_filter='' with_image=false
rebuild_all_on=()
while (($#)); do
	case $1 in
	--with-image) with_image=true ;;
	--ubuntu-only) target_filter=ubuntu ;;
	--trixie-only) target_filter=debian ;;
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
		# Deleted paths count: a package whose packaging lost a file must
		# rebuild. --no-renames shows a renamed manifest as delete + add. The
		# manifest check below drops names whose manifest is gone.
		mapfile -t names < <(
			git diff --name-only --no-renames "$base...$head" -- packages/ |
				sed -nE -e 's#^packages/([^/]+)\.(env|smoke\.sh|vendor-copyright|vendor-inventory)$#\1#p' -e 's#^packages/([^/]+)/.*#\1#p' |
				sort -u
		)
	fi
	;;
esac

entries=()
for name in "${names[@]}"; do
	# Skips packages whose manifest was deleted or renamed away.
	[[ -f packages/$name.env ]] || continue
	manifest_load "packages/$name.env"
	for series in "${MANIFEST_SERIES[@]}"; do
		[[ -z $target_filter || $(target_distro "$series") == "$target_filter" ]] || continue
		image=''
		if [[ $with_image == true ]]; then
			case $series in
			trixie) image=debian:trixie@sha256:3cda3ca472ce45507a5109c6a3907093e24d9ae67d55954c9a07a45665dafba2 ;;
			resolute) image=ubuntu:resolute@sha256:a8417def3fc37c2d8cf513fe69ef871d415a45a27847779fae461c5047710edd ;;
			*) image="ubuntu:$series" ;;
			esac
		fi
		entries+=("$name" "$series" "$MANIFEST_PPA" "$image")
	done
done

jq -cn --argjson with_image "$with_image" '$ARGS.positional as $a
	| {include: [range(0; $a | length; 4)
		| {package: $a[.], series: $a[. + 1], ppa: $a[. + 2]}
		  + (if $with_image then {image: $a[. + 3]} else {} end)]}' \
	--args "${entries[@]}"
