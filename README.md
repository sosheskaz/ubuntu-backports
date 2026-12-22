# ubuntu-backports

Automated package builds for Debian 13 (Trixie) and Ubuntu 26.04 (Resolute). Ubuntu packages are published through two Launchpad PPAs:

| PPA | What it carries |
|---|---|
| [`ppa:sosheskaz/backports`](https://launchpad.net/~sosheskaz/+archive/ubuntu/backports) | Other people's software, newer than Ubuntu ships it or not in Ubuntu at all: backported from Debian with Debian's packaging, or built from upstream releases where Debian's packaging doesn't build or Debian has none. |
| [`ppa:sosheskaz/ppa`](https://launchpad.net/~sosheskaz/+archive/ubuntu/ppa) | Software I write, built from its GitHub releases. |

When Debian or an upstream project publishes a new version of a tracked
package, Renovate opens a pull request. CI builds the package and
smoke-tests it on amd64 and arm64. Merging the pull request signs the source
package and uploads it to the package's PPA, where Launchpad builds and
publishes the binaries.

### `ppa:sosheskaz/backports`

| Package | Debian suite | Ubuntu series | Why |
|---|---|---|---|
| [zoxide](packages/zoxide.env) | `forky` (testing) | `resolute` (26.04) | Newer than resolute's 0.9.8; built from vendored crates with rustc 1.97 (see [Rust packages](#rust-packages)) |
| [golang-1.27](packages/golang-1.27.env) | `forky` (testing) | `resolute` (26.04) | Go 1.27 toolchain (`/usr/lib/go-1.27/bin/go`); `resolute` has Go 1.26. `ppa:sosheskaz/ppa` builds with it. |
| [ripgrep](packages/ripgrep.env) | `forky` (testing) | `resolute` (26.04) | Newer than resolute's 15.1.0; built from vendored crates with rustc 1.97 (see [Rust packages](#rust-packages)) |
| [htop](packages/htop.env) | `forky` (testing) | `resolute` (26.04) | 3.5.x adds the `CONTAINER` column, the `DiskIORate` meter and `show_cpu_smt_labels` |
| [tmux](packages/tmux.env) | `forky` (testing) | `resolute` (26.04) | 3.7 and 3.8 add floating and modal panes, built-in light and dark themes (set `theme` to `terminal` for the old colours) and hooks for OSC 133 shell prompts |
| [dust](packages/dust.env) (`du-dust`) | `forky` (testing) | `resolute` (26.04) | Newer than resolute's 1.2.4; built from vendored crates (see [Rust packages](#rust-packages)) |
| [duf](packages/duf.env) | `forky` (testing) | `resolute` (26.04) | Newer than Trixie's 0.8.1. Resolute already has 0.9.1-1, so APT keeps choosing Ubuntu's package until Debian moves past it; the backport then tracks forky |
| [fd](packages/fd.env) (`fd-find`) | `forky` (testing) | `resolute` (26.04) | Newer than resolute's 10.3.0; built from vendored crates (see [Rust packages](#rust-packages)). The command is `fdfind`, as in Ubuntu's package |
| [fzf](packages/fzf.env) | upstream ([junegunn/fzf](https://github.com/junegunn/fzf)) | `resolute` (26.04) | Newer than resolute's 0.67.0; built from upstream releases, since Debian's packaging needs tools resolute lacks (see [Go programs from upstream](#go-programs-from-upstream)) |
| [restic](packages/restic.env) | upstream ([restic/restic](https://github.com/restic/restic)) | `resolute` (26.04) | Newer than resolute's 0.18.1; built from upstream releases with the PPA's Go 1.27, since Debian's 0.20.0 needs `dh-go` and a Go newer than resolute's (see [Go programs from upstream](#go-programs-from-upstream)) |
| [go-yq](packages/go-yq.env) | upstream ([mikefarah/yq](https://github.com/mikefarah/yq)) | `resolute` (26.04) | mikefarah's Go yq, which neither Debian nor Ubuntu packages: their `yq` is kislyuk's Python jq wrapper. Installs `/usr/bin/yq` and conflicts with that `yq` package. Built from upstream releases (see [Go programs from upstream](#go-programs-from-upstream)) |
| [lolcrab](packages/lolcrab.env) | upstream ([crates.io](https://crates.io/crates/lolcrab)) | `resolute` (26.04) | lolcat with gradients and noise; neither Ubuntu nor Debian packages it. Built from its crates.io release (see [Rust programs from crates.io](#rust-programs-from-cratesio)) |

### `ppa:sosheskaz/ppa`

| Package | Upstream | Ubuntu series |
|---|---|---|
| [healthchecksio-cli](packages/healthchecksio-cli.env) | [sosheskaz/healthchecksio-cli](https://github.com/sosheskaz/healthchecksio-cli): ping healthchecks.io checks from the command line | `resolute` (26.04) |
| [swys](packages/swys.env) | [sosheskaz/swys](https://github.com/sosheskaz/swys): a sysadmin's Swiss Army knife | `resolute` (26.04) |

## Using the Debian Trixie archive

The Trixie archive carries htop, fzf, go-yq, swys, healthchecksio-cli, du-dust,
duf, and Go 1.27 on amd64 and arm64. It includes matching Debian source packages. Adding it at APT's default priority lets
newer versions of these packages be installed or upgraded automatically.

The archive's signing key fingerprint is:

```text
061F922994B832069D27D27D5549E4BE91C6105E
```

Download the key, check that `gpg` shows exactly that fingerprint, and install
it with the source (on a minimal system, first run
`sudo apt install curl gpg`):

```sh
curl -fsSL https://sosheskaz-apt.pages.dev/apt/archive-key.asc -o sosheskaz-trixie.asc
gpg --show-keys sosheskaz-trixie.asc   # must show the fingerprint above
sudo install -D -m 0644 sosheskaz-trixie.asc /etc/apt/keyrings/sosheskaz-trixie.asc
sudo tee /etc/apt/sources.list.d/sosheskaz-trixie.sources <<'EOF'
Types: deb deb-src
URIs: https://sosheskaz-apt.pages.dev/apt
Suites: sosheskaz-trixie
Components: main
Signed-By: /etc/apt/keyrings/sosheskaz-trixie.asc
EOF
```

Then run `sudo apt update` and `sudo apt install htop` (or
`fzf`, `go-yq`, `swys`, `healthchecksio-cli`, `du-dust`, `duf`, or `golang-1.27`).
`apt source htop` downloads its source without installing it.

The signed APT indexes and pool redirects are deployed together on Cloudflare
Pages. A Pages Function
([`packaging/trixie/pages`](packaging/trixie/pages/functions/apt/pool/))
redirects each pool path to the exact binary or source file attached to a
tagged public GitHub Release, using the `apt/pool-redirects.json` map the
publisher writes. Static `_redirects` rules can't do this, because Pages
doesn't decode the `%7e` and `%2b` that APT sends for `~` and `+`. APT
verifies those files against the signed indexes. Once published, a package version keeps its original bytes. Bump
`TRIXIE_REVISION` for a Debian packaging-only update.

## Using the FreeBSD and OPNsense pkg archives

The package build targets are FreeBSD 15.1 and 15.2 on amd64, and OPNsense
26.7 on amd64. Each feed has its own signed catalog and uses its platform's
native package names and dependencies. See the
[BSD package roster](packaging/pkg/packages.tsv) for names such as `go127`,
`dust` and `fd-find`. The `fd-find` package installs `fd` and conflicts with
the separate `shells/fd` port. The `go-yq` package installs `yq` and conflicts
with the Python `textproc/yq` port.

The production feed is hosted on
[GitHub Pages](https://sosheskaz.github.io/ubuntu-backports/). Download
`archive-key.pub` from your channel directory and verify its SHA-256 before
installing it as `/usr/local/etc/pkg/keys/sosheskaz.pub`:

```text
b9580dbb9f5bab48b6aab89a6299a5086fe7ef1ce42a2562ba730c03e94a547b
```

Create `/usr/local/etc/pkg/repos/Sosheskaz.conf`:

```ucl
Sosheskaz: {
  url: "https://sosheskaz.github.io/ubuntu-backports/pkg/freebsd/${ABI}",
  mirror_type: "none",
  signature_type: "pubkey",
  pubkey: "/usr/local/etc/pkg/keys/sosheskaz.pub",
  enabled: false
}
```

For OPNsense use the URL
`https://sosheskaz.github.io/ubuntu-backports/pkg/opnsense/26.7/${ABI}`.
This is a self-supported source for the CLI packages. Use the appliance's
own `OPNsense` catalog for firmware and shared dependencies. On FreeBSD
use the official ports repository for shared dependencies.

Run these commands as root. The dry run shows the proposed changes before
you install:

```sh
pkg update -f -r Sosheskaz
pkg install -n -r Sosheskaz swys
pkg install -r Sosheskaz swys
pkg upgrade -r Sosheskaz swys
```

For packages with official dependencies, install those dependencies before
using `-r Sosheskaz`. For example, install `libevent` from the official
catalog before installing `tmux`. An ordinary system upgrade keeps this
repository disabled. To return a package to the official feed, review
`pkg install -nf -r <official-repo> <package>` before reinstalling it from
that feed. If a package URL returns 404 after a new deployment, refresh
the catalog with `pkg update -f -r Sosheskaz` before retrying the install.

### Building and publishing the pkg archives

`scripts/plan-pkg.sh` derives both catalogs from the existing package
manifests and the BSD roster. Ports and distfiles are pinned. Poudriere can
reuse matching dependencies from each distribution's signed package catalog.
OPNsense also uses its signed auxiliary catalog for build tools such as Rust.
For Go release packages such as `swys`, the build takes the version and
SHA-256 from `packages/*.env` and generates the port's `distinfo` after
verifying the release archive. Renovate's manifest update supplies the
same release to APT and pkg. For other packages, update the pinned ports
recipe and its distinfo in the same PR when the upstream version changes.
The required `build-result` check includes both native package builds and
signed install rehearsals for changes to the package inputs.
For a version-only update to `swys` or `healthchecksio-cli`, CI can reuse the
other packages and source bundles from a successful **BSD CI baseline** run
on `main`. The run must match the build inputs, native SDK, and dependency
catalogs. CI still signs and install-tests the complete catalog. Dispatch
**BSD CI baseline** on `main` to refresh an expired or stale baseline.
Increment the BSD revision when the inputs recorded for a published
version change. This includes shared build recipes, which can affect multiple
packages. When publishing is enabled, CI checks the signed GitHub release
receipts for conflicts before starting native builds.

For release setup, configure GitHub Pages to deploy from GitHub Actions.
Restrict the `bsd-pkg` and `github-pages` environments to `main`. Store the
unencrypted RSA private PEM in the `PKG_SIGNING_KEY` secret in `bsd-pkg`.
Set the repository variable `PKG_SIGNING_SHA256` to the SHA-256 of the exact
public PEM produced by `openssl pkey -pubout`, and record the verified
checksum in the client instructions above. Set `PKG_PUBLISH_ENABLED=true`
to enable publishing from `main`, then dispatch **FreeBSD and OPNsense
pkg** on `main`. A dispatch while publishing is disabled runs the native
rehearsal.

Each GitHub release carries the package bytes and a signed receipt that binds
the release tag, build inputs, and asset digests. The publisher attaches the
receipt before uploading payloads, so a later run can recover the published
bytes even if the first deployment failed. GitHub Pages serves the signed
catalogs and their current binary payloads. The workflow tests native
installs from the signed site before deployment and repeats them against the
public HTTPS feed.

To resume an interrupted draft upload, use **Re-run failed jobs** while the
original commit is still at the tip of `main` and its build artifacts are
available. Later runs can finish a draft if they supply the same missing
bytes. If the publisher reports a draft that needs intervention, inspect
the draft and resolve the reported asset conflict before retrying. Preserve
published releases and tags when rolling back a Pages deployment.

## Using `ppa:sosheskaz/ppa`

Nothing in it replaces an Ubuntu package, so it needs no pinning:

```sh
sudo add-apt-repository ppa:sosheskaz/ppa
sudo apt install swys healthchecksio-cli
```

The programs are static Go binaries with no runtime dependencies; they need
nothing from `ppa:sosheskaz/backports`, which only provides the compiler
Launchpad builds them with. Shell completions for bash, zsh and fish are
installed with them.

## Using `ppa:sosheskaz/backports`

The PPA carries every package in the table above. **Pin it below the Ubuntu
archive and opt in per package.** The Ubuntu 26.04 example below opts into
`htop`. Install these pins before adding the PPA:

```text
# /etc/apt/preferences.d/sosheskaz-backports
Package: *
Pin: release o=LP-PPA-sosheskaz-backports
Pin-Priority: 100

Package: htop
Pin: release o=LP-PPA-sosheskaz-backports
Pin-Priority: 500

Package: htop
Pin: release o=Ubuntu,a=resolute-backports
Pin-Priority: 500
```

Then add the source, either with `sudo add-apt-repository ppa:sosheskaz/backports`
(which writes a deb822 source with the key embedded) or by hand:

```sh
fpr=$(curl -fsS https://api.launchpad.net/devel/~sosheskaz/+archive/ubuntu/backports | jq -r .signing_key_fingerprint)
curl -fsS "https://keyserver.ubuntu.com/pks/lookup?op=get&search=0x$fpr" |
  sudo gpg --dearmor -o /etc/apt/keyrings/sosheskaz-backports.gpg
gpg --show-keys /etc/apt/keyrings/sosheskaz-backports.gpg # must show $fpr
sudo tee /etc/apt/sources.list.d/sosheskaz-backports.sources <<EOF
Types: deb
URIs: https://ppa.launchpadcontent.net/sosheskaz/backports/ubuntu
Suites: $(. /etc/os-release && echo "$VERSION_CODENAME")
Components: main
Signed-By: /etc/apt/keyrings/sosheskaz-backports.gpg
EOF
sudo apt update
```

Check `apt-cache policy htop` before installing. With the default Ubuntu APT
policy and the pins above, APT can choose the newest `htop` from the PPA or
Ubuntu, including an official backport if it becomes available. `apt-cache
policy` also shows the origins and priorities for each candidate.

Priority 100 keeps Ubuntu preferred for other package names available from its
regular archive. A package only available from the PPA, such as the Go 1.27
toolchain or lolcrab on Ubuntu 26.04, can still be installed by name or pulled
in as a dependency. APT may also update already installed PPA packages at priority 100.

To return to Ubuntu packages, disable the PPA source, remove
`/etc/apt/preferences.d/sosheskaz-backports`, and run `sudo apt update`. Use
`apt-cache policy htop` to find the Ubuntu version. If it is older than the
installed version, select it explicitly with `sudo apt install htop=<version>`.
Remove any installed PPA-only packages you no longer need.

### Versions

Backports are versioned `<debian version>~bpo<series version>.1~ppa<revision>`, for
example `3.5.3-1~bpo26.04.1~ppa1`. This sorts above the series' own version
(`3.4.1-5build2`), and below an official Ubuntu backport of the same Debian
version. APT uses the priorities above before comparing versions. A backport
whose version doesn't sort above the series' own (because the series already
has that Debian version, say) still builds and uploads, with a warning in the
build log. APT keeps choosing the series' package until a later Debian version
is backported.

`PPA_REVISION` defaults to `1`. To release a packaging fix at the same Debian
version, increase `PPA_REVISION` in the package manifest. Launchpad reserves
accepted version numbers even after deletion. A new Debian version can start
at revision `1` again.

For a packaging fix whose Debian source has left the live suite, set
`DEBIAN_SNAPSHOT` to a [Debian Snapshot](https://snapshot.debian.org/) timestamp
that contains the exact source version. APT uses it only when the live suite
lacks that version and still verifies Debian's signature and file hashes.

Programs in `ppa:sosheskaz/ppa`, and [Go programs built from
upstream](#go-programs-from-upstream) and [Rust programs from
crates.io](#rust-programs-from-cratesio) in `ppa:sosheskaz/backports`, are versioned
`<release>-0ppa<revision>~ubuntu<series version>.1`, for example
`0.5.1-0ppa1~ubuntu26.04.1`, as [`ppa:git-core/ppa`](https://launchpad.net/~git-core/+archive/ubuntu/ppa)
versions git. The `-0` revision marks packaging that isn't Debian's, so a
package Debian or Ubuntu might ship (`-1`) sorts above it. Launchpad accepts
each version once per PPA across all series, so the series is part of it;
that also makes a later series' build an upgrade over an earlier one's.

## Adding a Debian backport

Add one file, `packages/<name>.env`:

```sh
# renovate: suite=forky depName=<binary package name>
DEBIAN_VERSION=<version currently in that suite>
SOURCE=debian-backport
PPA=backports
SERIES="resolute"
```

- The `# renovate:` comment must be immediately followed by the
  `DEBIAN_VERSION=` line, unquoted; Renovate tracks the version from that pair.
- `depName` is a **binary** package name from the suite's `Packages` index
  (that's what Renovate reads). If the **source** package name differs, add
  `SOURCE_PACKAGE=<source name>`.
- `suite` is normally `forky` (testing): a package only reaches testing after
  it has spent days in unstable without release-critical bugs, which is the
  soak period. Use `sid` if testing lags too far behind.
- `SERIES` lists the Ubuntu series to build for, separated by spaces.
- Optionally add an executable `packages/<name>.smoke.sh`. It runs after the
  built packages install, with `PACKAGE`, `PACKAGE_VERSION`,
  `UPSTREAM_VERSION`, `DEBIAN_VERSION` and `BACKPORT_VERSION` in its
  environment. Without one, the check is that every package installs at the
  backport version.

Open a pull request. CI builds and smoke-tests the new package, and merging
uploads it. Nothing else needs to change.

Backports start from Debian's packaging. Rust packages can opt in to building
from vendored crates (below), and a package can carry a source patch, as with
the Go compiler diagnostic test. A Go program whose Debian packaging can't
be backported can instead be built from its upstream releases
([below](#go-programs-from-upstream)).

## Rust packages

Debian builds Rust programs from its `librust-*-dev` crate packages, and an
Ubuntu series usually has older ones, so a plain backport often fails
`apt-get build-dep`. For such a package, add to its manifest:

```sh
RUST_VENDOR=1
# Optional: build with Ubuntu's versioned rustc-1.97, if the crates need a
# newer rustc than the series' default. (Comments go on their own lines.)
RUST_TOOLCHAIN=1.97
# Optional: system libraries that vendored -sys crates link.
RUST_VENDOR_BUILD_DEPENDS="libpcre2-dev pkgconf"
```

The source package then carries the crates pinned by upstream's `Cargo.lock`
(after Debian's patches; Linux targets only, other platforms' crates are
empty stubs) as a `<source>_<upstream>.orig-rust-vendor.tar.xz` component.
Its `librust-*` build dependencies are replaced, and it builds with dh-cargo's
vendored mode, as Ubuntu's own vendored packages do. The changelog entry reads
"Vendored-crate backport". If the crates need a newer rustc than the build
would use, vendoring fails and names the crate and the toolchains the series
has.

Debian's `librust-*-sys-dev` packages also bring in the C libraries their
crates link. A vendored `-sys` crate that doesn't find its library may
compile the copy it bundles and link it statically, and dh-cargo then stops
the build. `RUST_VENDOR_BUILD_DEPENDS` adds the series' packages to the build
dependencies instead (with `pkgconf` if the crate looks for the library
through pkg-config, as `pcre2-sys` does), so the binary links the shared
library and gets its security updates.

Every vendored package must pass these checks:

- Vendoring may drop lockfile entries that Debian's patches made unused, but
  never add a crate or change a checksum.
- Every crate with code must be available under licences from
  `LICENSE_ALLOWLIST` in [`scripts/lib/rust_vendor.py`](scripts/lib/rust_vendor.py):
  permissive ones, and MPL-2.0, whose copyleft covers only the crate's own
  files, which the source package carries.
- `packages/<name>.vendor-copyright` supplies reviewed DEP-5 stanzas for the
  vendored crates. The build checks `packages/<name>.vendor-inventory` against
  the actual vendor tarball and appends the notices to `debian/copyright`.
  If a crate changes, review its licence and copyright notices and regenerate
  the inventory from the crates the build vendored: unpack the source
  package's `<source>_<upstream>.orig-rust-vendor.tar.xz` (in
  `out/<package>-<series>/source/` after `mise run build:container <package>`,
  in the build job's `source-<package>-<series>` artifact, or on Launchpad
  once uploaded; the first two keep it when the notice check fails) and run `python3 -I scripts/lib/rust_vendor.py
  copyright-inventory <dir>/rust-vendor`. The built `.deb` must ship the
  reviewed notices.
- Each executable embeds its crate list ([cargo-auditable](https://github.com/rust-secure-code/cargo-auditable)),
  the package ships its `Cargo.lock` in `/usr/share/doc/<package>/`, and with
  `RUST_TOOLCHAIN` set, its `Static-Built-Using` field names that rustc.
- rustc links the Rust standard library into every executable, so each
  package with one also ships its notices in `/usr/share/doc/<package>/rust/`
  ([`packaging/rust/rust-std-license.mk`](packaging/rust/rust-std-license.mk)):
  `copyright`, the distribution's file from the toolchain's std package
  (`libstd-rust-<version>-dev` on Ubuntu, `libstd-rust-dev` on Debian), with
  the MIT terms and the crates linked into std; and upstream Rust's own
  `COPYRIGHT`, with its notice, in `upstream/`, from the toolchain's Rust
  source package (`rust-<version>-src` or `rust-src`), which the vendoring adds
  to the build dependencies. The build fails if either is missing, or if the
  two packages come from different Rust releases.

What this means for the people installing these packages:

- Crates are linked into the binary. A fixed crate reaches the PPA only when
  upstream releases a version that locks it, Debian packages that release,
  and its Renovate pull request is merged. There is no per-crate update path.
- This repository doesn't check the crates for known advisories. Anyone can
  audit an installed binary: scanners that read cargo-auditable's data (such
  as `cargo audit bin`, Trivy or Grype) find exactly the crates compiled into
  it. `/usr/share/doc/<package>/Cargo.lock` is upstream's lockfile, so it
  also lists crates only the tests or other platforms use, and a scan of it
  may over-report.
- Launchpad keeps one vendor tarball per upstream version. A later Debian
  revision of the same upstream version reuses the PPA's tarball, and the
  build fails before upload if its crates would differ. A tarball built with
  the same bytes is matched by the checksum Launchpad's API reports, without
  downloading it. One with other bytes is downloaded and compared; if
  Launchpad cannot serve it, the build fails rather than assume the name is
  free.

## Packaging a Go program

A Go program goes into `ppa:sosheskaz/ppa` from its GitHub releases. Its
upstream repository must publish, with each release, a **vendored source
archive** named `<repo>_<version>_source.tar.gz` and listed in the release's
checksums file: the git tree plus `vendor/`, under one top-level directory.
Launchpad's builders have no network, so `vendor/` is how they get the
modules. With goreleaser:

```yaml
before:
  hooks:
    - go mod vendor -o .artifacts/vendor # outside vendor/: release builds stay in module mode
source:
  enabled: true
  name_template: "{{ .ProjectName }}_{{ .Version }}_source"
  prefix_template: "{{ .ProjectName }}-{{ .Version }}/"
  files:
    - src: .artifacts/vendor # a directory, not a glob: keeps vendor/'s layout
      dst: vendor
```

Then add:

- `packages/<name>.env`:

  ```sh
  # renovate: datasource=github-release-attachments depName=<owner>/<repo>
  UPSTREAM_TAG=<release tag, e.g. v0.5.1>
  SOURCE_SHA256=<sha256 of the source archive, from the release's checksums file>
  SOURCE=go-release
  PPA=ppa
  SERIES="resolute"
  ```

  The three lines after the comment must stay together and unquoted:
  Renovate updates the tag and the digest together, finding the new digest
  in the next release's checksums file. Add `REVISION=2` (then 3, ...) to
  publish a packaging change for a release already uploaded.
- `packages/<name>/debian/control` and `copyright` (and optionally `docs`
  or any other debhelper file), like
  [swys's](packages/swys/debian). In `control`, `@MAINTAINER@` becomes
  `DEBFULLNAME <DEBEMAIL>` and `@GO_BUILD_DEPENDS@` becomes the toolchain the
  release's `go.mod` needs, such as `golang-1.27-go (>= 1.27.4)`.
- `packages/<name>.smoke.sh`, like the Debian backports' (above).
  `UPSTREAM_VERSION` is the release's version without the `v`.

[`packaging/go/debian/rules`](packaging/go/debian/rules) builds every Go
program the same way: offline from `vendor/`, with the exact toolchain
`go.mod` names, as a static binary with the version injected into
`<module>/internal/version.version`; it also runs `go test`, installs bash,
zsh and fish completions from the program's cobra `completion` command, and
ships the license files of the vendored modules and of the Go runtime it
links (from the toolchain's `copyright`, under
`/usr/share/doc/<name>/go/`). If `go.mod` needs a Go release
the PPAs don't have yet, the build fails and says which; add it as a Debian
backport (`packages/golang-1.N.env`) first.

## Go programs from upstream

When Debian's packaging of a Go program can't be backported (fzf's needs
debhelper 14 and dh-go, which `resolute` lacks), the backports PPA can
build it from the upstream project's release tags instead, with packaging
from this repository:

```sh
# renovate: datasource=github-releases depName=<owner>/<repo>
UPSTREAM_TAG=<release tag, e.g. v0.75.0>
UPSTREAM_COMMIT=<the 40-digit commit the tag points to>
SOURCE=go-upstream
PPA=backports
SERIES="resolute"
GO_TOOLCHAIN=1.26
```

- The three lines after the comment must stay together and unquoted;
  Renovate updates the tag and its commit together. For an annotated tag,
  the commit is `git ls-remote https://github.com/<owner>/<repo>
  'refs/tags/<tag>^{}'`. The build fetches the tag and fails if it points
  anywhere else, so a moved tag can't change what a version contains.
- `GO_TOOLCHAIN` picks the `golang-1.N-go` to build with. It must be at
  least the Go version in `go.mod`'s `go` directive, which is only the
  module's minimum. It comes from the series, or, as on Launchpad, whose
  builders see a PPA's own packages, from this PPA (restic uses backports'
  `golang-1.27-go`). CI adds the PPA only to install the toolchain, so the
  rest of the build doesn't see the PPA's earlier uploads.
- The tag's tree becomes `<name>_<version>.orig.tar.gz` (`git archive`),
  and its modules, vendored with that toolchain and checked against
  `go.sum`, become `<name>_<version>.orig-vendor.tar.xz`. Both are made
  deterministically, and, as for [Rust packages](#rust-packages), a later
  upload of the same version reuses the PPA's published bytes or fails if
  the contents differ.
- Launchpad also checks an orig tarball's name against Ubuntu's own
  archive when the PPA doesn't have it. When Ubuntu has the same upstream
  version (synced from Debian, say), its tarball has other bytes and often
  another top-level directory. The build compares the files and uploads
  Ubuntu's tarball if they match, and fails before vendoring if they don't.
- Packaging goes in `packages/<name>/debian/`, over the shared files in
  [`packaging/go`](packaging/go/debian), as for [a Go program](#packaging-a-go-program).
  A program that doesn't fit the shared `rules` ships its own, like
  [fzf's](packages/fzf/debian/rules); `debian/go.mk` gives it the toolchain,
  the release version and `GO_UPSTREAM_COMMIT`.
- Versions follow `ppa:sosheskaz/ppa`'s scheme
  (`<release>-0ppa<revision>~ubuntu<series version>.1`, see [Versions](#versions)),
  so Ubuntu's or Debian's own package of the same release sorts above it.
  Renovate's pull requests for these wait out the usual soak period.

## Rust programs from crates.io

A Rust program that neither Ubuntu nor Debian packages can go into the
backports PPA from its crates.io release, with packaging from this
repository:

```sh
# renovate: datasource=crate depName=<crate>
CRATE_VERSION=<version, e.g. 0.4.1>
SOURCE=crates-io
PPA=backports
SERIES="resolute"
```

- `CRATE_VERSION` must stay on the line after the comment, unquoted. There
  is no digest to pin: crates.io never replaces a published version, and the
  build reads the crate's entry in the crates.io index, refuses a yanked
  version, and checks the downloaded `.crate` against the index's SHA-256,
  which the changelog entry records.
- The `.crate` is `<name>_<version>.orig.tar.gz`, byte for byte, and must
  include upstream's `Cargo.lock` (cargo packages it for crates with a
  binary).
- Packaging goes in `packages/<name>/debian/` (at least `control`, `rules`
  and `copyright`), over the shared files in
  [`packaging/rust`](packaging/rust/debian). `control` fills the
  `@MAINTAINER@` placeholder and lists no `librust-*` crates; `rules` runs
  `dh $@ --buildsystem cargo` and must not define
  `execute_after_dh_installdocs` (see [lolcrab's](packages/lolcrab/debian)).
- The crates are then vendored as for a [Rust package](#rust-packages), with
  the same checks, notice review and standard library license, and
  `RUST_TOOLCHAIN` works the same way. `packages/<name>/debian/copyright`
  covers the crate itself; the vendored crates' notices are appended to it.
- `SERIES` lists Ubuntu series only: this mode has no Trixie packaging yet.
- Versions follow `ppa:sosheskaz/ppa`'s scheme (see [Versions](#versions));
  `REVISION` republishes the same crate version.
- `CRATE_VERSION` is a stable release, `X.Y.Z`. Pre-releases are refused:
  dpkg cannot order every semver pre-release as semver does (it would put
  `1.0.0-rc-fix` below `1.0.0-rc`), and Renovate proposes none from a stable
  version. A release published with build metadata (`0.18.8+1.9.7`) is
  written without it, as Renovate writes it; the build finds it in the index,
  and the Debian version leaves the metadata out.

## How it works

| Piece | What it does |
|---|---|
| [`.github/renovate.json5`](.github/renovate.json5) | Tracks each manifest (Debian backports with the `deb` datasource, Go programs with `github-release-attachments`, or `github-releases` when built from upstream tags, crates with `crate`) and opens one PR per package. On PRs, `renovate.yml` checks that the PR's own config tracks every manifest. |
| [`build.yml`](.github/workflows/build.yml) | On every PR and push: plans the changed packages, then in the target Ubuntu or Debian container on amd64 and arm64 builds the source package unsigned (a Debian backport with `backportpackage`, vendoring crates for [Rust packages](#rust-packages); a Go program from its release, with [`packaging/go`](packaging/go/debian); a Rust program from [crates.io](#rust-programs-from-cratesio)), builds binaries and smoke-tests them. For Ubuntu targets it also rehearses signing and `dput` with a throwaway key. Build jobs use no secrets. `build-result` is the single required check. |
| [`upload.yml`](.github/workflows/upload.yml) | On merge to `main` (or manually, for one package): skips versions the package's PPA already has, builds the source package without the key, then signs it, runs `dput` in the `launchpad` environment, and waits (up to 30 minutes) for Launchpad to accept the upload, since Launchpad accepts or rejects uploads after the transfer. |
| [`ppa-release.yml`](.github/workflows/ppa-release.yml) | Every six hours and on request: checks each Debian backport's exact version on Launchpad and installs it from the signed PPA in a clean Ubuntu container on amd64 and arm64. |
| [`scripts/`](scripts) | The steps above, runnable on their own in the target container. |

The publication scan reports `verified` after installation and the package's
smoke hook. A source, build, or APT index that is still pending is reported
separately in the run summary. Publication that is still pending after 48 hours
fails the scan. The clock starts at source acceptance or, if no source has been
accepted, at the latest manifest change. Failed or retired builds and errors
reading the archive fail the scan immediately. Use the publication workflow's
manual recheck to verify a release again without uploading it.

The Debian source is fetched with `apt-get source` from a `deb-src`-only
entry signed by `debian-archive-keyring`. That way the suite's signature,
the index and every file hash are verified before `backportpackage` sees the
source. A Go program's source archive must match the SHA-256 in its
manifest, and becomes the `.orig` tarball unchanged, so every series and
every later upload of a release share it, as Launchpad requires.

CI builds the way Launchpad does: build dependencies come from the series'
archive plus the PPAs the package's PPA depends on (`ppa_dependencies` in
[`scripts/lib/common.sh`](scripts/lib/common.sh), mirroring the Launchpad
setting), and binaries build as an unprivileged user without a home
directory. Unlike Launchpad, CI's build still has network access; Go builds
are offline by construction. A change to `scripts/`, `packaging/` or
`build.yml` rebuilds every package, so pipeline changes are tested before an
upload relies on them.

## Debian archive setup

1. Create a Cloudflare Pages Direct Upload project with production branch
   `main`. Set `APT_SITE_URL` to the HTTPS site root, without `/apt`.
2. In the protected `debian-apt` Actions environment, allow deployments from
   `main` and configure `APT_SITE_URL`, `CLOUDFLARE_PAGES_PROJECT`,
   `CLOUDFLARE_ACCOUNT_ID`, and `APT_SIGNING_FINGERPRINT`. Provision
   `APT_SIGNING_KEY` as a dedicated exported OpenPGP private key usable without
   an interactive passphrase. Set `CLOUDFLARE_API_TOKEN` with Pages deployment
   permission for the account. Publish the signing fingerprint in the install
   instructions.
3. Set `APT_BOOTSTRAP=true` in that environment for the first deployment only.
   Set the repository variable `APT_PUBLISH_ENABLED=true`, then dispatch Build
   on `main` with the package input empty. A Pages project with no
   production deployment answers every path with an error rather than 404,
   so during bootstrap the publisher asks the Pages API instead and starts
   an empty archive only when it reports none. Remove `APT_BOOTSTRAP` after
   the first successful deployment. Every enabled main build reconciles the
   complete Trixie package list, including withdrawals.
4. Verify `apt update`, install, upgrade, and `apt source` on a fresh Debian 13
   system. Retain the tagged releases backing package URLs in the signed
   publication catalog, including previously published paths.

## Launchpad setup

These steps involve the signing key, so the repository owner does them by
hand. Until they are done, `upload.yml` fails with a message naming what is
missing.

1. **Create the PPAs** `backports` and `ppa` on Launchpad and **enable
   arm64** in each one's architecture settings ("Change details" →
   processors). Then make `ppa` build against `backports`, where its Go
   toolchain is: on `ppa`'s page, "Edit PPA dependencies"
   (`https://launchpad.net/~sosheskaz/+archive/ubuntu/ppa/+edit-dependencies`),
   add `ppa:sosheskaz/backports`. This only affects Launchpad's builds; users
   of `ppa` don't need `backports`. CI mirrors it in `ppa_dependencies`
   ([`scripts/lib/common.sh`](scripts/lib/common.sh)); change both together.
2. **Create a dedicated signing key** (used for nothing else) and publish it:

   ```sh
   gpg --quick-generate-key 'ubuntu-backports uploads <you@example.com>' rsa4096 sign 2y
   gpg --list-secret-keys 'ubuntu-backports uploads'   # note the 40-digit fingerprint
   gpg --keyserver keyserver.ubuntu.com --send-keys <FINGERPRINT>
   ```

   Then [import the fingerprint on Launchpad](https://launchpad.net/~/+editpgpkeys)
   and complete its confirmation (see
   [Launchpad's guide](https://help.launchpad.net/YourAccount/ImportingYourPGPKey)).
3. **Give the key to CI.** Store it in the `launchpad` environment (whose
   deployments are limited to `main`) without writing it to disk:

   ```sh
   gpg --armor --export-secret-keys <FINGERPRINT> | gh secret set LP_SIGNING_KEY --env launchpad
   gh secret set LP_SIGNING_KEY_PASSPHRASE --env launchpad   # only if the key has one
   gh variable set SIGNING_KEY_ID --env launchpad --body <FINGERPRINT>
   ```

4. **Set repository variables:**

   | Variable | Value |
   |---|---|
   | `LP_USER` | `sosheskaz`, the owner of both PPAs. Each manifest's `PPA=` names its PPA. |
   | `DEBFULLNAME`, `DEBEMAIL` | Author of the changelog entries (and, for Go programs, the `Maintainer`); published in the PPAs. |

   `build.yml` reads `LP_USER` as well: a vendored Rust package, or a Go
   program built from upstream, reuses the orig tarballs its PPA (or Ubuntu)
   already has for its upstream version, and a package whose PPA depends on
   another builds against it.

### Renovate

Renovate runs from [`renovate.yml`](.github/workflows/renovate.yml) as a GitHub
App. Install the App on this repository and set the `RENOVATE_APP_ID` variable
and the `RENOVATE_APP_PRIVATE_KEY` secret. On pull requests that touch its
config or a manifest, it does a dry run.

## Development

Tools are pinned in [`.config/mise.toml`](.config/mise.toml):

```sh
mise run check          # everything below
mise run lint:shell     # shellcheck
mise run lint:actions   # actionlint + zizmor
mise run lint:renovate  # renovate-config-validator
mise run lint:python    # ruff, through uv
mise run test:scripts   # build-matrix planner, manifest parser, PPA lookup, Go packaging and Rust vendoring
mise run test:renovate  # Renovate tracks every manifest (uses the network)
mise run check:container  # build.yml's lint job in an Ubuntu container (below)
```

`test:renovate` reads the git file list, so commit a new manifest before
running it locally.

`check:container` runs the lint job's checks (`lint:shell`, `lint:actions`,
`lint:python` and `test:scripts`) on `ubuntu:resolute`, the release CI's
runners use, with the tools pinned in `.config/mise.toml` built into a local
image that is rebuilt when a pin changes. It uses Apple's `container`, Podman
or Docker, whichever it finds first; set `CONTAINER_RUNTIME` to choose. The
container gets a copy of the files git sees, so uncommitted changes are tested
and the checkout is never written to. Arguments run in place of the checks:
`mise run check:container mise run test:scripts`.

Python (`scripts/lib/rust_vendor.py`) runs on Ubuntu's own `python3` in the
build container. Outside it, uv runs it on the same Python version, pinned in
[`pyproject.toml`](pyproject.toml) to the build series' `python3` (resolute:
3.14), and installs the dev tools locked in `uv.lock`. Change that pin
together with `SERIES`; Renovate doesn't propose it.

To build and smoke-test a package locally the way CI's build job does, in the
stock target image (series defaults to the manifest's first):

```sh
mise run build:container htop            # packages land in out/htop-resolute/
mise run build:container htop trixie    # packages land in out/htop-trixie/
```

It uses the same container runtime as `check:container`, builds for the host's
architecture only, and takes `DEBFULLNAME` and `DEBEMAIL` from git's config
unless they are set. Set `LP_USER` as CI does
(`LP_USER=sosheskaz mise run build:container swys`): a package whose PPA
depends on another (`ppa` builds against `backports`) needs it to add that PPA
as an apt source, and a vendored Rust package uses it to check its PPA for its
vendor tarball.
