#!/usr/bin/env bash
# Exercise the publisher's asset handoff without writing to GitHub or Pages.
set -euo pipefail
cd "$(dirname "$0")/.."
uv run --locked python - <<'PY'
import json
import runpy
import tempfile
from pathlib import Path
from unittest.mock import patch

publisher = runpy.run_path("scripts/publish-trixie.py")
release_files = publisher["release_files"]
write_redirects = publisher["write_redirects"]
sha256 = publisher["sha256"]

with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    output = work / "site"
    pool = output / "apt/pool/main/h/htop"
    pool.mkdir(parents=True)
    old = pool / "htop_3.4_amd64.deb"
    old.write_bytes(b"published payload")
    prior_url = "https://github.com/example/archive/releases/download/trixie-1-1/old"
    previous = {
        "pool/main/h/htop/" + old.name: {"url": prior_url, "sha256": sha256(old)},
    }
    new = pool / "htop_3.5~bpo13+0_amd64.deb"
    new.write_bytes(b"new payload")
    digest = sha256(new)
    new_url = "https://github.com/example/archive/releases/download/trixie-2-1/" + digest
    removed = {"pool/main/h/htop/older.deb": {"url": prior_url}}
    calls = []

    def release_api(*args, **kwargs):
        calls.append(args[2])
        if args[2] == "upload":
            assert len(args[4:]) == 1, args
            assert Path(args[4]).name == digest, args
        if args[2] == "view":
            return json.dumps(
                {"assets": [{"name": digest, "digest": "sha256:" + digest, "url": new_url}]}
            )

    with patch.dict(release_files.__globals__, run=release_api):
        files = release_files(output, previous, work, "trixie-2-1", "sha")
    assert calls == ["create", "upload", "edit", "view"]
    assert len(files) == 2
    assert files["pool/main/h/htop/" + old.name] == next(iter(previous.values()))
    assert files["pool/main/h/htop/" + new.name]["url"] == new_url
    write_redirects(output, files, removed)
    redirects = (output / "_redirects").read_text()
    assert f"/apt/pool/main/h/htop/{old.name} {prior_url} 302" in redirects
    assert f"/apt/pool/main/h/htop/{new.name} {new_url} 302" in redirects
    assert f"/apt/pool/main/h/htop/older.deb {prior_url} 302" in redirects

    pool.mkdir(parents=True)
    old.write_bytes(b"changed payload")
    next_run = work / "next-run"
    next_run.mkdir()
    try:
        with patch.dict(release_files.__globals__, run=release_api):
            release_files(output, previous, next_run, "trixie-3-1", "sha")
    except ValueError as error:
        assert "would replace published bytes" in str(error), str(error)
    else:
        raise AssertionError("a different file must not replace already-published bytes")
    assert calls == ["create", "upload", "edit", "view"]

print("ok   reuse, upload, and retain immutable Trixie release assets")
PY
