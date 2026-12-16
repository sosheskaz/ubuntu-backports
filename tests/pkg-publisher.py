"""Exercise the pkg publisher using a local release service fixture."""

import hashlib
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

PUBLISHER = Path(__file__).resolve().parents[1] / "scripts/publish-pkg.py"
CHANNELS = {
    "freebsd": "pkg/freebsd/FreeBSD:15:amd64",
    "opnsense": "pkg/opnsense/26.7/FreeBSD:15:amd64",
}
TAG = "pkg-freebsd-amd64-swys-0.5.1"
OTHER_TAG = "pkg-opnsense26.7-amd64-swys-0.5.1"
RECEIPT = "pkg-receipt.json"


# Each command persists its remote state, including a partially uploaded draft.
FAKE_GH = r"""
import hashlib
import json
import os
import sys
from pathlib import Path

state = Path(os.environ["FAKE_GH_STATE"])
releases = json.loads(state.read_text())
args = sys.argv[1:]
read_only = os.getenv("FAKE_GH_READ_ONLY") == "yes"
receipt_name = "pkg-receipt.json"


def save():
    state.write_text(json.dumps(releases))


if args[0] == "api":
    endpoint = next(a for a in args if a.startswith("repos/"))
    if "--paginate" in args:
        assert "--slurp" in args, args
        if endpoint.endswith("/releases?per_page=100"):
            print(json.dumps([[r for r in releases if not (read_only and r["draft"])]]))
        else:
            assert endpoint.endswith("/git/matching-refs/tags/pkg-?per_page=100"), args
            tags = [r["tag_name"] for r in releases if not r["draft"]]
            if orphan := os.getenv("FAKE_GH_ORPHAN_TAG"):
                tags.append(orphan)
            print(json.dumps([[{"ref": f"refs/tags/{tag}"} for tag in tags]]))
    elif "POST" in args:
        assert not read_only and endpoint.endswith("/releases"), args
        fields = dict(a.split("=", 1) for a in args if "=" in a)
        release = {"id": len(releases) + 1, "assets": [], "draft": True,
                   "tag_name": fields["tag_name"], "prerelease": False,
                   "target_commitish": fields["target_commitish"]}
        assert fields["draft"] == "true", args
        releases.append(release)
        save()
        if os.getenv("FAKE_GH_INTERRUPT") == "create":
            sys.exit("simulated interruption after draft creation")
        print(json.dumps(release))
    elif "/releases/assets/" in endpoint:
        assert "Accept: application/octet-stream" in args, args
        asset = next(a for r in releases for a in r["assets"]
                     if endpoint.endswith(f"/releases/assets/{a['id']}"))
        sys.stdout.buffer.write(bytes.fromhex(asset["fixture_bytes"]))
    else:
        release = next(r for r in releases if endpoint.endswith(f"/releases/{r['id']}"))
        if "PATCH" in args:
            assert not read_only and release["draft"], args
            fields = dict(a.split("=", 1) for a in args if "=" in a)
            if "target_commitish" in fields:
                assert not release["assets"], args
                release["target_commitish"] = fields["target_commitish"]
            else:
                assert fields.get("draft") == "false" and fields.get("make_latest") == "false", args
                assert release["assets"][0]["name"] == receipt_name, args
                release["draft"] = False
            save()
        print(json.dumps(release))
elif args[:2] == ["release", "upload"]:
    tag = args[2]
    release = next(r for r in releases if r["tag_name"] == tag)
    assert not read_only and release["draft"] and "--clobber" not in args, args
    for path in map(Path, args[3:]):
        assert all(a["name"] != path.name for a in release["assets"]), args
        if path.name != receipt_name:
            assert release["assets"][0]["name"] == receipt_name, args
        release["assets"].append({
            "id": release["id"] * 100 + len(release["assets"]) + 1,
            "name": path.name,
            "state": "uploaded",
            "size": path.stat().st_size,
            "digest": "sha256:" + hashlib.sha256(path.read_bytes()).hexdigest(),
            "fixture_bytes": path.read_bytes().hex(),
            "browser_download_url": (
                "https://github.com/sosheskaz/ubuntu-backports/releases/download/"
                f"{tag}/{path.name}"
            ),
        })
        save()
        if path.name != receipt_name and os.getenv("FAKE_GH_INTERRUPT") == "payload":
            sys.exit("simulated interruption during asset upload")
else:
    sys.exit(f"unexpected command {args!r}")
"""


