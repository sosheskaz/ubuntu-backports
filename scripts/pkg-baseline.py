#!/usr/bin/env python3
"""Fetch a verified main-branch baseline for an independent Go CLI update."""

import hashlib
import json
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from zipfile import BadZipFile, ZipFile

REPO = "sosheskaz/ubuntu-backports"
WORKFLOW = ".github/workflows/pkg-baseline.yml"
LEAVES = {"swys", "healthchecksio-cli"}
LEAF_FILES = {f"packages/{package}.env" for package in LEAVES}
TOKEN = re.compile(r"[a-zA-Z0-9][a-zA-Z0-9._,-]*")
SHA = re.compile(r"[0-9a-f]{40}")
DIGEST = re.compile(r"sha256:[0-9a-f]{64}")
BASELINE_UNAVAILABLE = (
    AttributeError,
    BadZipFile,
    KeyError,
    OSError,
    StopIteration,
    subprocess.SubprocessError,
    TypeError,
    ValueError,
)


def github(path, *, timeout=15, **kwargs):
    return subprocess.run(
        ["gh", "api", path],
        check=True,
        timeout=timeout,
        stderr=subprocess.DEVNULL,
        **kwargs,
    )


def api(path):
    return json.loads(
        github(f"repos/{REPO}/actions/{path}", stdout=subprocess.PIPE).stdout
    )


def changed_leaves(run, base):
    sha = run["head_sha"]
    if (
        run["head_branch"] != "main"
        or run["path"] != WORKFLOW
        or run["event"] not in {"push", "workflow_dispatch"}
        or run["status"] != "completed"
        or run["conclusion"] != "success"
        or run["repository"]["full_name"] != REPO
        or run["head_repository"]["full_name"] != REPO
        or not SHA.fullmatch(sha)
    ):
        return set()
    if subprocess.run(
        ["git", "merge-base", "--is-ancestor", sha, base],
        stderr=subprocess.DEVNULL,
        check=False,
    ).returncode:
        return set()
    paths = set(
        subprocess.check_output(
            [
                "git",
                "diff",
                "--name-only",
                "--no-renames",
                "-z",
                sha,
                "HEAD",
                "--",
                "packaging/pkg",
                "scripts/build-pkg.sh",
                "scripts/plan-pkg.sh",
                "scripts/lib/common.sh",
                ":(glob)scripts/lib/pkg-build*.sh",
                ".github/workflows/pkg-baseline.yml",
                ".github/workflows/pkg-validate.yml",
                ":(glob)packages/*.env",
            ]
        )
        .decode()
        .rstrip("\0")
        .split("\0")
    )
    if paths <= LEAF_FILES:
        return {Path(path).stem for path in paths}
    return set()


def channel_plan(plan, channel):
    return next(row for row in plan["channels"] if row["id"] == channel)


def select_files(old, current, leaves):
    """Return the full binary and source roster for unchanged entries."""
    if old["path"] != current["path"]:
        raise ValueError("channel path changed")
    previous = {row["id"]: row for row in old["packages"]}
    packages = {row["id"]: row for row in current["packages"]}
    if len(previous) != len(old["packages"]) or len(packages) != len(
        current["packages"]
    ):
        raise ValueError("duplicate package in baseline or current plan")
    if previous.keys() != packages.keys() or not leaves or not leaves < packages.keys():
        raise ValueError("package roster changed")
    paths = []
    for package_id, row in packages.items():
        reference = previous[package_id]
        name, version = row["name"], row["version"]
        if not all(TOKEN.fullmatch(part) for part in (package_id, name, version)):
            raise ValueError("invalid package identity")
        if package_id in leaves:
            if (
                row["source"] != "go-release"
                or reference["source"] != "go-release"
                or row["origin"] != f"sysutils/{package_id}"
                or reference["origin"] != row["origin"]
                or row["name"] != package_id
                or reference["name"] != package_id
                or row["sources_required"]
                or reference["sources_required"]
                or row["upstream"] == reference["upstream"]
            ):
                raise ValueError("change is not a Go CLI version update")
            continue
        if row != reference:
            raise ValueError("unchanged package inputs differ")
        paths.append(f"packages/{package_id}/{name}-{version}.pkg")
        if row["sources_required"]:
            paths.append(f"sources/{package_id}/{name}-{version}-source.tar.gz")
    return paths


