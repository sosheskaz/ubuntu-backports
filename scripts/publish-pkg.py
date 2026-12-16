#!/usr/bin/env python3
"""Prepare the complete BSD catalog input and publish its versioned payloads."""

import argparse
import base64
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
RELEASES = f"repos/{REPOSITORY}/releases"
RECEIPT = "pkg-receipt.json"
RECEIPT_LIMIT = 1024**2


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

    def digests(self):
        return {name: payload.digest for name, payload in self.assets.items()}


@dataclass(frozen=True)
class PackagePlan:
    channel: str
    path: str
    id: str
    name: str
    version: str
    input_digest: str
    sources_required: bool

    @property
    def filename(self):
        return f"{self.name}-{self.version}.pkg"

    @property
    def asset_name(self):
        return f"{self.name}.pkg"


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


def read_plan(plan):
    channels = plan["channels"]
    if len(channels) != len(CHANNELS) or {c["id"] for c in channels} != CHANNELS.keys():
        raise ValueError("expected one plan for each BSD channel")
    packages = {}
    for channel in channels:
        channel_id = channel["id"]
        path, tag_platform = CHANNELS[channel_id]
        if channel["path"] != path or not channel["packages"]:
            raise ValueError(f"invalid or empty channel: {channel_id}")
        ids = set()
        names = set()
        for package in channel["packages"]:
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
            if tag in packages or package_id in ids or name in names:
                raise ValueError(f"duplicate package in {channel_id}: {package_id}")
            ids.add(package_id)
            names.add(name)
            input_digest = package["input_digest"]
            if not DIGEST.fullmatch(input_digest):
                raise ValueError(f"invalid input digest for {channel_id}/{package_id}")
            sources_required = package.get("sources_required", False)
            if not isinstance(sources_required, bool):
                raise TypeError(
                    f"invalid source requirement for {channel_id}/{package_id}"
                )
            packages[tag] = PackagePlan(
                channel_id,
                path,
                package_id,
                name,
                version,
                input_digest,
                sources_required,
            )
    return packages


def stage_packages(plan, artifacts, site, sources):
    """Validate the full artifact set before creating any public release."""
    require_names(artifacts, CHANNELS.keys())
    for channel in CHANNELS:
        inputs = artifacts / channel
        found = child_names(inputs)
        if "packages" not in found or found - {"packages", "sources"}:
            raise ValueError(f"invalid artifact tree: {inputs}")
        ids = {package.id for package in plan.values() if package.channel == channel}
        require_names(inputs / "packages", ids)
        if "sources" in found and (unexpected := child_names(inputs / "sources") - ids):
            raise ValueError(
                f"unexpected corresponding sources in {channel}: {sorted(unexpected)}"
            )

    staged = {}
    for tag, package in plan.items():
        inputs = artifacts / package.channel
        binary = inputs / "packages" / package.id
        require_names(binary, {package.filename})
        payloads = {
            package.asset_name: copy_file(
                binary / package.filename,
                site / package.path / "All" / tag / package.asset_name,
            )
        }
        source_dir = inputs / "sources" / package.id
        source_names = (
            child_names(source_dir)
            if source_dir.exists() or source_dir.is_symlink()
            else set()
        )
        if len(source_names) > 998:
            raise ValueError(f"too many GitHub release assets for {tag}")
        if package.sources_required and not source_names:
            raise ValueError(
                f"missing corresponding sources for {package.channel}/{package.id}"
            )
        for source in sorted(source_names):
            if not ASSET.fullmatch(source):
                raise ValueError(f"invalid source asset name: {source}")
            source_asset = f"source-{source}"
            payloads[source_asset] = copy_file(
                source_dir / source, sources / tag / source_asset
            )
        staged[tag] = PackageRelease(package.input_digest, payloads)
    return staged


def gh(*args, stdout=subprocess.PIPE):
    return subprocess.run(
        ("gh", *args),
        check=True,
        stdout=stdout,
        timeout=360,
        env=os.environ | {"GH_REPO": REPOSITORY},
    ).stdout


def api(*args):
    return json.loads(gh("api", *args))


def fetch(url, file, *, limit):
    return subprocess.run(
        (
            "curl",
            "--silent",
            "--show-error",
            "--location",
            "--proto",
            "=https",
            "--proto-redir",
            "=https",
            "--connect-timeout",
            "10",
            "--max-time",
            "360",
            "--max-filesize",
            str(limit),
            "--output",
            str(file),
            "--write-out",
            "%{http_code}",
            url,
        ),
        check=True,
        text=True,
        stdout=subprocess.PIPE,
        timeout=365,
    ).stdout


def canonical(receipt):
    return json.dumps(receipt, sort_keys=True, separators=(",", ":")).encode()


