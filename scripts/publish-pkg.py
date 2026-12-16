#!/usr/bin/env python3
"""Prepare the complete BSD catalog input and publish its versioned payloads."""

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path

REPOSITORY = "sosheskaz/ubuntu-backports"
DOWNLOAD = f"https://github.com/{REPOSITORY}/releases/download"
CHANNELS = {
    "freebsd": ("pkg/freebsd/FreeBSD:15:amd64", "freebsd"),
    "opnsense": ("pkg/opnsense/26.7/FreeBSD:15:amd64", "opnsense26.7"),
}
NAME = re.compile(r"[a-z0-9][a-z0-9-]*(?:[.][a-z0-9-]+)*")
VERSION = re.compile(r"[0-9][A-Za-z0-9]*(?:[._][A-Za-z0-9]+)*")
ASSET = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,200}")
DIGEST = re.compile(r"[a-f0-9]{64}")
RECEIPT_FILES = ("pkg-receipt.json", "pkg-receipt.sig", "pkg-receipt.pub")


@dataclass(frozen=True)
class Payload:
    file: Path
    digest: str

    @classmethod
    def from_file(cls, file):
        with file.open("rb") as handle:
            return cls(
                file, "sha256:" + hashlib.file_digest(handle, "sha256").hexdigest()
            )


@dataclass(frozen=True)
class PackageRelease:
    input_digest: str
    assets: dict[str, Payload]

    def receipt(self):
        return {
            "input_digest": self.input_digest,
            "assets": {name: payload.digest for name, payload in self.assets.items()},
        }


def child_names(directory):
    if directory.is_symlink() or not directory.is_dir():
        raise ValueError(f"expected a directory: {directory}")
    return {path.name for path in directory.iterdir()}


def require_names(directory, expected):
    found = child_names(directory)
    if found != expected:
        raise ValueError(
            f"{directory}: missing {sorted(expected - found)}, unexpected {sorted(found - expected)}"
        )


def copy_file(source, destination):
    if source.is_symlink() or not source.is_file() or source.stat().st_size == 0:
        raise ValueError(f"expected a nonempty regular file: {source}")
    if source.stat().st_size >= 2 * 1024**3:
        raise ValueError(f"GitHub release assets must be smaller than 2 GiB: {source}")
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(source, destination)
    return Payload.from_file(destination)


def stage_packages(plan, artifacts, site, sources):
    """Validate the full artifact set before creating any public release."""
    channels = plan["channels"]
    if len(channels) != len(CHANNELS) or {c["id"] for c in channels} != CHANNELS.keys():
        raise ValueError("expected one plan for each BSD channel")
    require_names(artifacts, CHANNELS.keys())
    staged = {}
    for channel in channels:
        channel_id = channel["id"]
        path, tag_platform = CHANNELS[channel_id]
        if channel["path"] != path or not channel["packages"]:
            raise ValueError(f"invalid or empty channel: {channel_id}")
        inputs = artifacts / channel_id
        found = child_names(inputs)
        if "packages" not in found or found - {"packages", "sources"}:
            raise ValueError(f"invalid artifact tree: {inputs}")
        packages = channel["packages"]
        ids = {package["id"] for package in packages}
        if len(ids) != len(packages) or len({p["name"] for p in packages}) != len(
            packages
        ):
            raise ValueError(f"duplicate package in {channel_id}")
        require_names(inputs / "packages", ids)
        source_ids = child_names(inputs / "sources") if "sources" in found else set()
        if source_ids - ids:
            raise ValueError(
                f"unexpected corresponding sources in {channel_id}: {source_ids - ids}"
            )
        for package in packages:
            package_id, name, version = (
                package[key] for key in ("id", "name", "version")
            )
            if not (
                NAME.fullmatch(package_id)
                and NAME.fullmatch(name)
                and VERSION.fullmatch(version)
            ):
                raise ValueError(
                    f"invalid pkg identity: {package_id} ({name}-{version})"
                )
            tag = f"pkg-{tag_platform}-amd64-{name}-{version}"
            if package["release_tag"] != tag:
                raise ValueError(
                    f"unexpected release tag for {channel_id}/{package_id}"
                )
            binary = inputs / "packages" / package_id
            filename = f"{name}-{version}.pkg"
            require_names(binary, {filename})
            asset = f"{name}.pkg"
            payloads = {
                asset: copy_file(binary / filename, site / path / "All" / tag / asset)
            }
            source_dir = inputs / "sources" / package_id
            source_names = (
                child_names(source_dir) if package_id in source_ids else set()
            )
            if len(source_names) > 999:
                raise ValueError(f"too many GitHub release assets for {tag}")
            if package.get("sources_required", False) and not source_names:
                raise ValueError(
                    f"missing corresponding sources for {channel_id}/{package_id}"
                )
            for source in sorted(source_names):
                if not ASSET.fullmatch(source):
                    raise ValueError(f"invalid source asset name: {source}")
                source_asset = f"source-{source}"
                payloads[source_asset] = copy_file(
                    source_dir / source, sources / tag / source_asset
                )
            input_digest = package["input_digest"]
            if not DIGEST.fullmatch(input_digest):
                raise ValueError(f"invalid input digest for {channel_id}/{package_id}")
            staged[tag] = PackageRelease(input_digest, payloads)
    return staged


