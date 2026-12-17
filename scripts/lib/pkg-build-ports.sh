# shellcheck shell=bash disable=SC2034,SC2154 # Sourced by build-pkg.sh.
# Pins for each base ports tree and its matching build environment. Individual
# port snapshots are pinned separately in packaging/pkg/port-overrides.tsv.
readonly FREEBSD_PORTS=0e8e766122b2ee9c29d4573a8a425445d1fbfd13 # 2026Q4
readonly OPNSENSE_PORTS=81b93c1a319a322ac1db3d314ad15bd5f0633f52 # 26.7.11
readonly OPNSENSE_TOOLS=2fee0462869fbee0bf9159f4e4119e21cb2ddf2d # 26.7.11
readonly OPNSENSE_BASE_SHA256=9543a9b0c39d797f3381df598256c3d6ea9bbfdd86c3950726b9a62f9e95f055
readonly OPNSENSE_RUST_VERSION=1.99.1_4 # lang/rust in the pinned OPNsense ports tree

fetch_https() {
	curl -fsSL --proto '=https' --proto-redir '=https' --retry 3 --connect-timeout 15 \
		--max-time 600 --output "$2" "$1"
}

seed_opnsense_rust() {
	local seed_dir=$1 version=$2 package="rust-$2.pkg" archive metadata osversion staged
	archive="$seed_dir/All/$package"
	if ! pkg-static -R "$seed_dir/repos" -o "PKG_DBDIR=$seed_dir/db" \
		fetch -y -r OPNsense-aux -o "$seed_dir" "rust-$version" || [[ ! -s $archive ]]; then
		printf 'The signed auxiliary package %s is unavailable. Building Rust from ports.\n' "$package"
		return
	fi
	osversion=$(awk '$1 == "#define" && $2 == "__FreeBSD_version" { print $3; exit }' "$jail/usr/include/sys/param.h")
	if ! metadata=$(tar -xOf "$archive" +COMPACT_MANIFEST) || ! jq -e \
		--arg version "$version" --arg osversion "$osversion" '
		.name == "rust" and .origin == "lang/rust" and .version == $version and
		.abi == "FreeBSD:15:amd64" and .prefix == "/usr/local" and
		((.annotations.FreeBSD_version | tonumber) <= ($osversion | tonumber))
	' <<<"$metadata" >/dev/null; then
		printf 'The auxiliary package %s has incompatible metadata. Building Rust from ports.\n' "$package"
		return
	fi
	staged=$(mktemp "$packages_all/.aux-rust.XXXXXXXX")
	install -m 0644 "$archive" "$staged"
	mv "$staged" "$packages_all/$package"
	printf 'Staged signed auxiliary package %s for Poudriere validation.\n' "$package"
}

ports_checkout() {
	local repository=$1 commit=$2 directory=$3
	mkdir -p "$directory"
	fetch_https "https://codeload.github.com/$repository/tar.gz/$commit" "$work/source.tgz"
	tar -xzf "$work/source.tgz" -C "$directory" --strip-components 1
	rm "$work/source.tgz"
}

stage_go_release() {
	local entry=$1 port=$2 id=$3 upstream=$4 repo tag digest archive staged size
	IFS=$'\t' read -r repo tag digest < <(jq -r '[.repo, .tag, .sha256] | @tsv' <<<"$entry")
	[[ $repo == "sosheskaz/$id" && $tag == "v$upstream" && $digest =~ ^[0-9a-f]{64}$ ]] ||
		die "$id has invalid Go release pins"
	archive="${id}_${upstream}_source.tar.gz"
	staged=$(mktemp "$cache/.go-release.XXXXXXXX")
	if ! fetch_https "https://github.com/$repo/releases/download/$tag/$archive" "$staged"; then
		rm -f "$staged"
		die "Could not download $archive"
	fi
	if [[ $(sha256 -q "$staged") != "$digest" ]]; then
		rm "$staged"
		die "SHA-256 mismatch for $archive"
	fi
	read -r size < <(wc -c < "$staged")
	chmod 0644 "$staged"
	mv "$staged" "$cache/$archive"
	printf 'SHA256 (%s) = %s\nSIZE (%s) = %s\n' "$archive" "$digest" "$archive" "$size" > "$port/distinfo"
}

