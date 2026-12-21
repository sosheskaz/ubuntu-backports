#!/usr/bin/env python3
"""Stage the signed Trixie Pages site and publish its new GitHub Release assets."""

import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

SUITE = "sosheskaz-trixie"
ARCHES = ("amd64", "arm64")
DIGEST = re.compile(r"[a-f0-9]{64}")
PACKAGE = re.compile(r"[a-z0-9][a-z0-9+.-]+")
POOL_PATH = re.compile(r"pool/main/(?:[a-z0-9+._~%-]+/)+[a-z0-9A-Z+._~%-]+")
HASH_DIRECTORY = rf"dists/{SUITE}/main/(binary-(amd64|arm64|all)|source)/by-hash/(MD5Sum|SHA1|SHA256|SHA512)"
HASH_PATH = re.compile(rf"{HASH_DIRECTORY}/[a-f0-9]{{32,128}}")
HASH_ALIAS = re.compile(
    rf"{HASH_DIRECTORY}/(?:(?:Packages|Sources)(?:\.gz|\.bz2)?|Release)"
)


def run(*args, capture=False, **kwargs):
    return subprocess.run(
        args, check=True, text=True, capture_output=capture, **kwargs
    ).stdout


def sha256(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def fetch(url, path, *, missing_ok=False):
    path.parent.mkdir(parents=True, exist_ok=True)
    status = run(
        "curl",
        "--silent",
        "--show-error",
        "--location",
        "--proto",
        "=https",
        "--proto-redir",
        "=https",
        "--connect-timeout",
        "15",
        "--max-time",
        "120",
        "--retry",
        "3",
        "--output",
        str(path),
        "--write-out",
        "%{http_code}",
        url,
        capture=True,
    )
    if status == "404" and missing_ok:
        path.unlink(missing_ok=True)
        return False
    if status != "200":
        raise ValueError(f"{url}: HTTP {status}")
    return True


def uncached(url):
    # Cloudflare's edge can keep serving a replaced catalog or InRelease, but
    # it caches by full URL while Pages ignores the query when serving assets.
    run_id = os.environ.get("GITHUB_RUN_ID", "local")
    return f"{url}?publish={run_id}-{os.environ.get('GITHUB_RUN_ATTEMPT', '1')}"


def check_path(pattern, path):
    if not pattern.fullmatch(path) or any(
        part in (".", "..") for part in path.split("/")
    ):
        raise ValueError(f"unexpected archive path {path!r}")


def read_state(work, site, signer, bootstrap, pages_empty=False):
    state = work / "catalog.asc"
    release = work / "InRelease"
    # A never-deployed Pages project answers every path with an error, not
    # 404, so the first publication relies on the Pages API instead.
    if bootstrap and pages_empty:
        return {"packages": {}, "files": {}, "pool_history": {}, "by_hash": {}}
    if not fetch(uncached(f"{site}/catalog.asc"), state, missing_ok=bootstrap):
        if fetch(uncached(f"{site}/dists/{SUITE}/InRelease"), release, missing_ok=True):
            raise ValueError("the archive exists without signed publisher state")
        return {"packages": {}, "files": {}, "pool_history": {}, "by_hash": {}}
    clear = work / "catalog.json"
    run(
        "gpg",
        "--batch",
        "--assert-signer",
        signer,
        "--output",
        str(clear),
        "--decrypt",
        str(state),
    )
    previous = json.loads(clear.read_text())
    fetch(uncached(f"{site}/dists/{SUITE}/InRelease"), release)
    if previous["release_sha256"] != sha256(release):
        raise ValueError(
            "previous catalog and InRelease belong to different deployments"
        )
    # Legacy catalogs recorded just the active files. Start recording their
    # known identities permanently once a new catalog is signed.
    history = previous.setdefault("pool_history", previous["files"])
    if any(history.get(path) != entry for path, entry in previous["files"].items()):
        raise ValueError("active files disagree with published pool history")
    return previous


def clearsign(gpg, signer, source, target):
    run(*gpg, "--output", str(target), "--clearsign", str(source))
    # GnuPG truncates cleartext lines past 19995 characters and still exits 0,
    # so confirm the signed text decodes to exactly what was meant to be signed.
    signed = subprocess.run(
        ("gpg", "--batch", "--assert-signer", signer, "--decrypt", str(target)),
        check=True,
        capture_output=True,
    ).stdout
    if signed != source.read_bytes():
        raise ValueError(f"{target.name} does not sign the complete {source.name}")


def stage_live_indexes(work, output, site, signer):
    # The verified catalog binds this exact InRelease. Fetch the indexes it
    # names by hash so a no-op still verifies the currently published assets.
    live_release = work / "InRelease"
    release = work / "Release"
    run(
        "gpg",
        "--batch",
        "--assert-signer",
        signer,
        "--output",
        str(release),
        "--decrypt",
        str(live_release),
    )
    hashes = re.search(
        r"^SHA256:\n((?:[ \t]+[^\n]+\n)+)", release.read_text(), re.MULTILINE
    )
    if not hashes:
        raise ValueError("live Release has no SHA256 index digests")
    digests = {}
    for line in hashes[1].splitlines():
        digest, _, relative = line.split()
        digests[relative] = digest
    dist = f"dists/{SUITE}"
    for relative in ("main/binary-amd64/Packages", "main/source/Sources"):
        digest = digests.get(relative, "")
        if not DIGEST.fullmatch(digest):
            raise ValueError(f"live Release has no SHA256 digest for {relative}")
        index = Path(relative)
        target = output / "apt" / dist / index
        fetch(f"{site}/{dist}/{index.parent}/by-hash/SHA256/{digest}", target)
        if sha256(target) != digest:
            raise ValueError(f"published index checksum mismatch: {relative}")
    shutil.copyfile(live_release, output / "apt" / dist / "InRelease")


def field(path, name):
    for line in path.read_text().splitlines():
        if line.startswith(f"{name}: "):
            return line.split(": ", 1)[1]
    raise ValueError(f"{path} has no {name} field")


def packages_for_publish(inputs, expected, previous, import_dir):
    packages = previous["packages"].copy()
    for name, source in expected.items():
        first = inputs / f"trixie-{name}-amd64"
        second = inputs / f"trixie-{name}-arm64"
        if not first.is_dir() or not second.is_dir():
            raise ValueError(
                f"{name} is missing build artifacts for one or both architectures"
            )
        (dsc,) = (first / "source").glob("*.dsc")
        version = field(dsc, "Version")
        if field(dsc, "Source") != source:
            raise ValueError(f"unexpected source in {dsc}")
        files = []
        names = {}
        for arch, artifact in zip(ARCHES, (first, second), strict=True):
            binaries = sorted((artifact / "debs").glob("*.deb"))
            if not binaries:
                raise ValueError(f"{name} has no {arch} binaries")
            for binary in binaries:
                package, binary_source, binary_version, actual_arch = run(
                    "dpkg-deb",
                    "--show",
                    "--showformat",
                    "${Package}\\n${Source}\\n${Version}\\n${Architecture}\\n",
                    str(binary),
                    capture=True,
                ).splitlines()
                if (
                    binary_version != version
                    or (binary_source.split(" ", 1)[0] or package) != source
                    or actual_arch not in (arch, "all")
                ):
                    raise ValueError(f"unexpected package metadata in {binary}")
                if actual_arch == "all" and arch != "amd64":
                    continue
                names.setdefault(arch, set()).add(package)
                files.append(binary)
        if not all(names.get(arch) for arch in ARCHES):
            raise ValueError(f"{name} has an incomplete architecture set")
        if name in packages:
            prior = packages[name]
            if prior["source"] != source:
                raise ValueError(
                    f"changing the published source name for {name} requires migration"
                )
            if version == prior["version"]:
                continue
            run("dpkg", "--compare-versions", version, "gt", prior["version"])
        packages[name] = {"version": version, "source": source}
        files.extend((first / "source").iterdir())
        destination = import_dir / source
        destination.mkdir()
        for path in files:
            if path.is_symlink() or not path.is_file():
                raise ValueError(f"expected a regular build artifact: {path}")
            if path.name.endswith(
                (
                    ".deb",
                    ".dsc",
                    ".tar.gz",
                    ".tar.xz",
                    ".tar.bz2",
                    ".tar.zst",
                    ".diff.gz",
                )
            ):
                shutil.copyfile(path, destination / path.name)
    return {name: packages[name] for name in expected}


def recover_packages(previous, packages, import_dir, repo):
    unchanged = {
        info["source"]
        for name, info in packages.items()
        if previous["packages"].get(name) == info
    }
    for relative, prior in previous["files"].items():
        check_path(POOL_PATH, relative)
        parent = Path(relative).parent.name
        if parent not in unchanged:
            continue
        url, digest = prior["url"], prior["sha256"]
        if not re.fullmatch(
            rf"https://github\.com/{re.escape(repo)}/releases/download/trixie-[0-9]+-[0-9]+/[a-f0-9]{{64}}",
            url,
        ) or not DIGEST.fullmatch(digest):
            raise ValueError(f"unexpected previous asset {relative}")
        target = import_dir / parent / Path(relative).name
        fetch(url, target)
        if sha256(target) != digest:
            raise ValueError(f"published file checksum mismatch: {relative}")


def build_archive(work, import_dir, output):
    config = work / "aptly.conf"
    config.write_text(json.dumps({"rootDir": str(work / "aptly")}))
    command = ("aptly", f"-config={config}")
    run(*command, "repo", "create", "trixie")
    if any(import_dir.iterdir()):
        run(*command, "repo", "add", "trixie", str(import_dir))
    run(*command, "snapshot", "create", "trixie", "from", "repo", "trixie")
    run(
        *command,
        "publish",
        "snapshot",
        "-distribution=" + SUITE,
        "-component=main",
        "-origin=sosheskaz",
        "-label=sosheskaz",
        "-architectures=amd64,arm64,source",
        "-acquire-by-hash",
        "-skip-contents",
        "-skip-signing",
        "trixie",
        "apt",
    )
    shutil.copytree(work / "aptly/public/apt", output / "apt")


def recover_previous_indexes(prior_paths, output, work, site):
    for relative, digest in prior_paths.items():
        # Aptly keeps these aliases for its own cleanup logic. Legacy signed
        # catalogs can list them, but clients only request the digest paths.
        if HASH_ALIAS.fullmatch(relative):
            continue
        check_path(HASH_PATH, relative)
        dest = output / "apt" / relative
        if dest.exists():
            continue
        staged = work / "old-index"
        fetch(f"{site}/{relative}", staged)
        if sha256(staged) != digest:
            raise ValueError(f"published index checksum mismatch: {relative}")
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(staged, dest)


def release_files(output, pool_history, work, tag, sha):
    pool = output / "apt/pool"
    if not pool.exists():
        return {}
    files, new = {}, {}
    payloads = work / "payloads"
    payloads.mkdir()
    for path in sorted(pool.rglob("*")):
        if not path.is_file():
            continue
        relative = path.relative_to(output / "apt").as_posix()
        check_path(POOL_PATH, relative)
        digest = sha256(path)
        if relative in pool_history:
            entry = pool_history[relative]
            if digest != entry["sha256"]:
                raise ValueError(f"would replace published bytes at {relative}")
            files[relative] = entry
        else:
            files[relative] = {"sha256": digest, "asset": digest}
            if digest not in new:
                dest = payloads / digest
                shutil.copyfile(path, dest)
                new[digest] = dest

    if new:
        if len(new) > 1000:
            raise ValueError("GitHub allows at most 1000 assets per release")
        run(
            "gh",
            "release",
            "create",
            tag,
            "--target",
            sha,
            "--title",
            f"Trixie APT assets ({tag})",
            "--notes",
            "Package payloads for the signed Trixie APT archive.",
            "--draft",
            "--latest=false",
        )
        run("gh", "release", "upload", tag, *(str(path) for path in new.values()))
        run("gh", "release", "edit", tag, "--draft=false", "--latest=false")
        published = json.loads(
            run("gh", "release", "view", tag, "--json", "assets", capture=True)
        )
        urls = {
            asset["name"]: asset["url"]
            for asset in published["assets"]
            if asset["digest"] == "sha256:" + asset["name"]
        }
        if set(urls) != set(new):
            raise ValueError("GitHub did not confirm every release asset digest")
        for entry in files.values():
            if "asset" in entry:
                entry["url"] = urls[entry.pop("asset")]
    shutil.rmtree(pool)
    return files


# APT percent-encodes these pool path characters in lowercase, and Pages
# matches redirect sources literally, so each needs its own rule.
APT_QUOTED = str.maketrans({"%": "%25", "+": "%2b", "~": "%7e"})


def apt_request_path(path):
    return path.translate(APT_QUOTED)


def write_redirects(output, files, previous):
    rules = []
    for path, entry in sorted((previous | files).items()):
        for source in dict.fromkeys((path, apt_request_path(path))):
            rules.append(f"/apt/{source} {entry['url']} 302\n")
    if len(rules) > 2000:
        raise ValueError("the Cloudflare Pages limit is 2000 static redirects")
    (output / "_redirects").write_text("".join(rules))


def main():
    inputs, output, expected_file = map(Path, sys.argv[1:])
    expected = json.loads(expected_file.read_text())
    repo = os.environ["GITHUB_REPOSITORY"]
    sha = os.environ["GITHUB_SHA"]
    tag = f"trixie-{os.environ['GITHUB_RUN_ID']}-{os.environ['GITHUB_RUN_ATTEMPT']}"
    site = os.environ["APT_SITE_URL"].rstrip("/") + "/apt"
    key = os.environ["APT_SIGNING_FINGERPRINT"].upper()
    if not re.fullmatch(r"[A-F0-9]{40}", key) or not site.startswith("https://"):
        raise ValueError("the APT signer fingerprint and HTTPS site URL are required")
    if not isinstance(expected, dict) or not all(
        PACKAGE.fullmatch(key) and isinstance(value, str) and PACKAGE.fullmatch(value)
        for key, value in expected.items()
    ):
        raise ValueError("invalid Trixie build plan")

    output.mkdir()
    work = output.parent.resolve() / "staging"
    work.mkdir()
    imports = work / "packages"
    imports.mkdir()
    gpg = ("gpg", "--batch", "--no-tty", "--local-user", key)
    (output / "_headers").write_text(
        "/apt/catalog.asc\n  Cache-Control: no-cache\n"
        f"/apt/dists/{SUITE}/InRelease\n  Cache-Control: no-cache\n"
    )
    # Without a top-level 404.html, Pages serves index.html with 200 for
    # missing paths, and APT needs 404 for the optional indexes it probes.
    (output / "404.html").write_text("Not found\n")
    run("gpg", "--batch", "--list-secret-keys", key, capture=True)
    previous = read_state(
        work,
        site,
        key,
        os.getenv("APT_BOOTSTRAP") == "true",
        os.getenv("APT_PAGES_EMPTY") == "true",
    )
    packages = packages_for_publish(inputs, expected, previous, imports)
    publisher_digest = sha256(Path(__file__))
    if (
        previous.get("publisher_sha256") == publisher_digest
        and packages == previous["packages"]
    ):
        print("The signed live archive already contains the desired package set.")
        stage_live_indexes(work, output, site, key)
        return
    recover_packages(previous, packages, imports, repo)
    build_archive(work, imports, output)

    by_hash = {}
    for path in sorted((output / "apt/dists").rglob("by-hash/*/*")):
        relative = path.relative_to(output / "apt").as_posix()
        if path.is_file() and HASH_PATH.fullmatch(relative):
            by_hash[relative] = sha256(path)
    if not by_hash:
        raise ValueError("aptly did not generate by-hash indexes")
    recover_previous_indexes(previous["by_hash"], output, work, site)
    files = release_files(output, previous["pool_history"], work, tag, sha)
    write_redirects(output, files, previous["files"])

    dist = output / "apt/dists" / SUITE
    clearsign(gpg, key, dist / "Release", dist / "InRelease")
    run(
        *gpg,
        "--armor",
        "--output",
        str(dist / "Release.gpg"),
        "--detach-sign",
        str(dist / "Release"),
    )
    state = work / "next.json"
    state.write_text(
        json.dumps(
            {
                "packages": packages,
                "files": files,
                "pool_history": previous["pool_history"] | files,
                "by_hash": by_hash,
                "release_sha256": sha256(dist / "InRelease"),
                "publisher_sha256": publisher_digest,
            },
            # One entry per line keeps the catalog under GnuPG's cleartext
            # line limit as the pool grows.
            indent=1,
            sort_keys=True,
        )
        + "\n"
    )
    clearsign(gpg, key, state, output / "apt/catalog.asc")
    run(
        *gpg,
        "--output",
        str(output / "apt/archive-key.asc"),
        "--armor",
        "--export",
        key,
    )


if __name__ == "__main__":
    main()
