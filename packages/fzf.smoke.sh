#!/usr/bin/env bash
# fzf smoke test: the installed binary reports the upstream version we built
# and filters its input non-interactively, fzf-tmux finds it, the package
# installs the files Ubuntu's own fzf package does, and it records the Go
# toolchain that built it.
# Environment (from scripts/smoke-test.sh): UPSTREAM_VERSION.
set -euo pipefail
fail() {
	printf '%s\n' "$*" >&2
	exit 1
}

reported=$(fzf --version)
# The build sets the revision to the tag's commit, printed after the version
# in parentheses; match only the first field so the suffix can change.
version=${reported%% *}
[[ $version == "${UPSTREAM_VERSION:?}" ]] ||
	fail "fzf --version reported '$reported', expected version $UPSTREAM_VERSION"
printf '%s\n' "$reported"

matched=$(printf 'apple\nbanana\ncherry\n' | fzf --filter ban)
[[ $matched == banana ]] || fail "fzf --filter ban printed '$matched', expected banana"
printf 'fzf --filter ban matched %s\n' "$matched"

# --version runs fzf through fzf-tmux without needing a tmux session; its
# probes for tmux and the terminal size only complain on stderr.
tmux_reported=$(fzf-tmux --version 2>/dev/null)
[[ $tmux_reported == "fzf-tmux (with fzf $reported)" ]] ||
	fail "fzf-tmux --version printed '$tmux_reported'"
printf '%s\n' "$tmux_reported"

# dpkg -L, not the filesystem: this container's dpkg skips docs and man
# pages when installing, but still records them.
listed=$(dpkg -L fzf)
for f in /usr/bin/fzf /usr/bin/fzf-tmux \
	/usr/share/man/man1/fzf.1.gz /usr/share/man/man1/fzf-tmux.1.gz \
	/usr/share/fish/vendor_functions.d/fzf_key_bindings.fish \
	/usr/share/doc/fzf/README.md.gz /usr/share/doc/fzf/README-VIM.md.gz \
	/usr/share/doc/fzf/README.Debian /usr/share/doc/fzf/copyright \
	/usr/share/doc/fzf/examples/completion.bash /usr/share/doc/fzf/examples/completion.zsh \
	/usr/share/doc/fzf/examples/key-bindings.bash /usr/share/doc/fzf/examples/key-bindings.fish \
	/usr/share/doc/fzf/examples/key-bindings.zsh /usr/share/doc/fzf/examples/fzf.vim \
	/usr/share/doc/fzf/examples/plugin/fzf.vim; do
	grep -qxF -- "$f" <<<"$listed" || fail "the fzf package does not install $f"
done
printf 'fzf installs the files Ubuntu'\''s fzf package does\n'

# smoke-test.sh runs this from the repository root.
toolchain=$(sed -n 's/^GO_TOOLCHAIN=//p' packages/fzf.env)
built_using=$(dpkg-query -W -f='${Static-Built-Using}' fzf)
[[ -n $toolchain && $built_using == "golang-$toolchain (="* ]] ||
	fail "Static-Built-Using is '$built_using', expected the golang-${toolchain:-?} toolchain (GO_TOOLCHAIN)"
printf 'Static-Built-Using: %s\n' "$built_using"
