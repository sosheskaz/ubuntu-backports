#!/usr/bin/env bash
# Exercise the publisher's asset handoff without writing to GitHub or Pages.
set -euo pipefail
cd "$(dirname "$0")/.."
uv run --locked python - <<'PY'
import json
import os
import runpy
import subprocess
import tempfile
from pathlib import Path
from unittest.mock import patch

publisher = runpy.run_path("scripts/publish-trixie.py")
release_files = publisher["release_files"]
write_redirects = publisher["write_redirects"]
read_state = publisher["read_state"]
recover_previous_indexes = publisher["recover_previous_indexes"]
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

    # Withdraw the package, then publish a new snapshot after its redirect expires.
    retired_run = work / "retired-run"
    retired_run.mkdir()
    retired = release_files(output, previous | files, retired_run, "trixie-3-1", "sha")
    assert retired == {}
    write_redirects(output, retired, files)
    assert f"/apt/pool/main/h/htop/{old.name} {prior_url} 302" in (
        output / "_redirects"
    ).read_text()
    write_redirects(output, {}, retired)
    assert (output / "_redirects").read_text() == ""

    # APT requests "~" and "+" as lowercase escapes, and Pages matches
    # redirect sources literally, so both spellings must route to the asset.
    backport = "pool/main/h/htop/htop_3.5.3-1~bpo13+0.sosheskaz1_amd64.deb"
    write_redirects(output, {backport: {"url": new_url}}, {})
    assert (output / "_redirects").read_text().splitlines() == [
        f"/apt/{backport} {new_url} 302",
        f"/apt/pool/main/h/htop/htop_3.5.3-1%7ebpo13%2b0.sosheskaz1_amd64.deb {new_url} 302",
    ]
    try:
        write_redirects(output, {f"pool/main/x/x/x{n}~1.deb": {"url": new_url} for n in range(1001)}, {})
    except ValueError as error:
        assert "2000 static redirects" in str(error), str(error)
    else:
        raise AssertionError("the redirect limit must count each encoded rule")

    def saved_catalog(catalog):
        state_dir = work / "state"
        state_dir.mkdir(exist_ok=True)
        release = state_dir / "InRelease"
        release.write_bytes(b"signed release")
        decoded = state_dir / "catalog.json"
        decoded.write_text(json.dumps(catalog | {"release_sha256": sha256(release)}))
        # Simulate retrieving and verifying the signed catalog without network or keys.
        with patch.dict(
            read_state.__globals__, fetch=lambda *args, **kwargs: True, run=lambda *args: None
        ):
            return read_state(state_dir, "https://example.invalid/apt", "signer", False)

    assert saved_catalog({"files": files})["pool_history"] == files

    # A never-deployed Pages project answers with an error, not 404. Only the
    # bootstrap run with the Pages API's empty verdict may skip the live read.
    fresh = {"packages": {}, "files": {}, "pool_history": {}, "by_hash": {}}

    def unreachable(*args, **kwargs):
        raise ValueError("https://example.invalid/apt/catalog.asc: HTTP 522")

    # Mutable state must bypass Cloudflare's edge cache, which can keep
    # serving a replaced catalog or InRelease after a new deployment.
    requested = []

    def missing(url, *args, **kwargs):
        requested.append(url)
        return False

    with patch.dict(read_state.__globals__, fetch=missing):
        assert read_state(work, "https://example.invalid/apt", "signer", True) == fresh
    assert [url.split("?publish=")[0] for url in requested] == [
        "https://example.invalid/apt/catalog.asc",
        "https://example.invalid/apt/dists/sosheskaz-trixie/InRelease",
    ], requested
    assert all("?publish=" in url for url in requested), requested

    with patch.dict(read_state.__globals__, fetch=unreachable):
        assert read_state(work, "https://example.invalid/apt", "signer", True, True) == fresh
        for bootstrap, pages_empty in ((True, False), (False, True)):
            try:
                read_state(work, "https://example.invalid/apt", "signer", bootstrap, pages_empty)
            except ValueError as error:
                assert "HTTP 522" in str(error), str(error)
            else:
                raise AssertionError("an unreachable archive must not be treated as empty")

    state = saved_catalog({"files": retired, "pool_history": previous | files})
    assert not state["files"]

    pool.mkdir(parents=True)
    old.write_bytes(b"published payload")
    same_run = work / "same-run"
    same_run.mkdir()
    with patch.dict(release_files.__globals__, run=release_api):
        reused = release_files(output, state["pool_history"], same_run, "trixie-4-1", "sha")
    assert reused == previous

    # A different payload cannot reclaim the same path, even generations later.
    pool.mkdir(parents=True)
    old.write_bytes(b"changed payload")
    next_run = work / "next-run"
    next_run.mkdir()
    try:
        with patch.dict(release_files.__globals__, run=release_api):
            release_files(output, state["pool_history"], next_run, "trixie-5-1", "sha")
    except ValueError as error:
        assert "would replace published bytes" in str(error), str(error)
    else:
        raise AssertionError("a different file must not replace already-published bytes")
    assert calls == ["create", "upload", "edit", "view"]

    index = work / "previous-index"
    index.write_bytes(b"cached index payload")
    index_digest = sha256(index)
    prefix = "dists/sosheskaz-trixie/main/binary-amd64/by-hash/SHA256/"
    downloads = []

    def download_index(url, destination):
        downloads.append(url)
        destination.write_bytes(index.read_bytes())

    with patch.dict(recover_previous_indexes.__globals__, fetch=download_index):
        recover_previous_indexes(
            {prefix + "Packages.gz": index_digest, prefix + index_digest: index_digest},
            output,
            work,
            "https://example.invalid/apt",
        )
    assert downloads == ["https://example.invalid/apt/" + prefix + index_digest]
    assert (output / "apt" / (prefix + index_digest)).read_bytes() == index.read_bytes()

    stage_live_indexes = publisher["stage_live_indexes"]
    noop = work / "noop"
    noop.mkdir()
    (noop / "InRelease").write_bytes(b"previous signed release")
    source_index = work / "source-index"
    source_index.write_bytes(b"source index payload")
    source_digest = sha256(source_index)
    paths = {
        f"main/binary-amd64/by-hash/SHA256/{index_digest}": index,
        f"main/source/by-hash/SHA256/{source_digest}": source_index,
    }

    def verify_release(*args):
        assert args[args.index("--assert-signer") + 1] == "signer"
        Path(args[args.index("--output") + 1]).write_text(
            "SHA256:\n"
            f" {index_digest} {index.stat().st_size} main/binary-amd64/Packages\n"
            f" {source_digest} {source_index.stat().st_size} main/source/Sources\n"
        )

    def download_verified_index(url, destination):
        path = url.removeprefix("https://example.invalid/apt/dists/sosheskaz-trixie/")
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_bytes(paths[path].read_bytes())

    staged = work / "noop-site"
    with patch.dict(
        stage_live_indexes.__globals__, run=verify_release, fetch=download_verified_index
    ):
        stage_live_indexes(noop, staged, "https://example.invalid/apt", "signer")
        dist = staged / "apt/dists/sosheskaz-trixie"
        assert (dist / "InRelease").read_bytes() == (noop / "InRelease").read_bytes()
        assert (dist / "main/binary-amd64/Packages").read_bytes() == index.read_bytes()
        assert (dist / "main/source/Sources").read_bytes() == source_index.read_bytes()
        source_index.write_bytes(b"unexpected source index")
        try:
            stage_live_indexes(noop, staged, "https://example.invalid/apt", "signer")
        except ValueError as error:
            assert "published index checksum mismatch" in str(error), str(error)
        else:
            raise AssertionError("no-op verification must reject different index bytes")