FAKE_CURL = r"""
import json
import os
import sys
from pathlib import Path
from urllib.parse import urlparse

args = sys.argv[1:]
url = urlparse(args[-1])
output = Path(args[args.index("--output") + 1])
assert url.scheme == "https", args
if url.hostname == "github.com":
    tag, name = url.path.split("/")[-2:]
    state = json.loads(Path(os.environ["FAKE_GH_STATE"]).read_text())
    release = next(r for r in state if r["tag_name"] == tag and not r["draft"])
    asset = next(a for a in release["assets"] if a["name"] == name)
    output.write_bytes(bytes.fromhex(asset["fixture_bytes"]))
else:
    sys.exit(f"unexpected fetch {args!r}")
print("200", end="")
"""


def stage(work):
    directory = work / "artifacts"
    directory.mkdir()
    channels = []
    for channel, release_tag in (("freebsd", TAG), ("opnsense", OTHER_TAG)):
        target = directory / channel
        packages = target / "packages/swys"
        packages.mkdir(parents=True)
        (packages / "swys-0.5.1.pkg").write_bytes(f"swys for {channel}".encode())
        channels.append(
            {
                "id": channel,
                "path": CHANNELS[channel],
                "packages": [
                    {
                        "id": "swys",
                        "name": "swys",
                        "origin": "sysutils/swys",
                        "version": "0.5.1",
                        "release_tag": release_tag,
                        "sources_required": channel == "freebsd",
                        "input_digest": ("a" if channel == "freebsd" else "b") * 64,
                    }
                ],
            }
        )
    sources = directory / "freebsd/sources/swys"
    sources.mkdir(parents=True)
    (sources / "corresponding.tar.gz").write_bytes(b"corresponding source")
    plan = work / "plan.json"
    plan.write_text(json.dumps({"channels": channels}))
    return plan, directory


def publisher(args, env, *, success=True):
    result = subprocess.run(
        [sys.executable, str(PUBLISHER), *args],
        check=False,
        env=env,
        capture_output=True,
        text=True,
        timeout=30,
    )
    assert (result.returncode == 0) == success, result.stderr
    return result


def invoke(plan, artifacts, site, env, *, dry_run=False, success=True):
    flags = ["--dry-run"] if dry_run else []
    return publisher([*flags, plan, artifacts, site], env, success=success)


def release_asset(releases, tag, name):
    release = next(release for release in releases if release["tag_name"] == tag)
    return next(asset for asset in release["assets"] if asset["name"] == name)


def replace_fixture_bytes(asset, contents, *, report_digest=True):
    asset["fixture_bytes"] = contents.hex()
    asset["size"] = len(contents)
    if report_digest:
        asset["digest"] = "sha256:" + hashlib.sha256(contents).hexdigest()


