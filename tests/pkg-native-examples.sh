#!/bin/sh
# Run in FreeBSD CI with pkg and jq. The fixture installs into a scratch root.
set -eu
export LC_ALL=C

fail() { printf '%s\n' "$*" >&2; exit 1; }

[ "$#" -eq 1 ] || fail "usage: pkg-native-examples.sh CHANNEL"
channel=$1
case $channel in
	freebsd) relative=pkg/freebsd/FreeBSD:15:amd64 ;;
	opnsense) relative=pkg/opnsense/26.7/FreeBSD:15:amd64 ;;
	*) fail "unknown pkg channel: $channel" ;;
esac
case "$(uname -s)/$(uname -m)/$(uname -r)" in
	FreeBSD/amd64/15.*) ;;
	*) fail "this test requires FreeBSD 15 amd64" ;;
esac
[ "$(id -u)" -eq 0 ] || fail "the scratch-root install requires root"

script=$(realpath "$(dirname "$0")/../scripts/pkg-catalog.sh")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/root/usr/local/bin" "$work/db" "$work/install-root" "$work/cache" "$work/repos"
openssl genrsa -out "$work/signing.key" 2048 2>/dev/null

build_example() {
	version=$1
	tag=pkg-example-$channel-$version
	base=$work/$version
	payload=$base/$relative/All/$tag
	mkdir -p "$payload"
	printf '#!/bin/sh\nprintf "version %s\\n"\n' "$version" > "$work/root/usr/local/bin/pkg-archive-example"
	chmod 755 "$work/root/usr/local/bin/pkg-archive-example"
	jq -n --arg version "$version" '{
		name: "pkg-archive-example", version: $version, origin: "misc/pkg-archive-example",
		abi: "FreeBSD:15:amd64", arch: "freebsd:15:x86:64",
		comment: "Example for the signed pkg archive", desc: "Example for the signed pkg archive",
		maintainer: "packages@example.invalid", www: "https://example.invalid/pkg-archive-example",
		prefix: "/usr/local", files: {"/usr/local/bin/pkg-archive-example": ""}
	}' > "$work/manifest"
	pkg create -M "$work/manifest" -r "$work/root" -o "$payload"
	mv "$payload/pkg-archive-example-$version.pkg" "$payload/pkg-archive-example.pkg"
	jq -n --arg channel "$channel" --arg path "$relative" --arg version "$version" --arg tag "$tag" '{
		channels: [{id: $channel, path: $path, packages: [{
			name: "pkg-archive-example", version: $version, origin: "misc/pkg-archive-example", release_tag: $tag
		}]}]
	}' > "$work/plan.json"
	"$script" "$channel" "$work/plan.json" "$base" "$work/signing.key"
}

point_to_version() {
	archive=$work/$1/$relative
	jq -n --arg url "file://$archive" --arg key "$archive/archive-key.pub" '{
		Example: {url: $url, signature_type: "pubkey", pubkey: $key, enabled: false}
	}' > "$work/repos/Example.conf"
}

client() {
	pkg -r "$work/install-root" -R "$work/repos" -o PKG_DBDIR="$work/db" -o PKG_CACHEDIR="$work/cache" "$@"
}

# Select and install from a signed, disabled-by-default catalog.
build_example 1.0
point_to_version 1.0
client update -f -r Example
client install -Uy -r Example pkg-archive-example
[ "$("$work/install-root/usr/local/bin/pkg-archive-example")" = "version 1.0" ]

# Upgrade the same installed package from a newer signed catalog.
build_example 1.1
point_to_version 1.1
client update -f -r Example
client upgrade -Uy -r Example pkg-archive-example
[ "$(client query '%v %R' pkg-archive-example)" = "1.1 Example" ]
[ "$("$work/install-root/usr/local/bin/pkg-archive-example")" = "version 1.1" ]

# A file mirror fetch still validates the payload digest, whereas an ordinary
# file:// installation takes a local shortcut. Change one byte in the package.
archive=$work/1.1/$relative
asset=$archive/All/pkg-example-$channel-1.1/pkg-archive-example.pkg
printf '\000' | dd of="$asset" bs=1 count=1 conv=notrunc 2>/dev/null
mkdir "$work/download"
if client fetch -Uya -r Example -o "$work/download" > "$work/fetch.log" 2>&1; then
	fail "pkg fetched bytes that did not match the signed catalog"
fi
grep -qi 'failed checksum' "$work/fetch.log" || {
	cat "$work/fetch.log" >&2
	fail "tampered package failed before reaching the checksum check"
}
printf 'Signed pkg example installed, upgraded and rejected tampered bytes.\n'