def openssl(*args, data=None):
    return subprocess.run(
        ("openssl", *args),
        input=data,
        check=True,
        capture_output=True,
        timeout=30,
    ).stdout


@dataclass(frozen=True)
class SigningKey:
    file: Path
    public: bytes

    @classmethod
    def load(cls, fingerprint):
        file = Path(os.environ["PKG_SIGNING_KEY_FILE"])
        if (
            file.is_symlink()
            or not file.is_file()
            or file.stat().st_mode & 0o077
            or file.resolve().is_relative_to(Path.cwd().resolve())
        ):
            raise ValueError(
                "pkg signing key must be a protected file outside the workspace"
            )
        public = openssl("rsa", "-in", file, "-pubout", "-passin", "pass:")
        if hashlib.sha256(public).hexdigest() != fingerprint:
            raise ValueError("pkg signing key does not match the pinned public key")
        return cls(file, public)

    def write_receipt(self, file, tag, package, commit):
        receipt = {
            "version": 1,
            "repository": REPOSITORY,
            "tag": tag,
            "commit": commit,
            "input_digest": package.input_digest,
            "assets": package.digests(),
        }
        signature = openssl(
            "dgst",
            "-sha256",
            "-sign",
            self.file,
            "-passin",
            "pass:",
            data=canonical(receipt),
        )
        file.parent.mkdir(parents=True, exist_ok=True)
        envelope = canonical(
            {
                "receipt": receipt,
                "public_key": self.public.decode("ascii"),
                "signature": base64.b64encode(signature).decode("ascii"),
            }
        )
        if len(envelope) >= RECEIPT_LIMIT:
            raise ValueError(f"signed receipt for {tag} is too large")
        file.write_bytes(envelope)
        return Payload.from_file(file)


def release_error(release, tag, reason):
    kind = "draft" if release["draft"] else "release"
    label = f"{kind} {tag} (release ID {release['id']})"
    if release["draft"]:
        reason += (
            "; inspect this draft. Resume a clean partial upload with the "
            "original build artifacts, or resolve the invalid draft asset manually"
        )
    return ValueError(f"{label}: {reason}")


def release_assets(release, tag):
    if release["tag_name"] != tag or release["prerelease"]:
        raise release_error(release, tag, "not the expected full release")
    assets = {}
    for asset in release["assets"]:
        name = asset["name"]
        if name in assets:
            raise release_error(release, tag, f"contains duplicate asset {name}")
        if asset["state"] != "uploaded":
            raise release_error(
                release, tag, f"has an incomplete upload of {name} ({asset['state']})"
            )
        if not re.fullmatch(r"sha256:[a-f0-9]{64}", asset.get("digest") or ""):
            raise release_error(
                release, tag, f"{name} has no valid GitHub asset digest"
            )
        if (
            not release["draft"]
            and asset["browser_download_url"] != f"{DOWNLOAD}/{tag}/{name}"
        ):
            raise release_error(release, tag, f"unexpected public asset URL for {name}")
        assets[name] = asset
    return assets


def verify_assets(release, tag, assets, expected, *, complete):
    for name, asset in assets.items():
        if name not in expected:
            raise release_error(release, tag, f"unexpected asset {name}")
        if asset["digest"] != expected[name]:
            raise release_error(release, tag, f"{name} does not match the signed bytes")
    missing = expected.keys() - assets.keys()
    if missing and (complete or not release["draft"]):
        raise release_error(release, tag, f"missing signed assets: {sorted(missing)}")
    return missing


def download_asset(release, tag, asset, destination):
    name = asset["name"]
    limit = RECEIPT_LIMIT if name == RECEIPT else 2 * 1024**3
    if release["draft"]:
        asset_id = asset["id"]
        if type(asset_id) is not int or asset_id <= 0:
            raise release_error(release, tag, f"invalid GitHub asset ID for {name}")
        if not (0 < asset["size"] < limit):
            raise release_error(release, tag, f"invalid size for {name}")
        with destination.open("wb") as stream:
            gh(
                "api",
                "-H",
                "Accept: application/octet-stream",
                f"{RELEASES}/assets/{asset_id}",
                stdout=stream,
            )
    else:
        status = fetch(f"{DOWNLOAD}/{tag}/{name}", destination, limit=limit)
        if status != "200":
            raise release_error(release, tag, f"{name} returned HTTP {status}")
    content = Payload.from_file(destination)
    if destination.stat().st_size >= limit or content.digest != asset["digest"]:
        raise release_error(
            release, tag, f"downloaded {name} failed digest or size verification"
        )
    return content


