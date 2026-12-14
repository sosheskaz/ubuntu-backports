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

example_releases_a_packaging_fix_at_the_same_debian_version() {
	new_ppa
	printf 'PPA_REVISION=2\n' >>packages/htop.env
	local revised=${VERSION%1}2
	# The Ubuntu CI runner also verifies APT's ordering with the native comparator.
	if [[ $(uname -s) == Linux ]]; then
		dpkg --compare-versions "$VERSION" lt "$revised"
		dpkg --compare-versions "$revised" lt "${VERSION%~ppa1}"
	fi
	respond ppa "http 200 $PENDING" "http 200 ${PENDING/"$VERSION"/"$revised"}"
	check htop resolute
	assert_eq 0 "$status"
	assert_eq "version=$revised
published=false" "$out"

	check htop resolute
	assert_eq 0 "$status"
	assert_eq "version=$revised
published=true" "$out"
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

example_looks_up_each_package_in_its_own_ppa() {
	new_ppa
	printf '%s\n' '# renovate: datasource=github-release-attachments depName=sosheskaz/swys' \
		'UPSTREAM_TAG=v0.5.1' "SOURCE_SHA256=$(printf 'ab%.0s' {1..32})" \
		'SOURCE=go-release' 'PPA=ppa' 'SERIES="resolute"' >packages/swys.env
	respond ppa "http 200 $EMPTY"
	check swys resolute
	assert_eq 0 "$status"
	assert_eq "version=0.5.1-0ppa1~ubuntu26.04.1
published=false" "$out"
	assert_contains "https://api.launchpad.net/devel/~sosheskaz/+archive/ubuntu/ppa ws.op=getPublishedSources source_name=swys exact_match=true version=0.5.1-0ppa1~ubuntu26.04.1 distro_series=$RESOLUTE" \
		"$(cat fake/requests)"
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
		'SOURCE=debian-backport' 'PPA=backports' 'SERIES="resolute"' >packages/htop.env
	respond series 'http 200 {"name": "resolute", "version": "26.04"}'
	: >fake/calls
	: >fake/requests
	write_fake_curl
	export PATH="$scratch/bin:$PATH" FAKE_DIR="$scratch/fake" PPA_POLL_INTERVAL=1 LP_RETRY_DELAYS='0 0'
	export LP_USER=sosheskaz GITHUB_OUTPUT="$scratch/github_output"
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

write_fake_curl() {
	cat >bin/curl <<'EOF'
#!/usr/bin/env bash
out=/dev/stdout url='' fail=false fresh=false data=()
while (($#)); do
	case $1 in
	--output) out=$2 && shift ;;
	--header) [[ $2 == 'Cache-Control: no-cache' ]] && fresh=true; shift ;;
	--fail) fail=true ;;
	--data-urlencode) data+=("$2") && shift ;;
	--write-out | --connect-timeout | --max-time) shift ;;
	-*) ;;
	*) url=$1 ;;
	esac
	shift
done
echo "$url ${data[*]}" >>"$FAKE_DIR/requests"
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
