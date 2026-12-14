# shellcheck shell=bash
# Helpers for Go programs built from an upstream project's release tag
# (SOURCE=go-upstream). Source after common.sh and go.sh, then manifest_load.
#
# The upstream source is the tag's git tree; its Go modules are vendored here
# into a second orig tarball, since Launchpad's builders have no network.

# env_without PREFIX: set ENV_WITHOUT to env(1) options that unset every
# exported variable whose name starts with PREFIX.
env_without() {
	local v
	ENV_WITHOUT=()
	for v in $(compgen -e); do
		if [[ $v == "$1"* ]]; then
			ENV_WITHOUT+=(-u "$v")
		fi
	done
}

# go_upstream_git ARGS...: git without the host's configuration or
# attributes, which could sign, rewrite URLs or change git archive's output
# (tar.umask, export-ignore, export-subst), and without inherited GIT_*
# variables, such as a git hook's GIT_DIR, which would point it elsewhere.
go_upstream_git() {
	env_without GIT_
	env "${ENV_WITHOUT[@]}" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_ATTR_NOSYSTEM=1 \
		git -c core.attributesFile=/dev/null -c advice.detachedHead=false "$@"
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
# gives the same bytes; GZIP in the environment could change the level.
# Callers run with pipefail, as every script here does.
go_upstream_orig() {
	local repo=$1 tarball=$2
	go_upstream_git -C "$repo" archive --format=tar \
		--prefix="$MANIFEST_PACKAGE-$MANIFEST_UPSTREAM_VERSION/" "$MANIFEST_UPSTREAM_COMMIT" |
		env -u GZIP gzip -n >"$tarball" || die "could not archive $MANIFEST_UPSTREAM_COMMIT"
}

# go_upstream_check_tree TREE: the tag's tree must be a Go module at its top
# level, without a vendor/ or debian/ of its own, which would mix with the
# ones added here. A symlink by either name counts, even a dangling one.
go_upstream_check_tree() {
	local tree=$1 f
	[[ -f $tree/go.mod ]] || die "$MANIFEST_UPSTREAM_TAG has no go.mod at its top level"
	for f in vendor debian; do
		[[ ! -e $tree/$f && ! -L $tree/$f ]] ||
			die "$MANIFEST_UPSTREAM_TAG ships its own $f/, which would mix with what this repository adds"
	done
}

# go_upstream_vendor TREE DEST: vendor TREE's Go modules with the toolchain
# go_toolchain_pin chose (GO_TOOLCHAIN_BIN), from the Go module proxy, and
# move vendor/ to the new directory DEST. It runs in a copy, so TREE keeps
# matching the orig tarball, and fails if vendoring changes go.mod or go.sum,
# whose checksums the modules are verified against. Go's settings in the
# environment (GOFLAGS, GOROOT, GONOSUMDB, GOINSECURE, ...) are cleared:
# they could change what is fetched, or skip its verification.
go_upstream_vendor() {
	local tree=$1 dest=$2 work f
	work=$(mktemp -d "$(dirname "$dest")/.vendoring.XXXXXX")
	cp -a -- "$tree" "$work/src"
	env_without GO
	(
		cd "$work/src" &&
			env "${ENV_WITHOUT[@]}" GOTOOLCHAIN=local GOPROXY=https://proxy.golang.org GOENV=off GOWORK=off \
				GOPATH="$work/gopath" GOMODCACHE="$work/gopath/pkg/mod" GOCACHE="$work/gocache" \
				"$GO_TOOLCHAIN_BIN" mod vendor
	) || die "go mod vendor failed for $MANIFEST_UPSTREAM_TAG"
	for f in go.mod go.sum; do
		if [[ -e $tree/$f || -e $work/src/$f ]]; then
			cmp -s -- "$tree/$f" "$work/src/$f" ||
				die "go mod vendor changed $f; $MANIFEST_UPSTREAM_TAG's module files are not tidy"
		fi
	done
	[[ -f $work/src/vendor/modules.txt ]] || die "go mod vendor wrote no vendor/modules.txt"
	mv -- "$work/src/vendor" "$dest"
	# The module cache is read-only.
	chmod -R u+w "$work" && rm -rf -- "$work"
}

# go_upstream_vendor_tarball DIR TARBALL: write DIR, a directory named
# vendor, to TARBALL as an xz-compressed tar holding vendor/, with the same
# bytes for the same files: sorted, with fixed times, owners and modes (go
# mod vendor's follow the umask), and without the options TAR_OPTIONS,
# XZ_OPT or XZ_DEFAULTS could add. Otherwise this is rust-vendor.sh's recipe.
go_upstream_vendor_tarball() {
	local dir=$1 tarball=$2
	[[ $(basename "$dir") == vendor ]] || die "go_upstream_vendor_tarball: $dir is not named vendor"
	env -u TAR_OPTIONS tar -C "$(dirname "$dir")" --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner \
		--mode=u+rwX,go=rX --format=pax --pax-option=exthdr.name=%d/PaxHeaders/%f,delete=atime,delete=ctime \
		-cf - vendor |
		env -u XZ_OPT -u XZ_DEFAULTS xz -6 -T1 -c >"$tarball" || die "could not write $(basename "$tarball")"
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