def signed_digests(release, tag, asset, plan, fingerprint, work):
    with tempfile.TemporaryDirectory(dir=work) as directory:
        scratch = Path(directory)
        envelope_asset = download_asset(release, tag, asset, scratch / RECEIPT)
        try:
            envelope = json.loads(envelope_asset.file.read_bytes())
            public = envelope["public_key"].encode("ascii")
            if hashlib.sha256(public).hexdigest() != fingerprint:
                raise ValueError("unexpected signing key")
            (scratch / "public.pem").write_bytes(public)
            (scratch / "receipt.sig").write_bytes(
                base64.b64decode(envelope["signature"], validate=True)
            )
            receipt = envelope["receipt"]
            openssl(
                "dgst",
                "-sha256",
                "-verify",
                scratch / "public.pem",
                "-signature",
                scratch / "receipt.sig",
                data=canonical(receipt),
            )
            if (
                receipt["version"] != 1
                or receipt["repository"] != REPOSITORY
                or receipt["tag"] != tag
                or not re.fullmatch(r"[a-f0-9]{40}", receipt["commit"])
                or receipt["commit"] != release["target_commitish"]
            ):
                raise ValueError(
                    "wrong receipt schema, repository, tag, or build commit"
                )
            digests = receipt["assets"]
            if (
                plan.asset_name not in digests
                or (plan.sources_required and len(digests) < 2)
                or not all(
                    (
                        name == plan.asset_name
                        or (name.startswith("source-") and ASSET.fullmatch(name[7:]))
                    )
                    and re.fullmatch(r"sha256:[a-f0-9]{64}", digest)
                    for name, digest in digests.items()
                )
            ):
                raise ValueError("invalid signed package or source assets")
        except subprocess.CalledProcessError as error:
            raise release_error(
                release, tag, "receipt signature verification failed"
            ) from error
        except (KeyError, TypeError, ValueError, AttributeError) as error:
            raise release_error(
                release, tag, f"invalid signed receipt: {error}"
            ) from error
        if receipt["input_digest"] != plan.input_digest:
            raise release_error(
                release, tag, "build inputs changed; bump the BSD packaging revision"
            )
        return digests | {RECEIPT: envelope_asset.digest}


def find_releases(tags, *, include_drafts):
    """The published-by-tag endpoint omits drafts, which the publisher must resume."""
    releases = {}
    for page in api("--paginate", "--slurp", f"{RELEASES}?per_page=100"):
        for release in page:
            tag = release["tag_name"]
            if tag not in tags or (release["draft"] and not include_drafts):
                continue
            if tag in releases:
                raise ValueError(f"multiple releases use {tag}")
            releases[tag] = release
    return releases


def reject_orphan_tags(tags, releases):
    missing = {tag for tag in tags if tag not in releases or releases[tag]["draft"]}
    if not missing:
        return
    prefix = "refs/tags/"
    for page in api(
        "--paginate",
        "--slurp",
        f"repos/{REPOSITORY}/git/matching-refs/tags/pkg-?per_page=100",
    ):
        for ref in page:
            tag = ref["ref"].removeprefix(prefix)
            if tag in missing:
                raise ValueError(
                    f"Git tag {tag} exists without a published release; "
                    "inspect the orphan tag or use a new BSD packaging revision"
                )


def check_plan(plan, fingerprint, work):
    releases = find_releases(plan, include_drafts=False)
    reject_orphan_tags(plan, releases)
    for tag, release in releases.items():
        assets = release_assets(release, tag)
        if RECEIPT not in assets:
            raise release_error(release, tag, "missing signed receipt")
        expected = signed_digests(
            release, tag, assets[RECEIPT], plan[tag], fingerprint, work
        )
        verify_assets(release, tag, assets, expected, complete=True)


