#!/bin/sh
# Point the native client at the local rehearsal or the exact signed deployment.
set -eu

[ "$#" -eq 3 ] || { echo 'usage: verify-pkg-site.sh CHANNEL PLAN ARTIFACT' >&2; exit 1; }
channel=$1
plan=$2
artifact=$3
path=$(jq -er --arg channel "$channel" '.channels[] | select(.id == $channel) | .path' "$plan")

local_site=$artifact/pkg-site
if [ -n "${PKG_TEST_URL:-}" ]; then
	url=$PKG_TEST_URL
	PKG_EXPECTED_DATA_SHA256=$(sha256 -q "$local_site/$path/data.pkg")
	export PKG_EXPECTED_DATA_SHA256
else
	url="file://$(realpath "$local_site")"
	"$(dirname "$0")/../tests/pkg-native-examples.sh" "$channel"
fi

PKG_SMOKE_DISPOSABLE=1 "$(dirname "$0")/verify-pkg-archive.sh" \
	"$channel" "$plan" "$url" "$local_site/$path/archive-key.pub"