def gh(*args):
    return subprocess.run(
        ("gh", *args),
        check=True,
        text=True,
        stdout=subprocess.PIPE,
        timeout=360,
        env=os.environ | {"GH_REPO": REPOSITORY},
    ).stdout


def api(*args):
    return json.loads(gh("api", *args))


def fetch(url, file, *, follow_redirects=False):
    # Only GitHub's package downloads need CDN redirects. Read the receipt
    # directly from the configured live Pages hostname.
    args = ["--location"] if follow_redirects else ["--max-filesize", "8388608"]
    return subprocess.run(
        (
            "curl",
            "--silent",
            "--show-error",
            "--proto",
            "=https",
            "--proto-redir",
            "=https",
            "--connect-timeout",
            "10",
            "--max-time",
            "180",
            "--output",
            str(file),
            "--write-out",
            "%{http_code}",
            *args,
            url,
        ),
        check=True,
        text=True,
        stdout=subprocess.PIPE,
        timeout=190,
    ).stdout


def read_receipt(directory, site_url, fingerprint, bootstrap):
    paths = [directory / name for name in RECEIPT_FILES]
    statuses = [fetch(f"{site_url}/{path.name}", path) for path in paths]
    if statuses == ["404"] * len(paths) and bootstrap:
        return {}
    if statuses != ["200"] * len(paths):
        raise ValueError(
            f"live pkg receipt HTTP statuses (document, signature, key): {statuses}"
        )
    receipt, signature, public_key = paths
    if Payload.from_file(public_key).digest != f"sha256:{fingerprint}":
        raise ValueError("live pkg receipt uses an unexpected signing key")
    subprocess.run(
        (
            "openssl",
            "dgst",
            "-sha256",
            "-verify",
            public_key,
            "-signature",
            signature,
            receipt,
        ),
        check=True,
        stdout=subprocess.PIPE,
        timeout=30,
    )
    decoded = json.loads(receipt.read_text(encoding="utf-8"))
    if decoded["version"] != 1 or not isinstance(decoded["releases"], dict):
        raise ValueError("invalid signed pkg receipt")
    return decoded["releases"]


def verify_release(release, tag, digests, *, complete):
    """Match existing draft or published bytes without overwriting an asset."""
    if release["tag_name"] != tag or release["prerelease"]:
        raise ValueError(f"not the expected full release: {tag}")
    found = set()
    for asset in release["assets"]:
        name = asset["name"]
        if name in found or name not in digests:
            raise ValueError(f"{tag} contains an unexpected asset: {name}")
        if asset["state"] != "uploaded" or asset["digest"] != digests[name]:
            raise ValueError(
                f"{tag}/{name} does not have the expected bytes; check the draft or bump the package revision"
            )
        if (
            not release["draft"]
            and asset["browser_download_url"] != f"{DOWNLOAD}/{tag}/{name}"
        ):
            raise ValueError(f"unexpected public asset URL for {tag}/{name}")
        found.add(name)
    missing = digests.keys() - found
    if missing and (complete or not release["draft"]):
        raise ValueError(f"{tag} is missing release assets: {sorted(missing)}")
    return missing


def recover_assets(release, tag, package, prior):
    """Reuse a signed, still-public asset when a cold rebuild differs."""
    known = prior["assets"]
    if release["draft"] or known.keys() != package.assets.keys():
        raise ValueError(f"{tag} differs from the signed receipt")
    verify_release(release, tag, known, complete=True)
    for name, payload in package.assets.items():
        if payload.digest == known[name]:
            continue
        status = fetch(f"{DOWNLOAD}/{tag}/{name}", payload.file, follow_redirects=True)
        if status != "200":
            raise ValueError(f"canonical pkg asset {tag}/{name} returned HTTP {status}")
        recovered = Payload.from_file(payload.file)
        if recovered.digest != known[name]:
            raise ValueError(
                f"canonical pkg asset {tag}/{name} differs from the signed receipt"
            )
        package.assets[name] = recovered


