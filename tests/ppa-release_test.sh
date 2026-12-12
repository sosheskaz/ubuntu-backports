#!/usr/bin/env bash
# Exercise the release check with the Launchpad responses it sees after upload.
set -euo pipefail
repo_root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
mkdir -p scripts/lib packages bin
cp "$repo_root/scripts/ppa-release.sh" scripts/
cp "$repo_root/scripts/lib/common.sh" scripts/lib/
cp "$repo_root/packages/htop.env" packages/

cat >scripts/ppa-published.sh <<'SH'
#!/usr/bin/env bash
printf '%s\n' 'version=3.5.3-1~bpo26.04.1~ppa1' "published=${LOOKUP_PUBLISHED:-true}"
SH
cat >bin/curl <<'SH'
#!/usr/bin/env bash
out= endpoint=source
while (($#)); do
	case $1 in
		--output) out=$2; shift ;;
		--head) endpoint=index ;;
		ws.op=getBuilds) endpoint=builds ;;
		ws.op=getPublishedBinaries) endpoint=binaries ;;
	esac
	shift
done
if [[ $endpoint == index ]]; then
	cat index.status
	exit
fi
cat "$endpoint.json" >"$out"
printf '200'
SH
chmod +x scripts/ppa-published.sh bin/curl
export PATH="$work/bin:$PATH" LP_USER=sosheskaz PPA_NAME=backports
export GITHUB_OUTPUT="$work/output"

readonly name=htop version=3.5.3-1~bpo26.04.1~ppa1
readonly series=https://api.launchpad.net/devel/ubuntu/resolute
readonly publication=https://api.launchpad.net/devel/~sosheskaz/+archive/ubuntu/backports/+sourcepub/19023037
source_record() {
	jq -cn --arg name "$name" --arg version "$version" --arg series "$series" --arg publication "$publication" \
		--arg created "$1" --arg status "$2" '{entries: [{source_package_name:$name, source_package_version:$version,
			distro_series_link:$series, self_link:$publication, date_created:$created, status:$status}]}' >source.json
}
check() {
	: >"$GITHUB_OUTPUT"
	scripts/ppa-release.sh htop resolute amd64 "$@" >result 2>error
}

source_record "$(date -u +%Y-%m-%dT%H:%M:%SZ)" Published
printf '%s\n' '{"entries":[{"arch_tag":"amd64","buildstate":"Successfully built"}]}' >builds.json
jq -cn --arg name "$name" --arg version "$version" --arg arch "$series/amd64" \
	'{entries: [{binary_package_name:$name,binary_package_version:$version,distro_arch_series_link:$arch,status:"Published"}]}' >binaries.json
check
grep -Fx 'release_status=ready' "$GITHUB_OUTPUT"
grep -Fx "version=$version" "$GITHUB_OUTPUT"

printf '404' >index.status
check --install
grep -Fx 'release_status=pending' "$GITHUB_OUTPUT"
grep -F 'signed Release metadata is still missing' result

source_record 2000-01-01T00:00:00Z Published
if check --install; then echo 'expected overdue Release metadata to fail' >&2; exit 1; fi
grep -F 'publication overdue (signed Release metadata is still missing' error

source_record "$(date -u +%Y-%m-%dT%H:%M:%SZ)" Published
printf '503' >index.status
if check --install; then echo 'expected an indeterminate APT endpoint to fail' >&2; exit 1; fi
grep -F 'InRelease returned HTTP 503' error

printf '%s\n' '{"entries":[]}' >binaries.json
check
grep -Fx 'release_status=pending' "$GITHUB_OUTPUT"

source_record "$(date -u +%Y-%m-%dT%H:%M:%SZ)" Deleted
if check; then echo 'expected a deleted source to fail verification' >&2; exit 1; fi
grep -F 'source is Deleted' error

source_record 2000-01-01T00:00:00Z Published
if check; then echo 'expected overdue publication to fail' >&2; exit 1; fi
grep -F 'overdue' error

source_record "$(date -u +%Y-%m-%dT%H:%M:%SZ)" Published
printf '%s\n' '{"entries":[{"arch_tag":"amd64","buildstate":"Failed to build"}]}' >builds.json
if check; then echo 'expected a failed build to fail verification' >&2; exit 1; fi
grep -F 'Failed to build' error

printf '%s\n' '{"entries":null}' >builds.json
if check; then echo 'expected a malformed response to fail verification' >&2; exit 1; fi
grep -F 'unexpected Launchpad response' error

git init -q -b main
git add packages/htop.env
git -c user.email=test@example.invalid -c user.name=test -c commit.gpgsign=false commit -qm 'add htop'
LOOKUP_PUBLISHED=false check
grep -Fx 'release_status=pending' "$GITHUB_OUTPUT"
grep -F 'no accepted source yet' result
