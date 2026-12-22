#!/bin/sh
# Exercise a signed catalog through the stock pkg client in a disposable guest.
set -eu
export LC_ALL=C

fail() { printf '%s\n' "$*" >&2; exit 1; }

[ "$#" -eq 4 ] || fail "usage: verify-pkg-archive.sh CHANNEL PLAN_JSON SITE_URL PUBLIC_KEY"
[ "${PKG_SMOKE_DISPOSABLE:-}" = 1 ] && [ "$(id -u)" -eq 0 ] ||
	fail "run as root in a disposable guest with PKG_SMOKE_DISPOSABLE=1 to verify installation"
case "$(uname -s)/$(uname -m)/$(uname -r)" in
	FreeBSD/amd64/15.*) ;;
	*) fail "expected a FreeBSD 15 amd64 guest" ;;
esac

channel=$1
plan=$2
site=${3%/}
key=$(realpath "$4")
case $site in
	https://*|http://*|file:///*) ;;
	*) fail "expected an HTTPS, HTTP or absolute file URL" ;;
esac
case $channel in
	freebsd)
		relative=pkg/freebsd/FreeBSD:15:amd64
		official=FreeBSD-ports
		! command -v opnsense-version >/dev/null || fail "use a stock FreeBSD guest for this channel"
		;;
	opnsense)
		relative=pkg/opnsense/26.7/FreeBSD:15:amd64
		official=OPNsense
		case "$(opnsense-version -v)" in
			26.7|26.7.*) ;;
			*) fail "expected a stock OPNsense 26.7 guest" ;;
		esac
		;;
	*) fail "unknown pkg channel: $channel" ;;
esac

url=$site/$relative
repo=Sosheskaz
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/repos" "$work/wrong-repo" "$work/wrong-db" "$work/cache"
jq -er --arg channel "$channel" --arg path "$relative" '
	[.channels[] | select(.id == $channel)] | if length != 1 then error("ambiguous pkg channel") else .[0] end
	| if .path != $path or (.packages | length) == 0 then error("invalid pkg channel") else .packages[] end
	| [.id, .name, .version, .origin, .upstream] | join(" ")
' "$plan" > "$work/rows"

fetch -q -o "$work/archive-key.pub" "$url/archive-key.pub"
cmp -s "$key" "$work/archive-key.pub" || fail "served pkg public key differs from the trusted key"

if [ -n "${PKG_EXPECTED_DATA_SHA256:-}" ]; then
	fetch -q -o "$work/data.pkg" "$url/data.pkg"
	[ "$(sha256 -q "$work/data.pkg")" = "$PKG_EXPECTED_DATA_SHA256" ] ||
		fail "served pkg catalog differs from the staged catalog"
fi

write_archive_config() {
	jq -n --arg url "$url" --arg key "$2" '{
		Sosheskaz: {url: $url, mirror_type: "none", signature_type: "pubkey", pubkey: $key, enabled: false}
	}' > "$1/Sosheskaz.conf"
}
write_archive_config "$work/repos" "$key"

case $channel in
	freebsd)
		cat > "$work/repos/official.conf" <<'CONF'
FreeBSD-ports: {
	url: "pkg+https://pkg.FreeBSD.org/${ABI}/quarterly",
	mirror_type: "srv",
	signature_type: "fingerprints",
	fingerprints: "/usr/share/keys/pkg",
	enabled: true
}
CONF
		;;
	opnsense) cp /usr/local/etc/pkg/repos/OPNsense.conf "$work/repos/official.conf" ;;
esac

client() { pkg -R "$work/repos" -o PKG_CACHEDIR="$work/cache" "$@"; }

# First use the exact opt-in flow required of a consumer.
client update -f -r "$repo"
awk '{print $2, $3, $4}' "$work/rows" > "$work/expected"
sort -o "$work/expected" "$work/expected"
client rquery -U -r "$repo" -a '%n %v %o' > "$work/observed"
sort -o "$work/observed" "$work/observed"
diff -u "$work/expected" "$work/observed" || fail "published $channel metadata differs from the plan"

# Re-run the same update with a different key and a fresh catalog database.
openssl genrsa -out "$work/wrong.key" 2048 2>/dev/null
openssl rsa -in "$work/wrong.key" -pubout -out "$work/wrong.pub" 2>/dev/null
rm "$work/wrong.key"
write_archive_config "$work/wrong-repo" "$work/wrong.pub"
wrong_client() { pkg -R "$work/wrong-repo" -o PKG_DBDIR="$work/wrong-db" "$@"; }
# After a signature failure pkg can report success when the fallback archive
# has the same timestamp. Verify the error and what the client can query.
wrong_client update -f -r "$repo" > "$work/wrong.log" 2>&1 || :
grep -qi 'invalid signature' "$work/wrong.log" || {
	cat "$work/wrong.log" >&2
	fail "wrong-key update did not report a signature verification failure"
}
wrong_client rquery -U -r "$repo" -a '%n' > "$work/wrong-catalog" 2>> "$work/wrong.log" || :
[ ! -s "$work/wrong-catalog" ] || fail "pkg loaded a catalog under the wrong public key"
printf 'The wrong public key left no queryable packages in %s.\n' "$repo"