def publish(staged, commit, previous):
    endpoint = f"repos/{REPOSITORY}/releases"
    releases = {}
    # The published-by-tag endpoint omits drafts. Listing with write credentials
    # finds both states and lets us reconcile a previous interrupted upload.
    for page in api("--paginate", "--slurp", f"{endpoint}?per_page=100"):
        for release in page:
            tag = release["tag_name"]
            if tag in staged:
                if tag in releases:
                    raise ValueError(f"multiple releases use {tag}")
                releases[tag] = release
                package = staged[tag]
                prior = previous.get(tag)
                if prior is not None and prior["input_digest"] == package.input_digest:
                    recover_assets(release, tag, package, prior)
                missing = verify_release(
                    release, tag, package.receipt()["assets"], complete=False
                )
                if missing and release["target_commitish"] != commit:
                    raise ValueError(
                        f"incomplete draft for {tag} belongs to a different commit"
                    )

    drafts = {}
    for tag, package in sorted(staged.items()):
        release = releases.get(tag)
        digests = package.receipt()["assets"]
        if release is None:
            if tag in previous:
                raise ValueError(f"signed pkg release is missing: {tag}")
            release = api(
                "-X",
                "POST",
                endpoint,
                "-f",
                f"tag_name={tag}",
                "-f",
                f"target_commitish={commit}",
                "-f",
                f"name={tag}",
                "-f",
                "body=Payloads for the signed BSD pkg catalog.",
                "-F",
                "draft=true",
                "-f",
                "make_latest=false",
            )
            if not release["draft"] or release["target_commitish"] != commit:
                raise ValueError(f"GitHub did not create the expected draft: {tag}")
        if not release["draft"]:
            continue
        missing = verify_release(release, tag, digests, complete=False)
        if missing:
            gh(
                "release",
                "upload",
                tag,
                *(str(package.assets[name].file) for name in sorted(missing)),
            )
        release_endpoint = f"{endpoint}/{release['id']}"
        checked = api(release_endpoint)
        if not checked["draft"]:
            raise ValueError(f"release became public during staging: {tag}")
        verify_release(checked, tag, digests, complete=True)
        drafts[tag] = release_endpoint

    for tag, release_endpoint in drafts.items():
        release = api(
            "-X",
            "PATCH",
            release_endpoint,
            "-F",
            "draft=false",
            "-f",
            "make_latest=false",
        )
        if release["draft"]:
            raise ValueError(f"GitHub did not publish {tag}")
        verify_release(release, tag, staged[tag].receipt()["assets"], complete=True)


def write_pages_config(site):
    # Keep the redirect independent of any catalog generation. A client that
    # cached an old catalog can still fetch that package after an update.
    prefixes = ("/pkg/freebsd", "/pkg/opnsense/26.7")
    (site / "_redirects").write_text(
        "".join(
            f"{prefix}/:abi/All/:tag/:asset {DOWNLOAD}/:tag/:asset 302\n"
            for prefix in prefixes
        ),
        encoding="utf-8",
    )
    (site / "_headers").write_text(
        "".join(
            f"{path}\n  Cache-Control: no-cache\n"
            for path in (*[f"{prefix}/*" for prefix in prefixes], "/pkg-receipt.*")
        ),
        encoding="utf-8",
    )
    # Pages otherwise treats a site without 404.html as a single-page app.
    (site / "404.html").write_text(
        "<!doctype html><title>Not found</title>\n", encoding="utf-8"
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="stage a local catalog without GitHub writes",
    )
    parser.add_argument("plan", type=Path)
    parser.add_argument("artifacts", type=Path)
    parser.add_argument("site", type=Path)
    args = parser.parse_args()
    if args.site.exists() or args.site.is_symlink():
        raise ValueError(f"site staging path already exists: {args.site}")
    if not args.dry_run:
        if os.environ.get("GITHUB_REPOSITORY") != REPOSITORY:
            raise ValueError(f"production publication is restricted to {REPOSITORY}")
        if not os.environ.get("GH_TOKEN"):
            raise ValueError("production publication requires a GitHub token")
        site_url = os.environ.get("PKG_SITE_URL", "")
        fingerprint = os.environ.get("PKG_SIGNING_SHA256", "")
        if not re.fullmatch(r"https://[a-z0-9.-]+", site_url) or not DIGEST.fullmatch(
            fingerprint
        ):
            raise ValueError(
                "production publication requires the live HTTPS site and pinned public key SHA-256"
            )
        commit = os.environ.get("GITHUB_SHA", "")
        if not re.fullmatch(r"[a-f0-9]{40}", commit):
            raise ValueError("production publication requires the exact GitHub commit")
    plan = json.loads(args.plan.read_text(encoding="utf-8"))
    with tempfile.TemporaryDirectory(prefix="pkg-", dir=args.site.parent) as work:
        directory = Path(work)
        site = directory / "site"
        staged = stage_packages(plan, args.artifacts, site, directory / "sources")
        write_pages_config(site)
        if not args.dry_run:
            previous = read_receipt(
                directory,
                site_url,
                fingerprint,
                os.environ.get("PKG_BOOTSTRAP") == "true",
            )
            publish(staged, commit, previous)
        (site / RECEIPT_FILES[0]).write_text(
            json.dumps(
                {
                    "version": 1,
                    "releases": {
                        tag: release.receipt() for tag, release in staged.items()
                    },
                },
                indent=2,
                sort_keys=True,
            )
            + "\n",
            encoding="utf-8",
        )
        site.rename(args.site)


if __name__ == "__main__":
    try:
        main()
    except (
        KeyError,
        OSError,
        TypeError,
        ValueError,
        subprocess.SubprocessError,
    ) as error:
        sys.exit(f"pkg publication: {error}")
