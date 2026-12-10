#!/usr/bin/env bash
# Examples and tests for scripts/ppa-published.sh, which upload.yml uses to
# skip versions the PPA already has and, after dput, to wait until Launchpad
# has accepted the upload. A fake curl replays scripted Launchpad API
# responses, so these tests need no network.
set -euo pipefail
repo_root=$(cd "$(dirname "$0")/.." && pwd)

readonly VERSION='3.5.3-1~bpo26.04.1~ppa1'
readonly RESOLUTE='https://api.launchpad.net/devel/ubuntu/resolute'
readonly EMPTY='{"total_size": 0, "entries": []}'
readonly PENDING='{"entries": [{"source_package_name": "htop", "source_package_version": "'$VERSION'", "distro_series_link": "'$RESOLUTE'", "status": "Pending"}]}'

# --- Examples: how upload.yml uses it ----------------------------------------

example_reports_whether_the_backport_is_already_in_the_ppa() {
	new_ppa
	respond ppa "http 200 $EMPTY"
	check htop resolute
	assert_eq 0 "$status"
	assert_eq "version=$VERSION
published=false" "$out"

	new_ppa
	respond ppa "http 200 $PENDING"
	check htop resolute
	assert_eq 0 "$status"
	assert_eq "version=$VERSION
published=true" "$out"
	assert_eq "version=$VERSION
published=true" "$(cat "$GITHUB_OUTPUT")"
}

example_waits_for_launchpad_to_accept_an_upload() {
	new_ppa
	respond ppa "http 200 $EMPTY" "http 200 $EMPTY" "http 200 $PENDING"
	check htop resolute --wait 30
	assert_eq 0 "$status"
	assert_eq "version=$VERSION
published=true" "$out"
	assert_eq 3 "$(calls ppa)"
}

example_on_the_series_own_image_the_version_comes_from_os_release() {
	new_ppa
	on_ubuntu resolute 26.04
	respond series "exit 28"
	respond ppa "http 200 $PENDING"
	check htop resolute
	assert_eq 0 "$status"
	assert_eq "version=$VERSION
published=true" "$out"
	assert_eq 0 "$(calls series)"
}

# --- The series version: os-release when it matches, otherwise Launchpad -----

test_another_series_os_release_asks_launchpad() {
	new_ppa
	on_ubuntu noble 24.04
	respond ppa "http 200 $PENDING"
	check htop resolute
	assert_eq 0 "$status"
	assert_contains "version=$VERSION" "$out"
	assert_eq 1 "$(calls series)"
}

test_a_derivative_reusing_the_codename_asks_launchpad() {
	new_ppa
	printf '%s\n' 'ID=example' 'ID_LIKE=ubuntu' 'VERSION_ID="3.2"' 'VERSION_CODENAME=resolute' >"$OS_RELEASE_FILE"
	respond ppa "http 200 $PENDING"
	check htop resolute
	assert_eq 0 "$status"
	assert_contains "version=$VERSION" "$out"
	assert_eq 1 "$(calls series)"
}

# --- Transient failures are retried until the deadline ------------------------

test_wait_retries_transient_ppa_errors() {
	new_ppa
	respond ppa "http 503 Service Unavailable" "exit 28" "http 429 slow down" "http 200 $PENDING"
	check htop resolute --wait 30
	assert_eq 0 "$status"
	assert_contains "published=true" "$out"
}

test_wait_retries_transient_series_lookup_errors() {
	new_ppa
	respond series "http 503 Service Unavailable" 'http 200 {"version": "26.04"}'
	respond ppa "http 200 $PENDING"
	check htop resolute --wait 30
	assert_eq 0 "$status"
	assert_contains "published=true" "$out"
	assert_eq 2 "$(calls series)"
}

test_a_single_check_asks_again_when_launchpad_hangs() {
	new_ppa
	respond ppa "exit 28" "http 503 Service Unavailable" "http 200 $PENDING"
	check htop resolute
	assert_eq 0 "$status"
	assert_contains "published=true" "$out"
	assert_eq 3 "$(calls ppa)"
}

test_a_single_check_gives_up_after_its_retries() {
	new_ppa
	respond ppa "exit 28"
	check htop resolute
	assert_no_answer
	assert_eq 3 "$(calls ppa)"
}

test_wait_fails_when_transient_errors_outlast_the_deadline() {
	new_ppa
	respond ppa "http 503 Service Unavailable"
	check htop resolute --wait 2
	assert_no_answer
	assert_contains "could not get an answer from the Launchpad API" "$err"
}

