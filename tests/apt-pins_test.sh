#!/usr/bin/env bash
# Exercise the README's real pins against disposable APT indexes. Ubuntu CI
# supplies APT; the macOS script suite has no native APT installation.
set -euo pipefail
if [[ $(uname -s) != Linux ]]; then
	printf 'APT pin integration test runs on Linux\n'
	exit 0
fi
repo_root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export APT_CONFIG="$work/apt.conf" LC_ALL=C
mkdir -p "$work"/{etc/preferences.d,state/lists/partial,cache/archives/partial}
: >"$work/status"
cat >"$APT_CONFIG" <<EOF
Dir "$work";
Dir::Etc "etc";
Dir::State "state";
Dir::State::status "$work/status";
Dir::Cache "cache";
APT::Architecture "amd64";
APT::Architectures { "amd64"; };
APT::Sandbox::User "$(id -un)";
EOF
awk '/^# \/etc\/apt\/preferences.d\/sosheskaz-backports$/ { copy=1; next }
	copy && /^```$/ { exit } copy { print }' "$repo_root/README.md" >"$work/etc/preferences.d/backports"
test -s "$work/etc/preferences.d/backports"

package_record() {
	cat <<EOF
Package: $1
Version: $2
Architecture: amd64
Maintainer: Fixture <test@example.invalid>
Filename: pool/$1.deb
Size: 1
Description: test package

EOF
}

write_archive() {
	local archive=$1 suite=$2 origin=$3 flags=$4
	local dir="$work/$archive/dists/$suite" index=main/binary-amd64/Packages
	mkdir -p "$dir/$(dirname "$index")"
	cat >"$dir/$index"
	{
		printf 'Origin: %s\nSuite: %s\nCodename: resolute\nArchitectures: amd64\nComponents: main\n' "$origin" "$suite"
		printf 'Date: %s\n' "$(date -Ru)"
		if [[ -n $flags ]]; then printf '%s\n' "$flags"; fi
		printf 'SHA256:\n %s %s %s\n' "$(sha256sum "$dir/$index" | cut -d' ' -f1)" "$(stat -c %s "$dir/$index")" "$index"
	} >"$dir/Release"
}

cat >"$work/etc/sources.list" <<EOF
deb [trusted=yes] file:$work/ubuntu resolute main
deb [trusted=yes] file:$work/ubuntu resolute-backports main
deb [trusted=yes] file:$work/ppa resolute main
EOF

candidate() {
	apt-cache policy "$1" | awk '$1 == "Candidate:" {print $2}'
}

official=3.4.1-5build2
ppa=3.5.3-1~bpo26.04.1~ppa1
newer=3.5.3-1~bpo26.04.1
backports_flags=$'NotAutomatic: yes\nButAutomaticUpgrades: yes'
{ package_record htop "$official"; package_record du-dust 1.2.4-1; } |
	write_archive ubuntu resolute Ubuntu ''
write_archive ubuntu resolute-backports Ubuntu "$backports_flags" < <(package_record another-package 1)
{ package_record htop "$ppa"; package_record du-dust 1.2.7-1; package_record golang-1.27-go 1.27.4-1; } |
	write_archive ppa resolute LP-PPA-sosheskaz-backports ''
apt-get update --error-on=any >"$work/apt-update.log" || { cat "$work/apt-update.log" >&2; exit 1; }
test "$(candidate htop)" = "$ppa"
test "$(candidate du-dust)" = 1.2.4-1
test "$(candidate golang-1.27-go)" = 1.27.4-1
apt-get -s install htop >"$work/install.log"
grep -F "Inst htop ($ppa " "$work/install.log"

# The README's example of opting into another package, by its binary name.
awk '/^# also in \/etc\/apt\/preferences.d\/sosheskaz-backports$/ { copy=1; next }
	copy && /^```$/ { exit } copy { print }' "$repo_root/README.md" >"$work/etc/preferences.d/another"
grep -qx 'Package: du-dust' "$work/etc/preferences.d/another"
test "$(candidate du-dust)" = 1.2.7-1
test "$(candidate htop)" = "$ppa"
rm -- "$work/etc/preferences.d/another"

{ printf 'Status: install ok installed\n'; package_record htop "$ppa"; } >"$work/status"
write_archive ubuntu resolute-backports Ubuntu "$backports_flags" < <(package_record htop "$newer")
apt-get update --error-on=any >"$work/apt-update.log" || { cat "$work/apt-update.log" >&2; exit 1; }
test "$(candidate htop)" = "$newer"
apt-get -s upgrade >"$work/upgrade.log"
grep -F "Inst htop [$ppa] ($newer " "$work/upgrade.log"
