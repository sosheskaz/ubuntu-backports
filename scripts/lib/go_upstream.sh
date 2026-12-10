# shellcheck shell=bash
# Helpers for Go programs built from an upstream project's release tag
# (SOURCE=go-upstream). Source after common.sh and go.sh, then manifest_load.
#
# The upstream source is the tag's git tree; its Go modules are vendored here
# into a second orig tarball, since Launchpad's builders have no network.

# go_upstream_git ARGS...: git without the host's configuration, which could
# sign, rewrite URLs or change git archive's output (tar.umask).
go_upstream_git() {
	GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -c advice.detachedHead=false "$@"
}

# go_upstream_fetch URL REPO: fetch the manifest's UPSTREAM_TAG from the git
# repository at URL into a new repository REPO, and fail unless the tag
# points to UPSTREAM_COMMIT. The commit, not the tag (which upstream can
# move), is what the package version stands for.
go_upstream_fetch() {
	local url=$1 repo=$2 got
	go_upstream_git init --quiet "$repo"
	go_upstream_git -C "$repo" fetch --quiet --depth 1 --no-tags -- "$url" "refs/tags/$MANIFEST_UPSTREAM_TAG" ||
		die "could not fetch tag $MANIFEST_UPSTREAM_TAG from $url"
	got=$(go_upstream_git -C "$repo" rev-parse --verify --quiet 'FETCH_HEAD^{commit}') ||
		die "$MANIFEST_UPSTREAM_TAG from $url is not a commit"
	[[ $got == "$MANIFEST_UPSTREAM_COMMIT" ]] ||
		die "tag $MANIFEST_UPSTREAM_TAG at $url points to $got, but the manifest pins UPSTREAM_COMMIT=$MANIFEST_UPSTREAM_COMMIT"
}

# go_upstream_orig REPO TARBALL: write the pinned commit's tree, under
# PACKAGE-UPSTREAM/, as a gzipped tar. git archive stamps every file with the
# commit's time and gzip -n leaves out the name and time, so the same commit
# gives the same bytes. Callers run with pipefail, as every script here does.
go_upstream_orig() {
	local repo=$1 tarball=$2
	go_upstream_git -C "$repo" archive --format=tar \
		--prefix="$MANIFEST_PACKAGE-$MANIFEST_UPSTREAM_VERSION/" "$MANIFEST_UPSTREAM_COMMIT" |
		gzip -n >"$tarball" || die "could not archive $MANIFEST_UPSTREAM_COMMIT"
}

# go_toolchain_pin GO_MOD: go_toolchain (which checks the go directive), then
# switch to the manifest's GO_TOOLCHAIN. The directive is only the module's
# minimum Go version; the pin may be newer, never older. With the pin's
# minor version above the directive's, any build of it will do.
go_toolchain_pin() {
	local need have
	go_toolchain "$1"
	need=${GO_TOOLCHAIN_PACKAGE#golang-1.}
	need=${need%-go}
	[[ $MANIFEST_GO_TOOLCHAIN =~ $GO_TOOLCHAIN_RE ]] ||
		die "GO_TOOLCHAIN '$MANIFEST_GO_TOOLCHAIN' is not a Go release such as 1.26"
	have=${MANIFEST_GO_TOOLCHAIN#1.}
	((10#$have >= 10#$need)) ||
		die "GO_TOOLCHAIN=$MANIFEST_GO_TOOLCHAIN is older than the go directive in $1, which needs Go 1.$need ($GO_TOOLCHAIN_DEPENDS)"
	((10#$have == 10#$need)) && return 0
	GO_TOOLCHAIN_PACKAGE=golang-$MANIFEST_GO_TOOLCHAIN-go
	# shellcheck disable=SC2034 # read by go_debian_tree and the build script
	GO_TOOLCHAIN_BIN=/usr/lib/go-$MANIFEST_GO_TOOLCHAIN/bin/go
	GO_TOOLCHAIN_DEPENDS=$GO_TOOLCHAIN_PACKAGE
}

# go_upstream_debian_tree TREE VERSION SERIES: go_debian_tree, then the
# commit for debian/rules (debian/go.mk) and a changelog entry naming the tag
# and commit instead of a source archive's digest.
go_upstream_debian_tree() {
	local tree=$1 version=$2 series=$3
	go_debian_tree "$tree" "$version" "$series"
	[[ $MANIFEST_UPSTREAM_COMMIT =~ $GIT_COMMIT_RE ]] || die "refusing to write '$MANIFEST_UPSTREAM_COMMIT' to debian/go.mk"
	printf 'GO_UPSTREAM_COMMIT := %s\n' "$MANIFEST_UPSTREAM_COMMIT" >>"$tree/debian/go.mk"
	cat >"$tree/debian/changelog" <<EOF
$MANIFEST_SOURCE_PACKAGE ($version) $series; urgency=medium

  * $MANIFEST_DEP_NAME $MANIFEST_UPSTREAM_TAG for $series, built from the tag's commit
    $MANIFEST_UPSTREAM_COMMIT with its Go modules vendored.

 -- $DEBFULLNAME <$DEBEMAIL>  $(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')
EOF
}