test_wait_fails_when_launchpad_never_accepts() {
	new_ppa
	respond ppa "http 200 $EMPTY"
	check htop resolute --wait 2
	assert_eq 1 "$status"
	assert_contains "published=false" "$out"
	assert_contains "Launchpad did not accept htop $VERSION for resolute" "$err"
}

# --- A failed lookup is never an answer --------------------------------------

test_series_lookup_failure_is_not_an_answer() {
	new_ppa
	respond series "http 503 Service Unavailable"
	check htop resolute
	assert_no_answer
	assert_eq 0 "$(calls ppa)"
}

test_series_without_a_version_is_not_an_answer() {
	new_ppa
	respond series 'http 200 {"name": "resolute"}'
	check htop resolute
	assert_no_answer
}

test_truncated_response_is_not_an_answer() {
	new_ppa
	respond ppa 'http 200 {"entries": [{"source_pa'
	check htop resolute
	assert_no_answer
}

test_non_array_entries_is_not_an_answer() {
	new_ppa
	respond ppa 'http 200 {"entries": "oops"}'
	check htop resolute
	assert_no_answer

	new_ppa
	respond ppa 'http 200 {"total_size": 1}'
	check htop resolute
	assert_no_answer

	# jq's .[] iterates an object's values, so only a type check stops a
	# matching entry nested in an object from counting.
	new_ppa
	respond ppa "http 200 {\"entries\": {\"x\": $(jq -c '.entries[0]' <<<"$PENDING")}}"
	check htop resolute
	assert_no_answer
}

# The pre-upload check must not read a partial record as "not published":
# that would let the workflow dput a version Launchpad already has.
test_incomplete_entries_are_not_an_answer() {
	local field
	for field in source_package_name source_package_version distro_series_link; do
		new_ppa
		respond ppa "http 200 $(jq -c --arg f "$field" 'del(.entries[0][$f])' <<<"$PENDING")"
		check htop resolute
		assert_no_answer
	done

	new_ppa
	respond ppa "http 200 $(jq -c '.entries[0].distro_series_link = null' <<<"$PENDING")"
	check htop resolute
	assert_no_answer

	new_ppa
	respond ppa "http 200 $(jq -c '.entries += ["not an entry"]' <<<"$PENDING")"
	check htop resolute
	assert_no_answer
}

test_absence_on_a_partial_page_is_not_an_answer() {
	new_ppa
	respond ppa 'http 200 {"entries": [], "next_collection_link": "https://api.launchpad.net/devel/~sosheskaz/+archive/ubuntu/backports?ws.start=75"}'
	check htop resolute
	assert_no_answer
}

test_only_this_source_version_and_series_count() {
	new_ppa
	respond ppa "http 200 ${PENDING//resolute/noble}"
	check htop resolute
	assert_eq 0 "$status"
	assert_contains "published=false" "$out"

	new_ppa
	respond ppa "http 200 ${PENDING//'~ppa1'/'~ppa2'}"
	check htop resolute
	assert_contains "published=false" "$out"
}

# --- Permanent failures stop at once -----------------------------------------

test_missing_ppa_fails_without_retrying() {
	new_ppa
	respond ppa "http 404 Object: <Archive>"
	check htop resolute --wait 30
	assert_no_answer
	assert_contains "does not exist yet" "$err"
	assert_eq 1 "$(calls ppa)"
}

test_unexpected_http_error_fails_without_retrying() {
	new_ppa
	respond ppa "http 403 Forbidden"
	check htop resolute --wait 30
	assert_no_answer
	assert_contains "HTTP 403" "$err"
	assert_eq 1 "$(calls ppa)"
}

# --- Helpers -----------------------------------------------------------------

# new_ppa: a scratch checkout with an htop manifest for resolute and a fake
# curl whose series lookup answers 26.04 unless a test says otherwise.
new_ppa() {
	scratch=$(mktemp -d)
	cd "$scratch"
	cp -R "$repo_root/scripts" scripts
	mkdir packages fake bin
	printf '%s\n' '# renovate: suite=forky depName=htop' 'DEBIAN_VERSION=3.5.3-1' \
		'SOURCE=debian-backport' 'SERIES="resolute"' >packages/htop.env
	respond series 'http 200 {"name": "resolute", "version": "26.04"}'
	: >fake/calls
	write_fake_curl
	export PATH="$scratch/bin:$PATH" FAKE_DIR="$scratch/fake" PPA_POLL_INTERVAL=1 LP_RETRY_DELAYS='0 0'
	export LP_USER=sosheskaz PPA_NAME=backports GITHUB_OUTPUT="$scratch/github_output"
	# No os-release by default, so the series lookup goes to the fake Launchpad
	# even where the tests themselves run on Ubuntu.
	export OS_RELEASE_FILE="$scratch/os-release"
	: >"$GITHUB_OUTPUT"
}

