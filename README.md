# ubuntu-backports

Automated backports of selected packages from Debian to Ubuntu, published
through one Launchpad PPA: [`ppa:sosheskaz/backports`](https://launchpad.net/~sosheskaz/+archive/ubuntu/backports).

When Debian publishes a new version of a tracked package, Renovate opens a pull
request. CI builds the backport and smoke-tests it on amd64 and arm64.
Merging the pull request signs the source package and uploads it to
Launchpad, which builds and publishes the binaries.

| Package | Debian suite | Ubuntu series | Why |
|---|---|---|---|
| [golang-1.27](packages/golang-1.27.env) | `forky` (testing) | `resolute` (26.04) | Go 1.27 toolchain (`/usr/lib/go-1.27/bin/go`); `resolute` has Go 1.26, and Go programs that need 1.27 cannot build without it |
| [htop](packages/htop.env) | `forky` (testing) | `resolute` (26.04) | 3.5.x adds the `CONTAINER` column, the `DiskIORate` meter and `show_cpu_smt_labels` |
| [dust](packages/dust.env) (`du-dust`) | `forky` (testing) | `resolute` (26.04) | Newer than resolute's 1.2.4; built from vendored crates (see [Rust packages](#rust-packages)) |

## Using the PPA

The PPA carries every package in this repository. **Pin it below the Ubuntu
archive and opt in per package**, or adding it offers all of its packages as
upgrades. Install the pins *before* adding the PPA:

```text
# /etc/apt/preferences.d/sosheskaz-backports
Package: *
Pin: release o=LP-PPA-sosheskaz-backports
Pin-Priority: 100

Package: htop
Pin: release o=LP-PPA-sosheskaz-backports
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

Check the result: `apt-cache policy htop` shows the PPA's version as the
candidate, and `apt-cache policy <any other package>` keeps the archive
candidate. The `o=` origin comes from the PPA's `Release` file;
`apt-cache policy` prints it, so confirm it there if a pin doesn't take effect.

### Versions

Backports are versioned `<debian version>~bpo<series version>.1~ppa<revision>`, for
example `3.5.3-1~bpo26.04.1~ppa1`. This sorts above the series' own version
(`3.4.1-5build2`), and below an official Ubuntu backport of the same Debian
version, so an official backport replaces ours when one appears.

`PPA_REVISION` defaults to `1`. To release a packaging fix at the same Debian
version, increase `PPA_REVISION` in the package manifest. Launchpad reserves
accepted version numbers even after deletion. A new Debian version can start
at revision `1` again.

For a packaging fix whose Debian source has left the live suite, set
`DEBIAN_SNAPSHOT` to a [Debian Snapshot](https://snapshot.debian.org/) timestamp
that contains the exact source version. APT uses it only when the live suite
lacks that version and still verifies Debian's signature and file hashes.

## Adding a package

Add one file, `packages/<name>.env`:

```sh
# renovate: suite=forky depName=<binary package name>
DEBIAN_VERSION=<version currently in that suite>
SOURCE=debian-backport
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
  built packages install, with `PACKAGE`, `DEBIAN_VERSION`,
  `UPSTREAM_VERSION` and `BACKPORT_VERSION` in its environment. Without one,
  the check is that every package installs at the backport version.

Open a pull request. CI builds and smoke-tests the new package, and merging
uploads it. Nothing else needs to change.

Debian's packaging is used unmodified, except that Rust packages can opt in to
building from vendored crates (below). If a package doesn't build on the
target series, the pull request fails; fixing it needs a decision about
carrying patches, which this repository doesn't do yet.

## Rust packages

Debian builds Rust programs from its `librust-*-dev` crate packages, and an
Ubuntu series usually has older ones, so a plain backport often fails
`apt-get build-dep`. For such a package, add to its manifest:

```sh
RUST_VENDOR=1
# Optional: build with Ubuntu's versioned rustc-1.97, if the crates need a
# newer rustc than the series' default. (Comments go on their own lines.)
RUST_TOOLCHAIN=1.97
```

The source package then carries the crates pinned by upstream's `Cargo.lock`
(after Debian's patches; Linux targets only, other platforms' crates are
empty stubs) as a `<source>_<upstream>.orig-rust-vendor.tar.xz` component.
Its `librust-*` build dependencies are replaced, and it builds with dh-cargo's
vendored mode, as Ubuntu's own vendored packages do. The changelog entry reads
"Vendored-crate backport". If the crates need a newer rustc than the build
would use, vendoring fails and names the crate and the toolchains the series
has.

Every vendored package must pass these checks:

- Vendoring may drop lockfile entries that Debian's patches made unused, but
  never add a crate or change a checksum.
- Every crate with code must be available under a permissive licence from
  `LICENSE_ALLOWLIST` in [`scripts/lib/rust_vendor.py`](scripts/lib/rust_vendor.py).
- `packages/<name>.vendor-copyright` supplies reviewed DEP-5 stanzas for the
  vendored crates. The build checks `packages/<name>.vendor-inventory` against
  the actual vendor tarball and appends the notices to `debian/copyright`.
  If a crate changes, review its licence and copyright notices and regenerate
  the inventory with `python3 -I scripts/lib/rust_vendor.py copyright-inventory
  <path-to-rust-vendor>`. The built `.deb` must ship the reviewed notices.
- Each executable embeds its crate list ([cargo-auditable](https://github.com/rust-secure-code/cargo-auditable)),
  the package ships its `Cargo.lock` in `/usr/share/doc/<package>/`, and with
  `RUST_TOOLCHAIN` set, its `Static-Built-Using` field names that rustc.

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

## How it works

| Piece | What it does |
|---|---|
| [`.github/renovate.json5`](.github/renovate.json5) | Tracks each manifest with the `deb` datasource and opens one PR per package. On PRs, `renovate.yml` checks that the PR's own config tracks every manifest. |
| [`build.yml`](.github/workflows/build.yml) | On every PR and push: plans the changed packages, then in an `ubuntu:<series>` container on amd64 and arm64 fetches the Debian source (vendoring crates for [Rust packages](#rust-packages)), runs `backportpackage` unsigned, builds binaries and smoke-tests them. It also rehearses signing and `dput` with a throwaway key. It uses no secrets. `build-result` is the single required check. |
| [`upload.yml`](.github/workflows/upload.yml) | On merge to `main` (or manually, for one package): skips versions the PPA already has, builds the source package without the key, then signs it, runs `dput` in the `launchpad` environment, and waits (up to 30 minutes) for Launchpad to accept the upload, since Launchpad accepts or rejects uploads after the transfer. |
| [`scripts/`](scripts) | The steps above, runnable on their own in an `ubuntu:<series>` container. |

The Debian source is fetched with `apt-get source` from a `deb-src`-only
entry signed by `debian-archive-keyring`. That way the suite's signature,
the index and every file hash are verified before `backportpackage` sees the
source. A change to `scripts/` or `build.yml` rebuilds every package, so
pipeline changes are tested before an upload relies on them.

## Launchpad setup

These steps involve the signing key, so the repository owner does them by
hand. Until they are done, `upload.yml` fails with a message naming what is
missing.

1. **Create the PPA** `backports` on Launchpad and **enable arm64** in its
   architecture settings ("Change details" → processors).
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
   | `LP_USER` | `sosheskaz` |
   | `PPA_NAME` | `backports` |
   | `DEBFULLNAME`, `DEBEMAIL` | Author of the backport changelog entries; published in the PPA's changelogs. |

   `build.yml` reads `LP_USER` and `PPA_NAME` as well, so a vendored Rust
   package reuses the PPA's vendor tarball for its upstream version.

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
mise run test:scripts   # build-matrix planner, manifest parser, PPA lookup and Rust vendoring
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
stock `ubuntu:<series>` image (series defaults to the manifest's first):

```sh
mise run build:container htop            # packages land in out/htop-resolute/
mise run build:container htop resolute
```

It uses the same container runtime as `check:container`, builds for the host's
architecture only, and takes `DEBFULLNAME` and `DEBEMAIL` from git's config
unless they are set. `LP_USER` and `PPA_NAME`, if set, let a vendored Rust
package check the PPA for its vendor tarball, as CI does.
