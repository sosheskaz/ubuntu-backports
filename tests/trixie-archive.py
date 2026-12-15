#!/usr/bin/env python3
"""Verify the native APT consumer with a throwaway signed redirected archive."""

import functools
import http.server
import os
import shutil
import subprocess
import tempfile
import threading
from pathlib import Path
from runpy import run_path

ROOT = Path(__file__).resolve().parents[1]
publisher = run_path(ROOT / "scripts/publish-trixie.py")
SUITE = publisher["SUITE"]


def run(*args, **kwargs):
    subprocess.run(args, check=True, **kwargs)


def package_inputs(work, version):
    artifact = work / "fixture"
    artifact.mkdir()
    tree = work / f"trixie-fixture-{version}"
    (tree / "debian/source").mkdir(parents=True)
    (tree / "debian/source/format").write_text("3.0 (native)\n")
    (tree / "debian/changelog").write_text(
        f"trixie-fixture ({version}) trixie; urgency=medium\n\n"
        "  * APT test package.\n\n"
        " -- Fixture <fixture@example.invalid>  Fri, 11 Dec 2026 12:00:00 +0000\n"
    )
    control = (
        "Package: trixie-fixture\n"
        "Maintainer: Fixture <fixture@example.invalid>\n"
        "Architecture: all\n"
        "Description: APT test package\n"
    )
    (tree / "debian/control").write_text(
        "Source: trixie-fixture\n"
        "Maintainer: Fixture <fixture@example.invalid>\n\n" + control
    )
    run("dpkg-source", "-b", str(tree), cwd=artifact)
    binary = work / "binary"
    (binary / "DEBIAN").mkdir(parents=True)
    (binary / "DEBIAN/control").write_text(control + f"Version: {version}\n")
    (binary / "usr/bin").mkdir(parents=True)
    (binary / "usr/bin/trixie-fixture").write_text(f"fixture v{version}\n")
    run(
        "dpkg-deb",
        "--root-owner-group",
        "--build",
        str(binary),
        str(artifact / f"trixie-fixture_{version}_all.deb"),
    )
    return artifact, control


class RedirectHandler(http.server.SimpleHTTPRequestHandler):
    def send_head(self):
        if self.path.startswith("/apt/pool/"):
            self.server.redirects.append(self.path)
            self.send_response(302)
            self.send_header("Location", "/release/" + Path(self.path).name)
            self.end_headers()
            return None
        return super().send_head()


def main(work):
    site = work / "site"
    redirect = functools.partial(RedirectHandler, directory=site)
    httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), redirect)
    httpd.redirects = []
    thread = threading.Thread(target=httpd.serve_forever, daemon=True)
    thread.start()

    gpg_home = work / "gpg"
    gpg_home.mkdir(mode=0o700)
    os.environ["GNUPGHOME"] = str(gpg_home)
    gpg = ("gpg", "--batch")
    run(
        *gpg,
        "--passphrase",
        "",
        "--quick-gen-key",
        "APT fixture <fixture@example.invalid>",
        "ed25519",
        "sign",
        "1d",
    )
    keyring = work / "archive.gpg"
    run(*gpg, "--output", str(keyring), "--export")

    for directory in (
        "etc/apt.conf.d",
        "etc/preferences.d",
        "state/lists/partial",
        "cache/archives/partial",
        "downloads",
    ):
        (work / directory).mkdir(parents=True)
    status = work / "status"
    status.touch()
    config = work / "apt.conf"
    config.write_text(
        f'Dir "{work}";\n'
        'Dir::Etc "etc";\n'
        'Dir::State "state";\n'
        f'Dir::State::status "{status}";\n'
        'Dir::Cache "cache";\n'
        'APT::Architecture "amd64";\n'
        'APT::Architectures { "amd64"; };\n'
        f'APT::Sandbox::User "{os.environ["USER"]}";\n'
    )
    os.environ["APT_CONFIG"] = str(config)
    (work / "etc/sources.list.d").mkdir()
    (work / "etc/sources.list.d/fixture.sources").write_text(
        "Types: deb deb-src\n"
        f"URIs: http://127.0.0.1:{httpd.server_port}/apt\n"
        f"Suites: {SUITE}\n"
        "Components: main\n"
        f"Signed-By: {keyring}\n"
    )

    try:
        for version in ("1", "2"):
            revision = work / version
            revision.mkdir()
            inputs, control = package_inputs(revision, version)
            stage = revision / "site"
            publisher["build_archive"](revision, inputs, stage)
            dist = stage / "apt/dists" / SUITE
            run(
                *gpg,
                "--output",
                str(dist / "InRelease"),
                "--clearsign",
                str(dist / "Release"),
            )
            # SimpleHTTPRequestHandler compares modification times at
            # one-second resolution. Model distinct deployments without a
            # sleep so APT's conditional GET sees the second signed index.
            deployed_at = 1_700_000_000 + int(version)
            os.utime(dist / "InRelease", (deployed_at, deployed_at))
            releases = stage / "release"
            releases.mkdir()
            for path in (stage / "apt/pool").rglob("*"):
                if path.is_file():
                    shutil.copyfile(path, releases / path.name)
            shutil.rmtree(stage / "apt/pool")
            if site.exists():
                shutil.rmtree(site)
            stage.rename(site)
            run("apt-get", "update", "--error-on=any")
            (accepted_release,) = (work / "state/lists").glob(
                f"*_dists_{SUITE}_InRelease"
            )
            assert (
                accepted_release.read_bytes()
                == (site / "apt/dists" / SUITE / "InRelease").read_bytes()
            )
            downloads = work / "downloads"
            if version == "1":
                run("apt-get", "download", "trixie-fixture", cwd=downloads)
                run(
                    "apt-get",
                    "source",
                    "--download-only",
                    "trixie-fixture",
                    cwd=downloads,
                )
                for name in (
                    "trixie-fixture_1_all.deb",
                    "trixie-fixture_1.dsc",
                    "trixie-fixture_1.tar.xz",
                ):
                    assert (downloads / name).read_bytes() == (
                        inputs / name
                    ).read_bytes()
                status.write_text(
                    control + "Version: 1\nStatus: install ok installed\n"
                )
            else:
                result = subprocess.check_output(
                    ["apt-get", "-s", "upgrade"],
                    text=True,
                    env=os.environ | {"LC_ALL": "C"},
                )
                assert "Inst trixie-fixture [1] (2 " in result, result
        assert {Path(path).name for path in httpd.redirects} == {
            "trixie-fixture_1_all.deb",
            "trixie-fixture_1.dsc",
            "trixie-fixture_1.tar.xz",
        }, httpd.redirects
    finally:
        httpd.shutdown()
        thread.join()
        httpd.server_close()
        run("gpgconf", "--kill", "all")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        main(Path(directory))