def extract(archive, output, plan, channel, leaves):
    with ZipFile(archive) as bundle:
        names = bundle.namelist()
        if len(set(names)) != len(names):
            raise ValueError("duplicate baseline entries")
        if not leaves <= set(bundle.read("baseline-leaves").decode().splitlines()):
            raise ValueError("the baseline graph includes consumers of a changed CLI")
        old = channel_plan(json.loads(bundle.read("baseline-plan.json")), channel)
        paths = select_files(old, channel_plan(plan, channel), leaves)
        with tempfile.TemporaryDirectory(dir=output.parent) as temporary:
            staging = Path(temporary) / "baseline"
            staging.mkdir()
            for name in ["baseline-env", *paths]:
                if not bundle.getinfo(name).file_size:
                    raise ValueError("empty baseline entry")
                target = staging / name
                target.parent.mkdir(parents=True, exist_ok=True)
                with bundle.open(name) as source, target.open("wb") as destination:
                    shutil.copyfileobj(source, destination)
            (staging / "rebuild").write_text(
                "".join(f"{name}\n" for name in sorted(leaves))
            )
            staging.rename(output)


def download(run, channel, archive):
    artifacts = api(f"runs/{int(run['id'])}/artifacts?name=pkg-build-{channel}")[
        "artifacts"
    ]
    eligible = [
        artifact
        for artifact in artifacts
        if artifact["name"] == f"pkg-build-{channel}"
        and not artifact["expired"]
        and DIGEST.fullmatch(artifact.get("digest") or "")
    ]
    if len(eligible) != 1:
        raise ValueError("no unique live artifact with a GitHub digest")
    artifact = eligible[0]
    with archive.open("wb") as destination:
        github(
            f"repos/{REPO}/actions/artifacts/{int(artifact['id'])}/zip",
            stdout=destination,
            timeout=75,
        )
    with archive.open("rb") as source:
        digest = hashlib.file_digest(source, "sha256").hexdigest()
    if artifact["digest"] != f"sha256:{digest}":
        raise ValueError("downloaded artifact digest mismatch")
    confirmed = api(f"runs/{int(run['id'])}")
    if (
        confirmed["run_attempt"] != run["run_attempt"]
        or confirmed["head_sha"] != run["head_sha"]
        or confirmed["status"] != "completed"
        or confirmed["conclusion"] != "success"
    ):
        raise ValueError("baseline run changed during download")


def main(channel, plan_path, output, base):
    if channel not in {"freebsd", "opnsense"} or not SHA.fullmatch(base):
        raise ValueError("invalid channel or pull request base")
    plan = json.loads(Path(plan_path).read_bytes())
    output = Path(output)
    runs = api("workflows/pkg-baseline.yml/runs?branch=main&status=success&per_page=5")
    for run in runs["workflow_runs"]:
        leaves = changed_leaves(run, base)
        if not leaves:
            continue
        try:
            with tempfile.TemporaryDirectory() as temporary:
                archive = Path(temporary) / "baseline.zip"
                download(run, channel, archive)
                extract(archive, output, plan, channel, leaves)
        except BASELINE_UNAVAILABLE:
            # A slow or unusable artifact must not delay a full native build.
            break
        print(f"Fetched {channel} baseline from successful main run {int(run['id'])}.")
        return
    print(f"No matching {channel} baseline. Building the full channel.")


if __name__ == "__main__":
    try:
        main(*sys.argv[1:])
    except BASELINE_UNAVAILABLE:
        print("Could not retrieve a verified baseline. Building the full channel.")