client update -f -r "$official"
client rquery -U -a '%R' > "$work/default-queries"
if grep -qxF "$repo" "$work/default-queries"; then
	fail "the pkg catalog participated in a repository query without opt-in"
fi

# With -r the client's solver only considers the named catalog. Install
# dependencies that are not part of this archive from the device's own feed.
client rquery -U -r "$repo" -a '%dn' > "$work/dependencies"
sort -u -o "$work/dependencies" "$work/dependencies"
awk '{print $2}' "$work/rows" > "$work/names"
set --
while IFS= read -r dependency; do
	[ -n "$dependency" ] || continue
	case $dependency in
		-*|*[!A-Za-z0-9_.+-]*) fail "invalid dependency name '$dependency'" ;;
	esac
	if ! grep -qxF "$dependency" "$work/names"; then
		set -- "$@" "$dependency"
	fi
done < "$work/dependencies"
[ "$#" -eq 0 ] || client install -Uy -r "$official" "$@"

# Where the native feed has an older package, rehearse replacing it.
client rquery -U -r "$official" -a '%n %v' > "$work/official-versions"
upgrade=''
while read -r _ name version _ _; do
	previous=$(awk -v name="$name" '$1 == name { print $2 }' "$work/official-versions")
	if [ -n "$previous" ] && [ "$(pkg version -t "$previous" "$version")" = '<' ]; then
		upgrade=$name
		break
	fi
done < "$work/rows"

if [ -n "$upgrade" ]; then
	client install -Ufy -r "$official" "$upgrade"
	[ "$(client query '%v' "$upgrade")" = "$previous" ] || fail "failed to install the native baseline for $upgrade"
	client upgrade -Un "$upgrade" > "$work/normal-upgrade"
	if grep -F "$upgrade:" "$work/normal-upgrade" | grep -qF "$version"; then
		fail "an ordinary upgrade selected the backport of $upgrade"
	fi
	client upgrade -Uy -r "$repo" "$upgrade"
	[ "$(client query '%v %R' "$upgrade")" = "$version $repo" ] ||
		fail "$upgrade did not upgrade from the selected archive"
else
	printf 'No published version exceeds a currently available native build on %s.\n' "$channel"
fi

set --
while read -r _ name _ _ _; do set -- "$@" "$name"; done < "$work/rows"
client install -Ufy -r "$repo" "$@"

version_line() {
	got=$1
	want=$2
	[ "$got" = "$want" ] || fail "binary reported '$got', expected '$want'"
}

while read -r id name version origin upstream; do
	installed=$(client query '%n %v %o %R' "$name")
	expected="$name $version $origin $repo"
	[ "$installed" = "$expected" ] || fail "$name installed as '$installed', expected '$expected'"
	case $id in
		duf)
			reported=$(duf --version)
			case $reported in "duf $upstream" | "duf $upstream "*) ;; *) fail "unexpected $reported" ;; esac
			duf --json > "$work/duf.json"
			grep -q '"mount_point": "/"' "$work/duf.json"
			;;
		dust) version_line "$(dust --version)" "Dust $upstream" ;;
		fd) version_line "$(fd --version)" "fd $upstream" ;;
		fzf)
			reported=$(fzf --version)
			version_line "${reported%% *}" "$upstream"
			[ "$(printf 'apple\nbanana\n' | fzf --filter ban)" = banana ]
			;;
		go-yq)
			version_line "$(yq --version)" "yq (https://github.com/mikefarah/yq/) version v$upstream"
			[ "$(printf 'a: {b: 1}\n' | yq '.a.b')" = 1 ]
			;;
		golang-1.27) version_line "$(go127 version)" "go version go$upstream freebsd/amd64" ;;
		healthchecksio-cli)
			version_line "$(healthchecksio-cli --version)" "healthchecksio-cli version $upstream"
			healthchecksio-cli exec --help > "$work/healthchecks-help"
			grep -q 'Usage:' "$work/healthchecks-help"
			;;
		htop)
			reported=$(htop --version)
			version_line "$(printf '%s\n' "$reported" | sed -n '1p')" "htop $upstream"
			;;
		lolcrab)
			reported=$(lolcrab --version)
			escape=$(printf '\033')
			version_line "$(printf '%s\n' "$reported" | sed "s/$escape\[[0-9;]*m//g")" "lolcrab $upstream"
			;;
		restic)
			reported=$(restic version)
			case $reported in "restic $upstream "*) ;; *) fail "unexpected $reported" ;; esac
			;;
		ripgrep)
			reported=$(rg --version)
			version_line "$(printf '%s\n' "$reported" | sed -n '1p')" "ripgrep $upstream"
			[ "$(printf 'foobar\nfoobaz\n' | rg --no-config --pcre2 'foo(?=baz)')" = foobaz ]
			;;
		swys) version_line "$(swys --version)" "swys version $upstream" ;;
		tmux) version_line "$(tmux -V)" "tmux $upstream" ;;
		zoxide) version_line "$(zoxide --version)" "zoxide $upstream" ;;
		*) fail "no native CLI smoke example defined for $id" ;;
	esac
	printf 'Installed and ran %s (%s) from %s.\n' "$name" "$version" "$repo"
done < "$work/rows"