print("ok   reuse, upload, and retain immutable Trixie release assets")

# GnuPG silently truncates cleartext lines past 19995 characters; a signed
# file must decode to exactly what the publisher meant to sign.
clearsign = publisher["clearsign"]
with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    home = work / "gnupg"
    home.mkdir(mode=0o700)
    os.environ["GNUPGHOME"] = str(home)
    subprocess.run(
        ("gpg", "--batch", "--passphrase", "", "--quick-gen-key", "test", "ed25519", "sign", "never"),
        check=True,
        capture_output=True,
    )
    signer = subprocess.run(
        ("gpg", "--batch", "--with-colons", "--list-secret-keys"),
        check=True,
        capture_output=True,
        text=True,
    ).stdout.split("fpr:::::::::")[1].split(":")[0]
    gpg = ("gpg", "--batch", "--no-tty", "--local-user", signer)
    catalog = work / "catalog.json"
    catalog.write_text(json.dumps({"files": {"pool/a.deb": "x" * 64}}, indent=1) + "\n")
    clearsign(gpg, signer, catalog, work / "catalog.asc")
    catalog.write_text(json.dumps({"files": {"pool/a.deb": "x" * 20000}}) + "\n")
    try:
        clearsign(gpg, signer, catalog, work / "long.asc")
    except ValueError as error:
        assert "does not sign the complete catalog.json" in str(error), str(error)
    else:
        raise AssertionError("a truncated cleartext signature must be rejected")
    subprocess.run(("gpgconf", "--kill", "all"), check=False)

print("ok   reject cleartext signatures that drop part of their input")
PY