def main():
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        plan, artifacts = stage(work)
        for tool, code in (("gh", FAKE_GH), ("curl", FAKE_CURL)):
            stub = work / tool
            stub.write_text(f"#!{sys.executable}\n{code}")
            stub.chmod(0o755)
        key = work / "fixture-key.pem"
        public_key = work / "fixture-key.pub"
        subprocess.run(
            [
                "openssl",
                "genpkey",
                "-algorithm",
                "RSA",
                "-pkeyopt",
                "rsa_keygen_bits:2048",
                "-out",
                key,
            ],
            check=True,
            capture_output=True,
        )
        subprocess.run(
            ["openssl", "pkey", "-in", key, "-pubout", "-out", public_key], check=True
        )
        key.chmod(0o600)
        state = work / "release-state.json"
        state.write_text("[]")
        env = os.environ | {
            "PATH": f"{work}:{os.environ['PATH']}",
            "GITHUB_REPOSITORY": "sosheskaz/ubuntu-backports",
            "GITHUB_SHA": "f" * 40,
            "FAKE_GH_STATE": str(state),
            "GH_TOKEN": "fixture-token",
            "PKG_SIGNING_KEY_FILE": str(key),
            "PKG_SIGNING_SHA256": hashlib.sha256(public_key.read_bytes()).hexdigest(),
        }
        read_only = env | {"FAKE_GH_READ_ONLY": "yes"}
        del read_only["PKG_SIGNING_KEY_FILE"]

        # A secretless rehearsal stages real catalog-relative paths locally.
        preview = work / "preview"
        invoke(plan, artifacts, preview, read_only, dry_run=True)
        assert state.read_text() == "[]"
        for channel, tag in (("freebsd", TAG), ("opnsense", OTHER_TAG)):
            staged = preview / CHANNELS[channel] / "All" / tag / "swys.pkg"
            assert staged.read_bytes() == f"swys for {channel}".encode()
        redirects = (preview / "_redirects").read_text()
        assert "/pkg/freebsd/:abi/All/:tag/:asset " in redirects, redirects
        assert "/pkg/opnsense/26.7/:abi/All/:tag/:asset " in redirects, redirects
        assert (
            "https://github.com/sosheskaz/ubuntu-backports/releases/download/:tag/:asset 302"
            in redirects
        )

        # An incomplete build does not create a release or a site.
        extra = artifacts / "opnsense/packages/swys/stale.pkg"
        extra.write_bytes(b"leftover")
        rejected = work / "rejected"
        invoke(plan, artifacts, rejected, env, success=False)
        assert state.read_text() == "[]" and not rejected.exists()
        extra.unlink()
        required_source = artifacts / "freebsd/sources/swys/corresponding.tar.gz"
        source_bytes = required_source.read_bytes()
        required_source.unlink()
        missing_source = invoke(plan, artifacts, rejected, env, success=False)
        assert "missing corresponding sources" in missing_source.stderr, (
            missing_source.stderr
        )
        assert state.read_text() == "[]" and not rejected.exists()
        required_source.write_bytes(source_bytes)

        # A tag alone is not a release the publisher may take over.
        orphan_env = {"FAKE_GH_ORPHAN_TAG": TAG}
        orphan = publisher(
            ["--check-plan", plan], read_only | orphan_env, success=False
        )
        assert TAG in orphan.stderr and "tag" in orphan.stderr
        orphan = invoke(plan, artifacts, rejected, env | orphan_env, success=False)
        assert TAG in orphan.stderr and "tag" in orphan.stderr
        assert state.read_text() == "[]" and not rejected.exists()

        # An empty draft can take a new commit before the receipt commits bytes.
        interrupted = invoke(
            plan,
            artifacts,
            rejected,
            env | {"FAKE_GH_INTERRUPT": "create"},
            success=False,
        )
        assert "simulated interruption after draft creation" in interrupted.stderr
        [empty] = json.loads(state.read_text())
        assert empty["draft"] and not empty["assets"] and not rejected.exists()
        interrupted_env = env | {"FAKE_GH_INTERRUPT": "payload", "GITHUB_SHA": "e" * 40}
        interrupted = invoke(plan, artifacts, rejected, interrupted_env, success=False)
        assert "simulated interruption during asset upload" in interrupted.stderr, (
            interrupted.stderr
        )
        [draft] = json.loads(state.read_text())
        assert draft["draft"] and len(draft["assets"]) == 2 and not rejected.exists()
        assert draft["id"] == empty["id"] and draft["target_commitish"] == "e" * 40
        proof, uploaded = draft["assets"]
        assert proof["name"] == RECEIPT
        payload_paths = {
            "source-corresponding.tar.gz": required_source,
            "swys.pkg": artifacts / "freebsd/packages/swys/swys-0.5.1.pkg",
        }
        missing = next(
            path for name, path in payload_paths.items() if name != uploaded["name"]
        )
        missing_bytes = missing.read_bytes()
        missing.write_bytes(b"different rebuilt bytes for missing upload")
        failed_draft = invoke(plan, artifacts, rejected, env, success=False)
        assert TAG in failed_draft.stderr and str(draft["id"]) in failed_draft.stderr
        assert "original build artifacts" in failed_draft.stderr
        assert json.loads(state.read_text()) == [draft] and not rejected.exists()
        missing.write_bytes(missing_bytes)

        # GitHub may leave an asset in starter state when an upload is cut off.
        broken = json.loads(state.read_text())
        release_asset(broken, TAG, uploaded["name"])["state"] = "starter"
        state.write_text(json.dumps(broken))
        failed_starter = invoke(plan, artifacts, rejected, env, success=False)
        assert (
            TAG in failed_starter.stderr and str(draft["id"]) in failed_starter.stderr
        )
        assert (
            "starter" in failed_starter.stderr
            and "revision" not in failed_starter.stderr
        )
        assert json.loads(state.read_text()) == broken and not rejected.exists()
        state.write_text(json.dumps([draft]))

        # Keep committed uploads intact even when a new run rebuilds one.
        received = payload_paths[uploaded["name"]]
        received_bytes = received.read_bytes()
        received.write_bytes(b"fresh rebuild of an uploaded asset")
        site = work / "site"
        invoke(plan, artifacts, site, env | {"GITHUB_SHA": "d" * 40})
        received.write_bytes(received_bytes)
        published = json.loads(state.read_text())
        assert {release["tag_name"] for release in published} == {TAG, OTHER_TAG}
        assert all(not release["draft"] for release in published)
        [freebsd] = [r for r in published if r["tag_name"] == TAG]
        assert {asset["name"] for asset in freebsd["assets"]} == {
            RECEIPT,
            "swys.pkg",
            "source-corresponding.tar.gz",
        }
        assert freebsd["assets"][:2] == draft["assets"]
        assert (site / "_redirects").read_bytes() == (
            preview / "_redirects"
        ).read_bytes()
        invoke(plan, artifacts, work / "retry", env)
        assert json.loads(state.read_text()) == published

        # A later run recovers the original bytes even if the deployment
        # after publishing these releases never happened.
        (artifacts / "opnsense/packages/swys/swys-0.5.1.pkg").write_bytes(
            b"cold rebuild"
        )
        recovered = work / "recovered-without-deployment"
        invoke(plan, artifacts, recovered, env | {"GITHUB_SHA": "e" * 40})
        assert (
            recovered / CHANNELS["opnsense"] / "All" / OTHER_TAG / "swys.pkg"
        ).read_bytes() == b"swys for opnsense"
        assert json.loads(state.read_text()) == published
        rejected = work / "collision"

        # A PR sees version collisions without running builds or needing the key.
        publisher(["--check-plan", plan], read_only)
        wrong_key = publisher(
            ["--check-plan", plan],
            read_only | {"PKG_SIGNING_SHA256": "0" * 64},
            success=False,
        )
        assert "signing key" in wrong_key.stderr, wrong_key.stderr
        configured = json.loads(plan.read_text())
        original_digest = configured["channels"][1]["packages"][0]["input_digest"]
        configured["channels"][1]["packages"][0]["input_digest"] = "c" * 64
        plan.write_text(json.dumps(configured))
        preflight = publisher(["--check-plan", plan], read_only, success=False)
        assert OTHER_TAG in preflight.stderr and "revision" in preflight.stderr
        invoke(plan, artifacts, rejected, env, success=False)
        assert json.loads(state.read_text()) == published and not rejected.exists()
        configured["channels"][1]["packages"][0]["input_digest"] = original_digest
        plan.write_text(json.dumps(configured))

        # The HTTP payload itself must match, even with authentic API metadata.
        modified = json.loads(state.read_text())
        replace_fixture_bytes(
            release_asset(modified, OTHER_TAG, "swys.pkg"),
            b"new payload",
            report_digest=False,
        )
        state.write_text(json.dumps(modified))
        changed = invoke(plan, artifacts, rejected, env, success=False)
        assert OTHER_TAG in changed.stderr and "swys.pkg" in changed.stderr
        assert json.loads(state.read_text()) == modified and not rejected.exists()

        # A substituted release asset is detected before starting expensive builds.
        replacement = release_asset(modified, OTHER_TAG, "swys.pkg")
        replace_fixture_bytes(replacement, bytes.fromhex(replacement["fixture_bytes"]))
        state.write_text(json.dumps(modified))
        changed = publisher(["--check-plan", plan], read_only, success=False)
        assert OTHER_TAG in changed.stderr and "swys.pkg" in changed.stderr

        # An altered proof cannot authenticate, even when GitHub reports a
        # matching checksum for the proof's substituted bytes.
        modified = json.loads(state.read_text())
        proof = release_asset(modified, OTHER_TAG, RECEIPT)
        envelope = json.loads(bytes.fromhex(proof["fixture_bytes"]))
        envelope["receipt"]["input_digest"] = "d" * 64
        replace_fixture_bytes(proof, json.dumps(envelope).encode())
        state.write_text(json.dumps(modified))
        invalid_proof = publisher(["--check-plan", plan], read_only, success=False)
        assert "signature" in invalid_proof.stderr

        # Neither preflight nor publication will adopt a public release with
        # assets and no authenticated receipt.
        modified = json.loads(json.dumps(published))
        release = next(entry for entry in modified if entry["tag_name"] == OTHER_TAG)
        release["assets"] = [
            asset for asset in release["assets"] if asset["name"] != RECEIPT
        ]
        state.write_text(json.dumps(modified))
        missing_proof = publisher(["--check-plan", plan], read_only, success=False)
        assert OTHER_TAG in missing_proof.stderr and "receipt" in missing_proof.stderr
        assert "receipt" in invoke(plan, artifacts, rejected, env, success=False).stderr
        assert json.loads(state.read_text()) == modified and not rejected.exists()


if __name__ == "__main__":
    main()
