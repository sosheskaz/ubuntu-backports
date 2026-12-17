#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
export PATH="$work/bin:$PATH"
export BUILDER_TEST_CALLS="$work/calls"
unset APT_CACHE_DIR

# Keep the fixture on the Ubuntu build path on every test host.
cat > "$work/bin/sed" <<'SH'
#!/usr/bin/env bash
[[ $* == '-n s/^VERSION_CODENAME=//p /etc/os-release' ]]
echo resolute
SH
cat > "$work/bin/sudo" <<'SH'
#!/usr/bin/env bash
exec "$@"
SH
cat > "$work/bin/sleep" <<'SH'
#!/usr/bin/env bash
exit 0
SH
cat > "$work/bin/apt-get" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$BUILDER_TEST_CALLS"
[[ $1 == update ]] || exit 0
if [[ $BUILDER_TEST_FAILURE == signature ]]; then
	echo 'E: The repository is not signed.' >&2
	exit 100
fi
if [[ $BUILDER_TEST_FAILURE == persistent || $# == 1 ]]; then
	echo 'File has unexpected size (1272697 != 1272717). Mirror sync in progress?' >&2
	exit 100
fi
SH
chmod +x "$work/bin/"*

BUILDER_TEST_FAILURE=transient scripts/setup-builder.sh build > "$work/log" 2>&1 || {
	cat "$work/log" >&2
	exit 1
}
[[ $(grep -c '^update' "$BUILDER_TEST_CALLS") == 2 ]]
grep -Fxq 'update -o Acquire::http::No-Cache=true' "$BUILDER_TEST_CALLS"
grep -q '^install ' "$BUILDER_TEST_CALLS"

for failure in persistent signature; do
	: > "$BUILDER_TEST_CALLS"
	status=0
	BUILDER_TEST_FAILURE="$failure" scripts/setup-builder.sh build > "$work/log" 2>&1 || status=$?
	[[ $status == 100 ]]
	if grep -q '^install ' "$BUILDER_TEST_CALLS"; then
		cat "$BUILDER_TEST_CALLS" >&2
		exit 1
	fi
	if [[ $failure == persistent ]]; then
		[[ $(grep -c '^update' "$BUILDER_TEST_CALLS") == 4 ]]
		grep -Fq 'Mirror sync in progress?' "$work/log"
	else
		[[ $(wc -l < "$BUILDER_TEST_CALLS") -eq 1 ]]
		grep -Fq 'The repository is not signed.' "$work/log"
	fi
done