stage_port() {
	local entry=$1 id origin upstream revision source port actual pin
	IFS=$'\t' read -r id origin upstream revision < <(
		jq -r '[.id, .origin, .upstream, .revision] | @tsv' <<<"$entry"
	)
	port="$ports/$origin"
	pin=$(awk -v channel="$channel" -v id="$id" -v version="$upstream" '
		$1 == channel && $2 == id && $3 == version {
			if (NF != 5 || ++matches > 1) exit 1
			print $4, $5
		}' "$packaging/port-overrides.tsv")
	if [[ -n $pin ]]; then
		# Fetch only the selected recipe and its patches rather than a second
		# full ports tree.
		local repository commit
		read -r repository commit <<<"$pin"
		[[ $repository == freebsd/freebsd-ports || $repository == opnsense/ports ]] ||
			die "$origin has an invalid port source repository"
		[[ $commit =~ ^[0-9a-f]{40}$ ]] || die "$origin has an invalid port commit"
		mkdir "$work/original"
		(
			cd "$work/original" || exit
			git init -q
			git remote add origin "https://github.com/$repository.git"
			git config remote.origin.promisor true
			git config remote.origin.partialclonefilter blob:none
			git sparse-checkout set "$origin"
			git fetch -q --depth=1 --filter=blob:none origin "$commit"
			git -c advice.detachedHead=false checkout -q FETCH_HEAD
		)
		[[ -f $work/original/$origin/Makefile ]] || die "missing override port $origin"
		rm -rf -- "$port"
		mv "$work/original/$origin" "$port"
		rm -rf -- "$work/original"
	fi
	if [[ -d $overlay/$origin ]]; then
		rm -rf -- "$port"
		mkdir -p "$port"
		cp -R "$overlay/$origin/." "$port"
	fi
	[[ -f $port/Makefile ]] || die "$channel does not have a recipe for $origin"
	source=$(jq -r .source <<<"$entry")
	actual=$(awk -F '[[:space:]]+' '$1 == "DISTVERSION=" || $1 == "PORTVERSION=" {print $2; exit}' "$port/Makefile")
	if [[ $source == go-release ]]; then
		[[ -z $actual ]] || die "$origin must use the Go release version from the manifest"
		stage_go_release "$entry" "$port" "$id" "$upstream"
	elif [[ $actual != "$upstream" ]]; then
		die "$channel $origin has upstream $actual, expected $upstream. Update its port and distinfo."
	fi
	if [[ $source == go-upstream ]]; then
		local expected repository tag refs
		IFS=$'\t' read -r repository tag expected < <(jq -r '[.repo, .tag, .commit] | @tsv' <<<"$entry")
		[[ $repository =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ && $tag == "v$upstream" &&
			$expected =~ ^[0-9a-f]{40}$ ]] || die "$origin has invalid upstream release pins"
		refs=$(git ls-remote --exit-code "https://github.com/$repository.git" "refs/tags/$tag" "refs/tags/$tag^{}")
		# ls-remote emits the ref then its peel for annotated tags. An
		# explicit selector also handles a lightweight tag.
		actual=$(awk 'END {print $1}' <<<"$refs")
		[[ $actual == "$expected" ]] || die "$origin release tag no longer matches the committed pin"
		if [[ $id == fzf ]]; then
			actual=$(awk '$1 == "COMMIT_ID=" {print $2; exit}' "$port/Makefile")
			[[ -n $actual && $expected == "$actual"* ]] || die "$origin port embeds an unexpected commit"
		fi
	fi

	{
		printf 'PORTREVISION=\t%s\n' "$revision"
		if [[ $source == go-release ]]; then
			printf 'DISTVERSION=\t%s\n' "$upstream"
		fi
		# Keep the curated crates separate from the shared cache that the
		# full ports tree can purge when it cleans other restricted ports.
		if grep -q '^SHA256 (rust/crates/' "$port/distinfo"; then
			printf 'CARGO_DIST_SUBDIR=\tbackports/crates\n'
			sed -E 's~^((SHA256|SIZE) \()rust/crates/~\1backports/crates/~' "$port/distinfo" >"$port/distinfo.next"
			mv "$port/distinfo.next" "$port/distinfo"
		fi
		# Build the Go module ports with the versioned toolchain in this
		# catalog. Use the staged module and crate source trees for notices.
		case "$id" in
		fzf | restic)
			cat <<'MAKE'
BACKPORTS_NOTICE_DIR=${GO_WRKSRC}/vendor
BACKPORTS_NOTICE_RUNTIME=go
.include "${PORTSDIR}/Mk/sosheskaz-notices.mk"
MAKE
			;;
		dust | fd | ripgrep)
			cat <<'MAKE'
BACKPORTS_NOTICE_DIR=${CARGO_VENDOR_DIR}
BACKPORTS_NOTICE_RUNTIME=rust
.include "${PORTSDIR}/Mk/sosheskaz-notices.mk"
MAKE
			;;
		esac
		sed -E -e '/^PORTREVISION[[:space:]]*=/d' -e '/^USES=/s/go:modules/go:1.27,modules/' "$port/Makefile"
	} >"$port/Makefile.next"
	mv "$port/Makefile.next" "$port/Makefile"
}

