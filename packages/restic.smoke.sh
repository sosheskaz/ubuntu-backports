#!/usr/bin/env bash
# restic smoke test: the installed binary reports the upstream version we
# built and the Go toolchain that built it, backs a directory up to a new
# local repository, checks it and restores it unchanged, has no self-update
# command, and the package installs its man pages, completions and the
# vendored modules' licenses.
# Environment (from scripts/smoke-test.sh): UPSTREAM_VERSION, GO_TOOLCHAIN.
set -euo pipefail
fail() {
	printf '%s\n' "$*" >&2
	exit 1
}

toolchain=${GO_TOOLCHAIN:?GO_TOOLCHAIN is unset; run this through scripts/smoke-test.sh}
reported=$(restic version)
[[ $reported == "restic ${UPSTREAM_VERSION:?} compiled with go$toolchain."* ]] ||
	fail "restic version reported '$reported', expected restic $UPSTREAM_VERSION compiled with Go $toolchain"
printf '%s\n' "$reported"

dir=$(mktemp -d)
trap 'rm -rf -- "$dir"' EXIT
export RESTIC_REPOSITORY="$dir/repo" RESTIC_PASSWORD=smoke-test RESTIC_CACHE_DIR="$dir/cache"
mkdir -p "$dir/data/sub"
printf 'hello\n' >"$dir/data/a.txt"
head -c 1048576 /dev/urandom >"$dir/data/sub/random.bin"
restic init --quiet
restic backup --quiet "$dir/data"
restic check --quiet
# snapshot:path restores that directory's contents into the target.
restic restore --quiet "latest:$dir/data" --target "$dir/restored"
diff -r "$dir/data" "$dir/restored" || fail "the restored files differ from the backed-up ones"
printf 'restic backed up, checked and restored a directory\n'

# Built without upstream's selfupdate tag: apt updates the binary.
if restic self-update --help >/dev/null 2>&1; then
	fail "restic has a self-update command, which would replace the packaged binary"
fi
printf 'restic has no self-update command\n'

# dpkg -L, not the filesystem: this container's dpkg skips docs and man
# pages when installing, but still records them.
listed=$(dpkg -L restic)
for f in /usr/bin/restic /usr/share/man/man1/restic.1.gz /usr/share/man/man1/restic-backup.1.gz \
	/usr/share/bash-completion/completions/restic /usr/share/zsh/vendor-completions/_restic \
	/usr/share/fish/vendor_completions.d/restic.fish /usr/share/doc/restic/copyright; do
	grep -qxF -- "$f" <<<"$listed" || fail "the restic package does not install $f"
done
# dh_compress gzips the larger license files.
for f in /usr/share/doc/restic/vendor/github.com/spf13/cobra/LICENSE.txt \
	/usr/share/doc/restic/vendor/github.com/hashicorp/golang-lru/v2/LICENSE; do
	grep -qxF -e "$f" -e "$f.gz" <<<"$listed" || fail "the restic package does not install $f (or $f.gz)"
done
printf 'restic installs its man pages, completions and vendored licenses\n'

built_using=$(dpkg-query -W -f='${Static-Built-Using}' restic)
[[ $built_using == "golang-$toolchain (="* ]] ||
	fail "Static-Built-Using is '$built_using', expected the golang-$toolchain toolchain (GO_TOOLCHAIN)"
printf 'Static-Built-Using: %s\n' "$built_using"