def create_draft(tag, commit):
    release = api(
        "-X",
        "POST",
        RELEASES,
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
    if release_assets(release, tag):
        raise release_error(release, tag, "new draft already contains assets")
    return release


def reconcile(release, tag, package, plan, fingerprint, work):
    assets = release_assets(release, tag)
    if not assets and release["draft"]:
        return None
    if RECEIPT not in assets:
        raise release_error(release, tag, "missing signed receipt")
    expected = signed_digests(release, tag, assets[RECEIPT], plan, fingerprint, work)
    if expected.keys() - {RECEIPT} != package.assets.keys():
        raise release_error(
            release, tag, "staged asset names differ from the signed receipt"
        )
    missing = verify_assets(release, tag, assets, expected, complete=False)
    for name, payload in package.assets.items():
        if payload.digest == expected[name]:
            continue
        if name in missing:
            raise release_error(
                release,
                tag,
                f"the rebuilt {name} differs from the missing signed asset",
            )
        # Replace staging bytes, rather than canonical GitHub assets.
        package.assets[name] = download_asset(release, tag, assets[name], payload.file)
    return expected, missing


def publish(staged, plan, commit, signer, fingerprint, work):
    releases = find_releases(staged, include_drafts=True)
    reject_orphan_tags(staged, releases)
    existing = {
        tag: reconcile(release, tag, staged[tag], plan[tag], fingerprint, work)
        for tag, release in releases.items()
    }
    drafts = {}
    for tag, package in sorted(staged.items()):
        release = releases.get(tag)
        if release is None:
            release = create_draft(tag, commit)
        if not release["draft"]:
            continue
        endpoint = f"{RELEASES}/{release['id']}"
        if (recovered := existing.get(tag)) is None:
            if release["target_commitish"] != commit:
                release = api(
                    "-X", "PATCH", endpoint, "-f", f"target_commitish={commit}"
                )
                if (
                    not release["draft"]
                    or release["target_commitish"] != commit
                    or release_assets(release, tag)
                ):
                    raise release_error(
                        release, tag, "could not retarget the empty draft"
                    )
            sidecar = signer.write_receipt(
                work / "receipts" / tag / RECEIPT, tag, package, commit
            )
            expected = package.digests() | {RECEIPT: sidecar.digest}
            # The receipt is the durable commit point for exactly these bytes.
            gh("release", "upload", tag, str(sidecar.file))
            release = api(endpoint)
            if not release["draft"]:
                raise release_error(release, tag, "became public during receipt upload")
            missing = verify_assets(
                release, tag, release_assets(release, tag), expected, complete=False
            )
            if RECEIPT in missing:
                raise release_error(release, tag, "receipt upload was not confirmed")
        else:
            expected, missing = recovered
        if missing:
            gh(
                "release",
                "upload",
                tag,
                *(str(package.assets[name].file) for name in sorted(missing)),
            )
        checked = api(endpoint)
        if not checked["draft"]:
            raise release_error(checked, tag, "became public during staging")
        verify_assets(
            checked, tag, release_assets(checked, tag), expected, complete=True
        )
        drafts[tag] = endpoint, expected

    for tag, (endpoint, expected) in drafts.items():
        release = api(
            "-X", "PATCH", endpoint, "-F", "draft=false", "-f", "make_latest=false"
        )
        if release["draft"]:
            raise release_error(release, tag, "GitHub did not publish the draft")
        verify_assets(
            release, tag, release_assets(release, tag), expected, complete=True
        )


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
            for path in (f"{prefix}/*" for prefix in prefixes)
        ),
        encoding="utf-8",
    )
    # Pages otherwise treats a site without 404.html as a single-page app.
    (site / "404.html").write_text(
        "<!doctype html><title>Not found</title>\n", encoding="utf-8"
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--dry-run", action="store_true", help="stage a local catalog")
    mode.add_argument(
        "--check-plan",
        action="store_true",
        help="verify that already published releases match the planned inputs",
    )
    parser.add_argument("plan", type=Path)
    parser.add_argument("artifacts", type=Path, nargs="?")
    parser.add_argument("site", type=Path, nargs="?")
    args = parser.parse_args()
    plan = read_plan(json.loads(args.plan.read_bytes()))
    if not args.dry_run:
        fingerprint = os.environ.get("PKG_SIGNING_SHA256", "")
        if not os.environ.get("GH_TOKEN") or not DIGEST.fullmatch(fingerprint):
            raise ValueError(
                "pkg publication requires a GitHub token and pinned public key SHA-256"
            )
    if args.check_plan:
        if args.artifacts or args.site:
            parser.error("--check-plan takes only the plan path")
        with tempfile.TemporaryDirectory(prefix="pkg-check-") as directory:
            check_plan(plan, fingerprint, directory)
        return
    if args.artifacts is None or args.site is None:
        parser.error("artifacts and site paths are required to stage a catalog")
    if args.site.exists() or args.site.is_symlink():
        raise ValueError(f"site staging path already exists: {args.site}")
    if not args.dry_run:
        if os.environ.get("GITHUB_REPOSITORY") != REPOSITORY:
            raise ValueError(f"production publication is restricted to {REPOSITORY}")
        commit = os.environ.get("GITHUB_SHA", "")
        if not re.fullmatch(r"[a-f0-9]{40}", commit):
            raise ValueError("production publication requires the exact GitHub commit")
        signer = SigningKey.load(fingerprint)
    with tempfile.TemporaryDirectory(prefix="pkg-", dir=args.site.parent) as directory:
        work = Path(directory)
        site = work / "site"
        staged = stage_packages(plan, args.artifacts, site, work / "sources")
        write_pages_config(site)
        if not args.dry_run:
            publish(staged, plan, commit, signer, fingerprint, work)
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
