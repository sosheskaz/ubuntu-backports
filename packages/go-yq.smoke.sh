#!/usr/bin/env bash
# go-yq smoke test: the installed yq reports the upstream version we built
# and evaluates an expression, /usr/bin/yq belongs to go-yq (not to the
# Python yq it conflicts with), the package installs its completions and the
# vendored modules' licenses, and it records the Go toolchain that built it.
# Environment (from scripts/smoke-test.sh): UPSTREAM_VERSION, GO_TOOLCHAIN.
set -euo pipefail
fail() {
	printf '%s\n' "$*" >&2
	exit 1
}

# The version is a constant in yq's source, printed with its v.
reported=$(yq --version)
[[ $reported == "yq (https://github.com/mikefarah/yq/) version v${UPSTREAM_VERSION:?}" ]] ||
	fail "yq --version reported '$reported', expected version v$UPSTREAM_VERSION"
printf '%s\n' "$reported"

value=$(printf 'a: {b: 1}\n' | yq '.a.b')
[[ $value == 1 ]] || fail "yq '.a.b' printed '$value', expected 1"
converted=$(printf 'a: {b: 1}\n' | yq -o=json -I=0 '.')
[[ $converted == '{"a":{"b":1}}' ]] || fail "yq -o=json printed '$converted'"
printf 'yq evaluated .a.b and converted YAML to %s\n' "$converted"

owner=$(dpkg -S /usr/bin/yq)
[[ $owner == 'go-yq: /usr/bin/yq' ]] || fail "dpkg -S /usr/bin/yq printed '$owner', expected go-yq"
printf '%s\n' "$owner"

# dpkg -L, not the filesystem: this container's dpkg skips docs when
# installing, but still records them.
listed=$(dpkg -L go-yq)
for f in /usr/share/bash-completion/completions/yq /usr/share/zsh/vendor-completions/_yq \
	/usr/share/fish/vendor_completions.d/yq.fish /usr/share/doc/go-yq/copyright; do
	grep -qxF -- "$f" <<<"$listed" || fail "the go-yq package does not install $f"
done
# dh_compress gzips the larger license files.
for f in /usr/share/doc/go-yq/vendor/github.com/spf13/cobra/LICENSE.txt \
	/usr/share/doc/go-yq/vendor/github.com/hashicorp/hcl/v2/LICENSE; do
	grep -qxF -e "$f" -e "$f.gz" <<<"$listed" || fail "the go-yq package does not install $f (or $f.gz)"
done
printf 'go-yq installs its completions and vendored licenses\n'

toolchain=${GO_TOOLCHAIN:?GO_TOOLCHAIN is unset; run this through scripts/smoke-test.sh}
built_using=$(dpkg-query -W -f='${Static-Built-Using}' go-yq)
[[ $built_using == "golang-$toolchain (="* ]] ||
	fail "Static-Built-Using is '$built_using', expected the golang-$toolchain toolchain (GO_TOOLCHAIN)"
printf 'Static-Built-Using: %s\n' "$built_using"