collect_port() {
	local entry=$1 id name version origin package compact
	IFS=$'\t' read -r id name version origin < <(
		jq -r '[.id, .name, .version, .origin] | @tsv' <<<"$entry"
	)
	package="$packages_all/$name-$version.pkg"
	[[ -s $package ]] || die "the build did not produce $name-$version.pkg ($origin)"
	compact=$(tar -xOf "$package" +COMPACT_MANIFEST)
	jq -e --arg name "$name" --arg version "$version" --arg origin "$origin" '
		.name == $name and .version == $version and .origin == $origin and .abi == "FreeBSD:15:amd64"
	' <<<"$compact" >/dev/null || die "wrong package metadata for $name-$version"
	mkdir -p "$staging/packages/$id"
	cp "$package" "$staging/packages/$id/"

	if jq -e '.sources_required' <<<"$entry" >/dev/null; then
		collect_sources "$id" "$name" "$version" "$origin"
	fi
}

collect_sources() {
	local id=$1 name=$2 version=$3 origin=$4 source_dir distfile
	source_dir="$work/corresponding-source/$id"
	mkdir -p "$source_dir/distfiles" "$source_dir/ports/Mk" "$source_dir/ports/$origin" "$staging/sources/$id"
	cp -R "$ports/$origin/." "$source_dir/ports/$origin"
	cp "$ports/Mk/sosheskaz-notices.mk" "$source_dir/ports/Mk/"
	cp "$etc/poudriere.d/make.conf" "$source_dir/make.conf"
	while IFS= read -r distfile; do
		[[ $distfile =~ ^[A-Za-z0-9][A-Za-z0-9.+_/-]*$ && $distfile != *../* ]] ||
			die "invalid distfile path: $distfile"
		[[ -s $cache/$distfile ]] || die "missing corresponding source distfile: $distfile"
		mkdir -p "$source_dir/distfiles/$(dirname "$distfile")"
		cp "$cache/$distfile" "$source_dir/distfiles/$distfile"
	done < <(sed -nE 's/^SHA256 \(([^)]+)\) = .*/\1/p' "$ports/$origin/distinfo")
	tar -czf "$staging/sources/$id/$name-$version-source.tar.gz" -C "$source_dir" .
}
