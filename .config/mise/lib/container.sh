# shellcheck shell=bash
# Helpers for the container tasks (check:container, build:container).

# container_runtime: CONTAINER_RUNTIME, or the first of Apple's container,
# podman and docker found. All three take the build and run flags these tasks
# use.
container_runtime() {
	local candidate
	if [[ -n ${CONTAINER_RUNTIME:-} ]]; then
		printf '%s\n' "$CONTAINER_RUNTIME"
		return
	fi
	for candidate in container podman docker; do
		if command -v "$candidate" >/dev/null; then
			printf '%s\n' "$candidate"
			return
		fi
	done
	echo "needs Apple's container, podman or docker (or set CONTAINER_RUNTIME)" >&2
	return 1
}

# git_files_tar: a tar archive, on stdout, of the files git sees here (tracked
# or untracked, not ignored). Containers get a copy rather than a mount: it
# works the same from a worktree, whose .git points outside it, and the
# container cannot write to the checkout.
git_files_tar() {
	local tar_opts=() f
	if [[ $(tar --version 2>/dev/null) == *bsdtar* ]]; then
		tar_opts=(--no-mac-metadata --no-xattrs)
	fi
	git ls-files -z --cached --others --exclude-standard |
		while IFS= read -r -d '' f; do
			if [[ -e $f || -L $f ]]; then printf '%s\0' "$f"; fi
		done |
		tar -c "${tar_opts[@]}" --null -T - -f -
}
