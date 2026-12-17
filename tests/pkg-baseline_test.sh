#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

uv run --locked python3 - <<'PY'
import ast
import hashlib
import json
import runpy
import tempfile
from pathlib import Path
from unittest.mock import patch
from zipfile import ZipFile

helper = Path("scripts/pkg-baseline.py")
# The lookup runs on the Ubuntu 24.04 runner's Python, without uv.
ast.parse(helper.read_text(), filename=str(helper), feature_version=(3, 12))
module = runpy.run_path(str(helper))
extract = module["extract"]
download = module["download"]
changed_leaves = module["changed_leaves"]

leaf = {
    "id": "swys",
    "name": "swys",
    "origin": "sysutils/swys",
    "upstream": "0.5.1",
    "version": "0.5.1",
    "source": "go-release",
    "sources_required": False,
}
rust = {"id": "fd", "name": "fd-find", "version": "10.3.0", "sources_required": True}
channel = {"id": "opnsense", "path": "pkg/opnsense/26.7/FreeBSD:15:amd64"}
previous = {"channels": [dict(channel, packages=[leaf, rust])]}
bump = dict(leaf, upstream="0.5.2", version="0.5.2")
plan = {"channels": [dict(channel, packages=[bump, rust])]}

repo = {"full_name": module["REPO"]}
run = dict(
    id=1, path=module["WORKFLOW"], head_branch="main", head_sha="a" * 40,
    event="push", status="completed", conclusion="success", run_attempt=1,
    repository=repo, head_repository=repo,
)
with (
    patch("subprocess.run", return_value=type("GitResult", (), {"returncode": 0})()),
    patch("subprocess.check_output", return_value=b"packages/swys.env\0"),
):
    assert changed_leaves(run, "b" * 40) == {"swys"}
    assert not changed_leaves(dict(run, event="pull_request"), "b" * 40)
    assert not changed_leaves(dict(run, head_repository={"full_name": "other/ubuntu-backports"}), "b" * 40)

with tempfile.TemporaryDirectory() as temporary:
    root = Path(temporary)
    archive = root / "test.zip"
    binary = "packages/fd/fd-find-10.3.0.pkg"
    sources = "sources/fd/fd-find-10.3.0-source.tar.gz"
    with ZipFile(archive, "w") as bundle:
        bundle.writestr("baseline-plan.json", json.dumps(previous))
        bundle.writestr("baseline-env", "matched native environment\n")
        bundle.writestr("baseline-leaves", "swys\n")
        bundle.writestr("packages/swys/swys-0.5.1.pkg", b"old CLI")
        bundle.writestr(binary, b"binary")
        bundle.writestr(sources, b"corresponding source")

    candidate = root / "baseline"
    extract(archive, candidate, plan, "opnsense", {"swys"})
    assert (candidate / binary).read_bytes() == b"binary"
    assert (candidate / sources).read_bytes() == b"corresponding source"
    assert (candidate / "rebuild").read_text() == "swys\n"
    assert not (candidate / "packages/swys").exists()

    wrong_plan = {"channels": [dict(channel, packages=[bump, dict(rust, version="10.4.0")])]}
    rejected = root / "rejected"
    try:
        extract(archive, rejected, wrong_plan, "opnsense", {"swys"})
    except ValueError:
        assert not rejected.exists()
    else:
        raise AssertionError("reuse accepted changed native package inputs")

    archive_bytes = archive.read_bytes()
    artifact = dict(
        id=2, name="pkg-build-opnsense", expired=False,
        digest=f"sha256:{hashlib.sha256(archive_bytes).hexdigest()}",
    )
    namespace = download.__globals__
    with patch.dict(
        namespace,
        api=lambda path: run if path == "runs/1" else {"artifacts": [artifact]},
        github=lambda path, stdout, timeout: stdout.write(archive_bytes),
    ):
        download(run, "opnsense", root / "downloaded.zip")
        artifact["digest"] = f"sha256:{'0' * 64}"
        try:
            download(run, "opnsense", rejected)
        except ValueError as error:
            assert "digest mismatch" in str(error)
        else:
            raise AssertionError("reuse accepted different artifact bytes")
PY
