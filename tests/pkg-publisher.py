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


def save():
    state.write_text(json.dumps(releases))


if args[0] == "api":
    endpoint = next(a for a in args if a.startswith("repos/"))
    if "--paginate" in args:
        assert "--slurp" in args and endpoint.endswith("/releases?per_page=100"), args
        print(json.dumps([releases]))
    elif "POST" in args:
        assert endpoint.endswith("/releases"), args
        fields = dict(a.split("=", 1) for a in args if "=" in a)
        release = {"id": len(releases) + 1, "assets": [], "draft": True,
                   "tag_name": fields["tag_name"], "prerelease": False,
                   "target_commitish": fields["target_commitish"]}
        assert fields["draft"] == "true", args
        releases.append(release)
        save()
        print(json.dumps(release))
    else:
        release = next(r for r in releases if endpoint.endswith(f"/releases/{r['id']}"))
        if "PATCH" in args:
            assert "draft=false" in args and "make_latest=false" in args, args
            assert release["draft"] and release["assets"], args
            release["draft"] = False
            save()
        print(json.dumps(release))
elif args[:2] == ["release", "upload"]:
    tag = args[2]
    release = next(r for r in releases if r["tag_name"] == tag)
    assert release["draft"] and "--clobber" not in args, args
    for i, path in enumerate(Path(a) for a in args[3:]):
        assert all(a["name"] != path.name for a in release["assets"]), args
        release["assets"].append({
            "name": path.name,
            "state": "uploaded",
            "digest": "sha256:" + hashlib.sha256(path.read_bytes()).hexdigest(),
            "fixture_bytes": path.read_bytes().hex(),
            "browser_download_url": (
                "https://github.com/sosheskaz/ubuntu-backports/releases/download/"
                f"{tag}/{path.name}"
            ),
        })
        save()
        if i == 0 and os.getenv("FAKE_GH_INTERRUPT") == "yes":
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
if url.hostname == "packages.example.test":
    file = Path(os.environ["FAKE_PAGES"]) / url.path[1:]
    if not file.exists():
        print("404", end="")
        sys.exit()
    output.write_bytes(file.read_bytes())
elif url.hostname == "github.com":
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


def invoke(plan, artifacts, site, env, *, dry_run=False, success=True):
    args = [sys.executable, str(PUBLISHER)]
    if dry_run:
        args.append("--dry-run")
    result = subprocess.run(
        [*args, plan, artifacts, site],
        check=False,
        env=env,
        capture_output=True,
        text=True,
    )
    assert (result.returncode == 0) == success, result.stderr
    return result


def main():
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        plan, artifacts = stage(work)
        for tool, code in (("gh", FAKE_GH), ("curl", FAKE_CURL)):
            stub = work / tool
            stub.write_text(f"#!{sys.executable}\n{code}")
            stub.chmod(0o755)
        live = work / "live"
        live.mkdir()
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
        state = work / "release-state.json"
        state.write_text("[]")
        env = os.environ | {
            "PATH": f"{work}:{os.environ['PATH']}",
            "GITHUB_REPOSITORY": "sosheskaz/ubuntu-backports",
            "GITHUB_SHA": "f" * 40,
            "FAKE_GH_STATE": str(state),
            "FAKE_PAGES": str(live),
            "GH_TOKEN": "fixture-token",
            "PKG_SITE_URL": "https://packages.example.test",
            "PKG_SIGNING_SHA256": hashlib.sha256(public_key.read_bytes()).hexdigest(),
            "PKG_BOOTSTRAP": "true",
        }

        # A secretless rehearsal stages real catalog-relative paths locally.
        preview = work / "preview"
        invoke(plan, artifacts, preview, env, dry_run=True)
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
        assert "missing corresponding sources" in missing_source.stderr
        assert state.read_text() == "[]" and not rejected.exists()
        required_source.write_bytes(source_bytes)

        # An interrupted upload resumes its draft without replacing existing bytes.
        interrupted_env = env | {"FAKE_GH_INTERRUPT": "yes"}
        invoke(plan, artifacts, rejected, interrupted_env, success=False)
        [draft] = json.loads(state.read_text())
        assert draft["draft"] and len(draft["assets"]) == 1 and not rejected.exists()
        site = work / "site"
        invoke(plan, artifacts, site, env)
        published = json.loads(state.read_text())
        assert {release["tag_name"] for release in published} == {TAG, OTHER_TAG}
        assert all(not release["draft"] for release in published)
        [freebsd] = [r for r in published if r["tag_name"] == TAG]
        assert {asset["name"] for asset in freebsd["assets"]} == {
            "swys.pkg",
            "source-corresponding.tar.gz",
        }
        assert (site / "_redirects").read_bytes() == (
            preview / "_redirects"
        ).read_bytes()
        invoke(plan, artifacts, work / "retry", env)
        assert json.loads(state.read_text()) == published

        # Until the live receipt is signed, changed bytes require a revision.
        (artifacts / "opnsense/packages/swys/swys-0.5.1.pkg").write_bytes(
            b"new payload"
        )
        rejected = work / "collision"
        failure = invoke(plan, artifacts, rejected, env, success=False)
        assert OTHER_TAG in failure.stderr and "revision" in failure.stderr
        assert json.loads(state.read_text()) == published and not rejected.exists()

        # After deployment, the signed input digest authorizes restoring the
        # original bytes to the staged path when the same build differs.
        receipt = live / "pkg-receipt.json"
        receipt.write_bytes((site / receipt.name).read_bytes())
        (live / "pkg-receipt.pub").write_bytes(public_key.read_bytes())
        subprocess.run(
            [
                "openssl",
                "dgst",
                "-sha256",
                "-sign",
                key,
                "-out",
                live / "pkg-receipt.sig",
                receipt,
            ],
            check=True,
        )
        recovered = work / "recovered"
        invoke(plan, artifacts, recovered, env | {"PKG_BOOTSTRAP": "false"})
        assert (
            recovered / CHANNELS["opnsense"] / "All" / OTHER_TAG / "swys.pkg"
        ).read_bytes() == b"swys for opnsense"
        assert (recovered / receipt.name).read_bytes() == receipt.read_bytes()

        # Changed inputs with the same version cannot use a previous signature.
        configured = json.loads(plan.read_text())
        original_digest = configured["channels"][1]["packages"][0]["input_digest"]
        configured["channels"][1]["packages"][0]["input_digest"] = "c" * 64
        plan.write_text(json.dumps(configured))
        invoke(plan, artifacts, rejected, env, success=False)
        configured["channels"][1]["packages"][0]["input_digest"] = original_digest
        plan.write_text(json.dumps(configured))

        # Even an exact GitHub API digest match cannot authorize changed bytes.
        modified = json.loads(state.read_text())
        changed_release = next(
            entry for entry in modified if entry["tag_name"] == OTHER_TAG
        )
        replacement = b"new payload"
        changed_release["assets"][0]["digest"] = (
            "sha256:" + hashlib.sha256(replacement).hexdigest()
        )
        changed_release["assets"][0]["fixture_bytes"] = replacement.hex()
        state.write_text(json.dumps(modified))
        assert (
            "does not have the expected bytes"
            in invoke(plan, artifacts, rejected, env, success=False).stderr
        )
        state.write_text(json.dumps(published))

        # Signature failure and an incomplete receipt both fail closed.
        receipt.write_text("{}")
        invoke(plan, artifacts, rejected, env, success=False)
        receipt.unlink()
        invoke(plan, artifacts, rejected, env, success=False)
        assert json.loads(state.read_text()) == published and not rejected.exists()


if __name__ == "__main__":
    main()
