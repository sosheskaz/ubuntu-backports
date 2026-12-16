#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

die() { printf '%s\n' "$*" >&2; exit 1; }

# shellcheck source=scripts/lib/pkg-build-ports.sh
. scripts/lib/pkg-build-ports.sh

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
packaging="$work/packaging"
overlay="$packaging/ports"
ports="$work/ports"
etc="$work/etc"
cache="$work/distfiles"
staging="$work/artifacts"
channel=freebsd
origin=sysutils/archive-example
fixture="$overlay/$origin"
crate=anstream-1.0.0.crate
mkdir -p "$fixture" "$ports/Mk" "$etc/poudriere.d" "$cache/rust/crates" "$work/unpacked"
: > "$packaging/port-overrides.tsv"
: > "$etc/poudriere.d/make.conf"
cp packaging/pkg/ports/Mk/sosheskaz-notices.mk "$ports/Mk/"
cat > "$fixture/Makefile" <<'MAKE'
PORTNAME=	archive-example
DISTVERSION=	1.0
USES=		cargo
.include <bsd.port.mk>
MAKE
printf 'archive source bytes\n' > "$cache/archive-example-1.0.tar.gz"
printf 'shared crate bytes\n' > "$cache/rust/crates/$crate"
source_hash=$(shasum -a 256 "$cache/archive-example-1.0.tar.gz" | awk '{print $1}')
crate_hash=$(shasum -a 256 "$cache/rust/crates/$crate" | awk '{print $1}')
cat > "$fixture/distinfo" <<EOF
SHA256 (archive-example-1.0.tar.gz) = $source_hash
SHA256 (rust/crates/$crate) = $crate_hash
SIZE (rust/crates/$crate) = 19
EOF

entry=$(jq -cn --arg origin "$origin" '{id:"archive-example", origin:$origin, upstream:"1.0", revision:1, source:"crates-io"}')
stage_port "$entry"

# Model the native ports location and the unrelated port cleaning the default
# cache. The corresponding-source consumer still needs the same crate bytes.
crate_dir=$(awk '$1 == "CARGO_DIST_SUBDIR=" {print $2}' "$ports/$origin/Makefile")
if [[ -n $crate_dir ]]; then
	mkdir -p "$cache/$crate_dir"
	cp "$cache/rust/crates/$crate" "$cache/$crate_dir/$crate"
fi
rm "$cache/rust/crates/$crate"
collect_sources archive-example archive-example 1.0_1 "$origin"

tar -xf "$staging/sources/archive-example/archive-example-1.0_1-source.tar.gz" -C "$work/unpacked"
bundle="$work/unpacked"
grep -Fx "SHA256 (backports/crates/$crate) = $crate_hash" "$bundle/ports/$origin/distinfo" >/dev/null
grep -Fx "SIZE (backports/crates/$crate) = 19" "$bundle/ports/$origin/distinfo" >/dev/null
grep -Fx "SHA256 (archive-example-1.0.tar.gz) = $source_hash" "$bundle/ports/$origin/distinfo" >/dev/null
printf '%s  %s\n' "$crate_hash" "$bundle/distfiles/backports/crates/$crate" | shasum -a 256 -c - >/dev/null
cmp "$cache/archive-example-1.0.tar.gz" "$bundle/distfiles/archive-example-1.0.tar.gz"
printf 'The source bundle retains its curated crate after shared-cache cleanup.\n'