# respond ENDPOINT RESPONSE...: the fake answers the Nth request to ENDPOINT
# (series or ppa) with the Nth RESPONSE, then repeats the last one; a request
# without Cache-Control: no-cache gets the first, as from the API's cache.
# A RESPONSE is "http STATUS BODY" or "exit CURL_EXIT_CODE".
respond() {
	local endpoint=$1
	shift
	printf '%s\n' "$@" >"fake/$endpoint"
}

calls() { grep -cx "$1" fake/calls || true; }

# on_ubuntu SERIES VERSION: the machine running the check is Ubuntu SERIES.
on_ubuntu() {
	printf '%s\n' 'NAME="Ubuntu"' "VERSION_ID=\"$2\"" 'ID=ubuntu' 'ID_LIKE=debian' \
		"VERSION_CODENAME=$1" "UBUNTU_CODENAME=$1" >"$OS_RELEASE_FILE"
}

write_fake_curl() {
	cat >bin/curl <<'EOF'
#!/usr/bin/env bash
out=/dev/stdout url='' fail=false fresh=false
while (($#)); do
	case $1 in
	--output) out=$2 && shift ;;
	--header) [[ $2 == 'Cache-Control: no-cache' ]] && fresh=true; shift ;;
	--fail) fail=true ;;
	--write-out | --connect-timeout | --max-time | --data-urlencode) shift ;;
	-*) ;;
	*) url=$1 ;;
	esac
	shift
done
case $url in
*/+archive/*) endpoint=ppa ;;
*/devel/ubuntu/*) endpoint=series ;;
*) echo "fake curl: unexpected URL $url" >&2 && exit 2 ;;
esac
echo "$endpoint" >>"$FAKE_DIR/calls"
n=$(grep -cx "$endpoint" "$FAKE_DIR/calls")
# Like the cache in front of the API: without no-cache, the first answer again.
[[ $fresh == true ]] || n=1
response=$(sed -n "${n}p" "$FAKE_DIR/$endpoint")
[[ -n $response ]] || response=$(tail -n 1 "$FAKE_DIR/$endpoint")
read -r kind code body <<<"$response"
case $kind in
exit) exit "$code" ;;
http)
	# Like curl: --fail turns HTTP errors into exit 22; otherwise
	# --write-out '%{http_code}' prints the status.
	if [[ $fail == true ]]; then
		((code < 400)) || exit 22
		printf '%s' "$body" >"$out"
	else
		printf '%s' "$body" >"$out" && printf '%s' "$code"
	fi
	;;
esac
EOF
	chmod +x bin/curl
}

# check ARGS...: run ppa-published.sh; sets out, err and status.
check() {
	status=0
	out=$(scripts/ppa-published.sh "$@" 2>"$scratch/stderr") || status=$?
	err=$(cat "$scratch/stderr")
}

# assert_no_answer: failed, and reported neither published= nor a version.
assert_no_answer() {
	if ((status == 0)); then
		printf '  expected failure, got exit 0\n  stdout: %s\n' "$out" >&2
		return 1
	fi
	assert_eq '' "$out"
	assert_eq '' "$(cat "$GITHUB_OUTPUT")"
}

assert_eq() {
	if [[ $1 != "$2" ]]; then
		printf '  expected: %s\n  actual:   %s\n' "$1" "$2" >&2
		return 1
	fi
}

assert_contains() {
	if [[ $2 != *"$1"* ]]; then
		printf '  expected to contain: %s\n  actual: %s\n' "$1" "$2" >&2
		return 1
	fi
}

# --- Runner ------------------------------------------------------------------

failures=0
err_file=$(mktemp)
# Run tests in file order (examples first); declare -F would sort them.
mapfile -t tests < <(grep -oE '^(example|test)_[a-z0-9_]+\(\)' "$0" | tr -d '()')
for t in "${tests[@]}"; do
	# Not in an `if`: set -e must stay active inside the test function.
	set +e
	(
		set -e
		"$t"
	) >/dev/null 2>"$err_file"
	status=$?
	set -e
	if ((status == 0)); then
		printf 'ok   %s\n' "$t"
	else
		printf 'FAIL %s\n' "$t"
		sed 's/^/     /' "$err_file"
		failures=$((failures + 1))
	fi
done
((failures == 0)) || {
	printf '%d failing\n' "$failures"
	exit 1
}
printf 'all %d passed\n' "${#tests[@]}"
