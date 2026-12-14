# shellcheck shell=bash
# Helpers for Go programs packaged from their release's vendored source
# archive (SOURCE=go-release). Source after common.sh, then manifest_load.

# A Go module path: elements of letters, digits and -._~ separated by '/'.
# Values written to debian/go.mk are expanded by make and pasted into shell
# commands in debian/rules, so they must hold nothing either would interpret.
readonly GO_MODULE_RE='^[A-Za-z0-9._~-]+(/[A-Za-z0-9._~-]+)*$'
readonly GO_MK_VALUE_RE='^[A-Za-z0-9._~/+-]+$'

# go_release_asset -> the source archive's name, as the upstream project's
# goreleaser `source` pipe publishes it (README "Packaging a Go program").
go_release_asset() {
	printf '%s_%s_source.tar.gz\n' "${MANIFEST_DEP_NAME##*/}" "$MANIFEST_RELEASE_VERSION"
}

go_release_url() {
	printf 'https://github.com/%s/releases/download/%s/%s\n' \
		"$MANIFEST_DEP_NAME" "$MANIFEST_UPSTREAM_TAG" "$(go_release_asset)"
}

# go_toolchain GO_MOD: set the toolchain a build of this module needs, from
# its go directive (the minimum Go version):
#   GO_TOOLCHAIN_PACKAGE  golang-1.27-go
#   GO_TOOLCHAIN_DEPENDS  golang-1.27-go (>= 1.27.4)
#   GO_TOOLCHAIN_BIN      /usr/lib/go-1.27/bin/go
# The build uses exactly that toolchain (GOTOOLCHAIN=local): Launchpad's
# builders cannot download another.
go_toolchain() {
	local directive series
	directive=$(sed -nE 's/^go[[:space:]]+([^[:space:]]+)[[:space:]]*(\/\/.*)?$/\1/p' "$1")
	[[ $directive =~ ^1\.([0-9]+)(\.[0-9]+)?$ ]] ||
		die "$1: unsupported go directive '$directive' (expected a release, 1.N or 1.N.P)"
	series=1.${BASH_REMATCH[1]}
	GO_TOOLCHAIN_PACKAGE=golang-$series-go
	GO_TOOLCHAIN_BIN=/usr/lib/go-$series/bin/go
	GO_TOOLCHAIN_DEPENDS=$GO_TOOLCHAIN_PACKAGE
	if [[ -n ${BASH_REMATCH[2]} ]]; then
		GO_TOOLCHAIN_DEPENDS+=" (>= $directive)"
	fi
}

go_module_path() {
	local module
	module=$(sed -nE 's/^module[[:space:]]+([^[:space:]]+)[[:space:]]*$/\1/p' "$1")
	[[ $module =~ $GO_MODULE_RE ]] || die "$1: missing or invalid module path '$module'"
	printf '%s\n' "$module"
}

# go_debian_tree TREE VERSION SERIES: give the unpacked release in TREE its
# debian/ directory: packaging/go/debian (shared by every Go program), then
# packages/PACKAGE/debian (its own control, copyright, docs, ...), with the
# placeholders in debian/control filled, debian/go.mk for the shared rules,
# and a changelog entry for VERSION on SERIES.
# Run from the repository root after manifest_load, go_toolchain and
# changelog_identity.
go_debian_tree() {
	local tree=$1 version=$2 series=$3 own="packages/$MANIFEST_PACKAGE/debian" control module f
	[[ ! -e $tree/debian ]] ||
		die "the release archive has its own debian/ directory, which would mix with this repository's packaging"
	for f in control copyright; do
		[[ -f $own/$f ]] || die "$own/$f is missing (README \"Packaging a Go program\")"
	done
	module=$(go_module_path "$tree/go.mod")
	cp -R packaging/go/debian "$tree/debian"
	cp -R "$own/." "$tree/debian/"

	control=$(<"$tree/debian/control")
	control=${control//@MAINTAINER@/"$DEBFULLNAME <$DEBEMAIL>"}
	control=${control//@GO_BUILD_DEPENDS@/"$GO_TOOLCHAIN_DEPENDS"}
	[[ ! $control =~ @[[:upper:]_]+@ ]] || die "$own/control: unknown placeholder ${BASH_REMATCH[0]}"
	printf '%s\n' "$control" >"$tree/debian/control"

	for f in "$GO_TOOLCHAIN_BIN" "$GO_TOOLCHAIN_PACKAGE" "$module" "$MANIFEST_RELEASE_VERSION"; do
		[[ $f =~ $GO_MK_VALUE_RE ]] || die "refusing to write '$f' to debian/go.mk"
	done
	cat >"$tree/debian/go.mk" <<EOF
# Written by build-source-go.sh for debian/rules.
GO := $GO_TOOLCHAIN_BIN
GO_TOOLCHAIN_PACKAGE := $GO_TOOLCHAIN_PACKAGE
GO_MODULE := $module
GO_RELEASE_VERSION := $MANIFEST_RELEASE_VERSION
EOF

	cat >"$tree/debian/changelog" <<EOF
$MANIFEST_SOURCE_PACKAGE ($version) $series; urgency=medium

  * $MANIFEST_DEP_NAME $MANIFEST_UPSTREAM_TAG for $series, built from the
    release's vendored source archive (sha256 $MANIFEST_SOURCE_SHA256).

 -- $DEBFULLNAME <$DEBEMAIL>  $(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')
EOF
}
