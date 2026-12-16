#!/bin/sh
# Generate a signed pkg catalog from the exact staged channel contents.
set -eu

fail() { printf '%s\n' "$*" >&2; exit 1; }

[ "$#" -eq 4 ] || fail "usage: pkg-catalog.sh CHANNEL PLAN_JSON SITE RSA_KEY"
channel=$1
plan=$2
site=$3
key=$(realpath "$4")
abi=FreeBSD:15:amd64
case $channel in
	freebsd) relative=pkg/freebsd/$abi ;;
	opnsense) relative=pkg/opnsense/26.7/$abi ;;
	*) fail "unknown pkg channel: $channel" ;;
esac

root=$site/$relative
[ -d "$root/All" ] || fail "payload staging directory is missing: $root/All"
[ -f "$key" ] || fail "missing pkg signing key"
case $key in
	"$(realpath "$site")"/*) fail "signing key must be outside the staged site" ;;
esac

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
jq -er --arg channel "$channel" --arg path "$relative" '
	[.channels[] | select(.id == $channel)] | if length != 1 then error("ambiguous pkg channel") else .[0] end
	| if .path != $path or (.packages | length) == 0 then error("invalid pkg channel") else .packages[] end
	| if (.name | test("^[a-z0-9][a-z0-9-]*$"))
		and (.release_tag | test("^pkg-[a-zA-Z0-9][a-zA-Z0-9._-]*$"))
		and (.version | test("^[0-9][a-zA-Z0-9._,]*$"))
		and (.origin | test("^[a-z0-9][a-z0-9-]*/[a-zA-Z0-9][a-zA-Z0-9._+-]*$"))
	then [.release_tag, .name, .version, .origin] | join(" ")
	else error("invalid pkg manifest identity") end
' "$plan" > "$work/rows"

while read -r tag name version origin; do
	file=$root/All/$tag/$name.pkg
	[ -f "$file" ] && [ ! -L "$file" ] || fail "missing or invalid staged package: $file"
	actual=$(pkg query -F "$file" '%n %v %o %q')
	expected="$name $version $origin $abi"
	[ "$actual" = "$expected" ] || fail "$file has package identity '$actual', expected '$expected'"
	printf '%s\n' "$file"
done < "$work/rows" > "$work/expected-files"
LC_ALL=C sort -o "$work/expected-files" "$work/expected-files"
# pkg repo walks the whole channel recursively, so verify files outside All
# too. The known catalog outputs may be present when rehearsing a retry.
find "$root" ! -type d -print > "$work/paths"
while IFS= read -r path; do
	case $path in
		"$root"/meta.conf|"$root"/packagesite.pkg|"$root"/data.pkg|"$root"/archive-key.pub)
			[ -f "$path" ] && [ ! -L "$path" ] || fail "invalid existing catalog file: $path"
			;;
		*) printf '%s\n' "$path" ;;
	esac
done < "$work/paths" > "$work/actual-files"
LC_ALL=C sort -o "$work/actual-files" "$work/actual-files"
diff -u "$work/expected-files" "$work/actual-files" || fail "staged packages do not match $channel plan"

mkdir "$work/catalog"
openssl rsa -in "$key" -passin pass: -pubout -out "$work/catalog/archive-key.pub" 2>/dev/null ||
	fail "cannot read an unencrypted RSA signing key"
pkg repo -o "$work/catalog" "$root" "rsa:$key" </dev/null

# pkg controls the format. Keep the native archives it produces together.
for file in meta.conf packagesite.pkg data.pkg archive-key.pub; do
	[ -s "$work/catalog/$file" ] || fail "pkg repo did not generate $file"
	install -m 0644 "$work/catalog/$file" "$root/$file"
done
